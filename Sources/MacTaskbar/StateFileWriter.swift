import Foundation

/// A serial disk writer whose ordinary updates retain only the latest value.
/// Awaited writes are barriers: they are never replaced by a later update, and
/// their caller resumes only after its exact value has been written.
@MainActor final class StateFileWriter<Value: Equatable> {
    private struct Write {
        let value: Value
        let completion: ((Result<Void,Error>) -> Void)?
    }
    private let queue: DispatchQueue
    private let writeValue: (Value) throws -> Void
    private var pending: [Write] = []
    private var active: Value?
    private var lastSaved: Value?
    private var drainWaiters: [CheckedContinuation<Void,Never>] = []
    var onFailure: ((Error) -> Void)?
    var pendingCount: Int { pending.count }

    init(label: String, write: @escaping (Value) throws -> Void) {
        queue = DispatchQueue(label: label,qos: .utility)
        writeValue = write
    }
    func submit(_ value: Value) {
        if pending.isEmpty, active == value || (active == nil && lastSaved == value) { return }
        let update = Write(value: value,completion: nil)
        if let last = pending.last, last.completion == nil {
            pending[pending.count-1] = update
        } else { pending.append(update) }
        startNext()
    }
    func write(_ value: Value) async throws {
        try await withCheckedThrowingContinuation { continuation in
            pending.append(Write(value: value,completion: { continuation.resume(with: $0) }))
            startNext()
        }
    }
    /// Suspends the caller without blocking its executor or the main run loop.
    func flush() async {
        guard active != nil || !pending.isEmpty else { return }
        await withCheckedContinuation { drainWaiters.append($0) }
    }
    private func startNext() {
        guard active == nil else { return }
        guard !pending.isEmpty else {
            let waiters = drainWaiters; drainWaiters.removeAll()
            waiters.forEach { $0.resume() }
            return
        }
        let next = pending.removeFirst()
        active = next.value
        let write = writeValue
        queue.async {
            let result = Result { try write(next.value) }
            DispatchQueue.main.async {
                self.active = nil
                switch result {
                case .success: self.lastSaved = next.value
                case let .failure(error): self.lastSaved = nil; self.onFailure?(error)
                }
                next.completion?(result)
                self.startNext()
            }
        }
    }
}
