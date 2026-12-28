import Foundation
import CoreGraphics

/// Fresh observations only. A failed AX fullscreen read is nil, not false.
public struct FullscreenWindow {
    public var identity: WindowIdentity
    public var frame: CGRect
    public var native: Bool?
    public var customStructure: Bool?
    public var eligible: Bool
    public init(identity: WindowIdentity, frame: CGRect, native: Bool?, customStructure: Bool?, eligible: Bool) {
        self.identity = identity; self.frame = frame; self.native = native
        self.customStructure = customStructure; self.eligible = eligible
    }
}
public struct FullscreenSurface {
    public var id: UInt32
    public var pid: Int32
    public var frame: CGRect
    public var ordinary: Bool
    public init(id: UInt32, pid: Int32, frame: CGRect, ordinary: Bool) {
        self.id = id; self.pid = pid; self.frame = frame; self.ordinary = ordinary
    }
}

/// Classifies fullscreen independently from the taskbar's retained window inventory.
public struct FullscreenDetector {
    private struct State {
        var window: FullscreenWindow
        var display: DisplayGeometry
        var since: TimeInterval
        var lastValid: TimeInterval
        var confirmed: Bool
        var native: Bool
    }
    private var states: [WindowIdentity: State] = [:]
    public private(set) var hiddenDisplays = Set<UInt32>()
    public private(set) var fullscreenWindows = Set<WindowIdentity>()
    public private(set) var unconfirmedDisplays = Set<UInt32>()
    public private(set) var reasons: [UInt32: String] = [:]
    public private(set) var needsFollowup = false
    public static let confirmedCheckInterval: TimeInterval = 2
    public private(set) var followupInterval = Self.confirmedCheckInterval
    public init() {}
    public mutating func reset() { self = Self() }

    public mutating func observe(windows: [FullscreenWindow], surfaces: [FullscreenSurface]?,
                                displays: [DisplayGeometry], runningPIDs: Set<Int32>,
                                successfulPIDs: Set<Int32>, closed: Set<WindowIdentity> = [],
                                scannedPIDs: Set<Int32>? = nil, processLaunches: [Int32:TimeInterval] = [:],
                                presentingPID: Int32?, frontPID: Int32?, now: TimeInterval) {
        let previousHidden = hiddenDisplays
        var next: [WindowIdentity: State] = [:]
        let fresh = Dictionary(uniqueKeysWithValues: windows.map { ($0.identity, $0) })
        hiddenDisplays = []; fullscreenWindows = []; unconfirmedDisplays = []
        reasons = [:]; needsFollowup = false; followupInterval = Self.confirmedCheckInterval
        for id in Set(fresh.keys).union(states.keys) where runningPIDs.contains(id.pid) && !closed.contains(id) {
            if let launched = processLaunches[id.pid], launched != id.launched { continue }
            let w = fresh[id]
            let previous = states[id]
            let surfaceIndex = surfaces?.firstIndex { $0.id == id.windowID && $0.pid == id.pid }
            // A successful server query proves absence even when AX is temporarily unavailable.
            if surfaces != nil && surfaceIndex == nil { continue }
            if w?.eligible == false { continue }
            let uncertain = surfaces == nil || w?.native == nil || (w?.native == false && w?.customStructure == nil)
            var state: State
            if w == nil, let scannedPIDs, !scannedPIDs.contains(id.pid),
               let old = previous, let index = surfaceIndex, let surfaces,
               displays.contains(old.display) {
                // A local scan deliberately omitted this app; it did not fail AX.
                // Preserve its classification without confirming or refreshing its
                // evidence age. Fresh server absence, geometry and stacking still apply.
                guard old.native || (Self.covers(surfaces[index].frame, old.display.frame) &&
                    (presentingPID == id.pid || frontPID != id.pid)) else { continue }
                state = old; needsFollowup = true; followupInterval = min(followupInterval, 0.2)
            } else if uncertain {
                // Never confirm from missing evidence; expire prior confirmation after one second.
                guard let old = previous, old.confirmed, now-old.lastValid < 1,
                      displays.contains(old.display),
                      w == nil || Self.covers(w!.frame, old.window.frame),
                      w != nil || !successfulPIDs.contains(id.pid) else { continue }
                state = old; needsFollowup = true; followupInterval = 0.2
            } else {
                guard let w, let display = Geometry.owner(of: w.frame, displays: displays) else { continue }
                let same = previous?.display == display && previous.map { Self.covers($0.window.frame, w.frame) } == true
                if w.native == true {
                    // Native fullscreen is authoritative and deliberately bypasses full-display geometry.
                    state = State(window: w, display: display, since: now, lastValid: now, confirmed: true, native: true)
                } else {
                    guard w.customStructure == true, Self.covers(w.frame, display.frame),
                          let index = surfaceIndex, let surfaces,
                          Self.covers(surfaces[index].frame, display.frame) else { continue }
                    let supported = presentingPID == id.pid
                    let retained = same && previous?.confirmed == true && previous?.native == false
                    // Presentation options describe the active app. Focus on another display must
                    // not erase an already confirmed fullscreen window, or confirm a new one.
                    guard supported || (retained && frontPID != id.pid) else { continue }
                    let since = same && previous?.native == false ? previous!.since : now
                    state = State(window: w, display: display, since: since, lastValid: now,
                                  confirmed: retained || (supported && now-since >= 0.3), native: false)
                    needsFollowup = true
                    if !state.confirmed { followupInterval = min(followupInterval, 0.35) }
                }
            }
            next[id] = state
            guard state.confirmed else { unconfirmedDisplays.insert(state.display.id); continue }
            fullscreenWindows.insert(id)
            let blocked: Bool
            if let surfaces, let index = surfaceIndex {
                blocked = surfaces.prefix(index).contains {
                    $0.pid != id.pid && $0.ordinary && Geometry.area($0.frame.intersection(state.display.frame)) > 10_000
                }
            } else { blocked = !previousHidden.contains(state.display.id) }
            if !blocked {
                hiddenDisplays.insert(state.display.id)
                reasons[state.display.id] = state.native ? "native" : "custom-confirmed"
            } else if reasons[state.display.id] == nil { reasons[state.display.id] = "ordinary-app-ahead" }
        }
        states = next
    }
    private static func covers(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX-b.minX) <= 2 && abs(a.minY-b.minY) <= 2 && abs(a.maxX-b.maxX) <= 2 && abs(a.maxY-b.maxY) <= 2
    }
}
