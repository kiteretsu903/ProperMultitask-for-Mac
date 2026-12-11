import Foundation

/// Shared capsule sizing with separate outer margins and inter-capsule spacing.
public struct TaskbarSpacing {
    public static let defaultGap: Double = 1
    public static let defaultCapsuleGap: Double = 5
    public static let maximumCapsuleGap: Double = 16
    public let scale: Double
    public let gap: Double
    public let spacing: Double
    public init(scale: Double, gap: Double, spacing: Double) {
        self.scale = scale
        self.gap = gap
        self.spacing = spacing
    }
    public var controlHeight: Double { 32 * scale }
    public var barHeight: Double { controlHeight + 2 * gap }
    public var controlY: Double { gap }
    public var leadingInset: Double { gap }
    public var trailingInset: Double { gap }
    public var horizontalInsets: Double { leadingInset + trailingInset }
}
