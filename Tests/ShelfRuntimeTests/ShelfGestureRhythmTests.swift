import XCTest
@testable import MacTaskbar

final class ShelfGestureRhythmTests: XCTestCase {
    func testUnifiedReleasePreservesContactVelocityInBothDirections() {
        for inward in [false,true] {
            var p = ShelfGesturePlayback(visibility:inward ? 0 : 1)
            if inward {
                p.trackInward(rawAmount:0.0864,origin:0,velocity:8,limit:0.1)
            } else { p.track(visibility:0.88,velocity:-8) }
            _ = p.advance(seconds:1.0/60)
            let entry = p.velocity
            XCTAssertGreaterThan(abs(entry),0)
            p.settle(to:inward ? 1 : 0,velocity:inward ? 8 : -8,reduced:false)
            XCTAssertEqual(p.releasePath,inward ? "openingMomentum" : "monotonic")
            _ = p.advance(seconds:0.0000001)
            XCTAssertEqual(p.velocity,entry,accuracy:0.001)
        }
    }

    private func followed(at time: Double, frame: Double) -> ShelfGesturePlayback {
        var p = ShelfGesturePlayback(visibility:1,progress:2.25)
        p.track(visibility:0,velocity:-8)
        var elapsed = 0.0
        while elapsed < time-1e-12 {
            let step = min(frame,time-elapsed)
            _ = p.advance(seconds:step); elapsed += step
        }
        return p
    }

    func testLimitedTrackingConvergesAcrossRefreshRatesAndALongFirstFrame() {
        for time in [0.030733,0.05,0.1,0.15] {
            let reference = followed(at:time,frame:1.0/92160)
            let sixty = followed(at:time,frame:1.0/60)
            let oneTwenty = followed(at:time,frame:1.0/120)
            let long = followed(at:time,frame:0.030733)
            for actual in [sixty,oneTwenty,long] {
                XCTAssertEqual(actual.progress,reference.progress,accuracy:0.006)
                // Judge integrator error in canonical velocity units; the
                // displayed derivative scales with the shared playback clock.
                XCTAssertEqual(actual.velocity/ShelfGestureTiming.animationSpeed,
                               reference.velocity/ShelfGestureTiming.animationSpeed,accuracy:0.2)
            }
            XCTAssertEqual(sixty.progress,oneTwenty.progress,accuracy:0.0001)
            XCTAssertEqual(sixty.velocity,oneTwenty.velocity,accuracy:0.01)
        }
    }

    func testSteadyLimitedMotionCarriesItsVisibleSpeedIntoRelease() {
        for hz in [60.0,120] {
            var p = followed(at:0.05,frame:1/hz)
            let q = p.progress
            _ = p.advance(seconds:1/hz)
            let frameSpeed = (p.progress-q)*hz
            XCTAssertEqual(p.velocity,frameSpeed,accuracy:0.2,"Only a steady segment should match its frame mean")
            XCTAssertLessThanOrEqual(abs(p.velocity),ShelfGesturePlayback.maximumDisplayedTrackingRate)
            let entry = p.velocity
            p.settle(to:0,velocity:-8,paceVelocity:-8,reduced:false)
            XCTAssertEqual(p.velocity,entry,accuracy:1e-10)
            _ = p.advance(seconds:1/hz)
            XCTAssertEqual(p.visibility,p.progress/2.25,accuracy:0.0000001)
        }
    }

    func testVisibleTrackingOpacityUsesItsOwnGeometricAnchor() {
        for (q0,a0) in [(1.0,1.0),(0.98,1),(1.8,0.7),(0.7,0.3)] {
            var p = ShelfGesturePlayback(visibility:a0,progress:q0)
            p.track(visibility:q0*0.2,velocity:-8,alpha:a0*0.2)
            XCTAssertEqual(p.progress,q0); XCTAssertEqual(p.visibility,a0)
            for _ in 0..<6 {
                _ = p.advance(seconds:1.0/60)
                XCTAssertEqual(p.visibility,a0*max(0,min(1,p.progress/q0)),accuracy:1e-12)
            }
        }
    }

