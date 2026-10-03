import AppKit
import SwiftUI

/// Production adaptation of panel-motion-preview choice 3. Uses Apple's public
/// spring model and a content-only Gaussian blur reveal.
struct ShelfSoftFocusMotion {
    static let spring = Spring(duration: 0.52, bounce: 0.025)
    let from: Double
    let to: Double
    let velocity: Double
    var duration: TimeInterval {
        max(0.12, Self.spring.settlingDuration(target:to-from,initialVelocity:velocity,epsilon:0.0005))
    }
    func value(at time: TimeInterval) -> Double {
        if time >= duration { return to }
        return from+Self.spring.value(target:to-from,initialVelocity:velocity,time:max(0,time))
    }
    func velocity(at time: TimeInterval) -> Double {
        time >= duration ? 0 : Self.spring.velocity(target:to-from,initialVelocity:velocity,time:max(0,time))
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
