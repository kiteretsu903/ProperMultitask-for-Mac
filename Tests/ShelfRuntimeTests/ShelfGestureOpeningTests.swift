import XCTest
@testable import MacTaskbar

final class ShelfGestureOpeningTests: XCTestCase {
    func testHeldAndImmediatelyReleasedAppearanceUseTheUnified100msRate() {
        for hz in [60.0,120] {
            for lifted in [false,true] {
                var p = ShelfGesturePlayback(visibility:0)
                p.trackInward(rawAmount:ShelfGestureOverpull.fullTravel,origin:0,velocity:8,limit:0.1,initializeHidden:true)
                p.beginFreshInwardDisplay()
                if lifted { p.settle(to:1,velocity:8,paceVelocity:8,reduced:false) }
                for _ in 0..<Int(hz*0.05) { _ = p.advance(seconds:1/hz) }
                XCTAssertGreaterThan(p.progress,ShelfGesturePlayback.freshStartProgress)
                XCTAssertLessThanOrEqual(p.progress-ShelfGesturePlayback.freshStartProgress,0.05*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-9)
                XCTAssertGreaterThan(p.visibility,0)
                XCTAssertLessThanOrEqual(p.visibility,0.05*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-9)
            }
        }
    }

    func testPreparationUpdatesTargetsWithoutConsumingTheVisibleAppearance() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:ShelfGestureOverpull.fullTravel,origin:0,velocity:8,limit:0.1,initializeHidden:true)
        for raw in [0.55,0.89,1.5,3] {
            p.refreshUnpresentedInwardTarget(rawAmount:raw,origin:0,velocity:80,limit:0.1,opacityOrigin:0)
            XCTAssertEqual(p.progress,0); XCTAssertEqual(p.visibility,0); XCTAssertEqual(p.velocity,0)
            XCTAssertEqual(p.requestedPose,ShelfGestureOverpull.progress(rawAmount:raw,origin:0,limit:0.1))
        }
        _ = p.advance(seconds:1.0/60)
        XCTAssertGreaterThan(p.visibility,0)
        XCTAssertLessThanOrEqual(p.visibility,ShelfGesturePlayback.maximumDisplayedTrackingRate/60+1e-9)
        XCTAssertEqual(p.visibility,p.progress,accuracy:1e-12)
    }

    func testEarlyLiftFinishesActualInputStretchAtThePacedRate() {
        for hz in [60.0,120] {
            for heldFrames in [0,1,5,10] {
                var p = ShelfGesturePlayback(visibility:0)
                p.trackInward(rawAmount:3,origin:0,velocity:80,limit:0.1,initializeHidden:true)
                p.beginFreshInwardDisplay()
                for _ in 0..<heldFrames { _ = p.advance(seconds:1/hz) }
                guard p.progress < 1 else { continue }
                let q = p.progress, v = p.velocity, a = p.visibility
                p.settle(to:1,velocity:80,paceVelocity:8,reduced:false)
                XCTAssertEqual(p.releasePath,"openingMomentum")
                XCTAssertEqual(p.progress,q); XCTAssertEqual(p.velocity,v); XCTAssertEqual(p.visibility,a)
                var finished = false
                for frame in heldFrames..<Int(hz) {
                    let before = p.progress
                    finished = p.advance(seconds:1/hz)
                    XCTAssertLessThanOrEqual(p.progress-before,ShelfGesturePlayback.maximumDisplayedTrackingRate/hz+1e-8)
                    XCTAssertLessThanOrEqual(p.progress,2.25)
                    XCTAssertGreaterThanOrEqual(p.visibility,min(1,p.progress)-1e-12)
                    if Double(frame+1)/hz < 0.1 { XCTAssertLessThan(p.visibility,1) }
                    if finished { break }
                }
                XCTAssertTrue(finished)
                XCTAssertEqual(p.visibility,1); XCTAssertEqual(p.progress,1)
            }
        }
    }

    func testHeldOpeningCanStretchThenUseThePacedSpring() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:3,origin:0,velocity:8,limit:0.1,initializeHidden:true)
        for _ in 0..<60 { _ = p.advance(seconds:1.0/120) }
        XCTAssertGreaterThan(p.progress,1.375); XCTAssertEqual(p.visibility,1)
        let q = p.progress
        p.settle(to:1,velocity:8,paceVelocity:8,reduced:false)
        XCTAssertEqual(p.progress,q); XCTAssertEqual(p.releasePath,"elastic")
        for _ in 0..<200 {
            let finished = p.advance(seconds:1.0/120)
            XCTAssertEqual(p.visibility,1)
            if finished { break }
        }
        XCTAssertEqual(p.progress,1)
    }

    func testReversingDuringFreshTrackingUsesTheLatestTargetAndSharedOpacity() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:1,origin:0,velocity:8,limit:0.1,initializeHidden:true)
        for _ in 0..<6 { _ = p.advance(seconds:1.0/120) }
        let before = p.progress
        p.trackInward(rawAmount:0.05,origin:0,velocity:-8,limit:0.1)
        XCTAssertEqual(p.progress,before)
        for _ in 0..<30 {
            _ = p.advance(seconds:1.0/120)
            XCTAssertEqual(p.visibility,p.progress,accuracy:1e-12)
        }
        XCTAssertEqual(p.progress,0.05/ShelfGestureOverpull.fullTravel,accuracy:1e-6)
    }

    func testLiftDuringInwardVelocityKeepsOpacityCoupledBelowTheLiftPose() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:1,origin:0,velocity:8,limit:0.1,initializeHidden:true)
        for _ in 0..<25 { _ = p.advance(seconds:1.0/120) }
        p.trackInward(rawAmount:0.175,origin:0,velocity:-8,limit:0.1)
        for _ in 0..<60 {
            _ = p.advance(seconds:1.0/120)
            if p.progress < 1 { break }
        }
        XCTAssertLessThan(p.progress,1); XCTAssertLessThan(p.velocity,0)
        let before = p.progress
        p.settle(to:1,velocity:-8,paceVelocity:8,reduced:false)
        // During the paced opening the brief reversal may recover within a full frame.
        _ = p.advance(seconds:0.0001)
        XCTAssertLessThan(p.progress,before)
        XCTAssertGreaterThanOrEqual(p.visibility,p.progress)
        for _ in 0..<80 {
            let finished = p.advance(seconds:1.0/120)
            XCTAssertGreaterThanOrEqual(p.visibility,p.progress-1e-12)
            if finished { break }
        }
        XCTAssertEqual(p.progress,1)
    }

    func testUncommittedLiftClosesFromTheActualPartiallyVisiblePose() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:ShelfGestureOverpull.fullTravel,origin:0,velocity:8,limit:0.1,initializeHidden:true)
        for _ in 0..<6 { _ = p.advance(seconds:1.0/120) }
        let q = p.progress, a = p.visibility
        p.settle(to:0,velocity:-8,paceVelocity:-8,reduced:false)
        XCTAssertEqual(p.progress,q); XCTAssertEqual(p.visibility,a)
        var finished = false
        for _ in 0..<120 {
            finished = p.advance(seconds:1.0/120)
            XCTAssertEqual(p.visibility,p.progress,accuracy:1e-12)
            if finished { break }
        }
        XCTAssertTrue(finished); XCTAssertEqual(p.visibility,0)
    }

    func testVisibleTakeoverUsesDisplayedMomentumWithoutCompletingTheInputTarget() {
        for q in [0.6,0.99,1] {
            for speed in [-6.6,0,6.6] {
                var p = ShelfGesturePlayback(visibility:q,progress:q,velocity:speed)
                p.trackInward(rawAmount:0.68,origin:q,velocity:8,limit:0.1)
                p.settle(to:1,velocity:8,paceVelocity:8,reduced:false)
                XCTAssertEqual(p.progress,q); XCTAssertEqual(p.visibility,q)
                XCTAssertEqual(p.releasePath,"openingMomentum")
                XCTAssertEqual(p.velocity,speed)
                var peak = q, finished = false
                for _ in 0..<240 {
                    let previous = p.progress, opacity = p.visibility
                    finished = p.advance(seconds:1.0/120)
                    XCTAssertLessThanOrEqual(abs(p.progress-previous),ShelfGesturePlayback.maximumDisplayedTrackingRate/120+1e-8)
                    XCTAssertGreaterThanOrEqual(p.visibility,opacity)
                    peak = max(peak,p.progress)
                    if finished { break }
                }
                XCTAssertLessThanOrEqual(peak,2.25)
                if speed <= 0 { XCTAssertLessThan(peak,1.1) }
                else { XCTAssertGreaterThan(peak,1) }
                XCTAssertTrue(finished); XCTAssertEqual(p.progress,1)
            }
        }
    }
}
