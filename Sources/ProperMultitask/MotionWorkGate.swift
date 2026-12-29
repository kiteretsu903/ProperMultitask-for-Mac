import Foundation

/// Only expendable maintenance uses this gate. Input, Space changes, window
/// actions and recovery writes must remain immediate. One latest closure per
/// kind bounds retained work; one job per turn avoids a burst at motion end.
@MainActor final class MotionWorkGate {
    enum Kind: CaseIterable { case refresh, render, status, artwork }
    var shouldDefer: () -> Bool = { false }
    var shouldDeferInventory: () -> Bool = { false }
    private var pending: [Kind:() -> Void] = [:]
    private var order: [Kind] = []
    private var retry: DispatchWorkItem?
    private var stopped = false
    private(set) var deferredCount = 0
    var pendingCount: Int { pending.count }

    private func isDeferred(_ kind: Kind) -> Bool {
        switch kind {
        case .refresh, .render: shouldDeferInventory()
        case .status, .artwork: shouldDefer()
        }
    }

    /// Returns false when the caller can perform its normal work immediately.
    @discardableResult func deferIfNeeded(_ kind: Kind, _ work: @escaping () -> Void) -> Bool {
        guard !stopped else { return true }
        let deferred = isDeferred(kind)
        guard deferred || pending[kind] != nil else { return false }
        deferredCount += 1
        if pending[kind] == nil { order.append(kind) }
        pending[kind] = work
        if !deferred {
            retry?.cancel(); retry = nil
            let item = DispatchWorkItem { [weak self] in self?.drainIfReady() }
            retry = item
            DispatchQueue.main.async(execute: item)
        } else {
            arm(after:0.05)
        }
        return true
    }
    private func arm(after delay: TimeInterval) {
        guard !stopped, retry == nil, !pending.isEmpty else { return }
        let item = DispatchWorkItem { [weak self] in self?.drainIfReady() }
        retry = item
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:item)
    }
    func drainIfReady() {
        retry?.cancel(); retry = nil
        guard !stopped, !order.isEmpty else { return }
        guard let index = order.firstIndex(where: { !isDeferred($0) }) else {
            arm(after:0.05)
            return
        }
        let kind = order.remove(at: index)
        let work = pending.removeValue(forKey:kind)
        work?()
        // Recheck the motion predicate on the next turn, including reversals.
        arm(after:0.016)
    }
    func cancelPending() {
        retry?.cancel(); retry = nil; pending.removeAll(); order.removeAll()
    }
    func stop() { stopped = true; cancelPending() }
    deinit { retry?.cancel() }
}
