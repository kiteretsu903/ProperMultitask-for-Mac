import Foundation

/// Shared capsule sizing with separate outer margins and inter-capsule spacing.
public struct TaskbarSpacing {
    public static let defaultGap: Double = 3
    public static let defaultCapsuleGap: Double = 5
    public static let maximumCapsuleGap: Double = 16
    public let scale: Double
    public let gap: Double
    public let spacing: Double
    public init(scale: Double, gap: Double, spacing: Double? = nil) {
        self.scale = scale
        let outerGap = gap.isFinite ? min(24,max(0,gap)) : Self.defaultGap
        self.gap = outerGap
        self.spacing = spacing.map { $0.isFinite ? min(24,max(0,$0)) : outerGap } ?? outerGap
    }
    public var controlHeight: Double { 32 * scale }
    public var barHeight: Double { controlHeight + 2 * gap }
    public var controlY: Double { gap }
    public var leadingInset: Double { gap }
    public var rescueInset: Double { gap + controlHeight }
    public func trailingInset(hasRescue: Bool) -> Double {
        hasRescue ? rescueInset + spacing : gap
    }
    public func trailingSpace(hasRescue: Bool) -> Double {
        leadingInset + trailingInset(hasRescue: hasRescue)
    }
}
