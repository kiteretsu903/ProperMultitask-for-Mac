import AppKit
import Darwin
import TaskbarCore

enum ProcessLaunch {
    static func kernelTime(_ pid: Int32) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,size) == size, info.pbi_start_tvsec > 0 else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec)/1_000_000
    }
    static func matches(_ identity: WindowIdentity, app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.processIdentifier == identity.pid,
              let kernel = kernelTime(identity.pid) else { return false }
        return kernel == identity.launched
    }
}

struct NativeWindowKey: Hashable {
    var pid: Int32
    var id: UInt32
    init(_ identity: WindowIdentity) { pid = identity.pid; id = identity.windowID }
}

struct WindowServerEvidence {
    var alpha: Double?
    var onScreen: Bool?
}

enum WindowClosureValidation {
    static func confirmedClosed(elements: [WindowIdentity:AXUIElement], present: Set<WindowIdentity>,
                                successfulPIDs: Set<Int32>) -> Set<WindowIdentity> {
        var closed = Set<WindowIdentity>()
        for (id,element) in elements {
            // An unsuccessful enumeration cannot confirm closure. Check before
            // IPC, otherwise one hung app costs another timeout per cached window.
            guard !present.contains(id), successfulPIDs.contains(id.pid) else { continue }
            // Invalid AX is stronger than server-list presence: AppKit may keep
            // an ordered-out backing window after close. Other errors are unknown.
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element,kAXRoleAttribute as CFString,&value) == .invalidUIElement {
                closed.insert(id)
            }
        }
        return closed
    }
}

struct WindowAdmission {
    private var admitted = Set<WindowIdentity>()
    private var deferred: [WindowIdentity:TimeInterval] = [:]
    private(set) var needsFollowup = false
    mutating func beginScan() { needsFollowup = false }
    mutating func includes(_ id: WindowIdentity, evidence: WindowServerEvidence?, minimized: Bool,
                           appHidden: Bool, now: TimeInterval) -> Bool {
        // Off-screen alone never means auxiliary: it includes other Spaces,
        // hidden applications and minimized windows.
        if admitted.contains(id) || minimized || evidence?.alpha.map({ $0 > 0 }) == true {
            admitted.insert(id); deferred[id] = nil; return true
        }
        // Once positively identified as never-visible, merely hiding its app
        // or moving off-screen must not promote the helper to a taskbar item.
        if deferred[id] == nil && (appHidden || evidence?.onScreen == false) {
            admitted.insert(id); return true
        }
        if (evidence?.alpha == 0 && evidence?.onScreen == true) || deferred[id] != nil {
            let since = deferred[id] ?? now
            deferred[id] = since
            // Retry a new window's fade-in promptly, but do not poll permanent
            // invisible helpers forever. The normal scan remains a fallback.
            needsFollowup = needsFollowup || now-since < 1
            return false
        }
        admitted.insert(id); return true // No positive invisibility evidence.
    }
    mutating func invalidate(_ id: WindowIdentity) { admitted.remove(id); deferred[id] = nil }
    mutating func retain(_ identities: Set<WindowIdentity>) {
        admitted.formIntersection(identities)
        deferred = deferred.filter { identities.contains($0.key) }
    }
}

extension WindowScan {
    func normalized() -> WindowScan {
        var result = self
        var candidates: [NativeWindowKey:TrackedWindow] = [:], order: [NativeWindowKey] = []
        var conflicts = Set<NativeWindowKey>()
        for window in windows {
            let key = NativeWindowKey(window.identity)
            if let old = candidates[key] {
                if old.identity != window.identity { conflicts.insert(key); result.successfulPIDs.remove(key.pid) }
            } else { order.append(key) }
            candidates[key] = window
        }
        result.windows = order.filter { !conflicts.contains($0) }.compactMap { candidates[$0] }
        return result
    }
}

// A surface is evidence for activating its application, never a window action target.
struct WindowServerApp: Equatable {
    let identity: WindowIdentity
    let bundleID: String
    let name: String
    let frame: CGRect
    let spaces: [UInt64]
    let onScreen: Bool
    let focused: Bool

    static func frame(from row: NSDictionary, retaining: Bool) -> CGRect? {
        guard (row[kCGWindowLayer] as? NSNumber)?.intValue == 0,
              let alpha = (row[kCGWindowAlpha] as? NSNumber)?.doubleValue, alpha > 0,
              let bounds = row[kCGWindowBounds] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty,
              retaining || (frame.size.width >= 320 && frame.size.height >= 180) else { return nil }
        return frame
    }

