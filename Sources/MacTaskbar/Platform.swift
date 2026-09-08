import AppKit
import ApplicationServices
import ScreenCaptureKit
import TaskbarCore

enum WindowControlPermission {
    static var name: String {
        if #available(macOS 27.0, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }
}

struct ActiveSpace: Equatable {
    enum Kind { case desktop, fullscreen, unknown }
    let id: UInt64
    let kind: Kind
}

// Signatures and Space membership parsing for WindowServer Space membership and AX window IDs.
// Dynamic lookup and optional results are deliberate: a changed private API disables filtering,
// rather than crashing the bar or treating a failed query as an empty desktop.
final class PrivateWindowAPI {
    static let shared = PrivateWindowAPI()
    typealias Connection = @convention(c) () -> UInt32
    typealias WindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    typealias Spaces = @convention(c) (UInt32, UInt64, CFArray) -> Unmanaged<CFArray>?
    typealias Displays = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    typealias WindowSpaces = @convention(c) (UInt32, CFArray, CFArray) -> Void
    typealias SetWindowTags = @convention(c) (UInt32, UInt32, UnsafePointer<UInt32>, Int32) -> Int32
    private let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let p = dlsym(handle, name) ?? dlsym(dlopen(nil, RTLD_LAZY), name) else { return nil }
        return unsafeBitCast(p, to: type)
    }
    private lazy var connection = symbol("CGSMainConnectionID", Connection.self)
    private lazy var getID = symbol("_AXUIElementGetWindow", WindowID.self)
    private lazy var getSpaces = symbol("CGSCopySpacesForWindows", Spaces.self)
    private lazy var getDisplays = symbol("CGSCopyManagedDisplaySpaces", Displays.self)
    private lazy var addWindowSpaces = symbol("CGSAddWindowsToSpaces", WindowSpaces.self)
    private lazy var removeWindowSpaces = symbol("CGSRemoveWindowsFromSpaces", WindowSpaces.self)
    func attachToFullscreenSpace(windowNumber: Int, space: UInt64) {
        guard windowNumber > 0, let connection, let addWindowSpaces else { return }
        addWindowSpaces(connection(),[NSNumber(value: windowNumber)] as CFArray,[NSNumber(value: space)] as CFArray)
    }
    // Only our own taskbar panels: one prepared desktop at a time prevents the
    // compositor from exposing the previous desktop's contents on arrival.
    func attachToDesktopSpace(windowNumber: Int, space: UInt64?, display: String, main: Bool) {
        guard windowNumber > 0, let connection, let getDisplays, let addWindowSpaces, let removeWindowSpaces,
              let rows = getDisplays(connection())?.takeRetainedValue() as? [[String:Any]],
              let row = rows.first(where: { ($0["Display Identifier"] as? String) == display }) ??
                (main ? rows.first(where: { ($0["Display Identifier"] as? String) == "Main" }) : nil),
              let entries = row["Spaces"] as? [[String:Any]] else { return }
        let desktops = Set(entries.compactMap { entry -> UInt64? in
            guard (entry["type"] as? NSNumber)?.intValue == 0 else { return nil }
            return (entry["id64"] as? NSNumber)?.uint64Value
        })
        // A hidden panel leaving fullscreen may not have rendered a desktop yet.
        // Park it on one ordinary desktop until the controller prepares a destination.
        guard let destination = space ?? desktops.min(), desktops.contains(destination),
              let membership = spaces(UInt32(windowNumber)) else { return }
        let current = Set(membership), windows = [NSNumber(value: windowNumber)] as CFArray
        let desired: Set<UInt64> = [destination]
        let missing = desired.subtracting(current), obsolete = current.subtracting(desired)
        if !missing.isEmpty { addWindowSpaces(connection(),windows,missing.map { NSNumber(value: $0) } as CFArray) }
        if !obsolete.isEmpty { removeWindowSpaces(connection(),windows,obsolete.map { NSNumber(value: $0) } as CFArray) }
    }
    private lazy var setWindowTags = symbol("CGSSetWindowTags", SetWindowTags.self)
    private lazy var clearWindowTags = symbol("CGSClearWindowTags", SetWindowTags.self)
    // Bit 16 is NeverSticky: it breaks all-Spaces visibility and must not be used.
    @discardableResult
    func setSwipeBackdrop(windowNumber: Int, enabled: Bool) -> Bool {
        guard #available(macOS 27.0, *), windowNumber > 0,
              let connection, let setWindowTags, let clearWindowTags else { return false }
        let tags: [UInt32] = [0, 1 << 23]
        return tags.withUnsafeBufferPointer {
            (enabled ? setWindowTags : clearWindowTags)(connection(), UInt32(windowNumber), $0.baseAddress!, 64) == 0
        }
    }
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
        activeSpaceStates().mapValues(\.id)
    }
    func activeSpaceStates() -> [String: ActiveSpace] {
        guard let connection, let getDisplays,
              let rows = getDisplays(connection())?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        return Self.decodeActiveSpaces(rows)
    }
    func desktopSpaceIDs() -> [String:Set<UInt64>]? {
        guard let connection, let getDisplays,
              let rows = getDisplays(connection())?.takeRetainedValue() as? [[String:Any]] else { return nil }
        return Self.decodeDesktopSpaces(rows)
    }
    static func decodeDesktopSpaces(_ rows: [[String:Any]]) -> [String:Set<UInt64>] {
        var result: [String:Set<UInt64>] = [:]
        for row in rows {
            guard let display = row["Display Identifier"] as? String,
                  let entries = row["Spaces"] as? [[String:Any]] else { continue }
            result[display] = Set(entries.compactMap { entry in
                guard (entry["type"] as? NSNumber)?.intValue == 0 else { return nil }
                return (entry["id64"] as? NSNumber)?.uint64Value
            })
        }
        return result
    }
    static func decodeActiveSpaces(_ rows: [[String:Any]]) -> [String:ActiveSpace] {
        var result: [String: ActiveSpace] = [:]
        for row in rows {
            if let display = row["Display Identifier"] as? String,
               let current = row["Current Space"] as? [String: Any], let id = current["id64"] as? NSNumber {
                // WindowServer uses 0 for desktop and 4 for native fullscreen /
                // Split View. Unknown values must not be treated as an empty desktop.
                let type = (current["type"] as? NSNumber)?.intValue
                result[display] = ActiveSpace(id: id.uint64Value,kind: type == 0 ? .desktop : type == 4 ? .fullscreen : .unknown)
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
    static func absent(_ e: AXUIElement, _ attr: String) -> Bool? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(e, attr as CFString, &value)
        if error == .attributeUnsupported || error == .noValue { return true }
        return error == .success ? value == nil : nil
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
    static func setFrame(_ e: AXUIElement, _ frame: CGRect, sizeAfterPosition: Bool = false) -> Bool {
        guard let current = self.frame(e) else { return false }
        if abs(current.width-frame.width) > 2 || abs(current.height-frame.height) > 2 {
            var s = frame.size
            guard let value = AXValueCreate(.cgSize, &s),
                  AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, value) == .success else { return false }
        }
        guard position(e, frame.origin) else { return false }
        if sizeAfterPosition, let actual = self.frame(e),
           abs(actual.width-frame.width) > 2 || abs(actual.height-frame.height) > 2 {
            // macOS can constrain the initial resize using the old position.
            // A single post-position size write follows Rectangle's established AX sequence.
            var size = frame.size
            guard let value = AXValueCreate(.cgSize,&size),
                  AXUIElementSetAttributeValue(e,kAXSizeAttribute as CFString,value) == .success else { return false }
        }
        return true
    }
    static func windows(_ app: AXUIElement) -> [AXUIElement]? {
        guard let values = value(app, kAXWindowsAttribute) as? [AnyObject] else { return nil }
        return values.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil }
    }
}