    func testCancelledCloseOfPartialFadeReturnsToFullyOpaqueRest() {
        var p = ShelfGesturePlayback(visibility:0.3,progress:0.8)
        p.track(visibility:0.4,velocity:-8,alpha:0.15)
        _ = p.advance(seconds:1.0/60)
        let q = p.progress, a = p.visibility
        p.settle(to:1,velocity:0,paceVelocity:0,reduced:false)
        XCTAssertEqual(p.progress,q); XCTAssertEqual(p.visibility,a)
        var finished = false
        for _ in 0..<100 {
            let previous = p.visibility
            finished = p.advance(seconds:1.0/120)
            XCTAssertGreaterThanOrEqual(p.visibility,previous)
            XCTAssertEqual(p.visibility,a+(1-a)*(p.progress-q)/(1-q),accuracy:1e-12)
            if finished { break }
        }
        XCTAssertTrue(finished); XCTAssertEqual(p.progress,1); XCTAssertEqual(p.visibility,1)
    }

    func testOpaqueElasticUndershootAndPartialReverseHaveNoOpacityJump() {
        var p = ShelfGesturePlayback(visibility:1,progress:1.375)
        p.trackInward(rawAmount:1,origin:1,velocity:0,limit:0.1,opacityOrigin:1)
        p.settle(to:1,velocity:0,reduced:false)
        for _ in 0..<35 {
            _ = p.advance(seconds:1.0/120)
            XCTAssertEqual(p.visibility,1)
        }
        let q = p.progress, v = p.velocity
        var reverse = ShelfGesturePlayback(visibility:p.visibility,progress:q,velocity:v)
        reverse.track(visibility:q*0.8,velocity:-8,alpha:0.8)
        XCTAssertEqual(reverse.progress,q); XCTAssertEqual(reverse.velocity,v); XCTAssertEqual(reverse.visibility,1)
        _ = reverse.advance(seconds:1.0/120)
        XCTAssertEqual(reverse.visibility,max(0,min(1,reverse.progress/q)),accuracy:1e-12)
    }

    func testGeometryAtRestCanFinishAPartialOpacityChannel() {
        var p = ShelfGesturePlayback(visibility:0.3,progress:1)
        p.trackInward(rawAmount:1,origin:1,velocity:0,limit:0.1,opacityOrigin:0.3)
        p.settle(to:1,velocity:0,reduced:false)
        var finished = false
        for _ in 0..<100 {
            finished = p.advance(seconds:1.0/120)
            if finished { break }
        }
        XCTAssertTrue(finished); XCTAssertEqual(p.visibility,1); XCTAssertEqual(p.progress,1)
    }
    func testEarlierFullSizeEntryKeepsTheDailyAndForcefulScaleLandmarks() {
        for origin in [0.0,0.4,1] {
            XCTAssertEqual(ShelfGestureOverpull.progress(rawAmount:ShelfGestureOverpull.fullTravel,origin:origin,limit:0.1),1,accuracy:1e-12)
        }
        let normal = ShelfGestureOverpull.progress(rawAmount:ShelfGestureOverpull.fullTravel,origin:0,limit:0.1)
        let everyday = ShelfGestureOverpull.progress(rawAmount:ShelfGestureOverpull.fullTravel+0.05,origin:0,limit:0.1)
        XCTAssertEqual(0.92+0.08*normal,1,accuracy:1e-12)
        XCTAssertGreaterThan(0.92+0.08*everyday,1)
        XCTAssertLessThan(0.92+0.08*everyday,1.03)
        XCTAssertEqual(ShelfGestureOverpull.offset(progress:ShelfGestureOverpull.progress(rawAmount:ShelfGestureOverpull.fullTravel+0.28,origin:0,limit:0.1),limit:0.1),0.03,accuracy:1e-12)
        XCTAssertEqual(ShelfGestureOverpull.offset(progress:ShelfGestureOverpull.progress(rawAmount:30,origin:0,limit:0.1),limit:0.1),0.10,accuracy:1e-12)
    }

