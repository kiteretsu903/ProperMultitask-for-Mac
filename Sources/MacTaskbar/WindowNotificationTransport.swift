import AppKit

/// Notification registration is cross-process AX IPC, just like reading an
/// attribute. Keep it off the UI and inventory workers; serialize add/remove so
/// a retiring window cannot be registered again by an older queued request.
final class WindowNotificationTransport {
    typealias Add = (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> AXError
    typealias Remove = (AXObserver, AXUIElement, CFString) -> AXError
    private let queue = DispatchQueue(label: "app.mactaskbar.ax-notifications",qos: .utility)
    private let add: Add
    private let remove: Remove

    init(add: @escaping Add = AXObserverAddNotification,
         remove: @escaping Remove = AXObserverRemoveNotification) {
        self.add = add; self.remove = remove
    }

    func register(_ observer: AXObserver, element: AXUIElement, name: String,
                  context: UnsafeMutableRawPointer, completion: @escaping (AXError) -> Void) {
        queue.async { [self] in
            let error = add(observer,element,name as CFString,context)
            DispatchQueue.main.async { completion(error) }
        }
    }

    func unregister(_ observer: AXObserver, element: AXUIElement, name: String) {
        queue.async { [self] in _ = remove(observer,element,name as CFString) }
    }
}
