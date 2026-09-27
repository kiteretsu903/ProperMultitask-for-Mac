import Foundation

public struct InventoryEvent: Hashable {
    public enum Kind: String, CaseIterable {
        case manual, calibration, launch, termination, created, destroyed, validation, state, metadata, content, contentRetry, space
        public var delay: TimeInterval {
            switch self {
            case .manual,.metadata: return 0.12
            case .calibration,.termination,.space: return 0
            default: return 0.016
            }
        }
        public var maximumWait: TimeInterval {
            switch self {
            case .manual,.metadata: return 0.15
            case .calibration,.termination,.space: return 0
            default: return 0.05
            }
        }
    }
    public var kind: Kind
    public var pid: Int32?
    public var window: WindowIdentity?
    public init(_ kind: Kind, pid: Int32? = nil, window: WindowIdentity? = nil) {
        self.kind = kind; self.pid = window?.pid ?? pid; self.window = window
    }
}

/// Pure monotonic-clock policy. A batch is consumed only when work starts;
/// events arriving while work runs belong to the next batch.
public struct RefreshSchedule {
    public struct Batch {
        public var firstPendingAt: TimeInterval
        public var deadline: TimeInterval
        public var eventCount: Int
        public var events: Set<InventoryEvent>
    }
    private struct Pending {
        var first: TimeInterval
        var deadline: TimeInterval
        var count: Int
        var immediate: Bool
    }
    private var pending: [InventoryEvent:Pending] = [:]
    public init() {}
    public var deadline: TimeInterval? { pending.values.map(\.deadline).min() }
    public var isEmpty: Bool { pending.isEmpty }
    public mutating func enqueue(_ event: InventoryEvent, now: TimeInterval, immediate: Bool = false) {
        var entry = pending[event] ?? Pending(first: now,deadline: now,count: 0,immediate: false)
        entry.immediate = entry.immediate || immediate
        entry.count += 1
        entry.deadline = entry.immediate ? min(entry.deadline,now) :
            min(now + event.kind.delay,entry.first + event.kind.maximumWait)
        pending[event] = entry
    }
    public mutating func begin() -> Batch? {
        guard let first = pending.values.map(\.first).min(), let deadline else { return nil }
        let batch = Batch(firstPendingAt: first,deadline: deadline,eventCount: pending.values.reduce(0) { $0+$1.count },events: Set(pending.keys))
        pending.removeAll(keepingCapacity: true)
        return batch
    }
}
