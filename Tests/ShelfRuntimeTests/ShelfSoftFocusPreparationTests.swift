import AppKit
import SwiftUI
import XCTest
@testable import MacTaskbar

@MainActor final class ShelfSoftFocusPreparationTests: XCTestCase {
    func testCachedMotionMatchesLegacyClockForOpeningClosingAndReversals() {
        for fast in [false,true] {
            for (from,to,velocity) in [(0.0,1.0,0.0),(1,0,0),(0.35,0,2.5),(0.8,1,-1.4),(0.4,0.4,0)] {
                let old = LegacySoftFocusMotion(from:from,to:to,velocity:velocity,fast:fast)
                let motion = ShelfSoftFocusMotion(from:from,to:to,velocity:velocity,fast:fast)
                XCTAssertEqual(motion.duration,old.duration)
                for sample in -1...101 {
                    let time = Double(sample)/100*old.duration
                    XCTAssertEqual(motion.value(at:time),old.value(at:time))
                    XCTAssertEqual(motion.velocity(at:time),old.velocity(at:time))
                }
                for fraction in [0.05,0.3,0.7] {
                    let time = motion.duration*fraction
                    let reverse = ShelfSoftFocusMotion(from:motion.value(at:time),to:from,
                        velocity:motion.velocity(at:time),fast:fast)
                    XCTAssertEqual(reverse.value(at:0),motion.value(at:time),accuracy:0.000000001)
                    XCTAssertEqual(reverse.velocity(at:0),motion.velocity(at:time),accuracy:0.000000001)
                }
            }
        }
    }

    func testPreparedTracksPreserveEveryLegacyGeometryAndOpacitySample() throws {
        _ = NSApplication.shared
        let final = NSRect(x:80,y:50,width:800,height:600), seed = NSRect(x:460,y:704,width:40,height:34)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:final.size))
            let host = ShelfRevealHost(canvas:canvas)
            host.frame = NSRect(x:0,y:0,width:960,height:760)
            host.revealStyle = .softFocus
            canvas.style(.init(renderingMode:mode),appearance:.dark)
            defer { host.cancelReveal() }
            for fast in [false,true] {
                for (from,to,velocity) in [(0.0,1.0,0.0),(1,0,0),(0.35,0,2.5),(0.8,1,-1.4)] {
                    host.present(final)
                    let old = LegacySoftFocusMotion(from:from,to:to,velocity:velocity,fast:fast)
                    host.softFocusMotion = .init(from:from,to:to,velocity:velocity,fast:fast)
                    host.animate(from:seed,to:final,fromOpacity:from,toOpacity:to,
                        duration:old.duration,destination:final,origin:seed)
                    let content = try XCTUnwrap(canvas.layer)
                    let plate = try XCTUnwrap(canvas.superview?.subviews.compactMap { $0 as? MaterialSurface }.first?.layer)
                    let opacity = try track(content,"opacity"), blur = try track(content,"filters.shelfRevealFocus.inputRadius")
                    let maskPosition = try track(host.outlineMask,"position"), maskBounds = try track(host.outlineMask,"bounds")
                    let radius = try track(host.outlineMask,"cornerRadius")
                    let platePosition = try track(plate,"position"), plateTransform = try track(plate,"transform")
                    let plateOpacity = try track(plate,"opacity")
                    let shadowPosition = try track(host.softShadow,"position"), shadowTransform = try track(host.softShadow,"transform")
                    let shadowOpacity = try track(host.softShadow,"opacity")
                    for animation in [opacity,blur,maskPosition,maskBounds,radius,platePosition,plateTransform,plateOpacity,shadowPosition,shadowTransform,shadowOpacity] {
                        XCTAssertEqual(animation.duration,old.duration)
                        XCTAssertEqual(animation.values?.count,91)
                        XCTAssertEqual(animation.keyTimes,(0...90).map { NSNumber(value:Double($0)/90) })
                    }
                    for index in 0...90 {
                        let p = old.value(at:Double(index)/90*old.duration)
                        let frame = ShelfSoftFocusMotion.frame(p,seed:seed,final:final)
                        let local = NSPoint(x:frame.minX-final.minX,y:frame.minY-final.minY)
                        XCTAssertEqual(try number(opacity,index),old.contentOpacity(p))
                        XCTAssertEqual(try number(blur,index),10*(1-old.contentOpacity(p)))
                        XCTAssertEqual(try value(maskPosition,index).pointValue,local)
                        XCTAssertEqual(try value(maskBounds,index).rectValue,NSRect(origin:.zero,size:frame.size))
                        XCTAssertEqual(try number(radius,index),17+min(1,max(0,p)))
                        XCTAssertEqual(try value(platePosition,index).pointValue,local)
                        XCTAssertEqual(try value(shadowPosition,index).pointValue,frame.origin)
                        let expected = CATransform3DMakeScale(frame.width/final.width,frame.height/final.height,1)
                        XCTAssertTrue(CATransform3DEqualToTransform(try value(plateTransform,index).caTransform3DValue,expected))
                        XCTAssertTrue(CATransform3DEqualToTransform(try value(shadowTransform,index).caTransform3DValue,expected))
                        XCTAssertEqual(try number(plateOpacity,index),min(1,max(0,p*8)))
                        XCTAssertEqual(try number(shadowOpacity,index),min(1,max(0,p*8)))
                    }
                    XCTAssertTrue(content.mask === host.outlineMask)
                    XCTAssertNil(canvas.superview?.superview?.layer?.mask)
                }
            }
        }
    }

    // Run this same entrypoint against both source revisions in Release. It
    // measures synchronous preparation/submission only, never displayed FPS.
    func testOptInFirstKeyframePreparationBenchmark() throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_SOFT_FOCUS_PREPARATION"] else {
            throw XCTSkip("Opt-in Soft Focus preparation microbenchmark")
        }
        _ = NSApplication.shared
        let final = NSRect(x:80,y:50,width:800,height:600), seed = NSRect(x:460,y:704,width:40,height:34)
        var results: [[String:Any]] = []
        var sampling: [[String:Any]] = []
        for fast in [false,true] {
            var oldSamples: [Double] = [], sharedSamples: [Double] = [], checksum = 0.0
            let times = (0...90).map { Double($0)/90 }
            for _ in 0..<31 {
                let oldStart = CACurrentMediaTime()
                let old = LegacySoftFocusMotion(from:0,to:1,velocity:0,fast:fast), duration = old.duration
                let repeated = (0..<11).map { _ in times.map { old.value(at:$0*duration) } }
                oldSamples.append((CACurrentMediaTime()-oldStart)*1000)
                let sharedStart = CACurrentMediaTime()
                let motion = ShelfSoftFocusMotion(from:0,to:1,velocity:0,fast:fast)
                let progress = times.map { motion.value(at:$0*motion.duration) }
                let shared = Array(repeating:progress,count:11)
                sharedSamples.append((CACurrentMediaTime()-sharedStart)*1000)
                XCTAssertEqual(repeated,shared)
                checksum += repeated.reduce(0) { $0+$1.reduce(0,+) } + shared.reduce(0) { $0+$1.reduce(0,+) }
            }
            sampling.append(["fast":fast,"legacyRepeatedSpringSamplingMilliseconds":oldSamples,
                "cachedSharedSpringSamplingMilliseconds":sharedSamples,"checksum":checksum])
        }
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for fast in [false,true] {
                let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:final.size))
                let host = ShelfRevealHost(canvas:canvas)
                host.frame = NSRect(x:0,y:0,width:960,height:760); host.revealStyle = .softFocus
                canvas.style(.init(renderingMode:mode),appearance:.dark)
                defer { host.cancelReveal() }
                var samples: [Double] = []
                for _ in 0..<31 {
                    host.present(final)
                    let start = CACurrentMediaTime()
                    let motion = ShelfSoftFocusMotion(from:0,to:1,velocity:0,fast:fast)
                    host.softFocusMotion = motion
                    host.animate(from:seed,to:final,fromOpacity:0,toOpacity:1,
                        duration:motion.duration,destination:final,origin:seed)
                    samples.append((CACurrentMediaTime()-start)*1000)
                }
                results.append(["mode":mode.rawValue,"fast":fast,"firstMilliseconds":samples[0],
                    "warmMilliseconds":Array(samples.dropFirst())])
            }
        }
        let url = URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:[
            "measurement":"main-thread keyframe preparation, without display submission or frame capture",
            "results":results,"springSamplingOnly":sampling,
            "comparisonScope":"legacy versus shared spring evaluation only; host preparation has no legacy host comparator"
        ],options:[.prettyPrinted,.sortedKeys]).write(to:url)
    }

    private func track(_ layer: CALayer, _ key: String) throws -> CAKeyframeAnimation {
        let group = try XCTUnwrap(layer.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        return try XCTUnwrap(group.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == key })
    }
    private func number(_ animation: CAKeyframeAnimation, _ index: Int) throws -> Double {
        try XCTUnwrap(animation.values?[index] as? NSNumber).doubleValue
    }
    private func value(_ animation: CAKeyframeAnimation, _ index: Int) throws -> NSValue {
        try XCTUnwrap(animation.values?[index] as? NSValue)
    }
}

