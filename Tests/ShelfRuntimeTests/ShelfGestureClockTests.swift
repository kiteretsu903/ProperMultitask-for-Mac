import XCTest
@testable import MacTaskbar

final class ShelfGestureClockTests: XCTestCase {
    private let speed = ShelfGestureTiming.animationSpeed

    private func advance(_ p: inout ShelfGesturePlayback, seconds: Double) -> Bool {
        var remaining = seconds, done = false
        while remaining > 1e-12 {
            let step = min(remaining,1.0/2400)
            done = p.advance(seconds:step); remaining -= step
        }
        return done
    }

    private func compare(_ base: ShelfGesturePlayback, _ fast: ShelfGesturePlayback,
                         hz: Double = 120, rate: Double? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let speed = rate ?? self.speed
        var base = base, fast = fast
        for _ in 0..<Int(hz*2) {
            let fastDone = fast.advance(seconds:1/hz)
            let baseDone = advance(&base,seconds:speed/hz)
            XCTAssertEqual(fast.progress,base.progress,accuracy:0.0002,file:file,line:line)
            XCTAssertEqual(fast.visibility,base.visibility,accuracy:0.0002,file:file,line:line)
            XCTAssertEqual(fast.velocity,base.velocity*speed,accuracy:0.015,file:file,line:line)
            if fastDone && baseDone { return }
        }
        XCTFail("Both clock rates must reach rest",file:file,line:line)
    }

    func testSharedReferenceRemains100msAndDefaultClockIsOnePointFourSeven() {
        XCTAssertEqual(ShelfGestureTiming.fullTravelReference,0.1)
        XCTAssertEqual(speed,1.47)
        XCTAssertEqual(ShelfGesturePlayback.maximumTrackingRate,10)
        XCTAssertEqual(ShelfGesturePlayback.maximumDisplayedTrackingRate,14.7)
    }

    func testOutwardTrackingAndReleaseUseOneSlowerClock() {
        let rate = ShelfGestureTiming.outwardAnimationSpeed
        XCTAssertEqual(rate,1.25)
        for hz in [30.0,60,120] {
            var base = ShelfGesturePlayback(visibility:1,animationSpeed:1)
            var slower = ShelfGesturePlayback(visibility:1,animationSpeed:rate)
            base.track(visibility:0,velocity:-8)
            slower.track(visibility:0,velocity:-8)
            _ = advance(&base,seconds:rate/hz)
            _ = slower.advance(seconds:1/hz)
            XCTAssertEqual(slower.progress,base.progress,accuracy:0.0002)
            XCTAssertEqual(slower.visibility,base.visibility,accuracy:0.0002)
            XCTAssertEqual(slower.velocity,base.velocity*rate,accuracy:0.015)
            base.settle(to:0,velocity:-8,reduced:false)
            slower.settle(to:0,velocity:-8,reduced:false)
            compare(base,slower,hz:hz,rate:rate)
        }
    }

    func testUnseenReleaseScalesTheWholeOpeningMomentumAndFade() {
        for handSpeed in [-5.0,0,4,10,18] {
            func released(_ rate: Double) -> ShelfGesturePlayback {
                var p = ShelfGesturePlayback(visibility:0,animationSpeed:rate)
                p.trackInward(rawAmount:0.73,origin:0,velocity:handSpeed,limit:0.1,initializeHidden:true)
                p.settle(to:1,velocity:handSpeed,reduced:false,
                         releaseMotion:.init(velocity:handSpeed,confidence:1,braking:handSpeed > 0 ? 1 : 0))
                p.beginFreshInwardDisplay()
                return p
            }
            for hz in [30.0,60,120] { compare(released(1),released(speed),hz:hz) }
        }
    }

    func testVisibleElasticReturnWallBrakeAndTightRestUseTheSameClock() {
        for (q,v) in [(1.375,0.0),(1.25,6),(2.2499,8),(2.249,0.00001),(1.001,-8),(0.95,0.00001)] {
            func released(_ rate: Double) -> ShelfGesturePlayback {
                var p = ShelfGesturePlayback(visibility:1,progress:q,velocity:v*rate,animationSpeed:rate)
                p.trackInward(rawAmount:3,origin:0,velocity:8,limit:0.1)
                p.settle(to:1,velocity:8,reduced:false)
                XCTAssertEqual(p.velocity,v*rate,accuracy:1e-10)
                return p
            }
            compare(released(1),released(speed),hz:60)
        }
    }

    func testMonotonicCloseAndPartialOpacityScaleTogether() {
        for (q,alpha,v) in [(0.7,0.3,-4.0),(1.8,1,-8),(1,0.3,0.01)] {
            func released(_ rate: Double) -> ShelfGesturePlayback {
                var p = ShelfGesturePlayback(visibility:alpha,progress:q,velocity:v*rate,animationSpeed:rate)
                if q == 1 { p.trackInward(rawAmount:0.8,origin:q,velocity:0,limit:0.1,opacityOrigin:alpha) }
                else { p.track(visibility:0,velocity:-8,alpha:0) }
                p.settle(to:q == 1 ? 1 : 0,velocity:q == 1 ? 0 : -8,reduced:false)
                return p
            }
            compare(released(1),released(speed))
        }
    }