struct TrackedWindow: Equatable {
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
    var nativeFullscreen: Bool? = nil
    var customFullscreenStructure: Bool? = false
    var standardWindow = false
    var token: String { identity.token }
}
struct WindowScan {
    var windows: [TrackedWindow]
    var successfulPIDs: Set<Int32>
    var runningPIDs: Set<Int32>
    var activeSpaces: [String: UInt64]
    var confirmedClosed: Set<WindowIdentity>
    var serverWindowIDs: Set<UInt32>?
    var fullscreenSurfaces: [FullscreenSurface]?
    var frontPID: Int32?
    var presentingPID: Int32?
    var spaceStates: [String:ActiveSpace] = [:]
    var appIcons: [TaskbarAppIdentity:NSImage] = [:]
    var desktopSpaces: [String:Set<UInt64>]? = nil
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

enum FullscreenCompatibility {
    // VLC creates an AXUnknown fullscreen surface. Keep this exception app-specific.
    static let customApps: Set<String> = ["org.videolan.vlc"]
}

final class WindowService {
    private let queue = DispatchQueue(label: "app.mactaskbar.accessibility", qos: .userInitiated)
    private var elements: [WindowIdentity: AXUIElement] = [:]
    private var observers: [Int32: AXObserver] = [:] // Main-thread owned.
    private var observedWindowIDs: [Int32: Set<UInt32>] = [:]
    var onEvent: (() -> Void)?
    var onlyPID: Int32?
    private let taskbarIcons = TaskbarIconCache()

