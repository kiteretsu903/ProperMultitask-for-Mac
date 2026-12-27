import AppKit
import ApplicationServices
import IOKit

enum ShelfDesktopMode: String { case unknown, normal, showDesktop, missionControl }

struct ShelfGestureSystemSettings: Equatable {
    var occupiedSwipeFingers: Set<Int> = []

    var hasTrackpad = false

    @MainActor var availableSwipeFingers: Int? {
        guard hasTrackpad, !occupiedSwipeFingers.isSuperset(of: [3, 4]) else { return nil }
        return WindowGlobalGesture.smartDefaultFingers(occupied: occupiedSwipeFingers)
    }

    static func read(sync: Bool = true) -> Self {
        let keys = [
            ("TrackpadThreeFingerHorizSwipeGesture", 3),
            ("TrackpadThreeFingerVertSwipeGesture", 3),
            ("TrackpadThreeFingerDrag", 3),
            ("TrackpadFourFingerHorizSwipeGesture", 4),
            ("TrackpadFourFingerVertSwipeGesture", 4),
        ]
        var result = Self()
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(iterator) }
        var synchronizedDomains = Set<String>()
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            let fourFinger = (IORegistryEntryCreateCFProperty(device, "TrackpadFourFingerGestures" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.boolValue == true
            let threeFingerDrag = (IORegistryEntryCreateCFProperty(device, "TrackpadThreeFingerDrag" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.boolValue != nil
            let multitouchPrefs = IORegistryEntryCreateCFProperty(device, "MultitouchPreferences" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            guard fourFinger || threeFingerDrag || multitouchPrefs != nil else {
                continue
            }
            result.hasTrackpad = true
            let effective = multitouchPrefs as? [String: Any]
            var fallbackDomain: CFString?
            if let builtIn = (IORegistryEntryCreateCFProperty(device, "MT Built-In" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.boolValue {
                let name = builtIn ? "com.apple.AppleMultitouchTrackpad" : "com.apple.driver.AppleBluetoothMultitouch.trackpad"
                let domain = (builtIn ? "com.apple.AppleMultitouchTrackpad" : "com.apple.driver.AppleBluetoothMultitouch.trackpad") as CFString
                if sync, synchronizedDomains.insert(name).inserted {
                    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                }
                fallbackDomain = domain
            }
            for (key, fingers) in keys {
                if let effectiveValue = effective?[key] as? NSNumber {
                    if effectiveValue.intValue > 0 { result.occupiedSwipeFingers.insert(fingers) }
                    continue
                }
                if let fallbackDomain {
                    let value = CFPreferencesCopyValue(key as CFString, fallbackDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                        ?? CFPreferencesCopyValue(key as CFString, fallbackDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                    if ((value as? NSNumber)?.intValue ?? 0) > 0 {
                        result.occupiedSwipeFingers.insert(fingers)
                    }
                }
            }
        }
        return result
    }
}

/// Thread-safe SkyLight probe that compares layer-0 window bounds against
/// WindowServer transforms on the target display. This detects macOS 27.3+
/// Show Desktop and Mission Control even when Dock AX notifications stay silent.
final class ShelfDesktopProbe: @unchecked Sendable {
    enum Result: Equatable {
        case normal(windowCount: Int)
        case displaced
        case unavailable
    }

    static let shared = ShelfDesktopProbe()

    private typealias Connection = @convention(c) () -> UInt32
    private typealias Transform = @convention(c) (UInt32, UInt32, UnsafeMutablePointer<CGAffineTransform>) -> Int32

    private let handle: UnsafeMutableRawPointer?
    private let connection: Connection?
    private let transform: Transform?
    private let ownPID = getpid()
    private let cacheLock = NSLock()
    private var cached: (displayID: CGDirectDisplayID, time: TimeInterval, result: Result)?

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
        self.handle = handle
        self.connection = handle.flatMap { dlsym($0, "CGSMainConnectionID") }.map { unsafeBitCast($0, to: Connection.self) }
        self.transform = handle.flatMap { dlsym($0, "CGSGetWindowTransform") }.map { unsafeBitCast($0, to: Transform.self) }
    }

    deinit {
        if let handle { dlclose(handle) }
    }

    func probe(displayID: CGDirectDisplayID? = nil, pointer: CGPoint? = nil, maxAge: TimeInterval = 0) -> Result {
        let resolvedDisplayID = displayID ?? Self.displayID(for: pointer)
        let now = ProcessInfo.processInfo.systemUptime
        if maxAge > 0, let entry = cacheLock.withLock({ cached }),
           entry.displayID == resolvedDisplayID, now - entry.time <= maxAge {
            return entry.result
        }

        let result = evaluate(displayID: resolvedDisplayID)
        cacheLock.withLock {
            cached = (resolvedDisplayID, now, result)
        }
        return result
    }

    private func evaluate(displayID: CGDirectDisplayID) -> Result {
        guard let connection, let transform,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return .unavailable
        }
        let conn = connection()
        let displayBounds = CGDisplayBounds(displayID)
        var normalCount = 0
        var displacedCount = 0

        for window in windows {
            let owner = window[kCGWindowOwnerName as String] as? String
            let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue
            let alpha = (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0
            let boundsValue = window[kCGWindowBounds as String] as? [String: Any]
            let rect = boundsValue.flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .zero
            if Self.isShowDesktopOverlay(
                owner: owner,
                name: window[kCGWindowName as String] as? String,
                layer: layer,
                alpha: alpha,
                rect: rect,
                displayBounds: displayBounds
            ) {
                return .displaced
            }

            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != ownPID,
                  owner != "Dock",
                  layer == 0,
                  alpha > 0.1,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  rect.width > 80, rect.height > 60 else { continue }

            var pose = CGAffineTransform.identity
            guard transform(conn, id, &pose) == 0 else { continue }

            let originRect = (pose.tx.isFinite && pose.ty.isFinite)
                ? CGRect(origin: CGPoint(x: -pose.tx, y: -pose.ty), size: rect.size)
                : .null
            guard rect.intersects(displayBounds) || (!originRect.isNull && originRect.intersects(displayBounds)) else { continue }

            let identityMatch = abs(pose.a - 1) < 0.001
                && abs(pose.d - 1) < 0.001
                && abs(pose.b) < 0.001
                && abs(pose.c) < 0.001
                && abs(pose.tx + rect.minX) < 1
                && abs(pose.ty + rect.minY) < 1
            if identityMatch {
                normalCount += 1
            } else {
                displacedCount += 1
            }
        }

        if displacedCount > 0 && normalCount == 0 {
            return .displaced
        }
        return .normal(windowCount: normalCount)
    }

    static func isShowDesktopOverlay(
        owner: String?,
        name: String?,
        layer: Int?,
        alpha: Double,
        rect: CGRect,
        displayBounds: CGRect
    ) -> Bool {
        guard owner == "WindowManager", alpha > 0.1, rect.intersects(displayBounds) else { return false }
        if let name, !name.isEmpty {
            return name == "ShowDesktopOverlay"
        }
        return layer == 18
            && abs(rect.width - displayBounds.width) < 2
            && abs(rect.height - displayBounds.height) < 2
    }

    static func classify(normalCount: Int, displacedCount: Int, axMode: ShelfDesktopMode) -> ShelfDesktopMode {
        if displacedCount > 0 && normalCount == 0 {
            return axMode == .missionControl ? .missionControl : .showDesktop
        }
        if normalCount > 0 {
            return .normal
        }
        if (axMode == .showDesktop || axMode == .missionControl) { return axMode }
        return .normal
    }

    static func classifyUnavailable(axMode: ShelfDesktopMode, previousMode: ShelfDesktopMode) -> ShelfDesktopMode {
        if axMode == .showDesktop || axMode == .missionControl { return axMode }
        if previousMode == .showDesktop || previousMode == .missionControl { return previousMode }
        return axMode == .normal ? .normal : .unknown
    }

    private static func displayID(for pointer: CGPoint?) -> CGDirectDisplayID {
        let location = pointer ?? CGEvent(source: nil)?.location
        var count: UInt32 = 0
        if let location, CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 {
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            var actual: UInt32 = 0
            if CGGetActiveDisplayList(count, &ids, &actual) == .success {
                for id in ids.prefix(Int(actual)) where CGDisplayBounds(id).contains(location) {
                    return id
                }
            }
        }
        return CGMainDisplayID()
    }
}

@MainActor protocol ShelfDesktopMonitoring: AnyObject {
    var mode: ShelfDesktopMode { get }
    var changed: (() -> Void)? { get set }
    func setTargetDisplay(_ provider: (@Sendable () -> CGDirectDisplayID?)?)
    func start() -> Bool
    func check()
    func stop()
    nonisolated func allowsInterception() -> Bool
}

extension ShelfDesktopMonitoring {
    func setTargetDisplay(_ provider: (@Sendable () -> CGDirectDisplayID?)?) {}
}

private let shelfDesktopCallback: AXObserverCallback = { _, _, name, context in
    guard let context else { return }
    MainActor.assumeIsolated {
        Unmanaged<ShelfDesktopObserver>.fromOpaque(context).takeUnretainedValue().receive(name as String)
    }
}

/// Dock's undocumented AX Exposé notifications are supplemented by live
/// SkyLight transform probing because
/// macOS 27.3 can leave those AX notifications silent.
@MainActor final class ShelfDesktopObserver: ShelfDesktopMonitoring {
    private(set) var mode: ShelfDesktopMode = .unknown
    var changed: (() -> Void)?
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var dockPID: pid_t = 0
    private var lastAttachAttempt = 0.0
    private let stateLock = NSLock()
    private nonisolated(unsafe) var axMode: ShelfDesktopMode = .unknown
    private nonisolated(unsafe) var observedMode: ShelfDesktopMode = .unknown
    private nonisolated(unsafe) var targetDisplayProvider: (@Sendable () -> CGDirectDisplayID?)?
    private let names = ["AXExposeShowDesktop", "AXExposeExit", "AXExposeShowAllWindows", "AXExposeShowFrontWindows"]

    func setTargetDisplay(_ provider: (@Sendable () -> CGDirectDisplayID?)?) {
        stateLock.withLock { targetDisplayProvider = provider }
    }

    @discardableResult func start() -> Bool {
        stop()
        _ = attachAXObserver()
        reconcileMode(maxAge: 0.15)
        return true
    }

    private func attachAXObserver() -> Bool {
        guard WindowControlPermission.granted, let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        var observer: AXObserver?
        guard AXObserverCreate(dock.processIdentifier, shelfDesktopCallback, &observer) == .success, let observer else { return false }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var registered: [String] = []
        for name in names {
            guard AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else {
                for old in registered { AXObserverRemoveNotification(observer, app, old as CFString) }
                return false
            }
            registered.append(name)
        }
        self.observer = observer
        self.application = app
        self.dockPID = dock.processIdentifier
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return true
    }

    private func detachAXObserver() {
        if let observer, let application {
            for name in names { AXObserverRemoveNotification(observer, application, name as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        application = nil
        dockPID = 0
    }

    func receive(_ notification: String) {
        let next: ShelfDesktopMode?
        switch notification {
        case "AXExposeShowDesktop": next = .showDesktop
        case "AXExposeExit": next = .normal
        case "AXExposeShowAllWindows", "AXExposeShowFrontWindows": next = .missionControl
        default: next = nil
        }
        guard let next else { return }
        stateLock.withLock { axMode = next }
        setMode(next)
    }

    func check() {
        guard WindowControlPermission.granted else {
            stateLock.withLock { axMode = .unknown }
            setMode(.unknown)
            return
        }
        let currentDockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        if observer == nil {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastAttachAttempt >= 1 {
                lastAttachAttempt = now
                _ = attachAXObserver()
            }
        } else if let currentDockPID, currentDockPID != dockPID {
            detachAXObserver()
            lastAttachAttempt = ProcessInfo.processInfo.systemUptime
            _ = attachAXObserver()
        }
        let currentAX = stateLock.withLock { axMode }
        if mode == .normal, currentAX != .showDesktop, currentAX != .missionControl {
            return
        }
        reconcileMode(maxAge: 0.15)
    }

    private func reconcileMode(maxAge: TimeInterval) {
        let (currentAX, provider) = stateLock.withLock { (axMode, targetDisplayProvider) }
        let displayID = provider?()
        switch ShelfDesktopProbe.shared.probe(displayID: displayID, maxAge: maxAge) {
        case .displaced:
            setMode(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 1, axMode: currentAX))
        case .normal(let count):
            if count > 0, currentAX == .showDesktop || currentAX == .missionControl {
                stateLock.withLock { axMode = .normal }
            }
            setMode(ShelfDesktopProbe.classify(normalCount: count, displacedCount: 0, axMode: currentAX))
        case .unavailable:
            setMode(ShelfDesktopProbe.classifyUnavailable(axMode: currentAX, previousMode: mode))
        }
    }

    nonisolated func allowsInterception() -> Bool {
        let (currentAX, observed, provider) = stateLock.withLock { (axMode, observedMode, targetDisplayProvider) }
        let displayID = provider?()
        switch ShelfDesktopProbe.shared.probe(displayID: displayID, maxAge: 0.12) {
        case .displaced:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let ax = self.stateLock.withLock { self.axMode }
                    self.setMode(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 1, axMode: ax))
                }
            }
            return false
        case .normal(let count):
            if count > 0 {
                if currentAX == .showDesktop || currentAX == .missionControl || observed != .normal {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            let ax = self.stateLock.withLock { () -> ShelfDesktopMode in
                                if self.axMode == .showDesktop || self.axMode == .missionControl {
                                    self.axMode = .normal
                                }
                                return self.axMode
                            }
                            self.setMode(ShelfDesktopProbe.classify(normalCount: count, displacedCount: 0, axMode: ax))
                        }
                    }
                }
                return true
            }
            if observed != .normal, currentAX != .showDesktop, currentAX != .missionControl {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let ax = self.stateLock.withLock { self.axMode }
                        self.setMode(ShelfDesktopProbe.classify(normalCount: count, displacedCount: 0, axMode: ax))
                    }
                }
            }
            return currentAX != .showDesktop && currentAX != .missionControl
        case .unavailable:
            return ShelfDesktopProbe.classifyUnavailable(axMode: currentAX, previousMode: observed) == .normal
        }
    }

    private func setMode(_ value: ShelfDesktopMode) {
        stateLock.withLock { observedMode = value }
        guard mode != value else { return }
        mode = value
        changed?()
    }

    func stop() {
        detachAXObserver()
        lastAttachAttempt = 0
        stateLock.withLock { axMode = .unknown }
        setMode(.unknown)
    }

    deinit {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
}
