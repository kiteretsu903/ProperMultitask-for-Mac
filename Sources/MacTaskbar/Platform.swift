import AppKit
import ApplicationServices
import ScreenCaptureKit
import TaskbarCore

// Signatures and Space membership parsing for WindowServer Space membership and AX window IDs.
// Dynamic lookup and optional results are deliberate: a changed private API disables filtering,
// rather than crashing the bar or treating a failed query as an empty desktop.
final class PrivateWindowAPI {
    static let shared = PrivateWindowAPI()
    typealias Connection = @convention(c) () -> UInt32
    typealias WindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    typealias Spaces = @convention(c) (UInt32, UInt64, CFArray) -> Unmanaged<CFArray>?
    typealias Displays = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let p = dlsym(handle, name) ?? dlsym(dlopen(nil, RTLD_LAZY), name) else { return nil }
        return unsafeBitCast(p, to: type)
    }
    private lazy var connection = symbol("CGSMainConnectionID", Connection.self)
    private lazy var getID = symbol("_AXUIElementGetWindow", WindowID.self)
    private lazy var getSpaces = symbol("CGSCopySpacesForWindows", Spaces.self)
    private lazy var getDisplays = symbol("CGSCopyManagedDisplaySpaces", Displays.self)
    func id(_ element: AXUIElement) -> UInt32? {
        var id: UInt32 = 0
        guard getID?(element, &id) == .success, id != 0 else { return nil }
        return id
    }
    func spaces(_ id: UInt32) -> [UInt64]? {
        guard let connection, let getSpaces,
              let result = getSpaces(connection(), 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber] else { return nil }
        return result.map(\.uint64Value)
    }
    func activeSpaces() -> [String: UInt64] {
        guard let connection, let getDisplays,
              let rows = getDisplays(connection())?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        var result: [String: UInt64] = [:]
        for row in rows {
            if let display = row["Display Identifier"] as? String,
               let current = row["Current Space"] as? [String: Any], let id = current["id64"] as? NSNumber {
                result[display] = id.uint64Value
            }
        }
        return result
    }
}

enum AX {
    static func value(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &value) == .success else { return nil }
        return value
    }
    static func element(_ e: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let v = value(e, attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(v, to: AXUIElement.self)
    }
    static func bool(_ e: AXUIElement, _ attr: String) -> Bool { (value(e, attr) as? NSNumber)?.boolValue ?? false }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = value(e, kAXPositionAttribute), let s = value(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
    static func position(_ e: AXUIElement, _ point: CGPoint) -> Bool {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, value) == .success
    }
    static func setFrame(_ e: AXUIElement, _ frame: CGRect) -> Bool {
        guard let current = self.frame(e) else { return false }
        if abs(current.width-frame.width) > 2 || abs(current.height-frame.height) > 2 {
            var s = frame.size
            guard let value = AXValueCreate(.cgSize, &s),
                  AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, value) == .success else { return false }
        }
        return position(e, frame.origin)
    }
    static func windows(_ app: AXUIElement) -> [AXUIElement]? {
        guard let values = value(app, kAXWindowsAttribute) as? [AnyObject] else { return nil }
        return values.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil }
    }
}

struct TrackedWindow {
    var identity: WindowIdentity
    var appName: String
    var bundleID: String
    var title: String
    var frame: CGRect
    var spaces: [UInt64]
    var minimized: Bool
    var fullScreen: Bool
    var appHidden: Bool
    var focused: Bool
    var token: String { identity.token }
}
struct WindowScan {
    var windows: [TrackedWindow]
    var successfulPIDs: Set<Int32>
    var runningPIDs: Set<Int32>
    var activeSpaces: [String: UInt64]
    var confirmedClosed: Set<WindowIdentity>
    var serverWindowIDs: Set<UInt32>?
}

struct DisplayState {
    var geometry: DisplayGeometry
    var screen: NSScreen
    var uuid: String
    static func read() -> [DisplayState] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            guard CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(id)"
            return DisplayState(geometry: DisplayGeometry(id: id, frame: CGDisplayBounds(id), scale: screen.backingScaleFactor), screen: screen, uuid: uuid)
        }
    }
    static var primaryHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }
}

enum WindowActionError: LocalizedError {
    case gone, rejected, verification
    var errorDescription: String? {
        switch self { case .gone: return "This window is no longer available."
        case .rejected: return "The application declined the window action."
        case .verification: return "The window did not reach the requested position." }
    }
}

