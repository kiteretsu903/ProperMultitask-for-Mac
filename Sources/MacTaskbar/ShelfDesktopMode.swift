import AppKit
import ApplicationServices
import IOKit

enum ShelfDesktopMode: String { case unknown, normal, showDesktop, missionControl }

struct ShelfGestureSystemSettings: Equatable {
    var launchpad: Bool?
    var showDesktop: Bool?
    var majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    var occupiedSwipeFingers: Set<Int> = []
    var openingName: String? { majorVersion >= 27 ? "Apps" : majorVersion <= 15 ? "Launchpad" : nil }
    var openingConflict: Bool { openingName != nil && launchpad == true }
    var openingUnknown: Bool { openingName != nil && launchpad == nil }
    static func read() -> Self {
        let domain = "com.apple.dock" as CFString
        CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        func flag(_ name: String) -> Bool? {
            guard let value = CFPreferencesCopyValue(name as CFString,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        let version=ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        // macOS 27's Apps switch updates the trackpad's effective preferences;
        // the old Dock Launchpad flag can remain true after Apps is turned off.
        var result = resolve(majorVersion:version,legacyDock:version <= 15 ? flag("showLaunchpadGestureEnabled") : nil,
                       deviceStates:version >= 27 ? trackpadOpeningStates() : [],showDesktop:flag("showDesktopGestureEnabled"))
        result.occupiedSwipeFingers = readOccupiedSwipeFingers()
        return result
    }
    static func resolve(majorVersion: Int, legacyDock: Bool?, deviceStates: [Bool?], showDesktop: Bool?) -> Self {
        let opening=majorVersion >= 27 ? combine(deviceStates) : majorVersion <= 15 ? legacyDock : nil
        return .init(launchpad:opening,showDesktop:showDesktop,majorVersion:majorVersion)
    }
    static func pinchState(_ value: Any?) -> Bool? {
        guard let value=value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        let number=value.doubleValue
        guard number.isFinite, number >= 0, number.rounded() == number else { return nil }
        return number > 0
    }
    static func combine(_ states: [Bool?]) -> Bool? {
        if states.contains(where:{ $0 == true }) { return true }
        return !states.isEmpty && states.allSatisfy { $0 == false } ? false : nil
    }
    private static func readOccupiedSwipeFingers() -> Set<Int> {
        let keys = [
            ("TrackpadThreeFingerHorizSwipeGesture", 3),
            ("TrackpadThreeFingerVertSwipeGesture", 3),
            ("TrackpadThreeFingerDrag", 3),
            ("TrackpadFourFingerHorizSwipeGesture", 4),
            ("TrackpadFourFingerVertSwipeGesture", 4),
        ]
        var result = Set<Int>()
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
            let effective = multitouchPrefs as? [String: Any]
            var fallbackDomain: CFString?
            if let builtIn = (IORegistryEntryCreateCFProperty(device, "MT Built-In" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.boolValue {
                let name = builtIn ? "com.apple.AppleMultitouchTrackpad" : "com.apple.driver.AppleBluetoothMultitouch.trackpad"
                let domain = name as CFString
                if synchronizedDomains.insert(name).inserted {
                    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                }
                fallbackDomain = domain
            }
            for (key, fingers) in keys {
                if let effectiveValue = effective?[key] as? NSNumber {
                    if effectiveValue.intValue > 0 { result.insert(fingers) }
                    continue
                }
                if let fallbackDomain {
                    let value = CFPreferencesCopyValue(key as CFString, fallbackDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                        ?? CFPreferencesCopyValue(key as CFString, fallbackDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                    if ((value as? NSNumber)?.intValue ?? 0) > 0 {
                        result.insert(fingers)
                    }
                }
            }
        }
        return result
    }
    private static func trackpadOpeningStates() -> [Bool?] {
        var iterator: io_iterator_t=0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("AppleMultitouchDevice"),&iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var states: [Bool?]=[]
        while case let device=IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            // Ignore multitouch mice and other surfaces with no four-finger capability.
            guard (IORegistryEntryCreateCFProperty(device,"TrackpadFourFingerGestures" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber)?.boolValue == true else { continue }
            let effective=IORegistryEntryCreateCFProperty(device,"MultitouchPreferences" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? [String:Any]
            if let value=effective?["TrackpadFourFingerPinchGesture"] { states.append(pinchState(value)); continue }
            let builtIn=(IORegistryEntryCreateCFProperty(device,"MT Built-In" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber)?.boolValue
            guard let builtIn else { states.append(nil); continue }
            let domain=(builtIn ? "com.apple.AppleMultitouchTrackpad" : "com.apple.driver.AppleBluetoothMultitouch.trackpad") as CFString
            CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
            CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
            let value=CFPreferencesCopyValue("TrackpadFourFingerPinchGesture" as CFString,domain,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
                ?? CFPreferencesCopyValue("TrackpadFourFingerPinchGesture" as CFString,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
            states.append(pinchState(value))
        }
        return states
    }
    func allowsRawFallback(_ direction: ShelfPinchDirection) -> Bool {
        direction == .inward ? openingName != nil && launchpad == false : showDesktop == false
    }
    var summary: String {
        func title(_ value: Bool?) -> String { value.map { $0 ? "On" : "Off" } ?? "Unknown" }
        let opening=openingName.map { "System \($0): \(title(launchpad)) · " } ?? ""
        return opening+"Show Desktop: \(title(showDesktop))"
    }
}

@MainActor protocol ShelfDesktopMonitoring: AnyObject {
    var mode: ShelfDesktopMode { get }
    var changed: (() -> Void)? { get set }
    func start() -> Bool
    func check()
    func noteSystemSpread()
    func stop()
}

private let shelfDesktopCallback: AXObserverCallback = { _,_,name,context in
    guard let context else { return }
    MainActor.assumeIsolated {
        Unmanaged<ShelfDesktopObserver>.fromOpaque(context).takeUnretainedValue().receive(name as String)
    }
}

/// Dock's undocumented AX Exposé notifications are also used by Dock AX observer's
/// mission_control.c. Observe only; never invoke Dock actions or change prefs.
@MainActor final class ShelfDesktopObserver: ShelfDesktopMonitoring {
    private(set) var mode: ShelfDesktopMode = .unknown
    var changed: (() -> Void)?
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var dockPID: pid_t = 0
    private var lastProbe = 0.0
    private var lastAttachAttempt = 0.0
    private let names = ["AXExposeShowDesktop","AXExposeExit","AXExposeShowAllWindows","AXExposeShowFrontWindows"]
    private typealias Connection = @convention(c) () -> UInt32
    private typealias Transform = @convention(c) (UInt32,UInt32,UnsafeMutablePointer<CGAffineTransform>) -> Int32
    private let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",RTLD_LAZY|RTLD_LOCAL)
    private var connection: Connection? { handle.flatMap { dlsym($0,"CGSMainConnectionID") }.map { unsafeBitCast($0,to:Connection.self) } }
    private var transform: Transform? { handle.flatMap { dlsym($0,"CGSGetWindowTransform") }.map { unsafeBitCast($0,to:Transform.self) } }
    @discardableResult func start() -> Bool {
        stop()
        guard AXIsProcessTrusted(), let dock = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first else { return false }
        var observer: AXObserver?
        guard AXObserverCreate(dock.processIdentifier,shelfDesktopCallback,&observer) == .success, let observer else { return false }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var registered: [String] = []
        for name in names {
            guard AXObserverAddNotification(observer,app,name as CFString,Unmanaged.passUnretained(self).toOpaque()) == .success else {
                for old in registered { AXObserverRemoveNotification(observer,app,old as CFString) }
                return false
            }
            registered.append(name)
        }
        self.observer = observer; application = app; dockPID = dock.processIdentifier
        CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
        check(); return true
    }
    func receive(_ notification: String) {
        switch notification {
        case "AXExposeShowDesktop": setMode(.showDesktop)
        case "AXExposeExit": setMode(.normal)
        case "AXExposeShowAllWindows","AXExposeShowFrontWindows": setMode(.missionControl)
        default: break
        }
    }
    func noteSystemSpread() { setMode(.unknown); lastProbe = ProcessInfo.processInfo.systemUptime+0.5 }
    func check() {
        guard AXIsProcessTrusted() else { setMode(.unknown); return }
        if observer == nil {
            setMode(.unknown)
            let now = ProcessInfo.processInfo.systemUptime
            guard now-lastAttachAttempt >= 1 else { return }
            lastAttachAttempt = now; _ = start(); return
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first?.processIdentifier == dockPID else {
            _ = start(); return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard mode == .unknown, now-lastProbe >= 0.25 else { return }
        lastProbe = now
        // Notifications cannot replay the mode at subscription time. Positive
        // evidence from a normal foreground window can establish normal; an
        // empty desktop, missing transform SPI, or ambiguous window stays unknown.
        if hasNormalForegroundWindow() { setMode(.normal) }
    }
    private func hasNormalForegroundWindow() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication,
              !["com.apple.dock","com.apple.finder"].contains(front.bundleIdentifier ?? ""),
              let connection, let transform,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else { return false }
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == front.processIdentifier,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0.9,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let value = window[kCGWindowBounds as String] as? [String:Any],
                  let rect = CGRect(dictionaryRepresentation:value as CFDictionary), rect.width > 80, rect.height > 60 else { return false }
            var pose = CGAffineTransform.identity
            guard transform(connection(),id,&pose) == 0 else { return false }
            return abs(pose.a-1)<0.001 && abs(pose.d-1)<0.001 && abs(pose.b)<0.001 && abs(pose.c)<0.001 && abs(pose.tx+rect.minX)<1 && abs(pose.ty+rect.minY)<1
        }
    }
    private func setMode(_ value: ShelfDesktopMode) { guard mode != value else { return }; mode = value; changed?() }
    func stop() {
        if let observer, let application {
            for name in names { AXObserverRemoveNotification(observer,application,name as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
        }
        observer = nil; application = nil; dockPID = 0; lastProbe = 0; setMode(.unknown)
    }
    deinit { if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes) }; if let handle { dlclose(handle) } }
}
