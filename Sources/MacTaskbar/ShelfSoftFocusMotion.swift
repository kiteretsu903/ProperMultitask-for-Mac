import AppKit
import SwiftUI

/// Production adaptation of panel-motion-preview choice 3. Uses Apple's public
/// spring model and a content-only Gaussian blur reveal.
struct ShelfSoftFocusMotion {
    static let spring = Spring(duration: 0.52, bounce: 0.025)
    let from: Double
    let to: Double
    let velocity: Double
    let fast: Bool
    private let springDuration: TimeInterval
    init(from: Double, to: Double, velocity: Double, fast: Bool = false) {
        self.from = from; self.to = to; self.velocity = velocity; self.fast = fast
        // Retargeting changes this duration, sampling the same motion does not.
        // Solve once before preparing the compositor tracks or display callbacks.
        springDuration = max(0.12, Self.spring.settlingDuration(target:to-from,initialVelocity:velocity,epsilon:0.0005))
    }
    var duration: TimeInterval { springDuration / (fast ? 1.3 : 1) }
    // Retain the original launch/arrival rate, concentrate the extra speed in
    // the middle, and keep clock acceleration zero at both endpoints. This is
    // not uniform playback scaling. The original Soft Focus is unchanged.
    private func clock(at time: TimeInterval) -> (time: Double, rate: Double) {
        guard fast else { return (max(0,time),1) }
        let u = min(1,max(0,time/duration))
        let amount = 1-1/1.3, angle = 2*Double.pi*u
        return (springDuration*(u-amount*sin(angle)/(2*Double.pi)),
                1.3*(1-amount*cos(angle)))
    }
    func contentOpacity(_ progress: Double) -> Double {
        guard fast else { return Self.contentOpacity(progress) }
        let p = min(1,max(0,(progress-0.60)/0.39))
        return p*p*(3-2*p)
    }
    func value(at time: TimeInterval) -> Double {
        if time >= duration { return to }
        return from+Self.spring.value(target:to-from,initialVelocity:velocity,time:clock(at:time).time)
    }
    func velocity(at time: TimeInterval) -> Double {
        guard time < duration else { return 0 }
        let sample = clock(at:time)
        return Self.spring.velocity(target:to-from,initialVelocity:velocity,time:sample.time)*sample.rate
    }
    static func contentOpacity(_ progress: Double) -> Double {
        min(1,max(0,(progress-0.62)/0.36))
    }
    static func frame(_ progress: Double, seed: NSRect, final: NSRect) -> NSRect {
        let p = min(1,max(0,progress))
        return NSRect(x:seed.minX+(final.minX-seed.minX)*p,
                      y:seed.minY+(final.minY-seed.minY)*p,
                      width:seed.width+(final.width-seed.width)*p,
                      height:seed.height+(final.height-seed.height)*p)
    }
}