final class WindowService {
    private let queue = DispatchQueue(label: "app.mactaskbar.accessibility", qos: .userInitiated)
    private var elements: [WindowIdentity: AXUIElement] = [:]
    private var observers: [Int32: AXObserver] = [:] // Main-thread owned.
    private var observedWindowIDs: [Int32: Set<UInt32>] = [:]
    var onEvent: (() -> Void)?
    var onlyPID: Int32?

    func scan(_ completion: @escaping (WindowScan) -> Void) {
        let filter = onlyPID
        queue.async {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != getpid() && (filter == nil || $0.processIdentifier == filter)
            }
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            // AXWindows may contain only the active Space during native full screen.
            // The server's all-window list keeps omitted, still-existing windows distinct
            // from closed windows without inventing AX references or dropping inventory.
            let serverIDs = (CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]]).map {
                Set($0.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
            }
            var successful = Set<Int32>(), all: [TrackedWindow] = [], observed: [(Int32, AXUIElement)] = []
            for app in apps {
                let pid = app.processIdentifier, element = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(element, 0.18)
                guard let windows = AX.windows(element) else { continue } // Failure is not an empty inventory.
                successful.insert(pid)
                let focused = AX.element(element, kAXFocusedWindowAttribute).flatMap { PrivateWindowAPI.shared.id($0) }
                for w in windows {
                    AXUIElementSetMessagingTimeout(w, 0.18)
                    guard let role = AX.value(w, kAXRoleAttribute) as? String,
                          let frame = AX.frame(w), let id = PrivateWindowAPI.shared.id(w) else {
                        successful.remove(pid); continue
                    }
                    guard role == kAXWindowRole, frame.width >= 80, frame.height >= 50 else { continue }
                    let subrole = AX.value(w, kAXSubroleAttribute) as? String ?? ""
                    guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole.isEmpty else { continue }
                    let identity = WindowIdentity(pid: pid, launched: app.launchDate?.timeIntervalSince1970 ?? 0, windowID: id)
                    self.elements[identity] = w
                    observed.append((pid, w))
                    all.append(TrackedWindow(identity: identity, appName: app.localizedName ?? "Application", bundleID: app.bundleIdentifier ?? "pid:\(pid)",
                                             title: AX.value(w, kAXTitleAttribute) as? String ?? "Untitled", frame: frame,
                                             spaces: PrivateWindowAPI.shared.spaces(id) ?? [], minimized: AX.bool(w, kAXMinimizedAttribute),
                                             fullScreen: AX.bool(w, "AXFullScreen"), appHidden: app.isHidden,
                                             focused: frontPID == pid && focused == id))
                }
            }
            let pids = Set(apps.map(\.processIdentifier))
            let present = Set(all.map(\.identity))
            var closed = Set<WindowIdentity>()
            for (id,e) in self.elements where !present.contains(id) && successful.contains(id.pid) {
                var value: CFTypeRef?
                // An invalid AX window is stronger closure evidence than server-list
                // presence: AppKit can keep an ordered-out backing window after close.
                if AXUIElementCopyAttributeValue(e,kAXRoleAttribute as CFString,&value) == .invalidUIElement { closed.insert(id) }
            }
            // Retain failed apps' references for recovery, remove only terminated processes here.
            self.elements = self.elements.filter { pids.contains($0.key.pid) && !closed.contains($0.key) }
            let result = WindowScan(windows: all, successfulPIDs: successful, runningPIDs: pids, activeSpaces: PrivateWindowAPI.shared.activeSpaces(),confirmedClosed: closed,serverWindowIDs: serverIDs)
            DispatchQueue.main.async {
                self.updateObservers(apps.map(\.processIdentifier), windows: observed)
                completion(result)
            }
        }
    }

    private func updateObservers(_ pids: [Int32], windows: [(Int32, AXUIElement)]) {
        for pid in Array(observers.keys) where !pids.contains(pid) {
            if let o = observers.removeValue(forKey: pid) { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes) }
            observedWindowIDs[pid] = nil
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for pid in pids where observers[pid] == nil {
            var observer: AXObserver?
            if AXObserverCreate(pid, { _, _, _, ref in
                guard let ref else { return }
                Unmanaged<WindowService>.fromOpaque(ref).takeUnretainedValue().onEvent?()
            }, &observer) == .success, let observer {
                observers[pid] = observer
                let e = AXUIElementCreateApplication(pid)
                for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXApplicationHiddenNotification, kAXApplicationShownNotification] {
                    AXObserverAddNotification(observer, e, name as CFString, context)
                }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        for (pid, e) in windows {
            guard let observer = observers[pid], let id = PrivateWindowAPI.shared.id(e),
                  !observedWindowIDs[pid,default: []].contains(id) else { continue }
            observedWindowIDs[pid,default: []].insert(id)
            for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                         kAXMovedNotification, kAXResizedNotification, kAXTitleChangedNotification] {
                AXObserverAddNotification(observer, e, name as CFString, context)
            }
        }
    }

    private func resolve(_ identity: WindowIdentity) -> AXUIElement? {
        guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated,
              abs((app.launchDate?.timeIntervalSince1970 ?? 0) - identity.launched) < 0.01 else { return nil }
        if let e = elements[identity], AX.frame(e) != nil { return e }
        let e = AXUIElementCreateApplication(identity.pid)
        AXUIElementSetMessagingTimeout(e, 0.3)
        return AX.windows(e)?.first { PrivateWindowAPI.shared.id($0) == identity.windowID }
    }
    func frame(_ identity: WindowIdentity, completion: @escaping (CGRect?) -> Void) {
        queue.async {
            let frame = self.resolve(identity).flatMap(AX.frame)
            DispatchQueue.main.async { completion(frame) }
        }
    }
    func move(_ identity: WindowIdentity, frame: CGRect, positionOnly: Bool = false, completion: @escaping (Result<CGRect, Error>) -> Void) {
        queue.async {
            guard let e = self.resolve(identity) else { DispatchQueue.main.async { completion(.failure(WindowActionError.gone)) }; return }
            let ok = positionOnly ? AX.position(e, frame.origin) : AX.setFrame(e, frame)
            let actual = AX.frame(e)
            DispatchQueue.main.async {
                if ok, let actual { completion(.success(actual)) } else { completion(.failure(WindowActionError.rejected)) }
            }
        }
    }
    func action(_ identity: WindowIdentity, _ action: String, completion: @escaping (Bool) -> Void = { _ in }) {
        queue.async {
            guard let e = self.resolve(identity), let app = NSRunningApplication(processIdentifier: identity.pid) else {
                DispatchQueue.main.async { completion(false) }; return
            }
            var ok = false
            if action == "minimize" {
                ok = AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
            } else if action == "close" {
                if let button = AX.element(e, kAXCloseButtonAttribute) { ok = AXUIElementPerformAction(button, kAXPressAction as CFString) == .success }
            } else {
                if app.isHidden { app.unhide() }
                if AX.bool(e, kAXMinimizedAttribute) { _ = AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
                _ = AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue)
                app.activate(options: [])
                ok = AXUIElementPerformAction(e, kAXRaiseAction as CFString) == .success
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }
}

@MainActor final class SnapshotService {
    private var cache: [WindowIdentity: (NSImage, Date)] = [:]
    private var content: SCShareableContent?
    private var contentDate = Date.distantPast
    var permitted: Bool { CGPreflightScreenCaptureAccess() }
    func requestPermission() async {
        _ = try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly: true)
    }
    func cached(_ id: WindowIdentity) -> NSImage? { cache[id]?.0 }
    func capture(_ id: WindowIdentity, fresh: Bool = false) async -> NSImage? {
        if !fresh, let cached = cache[id], Date().timeIntervalSince(cached.1) < 3 { return cached.0 }
        guard permitted else { return nil }
        do {
            if content == nil || Date().timeIntervalSince(contentDate) > 2 {
                content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                contentDate = Date()
            }
            guard let window = content?.windows.first(where: { $0.windowID == id.windowID && $0.owningApplication?.processID == id.pid }) else { return cached(id) }
            let config = SCStreamConfiguration()
            let ratio = min(1, 1200 / max(1, window.frame.width))
            config.width = max(1, Int(window.frame.width * ratio))
            config.height = max(1, Int(window.frame.height * ratio))
            config.showsCursor = false; config.ignoreShadowsSingleWindow = true
            let cg = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
            let image = NSImage(cgImage: cg, size: window.frame.size)
            cache[id] = (image, Date())
            while cache.count > 24, let old = cache.min(by: { $0.value.1 < $1.value.1 })?.key { cache.removeValue(forKey: old) }
            return image
        } catch { return cached(id) }
    }
    func retain(_ ids: Set<WindowIdentity>) { cache = cache.filter { ids.contains($0.key) } }
}
