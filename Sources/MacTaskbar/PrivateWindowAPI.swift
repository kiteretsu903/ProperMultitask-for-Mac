import AppKit
import ApplicationServices

struct ActiveSpace: Equatable {
    enum Kind { case desktop, fullscreen, unknown }
    let id: UInt64
    let kind: Kind
}

enum DisplaySpaceLookup {
    /// A shared desktop is reported as "Main" for every physical display.
    /// With separate Spaces, a missing secondary row remains unknown.
    static func resolve<Value>(displayUUID: String, mainDisplay: Bool,
                               separateSpaces: Bool = NSScreen.screensHaveSeparateSpaces,
                               valueForKey: (String) -> Value?) -> Value? {
        valueForKey(displayUUID) ?? ((mainDisplay || !separateSpaces) ? valueForKey("Main") : nil)
    }
}

/// Bitmask passed to `CGSCopySpacesForWindows` (matches CGS `CGSSpaceMask`).
struct CGSSpaceMask: OptionSet {
    let rawValue: UInt64
    static let includesCurrent = CGSSpaceMask(rawValue: 1 << 0)
    static let includesOthers = CGSSpaceMask(rawValue: 1 << 1)
    static let includesUser = CGSSpaceMask(rawValue: 1 << 2)
    static let allSpaces: CGSSpaceMask = [.includesCurrent, .includesOthers, .includesUser]
}

/// Space entry `"type"` integers returned by `CGSCopyManagedDisplaySpaces`.
enum CGSSpaceType {
    static let desktop = 0
    static let fullscreen = 4
}

// Dynamic dlopen/dlsym lookup for WindowServer Space membership and AX window IDs.
// Dynamic lookup and optional results are deliberate: a changed private API disables filtering,
// rather than crashing the bar or treating a failed query as an empty desktop.
// All function pointers are resolved eagerly in init() so `shared` is immutable and Sendable.
final class PrivateWindowAPI: @unchecked Sendable {
    static let shared = PrivateWindowAPI()
    typealias Connection = @convention(c) () -> UInt32
    typealias WindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    typealias Spaces = @convention(c) (UInt32, UInt64, CFArray) -> Unmanaged<CFArray>?
    typealias Displays = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    typealias WindowSpaces = @convention(c) (UInt32, CFArray, CFArray) -> Void

