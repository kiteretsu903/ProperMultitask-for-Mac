import XCTest
@testable import MacTaskbar

final class ShelfFreshGeometryTests: XCTestCase {
    private func opening(_ raw: Double) -> ShelfGesturePlayback {
        var playback = ShelfGesturePlayback(visibility:0)
        playback.trackInward(rawAmount:raw,origin:0,velocity:80,limit:0.1,initializeHidden:true)
        return playback
    }

    func testFirstDisplayStartsNearEightyFivePercentAndUses100msReference() {
        XCTAssertEqual(ShelfGestureTiming.fullTravelReference,0.1,accuracy:1e-12)
        for raw in [0.05,0.2,0.48,0.8,3] {
            var playback = opening(raw)
            let target = playback.requestedPose
            playback.beginFreshInwardDisplay()
            XCTAssertEqual(0.92+0.08*playback.progress,0.85,accuracy:1e-12)
            XCTAssertEqual(playback.requestedPose,target)
            XCTAssertEqual(playback.visibility,0)
            _ = playback.advance(seconds:1.0/120)
            XCTAssertGreaterThan(0.92+0.08*playback.progress,0.85)
            XCTAssertLessThanOrEqual(0.92+0.08*playback.progress,
                                     0.85+0.08*ShelfGesturePlayback.maximumDisplayedTrackingRate/120+1e-10)
            XCTAssertLessThanOrEqual(abs(playback.velocity),1*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
        }
    }

    func testConfirmedHistoryUsesOnlyArrivedTargetsAndPreservesSmallFirstPose() {
        let history = ShelfPinchTrackingHistory(confirmedAt:1,samples:[
            .init(time:0.99,rawAmount:0.2),
            .init(time:1.02,rawAmount:0.68),
            .init(time:1.05,rawAmount:3)
        ])
        var playback = opening(3)
        let evaluated = playback.advanceToFirstDisplay(history,through:1.035,limit:0.1)
        XCTAssertEqual(evaluated?.seconds ?? 0,0.035,accuracy:1e-9)
        XCTAssertEqual(playback.requestedPose,1.375,accuracy:1e-12)
        XCTAssertGreaterThan(playback.visibility,0)
        XCTAssertLessThanOrEqual(playback.visibility,0.035*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
        XCTAssertLessThanOrEqual(playback.progress-ShelfGesturePlayback.freshStartProgress,(1.0/120)*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
        XCTAssertNil(playback.advanceToFirstDisplay(history,through:1.04,limit:0.1))
    }

    func testUnseenReleaseUsesBoundedMomentumWithoutRequiredTargetCompletion() {
        for raw in [ShelfGestureOverpull.fullTravel+0.01,0.68,0.7289503743099118,3] {
            for hz in [60.0,120] {
                var playback = opening(raw)
                let target = playback.requestedPose
                playback.settle(to:1,velocity:80,paceVelocity:8,reduced:false)
                XCTAssertEqual(playback.releasePath,"openingMomentum")
                playback.beginFreshInwardDisplay()
                var peak = playback.progress, finished = false, sawElastic = false
                for _ in 0..<Int(hz*2) {
                    let previous = playback.progress, alpha = playback.visibility
                    finished = playback.advance(seconds:1/hz)
                    XCTAssertLessThanOrEqual(abs(playback.progress-previous),(1/hz)*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-7)
                    XCTAssertLessThanOrEqual(playback.visibility-alpha,(1/hz)*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-7)
                    XCTAssertLessThanOrEqual(0.92+0.08*playback.progress,1.100001)
                    peak = max(peak,playback.progress)
                    sawElastic = sawElastic || playback.releasePath == "elastic"
                    if finished { break }
                }
                XCTAssertTrue(finished); XCTAssertTrue(sawElastic)
                XCTAssertLessThanOrEqual(peak,target+0.0011)
                XCTAssertEqual(playback.progress,1); XCTAssertEqual(playback.visibility,1)
            }
        }
    }

    func testLatestReversalReducesPendingPeakAndInputWithoutStretchOpensNormally() {
        var playback = opening(3)
        playback.beginFreshInwardDisplay()
        _ = playback.advance(seconds:1.0/120)
        playback.trackInward(rawAmount:ShelfGestureOverpull.fullTravel+0.05,origin:0,velocity:-8,limit:0.1)
        let target = playback.requestedPose
        playback.settle(to:1,velocity:-8,reduced:false)
        var peak = playback.progress
        for _ in 0..<240 {
            let done = playback.advance(seconds:1.0/120)
            peak = max(peak,playback.progress)
            if done { break }
        }
        XCTAssertEqual(peak,1,accuracy:1e-8)
        XCTAssertGreaterThan(target,1)

        var flat = opening(0.1)
        flat.settle(to:1,velocity:8,reduced:false)
        flat.beginFreshInwardDisplay()
        var finished = false
        for _ in 0..<240 {
            finished = flat.advance(seconds:1.0/120)
            XCTAssertLessThanOrEqual(flat.progress,1)
            if finished { break }
        }
        XCTAssertTrue(finished)
    }

    func testEarlyReleasedFirstGeometryBudgetIsIndependentOfRefreshRate() {
        for hz in [30.0,60,120] {
            var playback = opening(0.48)
            playback.settle(to:1,velocity:8,reduced:false)
            playback.beginFreshInwardDisplay()
            _ = playback.advance(seconds:1/hz,firstGeometryStep:1.0/120)
            XCTAssertLessThanOrEqual(playback.progress-ShelfGesturePlayback.freshStartProgress,(1.0/120)*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
            XCTAssertGreaterThan(playback.visibility,0)
        }
        let slowReduced = ShelfGestureSettle(from:0.5,target:0,velocity:0,paceVelocity:0,reduced:true)
        XCTAssertEqual(slowReduced.duration,0.15,accuracy:1e-12)
    }

    func testEarlyOutwardTakeoverAndRejectedReleaseShrinkFromTheDisplayedPose() {
        var opening = self.opening(0.48)
        opening.beginFreshInwardDisplay()
        _ = opening.advance(seconds:1.0/120)
        let q = opening.progress
        XCTAssertLessThan(q,0)
        var closing = ShelfGesturePlayback(visibility:opening.visibility,progress:q,velocity:opening.velocity)
        let lower = closing.hiddenPose
        closing.track(visibility:lower+(q-lower)*0.5,velocity:-8,alpha:opening.visibility*0.5)
        for _ in 0..<12 {
            let previous = closing.progress
            _ = closing.advance(seconds:1.0/120)
            XCTAssertLessThanOrEqual(abs(closing.progress-previous),(1.0/120)*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
            XCTAssertLessThan(closing.progress,0)
        }
        var resumed = ShelfGesturePlayback(visibility:closing.visibility,progress:closing.progress,velocity:closing.velocity)
        let resumeStart = resumed.progress
        let resumeOpacity = resumed.visibility
        resumed.trackInward(rawAmount:0.4,origin:resumeStart,velocity:8,limit:0.1,opacityOrigin:resumeOpacity)
        _ = resumed.advance(seconds:1.0/120)
        XCTAssertLessThanOrEqual(abs(resumed.progress-resumeStart),(1.0/120)*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
        XCTAssertLessThan(resumed.progress,0)
        resumed.trackInward(rawAmount:0,origin:resumeStart,velocity:-8,limit:0.1,opacityOrigin:resumeOpacity)
        for _ in 0..<120 { _ = resumed.advance(seconds:1.0/120) }
        XCTAssertEqual(resumed.progress,resumeStart,accuracy:1e-6)
        XCTAssertEqual(resumed.visibility,resumeOpacity,accuracy:1e-6)
        let before = closing.progress
        closing.settle(to:0,velocity:-8,reduced:false)
        XCTAssertEqual(closing.progress,before)
        var finished = false
        for _ in 0..<120 {
            finished = closing.advance(seconds:1.0/120)
            XCTAssertLessThanOrEqual(closing.progress,before+0.001)
            if finished { break }
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(closing.progress,ShelfGesturePlayback.freshStartProgress)
        XCTAssertEqual(closing.visibility,0)
    }

    func testVisibleCatchUpPreservesPoseAndReducedReleaseRemainsOpacityOnly() {
        var playback = ShelfGesturePlayback(visibility:0.5,progress:1.1,velocity:2)
        playback.trackInward(rawAmount:0.48,origin:0,velocity:8,limit:0.1)
        let position = playback.progress, velocity = playback.velocity
        playback.settle(to:1,velocity:80,reduced:false)
        XCTAssertEqual(playback.progress,position); XCTAssertEqual(playback.velocity,velocity)
        XCTAssertEqual(playback.releasePath,"elastic")
        var reduced = opening(3)
        reduced.settle(to:1,velocity:80,reduced:true)
        XCTAssertEqual(reduced.progress,1); XCTAssertEqual(reduced.releasePath,"reduced")
    }
}
