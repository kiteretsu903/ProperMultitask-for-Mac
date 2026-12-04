import AppKit
import QuartzCore

/// Request 120 Hz ProMotion cadence on supported displays for active motion.
@MainActor enum ShelfMotionRate {
    static let range = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    static func configure(_ link: CADisplayLink) {
        link.preferredFrameRateRange = range
    }
    static func configure(_ animation: CAAnimation) {
        animation.preferredFrameRateRange = range
    }
}