    func scan(_ completion: @escaping (WindowScan) -> Void) {
        let filter = onlyPID
        let frontAtStart = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let options = NSApp.currentSystemPresentationOptions
        let presenting = !options.intersection([.hideDock, .autoHideDock, .hideMenuBar, .autoHideMenuBar]).isEmpty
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
            let regularPIDs = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
            let surfaces = (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]).map { rows in
                rows.compactMap { row -> FullscreenSurface? in
                    guard let id = row[kCGWindowNumber as String] as? NSNumber,
                          let owner = row[kCGWindowOwnerPID as String] as? NSNumber,
                          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                          let frame = CGRect(dictionaryRepresentation: bounds),
                          (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
                    return FullscreenSurface(id: id.uint32Value, pid: owner.int32Value, frame: frame,
                        ordinary: owner.int32Value != getpid() && regularPIDs.contains(owner.int32Value) && (row[kCGWindowLayer as String] as? Int ?? 0) == 0)
                }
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
                    guard let role = AX.value(w, kAXRoleAttribute) as? String else {
                        successful.remove(pid); continue
                    }
                    // Finder includes AXDesktop (an AXScrollArea) in AXWindows.
                    // Non-window elements have no window ID; skip them before requiring one.
                    guard role == kAXWindowRole else { continue }
                    guard let frame = AX.frame(w), let id = PrivateWindowAPI.shared.id(w) else {
                        successful.remove(pid); continue
                    }
                    guard frame.width >= 80, frame.height >= 50 else { continue }
                    let readSubrole = AX.value(w, kAXSubroleAttribute) as? String
                    let subrole = readSubrole ?? ""
                    let customApp = FullscreenCompatibility.customApps.contains(app.bundleIdentifier ?? "")
                    guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole.isEmpty || (customApp && subrole == "AXUnknown") else { continue }
                    let customStructure: Bool? = customApp ? readSubrole.flatMap {
                        $0 == "AXUnknown" ? AX.absent(w,kAXCloseButtonAttribute) : false
                    } : false
                    if customStructure == nil { successful.remove(pid) }
                    let native = (AX.value(w, "AXFullScreen") as? NSNumber)?.boolValue
                    let identity = WindowIdentity(pid: pid, launched: app.launchDate?.timeIntervalSince1970 ?? 0, windowID: id)
                    self.elements[identity] = w
                    observed.append((pid, w))
                    all.append(TrackedWindow(identity: identity, appName: app.localizedName ?? "Application", bundleID: app.bundleIdentifier ?? "pid:\(pid)",
                                             title: AX.value(w, kAXTitleAttribute) as? String ?? "Untitled", frame: frame,
                                             spaces: PrivateWindowAPI.shared.spaces(id) ?? [], minimized: AX.bool(w, kAXMinimizedAttribute),
                                             fullScreen: native == true, appHidden: app.isHidden,
                                             focused: frontPID == pid && focused == id,
                                             nativeFullscreen: native,
                                             customFullscreenStructure: customStructure,
                                             standardWindow: subrole == kAXStandardWindowSubrole))
                }
            }
            let pids = Set(apps.map(\.processIdentifier))
            let present = Set(all.map(\.identity))
            var closed = Set<WindowIdentity>()
            for (id,e) in self.elements where !present.contains(id) && pids.contains(id.pid) {
                var value: CFTypeRef?
                // An invalid AX window is stronger closure evidence than server-list
                // presence: AppKit can keep an ordered-out backing window after close.
                // Validate each cached reference even if another element failed to scan.
                // Timeouts and other inconclusive errors still retain the window.
                if AXUIElementCopyAttributeValue(e,kAXRoleAttribute as CFString,&value) == .invalidUIElement { closed.insert(id) }
            }
            // Retain failed apps' references for recovery, remove only terminated processes here.
            self.elements = self.elements.filter { pids.contains($0.key.pid) && !closed.contains($0.key) }
            let appKeys = apps.map { TaskbarAppIdentity(pid: $0.processIdentifier,launched: $0.launchDate?.timeIntervalSince1970 ?? 0) }
            self.taskbarIcons.retain(Set(appKeys))
            var appIcons: [TaskbarAppIdentity:NSImage] = [:]
            for (app,key) in zip(apps,appKeys) {
                appIcons[key] = self.taskbarIcons.image(for: key) { TaskbarIconCache.prepare(app.icon) }
            }
            let spaceStates = PrivateWindowAPI.shared.activeSpaceStates()
            let result = WindowScan(windows: all, successfulPIDs: successful, runningPIDs: pids, activeSpaces: spaceStates.mapValues(\.id),confirmedClosed: closed,serverWindowIDs: serverIDs,
                                    fullscreenSurfaces: surfaces, frontPID: frontPID,
                                    presentingPID: presenting && frontPID == frontAtStart ? frontPID : nil,spaceStates: spaceStates,appIcons: appIcons,
                                    desktopSpaces: PrivateWindowAPI.shared.desktopSpaceIDs())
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
    /// Revalidate on the AX queue immediately before touching a foreign window.
    /// nil means stale/ineligible; false means the app refused or constrained it.
    func clearWorkArea(_ identity: WindowIdentity, expected: CGRect, target: CGRect,
                       displayUUID: String, mainDisplay: Bool, activeSpace: UInt64,
                       permit: WorkAreaPermit, completion: @escaping (Bool?) -> Void) {
        queue.async {
            var result: Bool?
            defer { let outcome = result; DispatchQueue.main.async { completion(outcome) } }
            guard !permit.cancelled, let e = self.resolve(identity),
                  let app = NSRunningApplication(processIdentifier: identity.pid), !app.isHidden,
                  AX.value(e,kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  (AX.value(e,"AXFullScreen") as? NSNumber)?.boolValue == false,
                  !AX.bool(e,kAXMinimizedAttribute), let current = AX.frame(e),
                  Geometry.approximatelyEqual(current,expected,tolerance: 1),
                  PrivateWindowAPI.shared.spaces(identity.windowID)?.contains(activeSpace) == true else { return }
            let spaces = PrivateWindowAPI.shared.activeSpaces()
            guard (spaces[displayUUID] ?? (mainDisplay ? spaces["Main"] : nil)) == activeSpace else { return }
            var positionSettable = DarwinBoolean(false), sizeSettable = DarwinBoolean(false)
            let resize = abs(target.height-current.height) > 1
            guard AXUIElementIsAttributeSettable(e,kAXPositionAttribute as CFString,&positionSettable) == .success,
                  positionSettable.boolValue else { result = false; return }
            if resize {
                guard AXUIElementIsAttributeSettable(e,kAXSizeAttribute as CFString,&sizeSettable) == .success,
                      sizeSettable.boolValue else { result = false; return }
            }
            guard !permit.cancelled,
                  !CGEventSource.buttonState(.combinedSessionState,button: .left),
                  !CGEventSource.buttonState(.combinedSessionState,button: .right) else { return }
            let ok = resize ? AX.setFrame(e,target,sizeAfterPosition: true) : AX.position(e,target.origin)
            result = ok && AX.frame(e).map { Geometry.approximatelyEqual($0,target,tolerance: 2) } == true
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

    private func newWindowCommand(_ identity: WindowIdentity) -> AXUIElement? {
        guard resolve(identity) != nil else { return nil }
        let app = AXUIElementCreateApplication(identity.pid)
        AXUIElementSetMessagingTimeout(app,0.1)
        guard let menu = AX.element(app,kAXMenuBarAttribute) else { return nil }
        var pending = [(menu,0)], visited = 0
        var shortcut: AXUIElement?
        let deadline = Date().addingTimeInterval(1.5)
        let titles: Set<String> = ["new window","新建窗口","新建视窗","新增視窗","新規ウインドウ","新規ウィンドウ","새 윈도우","새 창"]
        while !pending.isEmpty && visited < 400 && Date() < deadline {
            let (item,depth) = pending.removeFirst(); visited += 1
            AXUIElementSetMessagingTimeout(item,0.1)
            let children = AX.value(item,kAXChildrenAttribute) as? [AXUIElement] ?? []
            if depth < 4 { pending.append(contentsOf: children.map { ($0,depth+1) }) }
            guard children.isEmpty, AX.bool(item,kAXEnabledAttribute) else { continue }
            let title = (AX.value(item,kAXTitleAttribute) as? String ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
            if titles.contains(title) { return item }
            // Use the app's own ordinary New command when no explicit New Window
            // item exists. Invoke its AX action; never inject a global shortcut.
            if ["new","新建","新增","新規","새로 만들기"].contains(title),
               (AX.value(item,"AXMenuItemCmdChar") as? String)?.lowercased() == "n",
               (AX.value(item,"AXMenuItemCmdModifiers") as? NSNumber)?.intValue == 0 { shortcut = item }
        }
        return shortcut
    }
    func canCreateWindow(_ identity: WindowIdentity, completion: @escaping (Bool) -> Void) {
        queue.async {
            let available = self.newWindowCommand(identity) != nil
            DispatchQueue.main.async { completion(available) }
        }
    }
    func createWindow(_ identity: WindowIdentity, completion: @escaping (Bool) -> Void) {
        queue.async {
            guard let command = self.newWindowCommand(identity), let app = NSRunningApplication(processIdentifier: identity.pid) else {
                DispatchQueue.main.async { completion(false) }; return
            }
            if app.isHidden { app.unhide() }
            app.activate(options: [])
            let ok = AXUIElementPerformAction(command,kAXPressAction as CFString) == .success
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
            if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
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
