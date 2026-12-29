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
    private let queue = DispatchQueue(label: "app.propermultitask.ax-notifications", qos: .userInitiated)

    func register(_ observer: AXObserver, element: AXUIElement, name: String,
                  context: UnsafeMutableRawPointer, lifetime: WindowNotificationLifetime,
                  messagingTimeout: Float? = nil,
                  completion: @escaping (AXError) -> Void) {
        queue.async {
            // The completion guards also reject stale results, but doing that
            // only after IPC still makes replacements wait for every retired
            // registration's timeout. Skip queued stale work before sending.
            guard !lifetime.isCancelled else { return }
            if let messagingTimeout {
                AXUIElementSetMessagingTimeout(element, messagingTimeout)
            }
            let error = AXObserverAddNotification(observer, element, name as CFString, context)
            DispatchQueue.main.async { completion(error) }
        }
    }

    func unregister(_ observer: AXObserver, element: AXUIElement, name: String) {
        queue.async { _ = AXObserverRemoveNotification(observer,element,name as CFString) }
    }

    func retainUntilDrained(_ object: AnyObject) {
        queue.async { withExtendedLifetime(object) {} }
    }
}
