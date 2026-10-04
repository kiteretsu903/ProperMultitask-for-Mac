import AppKit
import ApplicationServices

enum ShelfDesktopMode: String { case unknown, normal, showDesktop, missionControl }

struct ShelfGestureSystemSettings: Equatable {
    var launchpad: Bool?
    var showDesktop: Bool?
    static func read() -> Self {
        let domain = "com.apple.dock" as CFString
        CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        func flag(_ name: String) -> Bool? {
            guard let value = CFPreferencesCopyValue(name as CFString,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        return .init(launchpad:flag("showLaunchpadGestureEnabled"),showDesktop:flag("showDesktopGestureEnabled"))
    }
    var summary: String {
        func title(_ value: Bool?) -> String { value.map { $0 ? "On" : "Off" } ?? "Unknown" }
        return "System Launchpad: \(title(launchpad)) · Show Desktop: \(title(showDesktop))"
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