    private typealias NotifyProc = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, UInt32) -> Void
    private typealias Observe = @convention(c) (UInt32, NotifyProc, UInt32, UnsafeMutableRawPointer?) -> Int32
    private typealias Subscribe = @convention(c) (UInt32, UnsafePointer<UInt32>, Int32) -> Int32
    private let register: Observe?
    private let unregister: Observe?
    private let subscribe: Subscribe?
    private let handle: UnsafeMutableRawPointer?
    private let connection: Connection?
    private let getID: WindowID?
    private let getSpaces: Spaces?
    private let getDisplays: Displays?
    private let addWindowSpaces: WindowSpaces?
    private let removeWindowSpaces: WindowSpaces?

    private init() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let processHandle = dlopen(nil, RTLD_LAZY)
        self.handle = skyLight
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let p = skyLight.flatMap({ dlsym($0, name) }) ?? processHandle.flatMap({ dlsym($0, name) }) else { return nil }
            return unsafeBitCast(p, to: type)
        }
        self.register = symbol("SLSRegisterConnectionNotifyProc", Observe.self)
        self.unregister = symbol("SLSRemoveConnectionNotifyProc", Observe.self)
        self.subscribe = symbol("SLSRequestNotificationsForWindows", Subscribe.self)
        self.connection = symbol("CGSMainConnectionID", Connection.self)
        self.getID = symbol("_AXUIElementGetWindow", WindowID.self)
        self.getSpaces = symbol("CGSCopySpacesForWindows", Spaces.self)
        self.getDisplays = symbol("CGSCopyManagedDisplaySpaces", Displays.self)
        self.addWindowSpaces = symbol("CGSAddWindowsToSpaces", WindowSpaces.self)
        self.removeWindowSpaces = symbol("CGSRemoveWindowsFromSpaces", WindowSpaces.self)
    }

    // Space membership and menu bar changes are wakeups, never proof of Exposé.
    // The connection needs one subscribed window even for these global signals.
    private static let spaceSignals: [UInt32] = [1325, 1326, 1508]
    @MainActor private var wake: AsyncStream<Void>.Continuation?
    private static let notify: NotifyProc = { _, _, _, _, _ in
        DispatchQueue.main.async { _ = PrivateWindowAPI.shared.wake?.yield(()) }
    }

    @MainActor func startSpaceSignals(windowNumber: Int, wake: AsyncStream<Void>.Continuation) -> Bool {
        guard let connection, let register, let unregister, let subscribe,
              var window = UInt32(exactly: windowNumber), window != 0 else { return false }
        let cid = connection()
        guard subscribe(cid, &window, 1) == 0 else { return false }
        for (index, event) in Self.spaceSignals.enumerated() {
            guard register(cid, Self.notify, event, nil) == 0 else {
                for previous in Self.spaceSignals.prefix(index) { _ = unregister(cid, Self.notify, previous, nil) }
                _ = subscribe(cid, &window, 0)
                return false
            }
        }
        self.wake = wake
        return true
    }

    @MainActor func stopSpaceSignals() {
        guard wake != nil, let connection, let unregister, let subscribe else { return }
        wake = nil
        let cid = connection()
        for event in Self.spaceSignals { _ = unregister(cid, Self.notify, event, nil) }
        var window: UInt32 = 0
        _ = subscribe(cid, &window, 0)
    }

    func attachToFullscreenSpace(windowNumber: Int, space: UInt64) {
        guard windowNumber > 0, let connection, let addWindowSpaces else { return }
        addWindowSpaces(connection(), [NSNumber(value: windowNumber)] as CFArray, [NSNumber(value: space)] as CFArray)
    }

    // Only our own taskbar panels: one prepared desktop at a time prevents the
    // compositor from exposing the previous desktop's contents on arrival.
    func attachToDesktopSpace(windowNumber: Int, space: UInt64?, display: String, main: Bool,
                              separateSpaces: Bool = NSScreen.screensHaveSeparateSpaces) {
        guard windowNumber > 0, let connection, let getDisplays, let addWindowSpaces, let removeWindowSpaces,
              let rows = getDisplays(connection())?.takeRetainedValue() as? [[String: Any]],
              let row = DisplaySpaceLookup.resolve(displayUUID: display, mainDisplay: main, separateSpaces: separateSpaces,
                valueForKey: { key in rows.first { ($0["Display Identifier"] as? String) == key } }),
              let entries = row["Spaces"] as? [[String: Any]] else { return }
        let desktops = Set(entries.compactMap { entry -> UInt64? in
            guard (entry["type"] as? NSNumber)?.intValue == CGSSpaceType.desktop else { return nil }
            return (entry["id64"] as? NSNumber)?.uint64Value
        })
        // A hidden panel leaving fullscreen may not have rendered a desktop yet.
        // Park it on one ordinary desktop until the controller prepares a destination.
        guard let destination = space ?? desktops.min(), desktops.contains(destination),
              let membership = spaces(UInt32(windowNumber)) else { return }
        let current = Set(membership), windows = [NSNumber(value: windowNumber)] as CFArray
        let desired: Set<UInt64> = [destination]
        let missing = desired.subtracting(current), obsolete = current.subtracting(desired)
        if !missing.isEmpty { addWindowSpaces(connection(), windows, missing.map { NSNumber(value: $0) } as CFArray) }
        if !obsolete.isEmpty { removeWindowSpaces(connection(), windows, obsolete.map { NSNumber(value: $0) } as CFArray) }
    }

    func id(_ element: AXUIElement) -> UInt32? {
        var id: UInt32 = 0
        guard getID?(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    func spaces(_ id: UInt32) -> [UInt64]? {
        guard let connection, let getSpaces,
              let result = getSpaces(connection(), CGSSpaceMask.allSpaces.rawValue, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber] else { return nil }
        return result.map(\.uint64Value)
    }

    func activeSpaces() -> [String: UInt64] {
        activeSpaceStates().mapValues(\.id)
    }

    func activeSpaceSnapshot() -> (states: [String: ActiveSpace], desktops: [String: Set<UInt64>]?) {
        guard let connection, let getDisplays,
              let rows = getDisplays(connection())?.takeRetainedValue() as? [[String: Any]] else { return ([:], nil) }
        return (Self.decodeActiveSpaces(rows), Self.decodeDesktopSpaces(rows))
    }

    func activeSpaceStates() -> [String: ActiveSpace] {
        activeSpaceSnapshot().states
    }

    func desktopSpaceIDs() -> [String: Set<UInt64>]? {
        activeSpaceSnapshot().desktops
    }

    static func decodeDesktopSpaces(_ rows: [[String: Any]]) -> [String: Set<UInt64>] {
        var result: [String: Set<UInt64>] = [:]
        for row in rows {
            guard let display = row["Display Identifier"] as? String,
                  let entries = row["Spaces"] as? [[String: Any]] else { continue }
            result[display] = Set(entries.compactMap { entry in
                guard (entry["type"] as? NSNumber)?.intValue == CGSSpaceType.desktop else { return nil }
                return (entry["id64"] as? NSNumber)?.uint64Value
            })
        }
        return result
    }

    static func decodeActiveSpaces(_ rows: [[String: Any]]) -> [String: ActiveSpace] {
        var result: [String: ActiveSpace] = [:]
        for row in rows {
            if let display = row["Display Identifier"] as? String,
               let current = row["Current Space"] as? [String: Any], let id = current["id64"] as? NSNumber {
                // WindowServer uses 0 for desktop and 4 for native fullscreen /
                // Split View. Unknown values must not be treated as an empty desktop.
                let type = (current["type"] as? NSNumber)?.intValue
                let kind: ActiveSpace.Kind = type == CGSSpaceType.desktop ? .desktop : type == CGSSpaceType.fullscreen ? .fullscreen : .unknown
                result[display] = ActiveSpace(id: id.uint64Value, kind: kind)
            }
        }
        return result
    }
}
