import Foundation

/// A serial disk writer that retains only the latest pending value.
@MainActor final class StateFileWriter<Value: Equatable> {
    private let queue: DispatchQueue
    private let writeValue: (Value) throws -> Void
    private var pending: Value?
    private var active: Value?
    private var lastSaved: Value?
    private var drainWaiters: [CheckedContinuation<Void,Never>] = []
    var onFailure: ((Error) -> Void)?
    var pendingCount: Int { pending == nil ? 0 : 1 }

    init(label: String, write: @escaping (Value) throws -> Void) {
        queue = DispatchQueue(label: label,qos: .utility)
        writeValue = write
    }
    func submit(_ value: Value) {
        if pending == nil, active == value || (active == nil && lastSaved == value) { return }
        pending = value
        startNext()
    }
    /// Suspends the caller without blocking its executor or the main run loop.
    func flush() async {
        guard active != nil || pending != nil else { return }
        await withCheckedContinuation { drainWaiters.append($0) }
    }
    private func startNext() {
        guard active == nil else { return }
        guard let next = pending else {
            let waiters = drainWaiters; drainWaiters.removeAll()
            waiters.forEach { $0.resume() }
            return
        }
        pending = nil
        active = next
        let write = writeValue
        queue.async {
            let result = Result { try write(next) }
            DispatchQueue.main.async {
                self.active = nil
                switch result {
                case .success: self.lastSaved = next
                case let .failure(error): self.lastSaved = nil; self.onFailure?(error)
                }
                self.startNext()
            }
        }
    }
}
