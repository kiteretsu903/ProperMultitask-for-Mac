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


@MainActor enum ScaleFadeMotion {
    static func centeredScaleTransform(_ scale: CGFloat, in size: CGSize) -> CATransform3D {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let toCenter = CATransform3DMakeTranslation(-cx, -cy, 0)
        let scaled = CATransform3DMakeScale(scale, scale, 1)
        let back = CATransform3DMakeTranslation(cx, cy, 0)
        return CATransform3DConcat(CATransform3DConcat(toCenter, scaled), back)
    }

    static func animate(_ layer: CALayer, key: String, duration: TimeInterval, timing: CAMediaTimingFunction,
                        fromOpacity: Float, fromTransform: CATransform3D) {
        func add(_ property: String, from: Any, to: Any) {
            let animation = CABasicAnimation(keyPath: property)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = timing
            animation.fillMode = .both
            ShelfMotionRate.configure(animation)
            layer.add(animation, forKey: "\(key)-\(property)")
        }
        add("opacity", from: fromOpacity, to: layer.opacity)
        add("transform", from: NSValue(caTransform3D: fromTransform), to: NSValue(caTransform3D: layer.transform))
    }
}
