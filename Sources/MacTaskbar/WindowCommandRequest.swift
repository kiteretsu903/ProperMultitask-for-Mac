import Foundation

/// Bridges cancellation across the UI task and the serial AX worker. Completion
/// is delivered exactly once, even when cancellation precedes its installation.
final class WindowCommandRequest {
    private let lock = NSLock()
    private var cancelled = false
    private var outcome: Bool?
    private var completion: ((Bool) -> Void)?

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func setCompletion(_ completion: @escaping (Bool) -> Void) {
        lock.lock()
        let result = outcome
        if result == nil { self.completion = completion }
        lock.unlock()
        if let result { DispatchQueue.main.async { completion(result) } }
    }

    func complete(_ result: Bool) { finish(result,cancel:false) }
    func cancel() { finish(false,cancel:true) }

    private func finish(_ result: Bool, cancel: Bool) {
        lock.lock()
        if cancel { cancelled = true }
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let callback = completion; completion = nil
        lock.unlock()
        if let callback { DispatchQueue.main.async { callback(result) } }
    }
}
