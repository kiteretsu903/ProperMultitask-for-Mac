import AppKit

/// Cancels registration work that has not entered AX yet. The UI retires a
/// lifetime while the transport reads it, so the flag has its own short lock.
final class WindowNotificationLifetime {
    let token = UUID()
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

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
                  context: UnsafeMutableRawPointer, lifetime: WindowNotificationLifetime? = nil,
                  completion: @escaping (AXError) -> Void) {
        queue.async { [self] in
            // The completion guards also reject stale results, but doing that
            // only after IPC still makes replacements wait for every retired
            // registration's timeout. Skip queued stale work before sending.
            guard lifetime?.isCancelled != true else { return }
            let error = add(observer,element,name as CFString,context)
            DispatchQueue.main.async { completion(error) }
        }
    }

    func unregister(_ observer: AXObserver, element: AXUIElement, name: String) {
        queue.async { [self] in _ = remove(observer,element,name as CFString) }
    }
}
