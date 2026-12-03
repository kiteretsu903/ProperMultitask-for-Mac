import XCTest
@testable import MacTaskbar

final class ShelfGesturePacingTests: XCTestCase {
    func testFastContactCannotCompleteTheNormalTravelWithin100ms() {
        for hz in [60.0,120] {
            var p = ShelfGesturePlayback(visibility:0)
            p.trackInward(rawAmount:0.2,origin:0,velocity:80,limit:0.1)
            for _ in 0..<Int(hz*0.1) {
                let before = p.progress
                _ = p.advance(seconds:1/hz)
                XCTAssertLessThanOrEqual(p.progress-before,ShelfGesturePlayback.maximumDisplayedTrackingRate/hz+1e-9)
                XCTAssertLessThanOrEqual(abs(p.velocity),ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-9)
            }
            XCTAssertLessThan(p.progress,1)
        }
    }

    func testFastAndSlowContactStillTrackTheLatestTargetWithoutPoseJumps() {
        for inputVelocity in [0.5,8.0,80] {
            var p = ShelfGesturePlayback(visibility:1,progress:1,velocity:0)
            p.trackInward(rawAmount:3,origin:0,velocity:inputVelocity,limit:0.1)
            XCTAssertEqual(p.progress,1)
            for _ in 0..<6 { _ = p.advance(seconds:1.0/120) }
            XCTAssertLessThanOrEqual(p.progress-1,0.05*ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-9)
            let before = p.progress
            p.trackInward(rawAmount:0.9,origin:0,velocity:-inputVelocity,limit:0.1)
            XCTAssertEqual(p.progress,before)
            for _ in 0..<100 { _ = p.advance(seconds:1.0/120) }
            XCTAssertEqual(p.progress,ShelfGestureOverpull.progress(rawAmount:0.9,origin:0,limit:0.1),accuracy:1e-6)
        }
    }

    func testOverspeedTakeoverIsBoundedOnTheFirstContactStep() {
        var p = ShelfGesturePlayback(visibility:1,progress:1.5,velocity:-20)
        p.track(visibility:0,velocity:-80)
        let before = p.progress
        _ = p.advance(seconds:1.0/120)
        XCTAssertLessThanOrEqual(abs(p.velocity),ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-9)
        XCTAssertLessThanOrEqual(abs(p.progress-before),ShelfGesturePlayback.maximumDisplayedTrackingRate/120+1e-9)
        XCTAssertGreaterThan(p.velocityBounds,0)
    }

    func testAdjacentReversingContactReleasesDoNotFlashOrStall() {
        var tracking = ShelfGesturePlayback(visibility:1,progress:1.5)
        tracking.trackInward(rawAmount:0.185,origin:0,velocity:-8,limit:0.1)
        for frame in 1...9 {
            _ = tracking.advance(seconds:1.0/120)
            guard frame >= 5 else { continue }
            var released = tracking
            let initial = released.progress
            let entryVelocity = released.velocity
            released.settle(to:1,velocity:-8,paceVelocity:8,reduced:false)
            XCTAssertEqual(released.progress,initial)
            XCTAssertEqual(released.velocity,entryVelocity)
            let earlyFrames = Int(ShelfGestureTiming.fullTravelReference*0.75*120)
            for _ in 0..<earlyFrames {
                let before = released.progress
                _ = released.advance(seconds:1.0/120)
                XCTAssertLessThanOrEqual(abs(released.progress-before),ShelfGesturePlayback.maximumDisplayedTrackingRate/120+1e-8)
                XCTAssertLessThanOrEqual(abs(released.velocity),ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-8)
            }
            if initial > 1 {
                XCTAssertLessThan(released.progress,initial,"The inherited return must keep moving continuously")
            } else { XCTAssertLessThanOrEqual(released.progress,1) }
            var finished = false
            for _ in 0..<109 {
                finished = released.advance(seconds:1.0/120)
                if finished { break }
            }
            XCTAssertTrue(finished)
        }
    }

}
