import Foundation

public enum TaskbarWidthMode: String, CaseIterable {
    case fixed, adaptive
    public var title: String { self == .fixed ? "Fixed" : "Adaptive" }
}

/// Window identity, rather than title, owns its width across focus and desktop changes.
public struct TaskbarWidthCache {
    private struct Entry {
        var title: String
        var width: CGFloat
        var pendingTitle: String?
        var pendingSince: TimeInterval = 0
    }
    public static let settlingDelay: TimeInterval = 0.5
    private var entries: [String:Entry] = [:]
    public init() {}
    public mutating func reset() { entries.removeAll() }
    public mutating func retain(_ identities: Set<String>) { entries = entries.filter { identities.contains($0.key) } }
    public var nextDeadline: TimeInterval? {
        entries.values.filter { $0.pendingTitle != nil }.map { $0.pendingSince+Self.settlingDelay }.min()
    }
    public mutating func width(identity: String, title: String, measured: @autoclosure () -> CGFloat, stable: Bool, now: TimeInterval) -> CGFloat {
        func measurement() -> CGFloat {
            let value = measured()
            return value.isFinite ? max(1,value) : 164
        }
        guard var entry = entries[identity] else {
            let measured = measurement()
            entries[identity] = Entry(title:title,width:measured)
            return measured
        }
        if stable { return entry.width }
        if title == entry.title {
            entry.pendingTitle = nil
        } else if entry.pendingTitle != title {
            entry.pendingTitle = title; entry.pendingSince = now
        } else if now >= entry.pendingSince+Self.settlingDelay {
            entry.title = title; entry.width = measurement(); entry.pendingTitle = nil
        }
        entries[identity] = entry
        return entry.width
    }
}