    func testTrackingAndReverseTakeoverPreserveRealVelocity() {
        var base = ShelfGesturePlayback(visibility:0,animationSpeed:1)
        var fast = ShelfGesturePlayback(visibility:0)
        base.trackInward(rawAmount:3,origin:0,velocity:10,limit:0.1)
        fast.trackInward(rawAmount:3,origin:0,velocity:10,limit:0.1)
        for _ in 0..<8 {
            // Keep the reversal probe below identity at a fixed canonical phase.
            _ = fast.advance(seconds:1/(120*speed)); _ = advance(&base,seconds:1.0/120)
            XCTAssertEqual(fast.progress,base.progress,accuracy:0.0001)
            XCTAssertEqual(fast.velocity,base.velocity*speed,accuracy:0.01)
        }
        var previous = fast.progress
        let derivative = fast.velocity
        _ = fast.advance(seconds:0.000001)
        XCTAssertEqual((fast.progress-previous)/0.000001,derivative,accuracy:0.01)
        previous = fast.progress
        let inherited = fast.velocity
        XCTAssertGreaterThan(previous,0)
        XCTAssertLessThan(previous,1,"The normal-close takeover must start inside its geometry bounds")
        XCTAssertGreaterThan(inherited,0)
        var reverse = ShelfGesturePlayback(visibility:fast.visibility,progress:previous,velocity:inherited)
        reverse.track(visibility:0,velocity:-8,alpha:0)
        XCTAssertEqual(reverse.velocity,inherited)
        _ = reverse.advance(seconds:0.000001)
        XCTAssertEqual((reverse.progress-previous)/0.000001,inherited,accuracy:0.02)
    }

    func testReducedMotionKeepsTheRealTimeOpacityPath() {
        var base = ShelfGesturePlayback(visibility:0.5,couplesOpacity:false,animationSpeed:1)
        var fast = ShelfGesturePlayback(visibility:0.5,couplesOpacity:false)
        base.settle(to:0,velocity:-8,reduced:true)
        fast.settle(to:0,velocity:-8,reduced:true)
        for _ in 0..<120 {
            _ = base.advance(seconds:1.0/120); _ = fast.advance(seconds:1.0/120)
            XCTAssertEqual(base.visibility.bitPattern,fast.visibility.bitPattern)
            XCTAssertEqual(base.progress,1); XCTAssertEqual(fast.progress,1)
        }
    }

    func testCompletionTimeIncludesTheEntireElasticTailAndFade() {
        func duration(_ rate: Double) -> Double {
            var p = ShelfGesturePlayback(visibility:0,animationSpeed:rate)
            p.trackInward(rawAmount:0.73,origin:0,velocity:10,limit:0.1,initializeHidden:true)
            p.settle(to:1,velocity:10,reduced:false)
            p.beginFreshInwardDisplay()
            for frame in 1...7200 {
                if p.advance(seconds:1.0/2400) { return Double(frame)/2400 }
            }
            XCTFail("Timed out"); return 3
        }
        XCTAssertEqual(duration(1)/duration(speed),speed,accuracy:0.005)
    }

    func testConfirmedHistoryScalesOpacityOnceAndKeepsRealFirstFrameBudget() {
        func first(_ rate: Double) -> ShelfGesturePlayback {
            var p = ShelfGesturePlayback(visibility:0,animationSpeed:rate)
            p.trackInward(rawAmount:0.8,origin:0,velocity:10,limit:0.1,initializeHidden:true)
            // Match control changes in canonical time for the1x reference.
            let scale = rate == 1 ? speed : 1
            let history = ShelfPinchTrackingHistory(confirmedAt:1,samples:[
                .init(time:1-0.01*scale,rawAmount:0.2),
                .init(time:1+0.02*scale,rawAmount:0.48)
            ])
            XCTAssertNotNil(p.advanceToFirstDisplay(history,through:1+0.035*scale,limit:0.1))
            return p
        }
        let baseline = first(1), accelerated = first(speed)
        XCTAssertEqual(baseline.visibility,accelerated.visibility,accuracy:0.00001)
        var expectedGeometry = ShelfGesturePlayback(visibility:0,animationSpeed:1)
        expectedGeometry.trackInward(rawAmount:0.48,origin:0,velocity:0,limit:0.1,initializeHidden:true)
        expectedGeometry.beginFreshInwardDisplay()
        _ = expectedGeometry.advance(seconds:speed/120)
        XCTAssertEqual(accelerated.progress,expectedGeometry.progress,accuracy:0.00001)
        XCTAssertEqual(accelerated.velocity,expectedGeometry.velocity*speed,accuracy:0.01)
        XCTAssertGreaterThanOrEqual(accelerated.progress,ShelfGesturePlayback.freshStartProgress)
        XCTAssertLessThanOrEqual(accelerated.progress-ShelfGesturePlayback.freshStartProgress,
                                 ShelfGesturePlayback.maximumDisplayedTrackingRate/120+1e-8)
    }
}