/// Frozen pre-cache equations from 03ee33b. Deliberately keep its repeated
/// duration/clock calls so equality checks do not reuse the optimized path.
private struct LegacySoftFocusMotion {
    let from: Double
    let to: Double
    let velocity: Double
    let fast: Bool
    private var springDuration: TimeInterval {
        max(0.12,ShelfSoftFocusMotion.spring.settlingDuration(target:to-from,initialVelocity:velocity,epsilon:0.0005))
    }
    var duration: TimeInterval { springDuration/(fast ? 1.3 : 1) }
    private func clock(at time: TimeInterval) -> (time:Double,rate:Double) {
        guard fast else { return (max(0,time),1) }
        let u = min(1,max(0,time/duration)), amount = 1-1/1.3, angle = 2*Double.pi*u
        return (springDuration*(u-amount*sin(angle)/(2*Double.pi)),1.3*(1-amount*cos(angle)))
    }
    func value(at time: TimeInterval) -> Double {
        if time >= duration { return to }
        return from+ShelfSoftFocusMotion.spring.value(target:to-from,initialVelocity:velocity,time:clock(at:time).time)
    }
    func velocity(at time: TimeInterval) -> Double {
        time >= duration ? 0 : ShelfSoftFocusMotion.spring.velocity(target:to-from,initialVelocity:velocity,time:clock(at:time).time)*clock(at:time).rate
    }
    func contentOpacity(_ progress: Double) -> Double {
        guard fast else { return min(1,max(0,(progress-0.62)/0.36)) }
        let p = min(1,max(0,(progress-0.60)/0.39))
        return p*p*(3-2*p)
    }
}
