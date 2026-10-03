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
    init(from: Double, to: Double, velocity: Double? = nil, fast: Bool = false) {
        self.from = from; self.to = to; self.fast = fast
        // A fresh tap should produce visible travel on its first frames. A
        // zero-speed spring plus the nonlinear clock otherwise spends them
        // almost stationary. Reversals always supply their actual velocity.
        self.velocity = velocity ?? (from == 0 && to == 1 ? 4 : 0)
        // Retargeting changes this duration, sampling the same motion does not.
        // Solve once before preparing the compositor tracks or display callbacks.
        springDuration = max(0.12, Self.spring.settlingDuration(target:to-from,initialVelocity:self.velocity,epsilon:0.0005))
    }
    // Standard inherits the previous Fast curve exactly. The new Fast takes
    // another 1.3x step, concentrating speed in the middle instead of scaling
    // the whole playback. Both clocks start/end at rate 1 with zero acceleration,
    // preserving incoming velocity when an in-flight motion is retargeted.
    private var speed: Double { fast ? 1.3*1.3 : 1.3 }
    var duration: TimeInterval { springDuration / speed }
    private func clock(at time: TimeInterval) -> (time: Double, rate: Double) {
        let u = min(1,max(0,time/duration))
        let amount = 1-1/speed, angle = 2*Double.pi*u
        return (springDuration*(u-amount*sin(angle)/(2*Double.pi)),
                speed*(1-amount*cos(angle)))
    }
    func contentOpacity(_ progress: Double) -> Double {
        Self.contentOpacity(progress)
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
        let p = min(1,max(0,(progress-0.60)/0.39))
        return p*p*(3-2*p)
    }
    static func frame(_ progress: Double, seed: NSRect, final: NSRect) -> NSRect {
        let p = min(1,max(0,progress))
        return NSRect(x:seed.minX+(final.minX-seed.minX)*p,
                      y:seed.minY+(final.minY-seed.minY)*p,
                      width:seed.width+(final.width-seed.width)*p,
                      height:seed.height+(final.height-seed.height)*p)
    }
}