    var runningApplication: NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: identity.pid),
              ProcessLaunch.matches(identity,app: app) else { return nil }
        return app
    }
}

struct WindowServerFallback {
    private enum Inspection: Equatable {
        case waiting(until: TimeInterval), capturing(UUID, retry: Bool), retry, visible, rejected
    }
    private var pending: (id: WindowIdentity, inspection: Inspection)?
    private var clearSurfaces = Set<WindowIdentity>()
    private(set) var apps: [String:WindowServerApp] = [:]

    var isEmpty: Bool { pending == nil && apps.isEmpty && clearSurfaces.isEmpty }

    var confirmation: (id: WindowIdentity, deadline: TimeInterval)? {
        guard let pending, case .waiting(let deadline) = pending.inspection else { return nil }
        return (pending.id, deadline)
    }

    var capturing: WindowIdentity? {
        guard case .capturing = pending?.inspection else { return nil }
        return pending?.id
    }

    mutating func complete(token: UUID, evidence: WindowContentEvidence) -> Bool {
        guard let current = pending, case .capturing(token, let retry) = current.inspection else { return false }
        switch evidence {
        case .visible: pending?.inspection = .visible
        case .clear:
            // A transparent overlay may be in front of a real document.
            clearSurfaces.insert(current.id)
            pending = nil
        case .unavailable:
            // Only the next ordinary observation may retry. Never schedule scans on failure.
            pending?.inspection = retry ? .rejected : .retry
            return false
        }
        return true
    }

    // Only accepted scans may advance discovery. A capture result requires another
    // live observation before publication, including a fresh AX enumeration failure.
    mutating func update(_ scan: WindowScan, windows: [TrackedWindow], excluded: Set<String>,
                         displays: [DisplayGeometry], active: [UInt32:UInt64], now: TimeInterval)
        -> (id: WindowIdentity, token: UUID)? {
        let known = Set(windows.map(\.bundleID)).union(excluded)
        func enumerated(_ pid: Int32) -> Bool {
            !scan.lifecycleOnly && scan.processLaunches[pid] != nil && !scan.failedWindowLists.contains(pid)
        }
        for (bundle,app) in apps {
            let id = app.identity
            if known.contains(bundle) || !scan.runningPIDs.contains(id.pid) ||
                scan.processLaunches[id.pid].map({ $0 != id.launched }) == true ||
                enumerated(id.pid) || scan.serverWindowIDs?.contains(id.windowID) == false {
                apps[bundle] = nil
                continue
            }
            guard let observations = scan.fallbackSurfaces[id.pid] else { continue }
            guard let current = observations.first(where: { $0.identity == id }),
                  let owner = Geometry.owner(of:current.frame,displays:displays) else {
                apps[bundle] = nil
                continue
            }
            // A closed AppKit window may keep an ordered-out backing surface.
            // Only confirmed membership elsewhere explains an off-screen surface.
            guard let space = active[owner.id], !current.spaces.isEmpty else { continue }
            apps[bundle] = current.onScreen || !current.spaces.contains(space) ? current : nil
        }
        clearSurfaces = clearSurfaces.filter {
            scan.runningPIDs.contains($0.pid) && !enumerated($0.pid) &&
                (scan.lifecycleOnly || scan.frontPID == $0.pid) && scan.serverWindowIDs?.contains($0.windowID) != false
        }
        guard !scan.lifecycleOnly else { return nil }
        if let id = pending?.id, scan.frontPID != id.pid || !scan.runningPIDs.contains(id.pid) ||
            scan.serverWindowIDs?.contains(id.windowID) == false { pending = nil }
        guard let pid = scan.frontPID else { return nil }
        if enumerated(pid) { pending = nil; return nil }
        guard scan.failedWindowLists.contains(pid), let candidates = scan.fallbackSurfaces[pid] else { return nil }
        guard let app = candidates.first(where: {
            guard $0.onScreen, !clearSurfaces.contains($0.identity), let owner = Geometry.owner(of:$0.frame,displays:displays),
                  let space = active[owner.id] else { return false }
            return $0.spaces.contains(space)
        }), !known.contains(app.bundleID), apps[app.bundleID] == nil else {
            pending = nil
            return nil
        }
        if pending?.id != app.identity { pending = (app.identity,.waiting(until: now + 0.45)) }
        switch pending?.inspection {
        case .waiting(let deadline) where now < deadline:
            break
        case .waiting, .retry:
            let token = UUID()
            pending = (app.identity,.capturing(token, retry: pending?.inspection == .retry))
            return (app.identity,token)
        case .visible:
            apps[app.bundleID] = app
            pending = nil
        default: break
        }
        return nil
    }
}