    func testReducedOpacityKeepsItsPreChangeBitPatterns() {
        let reduced: [UInt64] = [
            4600580159913355428,
            4599144600507881859,
            4599078466787938617,
            4598677959612380639,
            4597178163801694976,
            4594574867160568121,
            4590271521120976614
        ]
        var p = ShelfGesturePlayback(visibility:1,couplesOpacity:false)
        p.track(visibility:0.3,velocity:-8,alpha:0.3)
        for frame in 0..<3 {
            _ = p.advance(seconds:1.0/60)
            XCTAssertEqual(p.visibility.bitPattern,reduced[frame])
        }
        p.settle(to:0,velocity:-8,paceVelocity:-8,reduced:true)
        for frame in 3..<7 {
            _ = p.advance(seconds:1.0/60)
            XCTAssertEqual(p.visibility.bitPattern,reduced[frame])
        }
    }

    func testHardEnvelopeIsAppliedInsideTheIntegrationSteps() {
        for (initial,target,inward) in [(1.2,0.936,false),(2.24,2.22,true)] {
            func run(_ step:Double) -> ShelfGesturePlayback {
                var p = ShelfGesturePlayback(visibility:1,progress:initial,velocity:8)
                if inward {
                    // Saturated real forceful input approaches the actual 110% envelope.
                    p.trackInward(rawAmount:3,origin:0,velocity:8,limit:0.1)
                } else { p.track(visibility:target,velocity:-8) }
                var t = 0.0
                while t < 1.0/60-1e-12 {
                    let dt = min(step,1.0/60-t)
                    _ = p.advance(seconds:dt); t += dt
                }
                return p
            }
            let a = run(1.0/60), b = run(1.0/92160)
            XCTAssertGreaterThan(a.velocityBounds,0)
            XCTAssertEqual(a.progress,b.progress,accuracy:0.002)
            XCTAssertEqual(a.velocity,b.velocity,accuracy:0.2)
            XCTAssertLessThanOrEqual(a.progress,inward ? 2.25 : initial)
        }
    }

    func testCrossingAnInheritedOpacityAnchorDoesNotExtrapolate() {
        var closing = ShelfGesturePlayback(visibility:0.88,progress:0.4,velocity:8)
        closing.track(visibility:0.314,velocity:-8,alpha:0.69)
        _ = closing.advance(seconds:0.001)
        XCTAssertGreaterThan(closing.progress,0.4)
        XCTAssertEqual(closing.visibility,0.88)
        var opening = ShelfGesturePlayback(visibility:0.55,progress:1.8,velocity:8)
        opening.trackInward(rawAmount:ShelfGestureOverpull.fullTravel,origin:1,velocity:8,limit:0.1,opacityOrigin:0.55)
        _ = opening.advance(seconds:0.001)
        XCTAssertGreaterThan(opening.progress,1.8)
        XCTAssertEqual(opening.visibility,0.55)
        for _ in 0..<60 { _ = opening.advance(seconds:1.0/120) }
        XCTAssertEqual(opening.progress,1,accuracy:1e-6)
        XCTAssertEqual(opening.visibility,1,accuracy:1e-6)
    }

    func testHiddenTargetRefreshKeepsSizeAndOpacityOnOneProgress() {
        var p = ShelfGesturePlayback(visibility:0)
        p.refreshUnpresentedInwardTarget(rawAmount:0.85,origin:0,velocity:0,limit:0.1,opacityOrigin:0)
        XCTAssertEqual(p.visibility,0)
        _ = p.advance(seconds:0.001)
        XCTAssertGreaterThan(p.visibility,0)
        XCTAssertEqual(p.visibility,p.progress,accuracy:1e-12)
        XCTAssertLessThan(p.visibility,0.05)
    }

}
