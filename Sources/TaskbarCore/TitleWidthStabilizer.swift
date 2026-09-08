import Foundation

/// Keep title noise from moving the bar; compare against the last applied width.
public struct TitleWidthStabilizer {
    public struct Sample: Equatable {
        public let title: String
        public let width: CGFloat
        public init(title: String, width: CGFloat) { self.title = title; self.width = width }
    }
    public struct Resolution {
        public let widths: [String:CGFloat]
        public let nextDeadline: TimeInterval?
        public let resized: Bool
    }
    private struct Pending {
        let sample: Sample
        let deadline: TimeInterval
    }
    private var applied: [String:CGFloat] = [:]
    private var pending: [String:Pending] = [:]
    public init() {}
    public mutating func resolve(_ samples: [String:Sample], at now: TimeInterval, immediate: Bool = false) -> Resolution {
        if immediate || Set(applied.keys) != Set(samples.keys) {
            applied = samples.mapValues(\.width); pending.removeAll()
            return Resolution(widths: applied,nextDeadline: nil,resized: false)
        }
        var resized = false
        for (id,sample) in samples {
            guard abs(sample.width-applied[id]!) > 8 else { pending[id] = nil; continue }
            if pending[id]?.sample != sample { pending[id] = Pending(sample: sample,deadline: now+0.3) }
            if let candidate = pending[id], now >= candidate.deadline {
                applied[id] = sample.width; pending[id] = nil; resized = true
            }
        }
        return Resolution(widths: applied,nextDeadline: pending.values.map(\.deadline).min(),resized: resized)
    }
}
