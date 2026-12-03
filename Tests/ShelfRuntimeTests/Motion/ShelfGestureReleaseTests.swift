import XCTest
@testable import MacTaskbar

final class ShelfGestureReleaseTests: XCTestCase {
    private func state(speed: Double, brake: Double = 1) -> ShelfPinchReleaseMotion {
        .init(velocity:speed,confidence:1,braking:brake)
    }

    private func release(speed: Double, brake: Double = 1, q: Double? = nil, v: Double = 0,
                         raw: Double = 0.73) -> ShelfGesturePlayback {
        var p = ShelfGesturePlayback(visibility:q == nil ? 0 : 1,progress:q,velocity:v)
        p.trackInward(rawAmount:raw,origin:0,velocity:speed,limit:0.1,initializeHidden:q == nil)
        if q == nil { p.beginFreshInwardDisplay() }
        p.settle(to:1,velocity:speed,reduced:false,releaseMotion:state(speed:speed,brake:brake))
        return p
    }

    private func run(_ initial: ShelfGesturePlayback, hz: Double = 120) -> (peak: Double, time: Double, p: ShelfGesturePlayback) {
        var p = initial, peak = p.progress
        for frame in 1...Int(hz*3) {
            let previous = p.progress
            let done = p.advance(seconds:1/hz)
            XCTAssertTrue(p.progress.isFinite && p.velocity.isFinite)
            XCTAssertLessThanOrEqual(abs(p.velocity),ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-5)
            XCTAssertLessThanOrEqual(abs(p.progress-previous),ShelfGesturePlayback.maximumDisplayedTrackingRate/hz+1e-5)
            XCTAssertLessThanOrEqual(p.progress,2.25+1e-7)
            peak = max(peak,p.progress)
            if done { return (peak,Double(frame)/hz,p) }
        }
        XCTFail("Release did not settle")
        return (peak,3,p)
    }

    func testFlicksHaveDifferentNaturalPeaksWithoutRequiredInputCompletion() {
        // Leave enough input excursion to test velocity discrimination without
        // the separate energy ceiling saturating both stronger flicks.
        let low = run(release(speed:6,raw:3)), medium = run(release(speed:10,raw:3)), high = run(release(speed:13,raw:3))
        XCTAssertGreaterThan(low.peak,1.08)
        XCTAssertGreaterThan(medium.peak-low.peak,0.025)
        XCTAssertGreaterThan(high.peak-medium.peak,0.015)
        let everyday = run(release(speed:6))
        XCTAssertLessThan(everyday.peak,ShelfGestureOverpull.progress(rawAmount:0.73,origin:0,limit:0.1)-0.02)
        for result in [low,medium,high] {
            XCTAssertEqual(result.p.progress,1); XCTAssertEqual(result.p.visibility,1)
        }
        print("release peaks",[low,medium,high].map { [0.92+0.08*$0.peak,$0.time] })
    }

    func testHoldBrakeAndReverseCompleteOnlyOrdinaryOpening() {
        for value in [state(speed:0),state(speed:12,brake:0),state(speed:-6)] {
            var p = release(speed:12)
            p.settle(to:1,velocity:value.velocity,reduced:false,releaseMotion:value)
            let result = run(p)
            XCTAssertEqual(result.peak,1,accuracy:1e-8)
        }
    }

    func testAlreadyVisibleReleaseKeepsRealPositionAndVelocityWithoutExtraImpulse() {
        var moving = release(speed:13,q:1.25,v:6)
        XCTAssertEqual(moving.progress,1.25); XCTAssertEqual(moving.velocity,6)
        let first = run(moving)
        moving = release(speed:-6,q:1.25,v:6)
        let reverse = run(moving)
        XCTAssertEqual(first.peak,reverse.peak,accuracy:1e-10)
        XCTAssertGreaterThan(reverse.peak,1.25)
        XCTAssertLessThan(reverse.peak,1.8)
        let slow = run(release(speed:13,q:0.8,v:1))
        XCTAssertLessThan(slow.peak,1.1,"Do not kick a slow near-native panel to a remembered hand speed")
    }

    func testReleaseConvergesAcrossRefreshRates() {
        for hz in [30.0,60,120] {
            // Compare identical wall-clock times throughout the release;
            // different frame grids need not sample the actual turning point.
            var p = release(speed:10), reference = release(speed:10)
            for _ in 0..<Int(hz) {
                _ = p.advance(seconds:1/hz)
                for _ in 0..<Int(2400/hz) { _ = reference.advance(seconds:1.0/2400) }
                XCTAssertEqual(p.progress,reference.progress,accuracy:0.0002)
                XCTAssertEqual(p.velocity,reference.velocity,accuracy:0.015)
                XCTAssertEqual(p.visibility,reference.visibility,accuracy:0.0002)
            }
            XCTAssertEqual(p.progress,1); XCTAssertEqual(p.velocity,0)
            XCTAssertEqual(p.visibility,1)
        }
    }

    func testElasticEnvelopeAndEntryContinuityNearTheWall() {
        for q in [1.0,1.1,1.375,2.0,2.2,2.24,2.25] {
            for velocity in [-ShelfGesturePlayback.maximumDisplayedTrackingRate,0,ShelfGesturePlayback.maximumDisplayedTrackingRate] {
                let initial = release(speed:10,q:q,v:velocity)
                if q < 2.25 { XCTAssertEqual(initial.velocity,velocity) }
                _ = run(initial)
            }
        }
    }

    func testEstimatorKeepsUnsaturatedEndSpeedAndRejectsBrakingHoldAndStaleState() {
        func history(_ position: (Double) -> Double) -> ShelfPinchMotionHistory {
            var h = ShelfPinchMotionHistory()
            for i in 0...14 { let t = Double(i)*0.008; h.observe(position:-position(t),time:t) }
            return h
        }
        for speed in [6.0,10,13] {
            let end = history { $0*speed }.release(at:0.12,inward:true)
            XCTAssertEqual(end.velocity,speed,accuracy:1e-8)
            XCTAssertGreaterThan(end.confidence,0.99)
            XCTAssertEqual(end.braking,1,accuracy:1e-8)
        }
        let brake = history { min($0,0.08)*10+max(0,$0-0.08)*0.4 }.release(at:0.12,inward:true)
        XCTAssertLessThan(brake.crossingSpeed,0.01)
        let hold = history { min($0,0.072)*10 }.release(at:0.12,inward:true)
        XCTAssertEqual(hold.crossingSpeed,0,accuracy:1e-8)
        let stale = history { $0*10 }.release(at:0.20,inward:true)
        XCTAssertEqual(stale.crossingSpeed,0)
        let reverse = history { min($0,0.072)*10-max(0,$0-0.072)*6 }.release(at:0.12,inward:true)
        XCTAssertLessThan(reverse.velocity,0); XCTAssertEqual(reverse.crossingSpeed,0)
    }

    func testEarlyTerminalKeepsSmallFirstPoseAndReducedMotionContract() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:0.73,origin:0,velocity:10,limit:0.1,initializeHidden:true)
        p.settle(to:1,velocity:10,reduced:false,releaseMotion:state(speed:10))
        p.beginFreshInwardDisplay()
        _ = p.advance(seconds:1.0/60,firstGeometryStep:1.0/120)
        XCTAssertGreaterThanOrEqual(0.92+0.08*p.progress,0.85)
        XCTAssertLessThan(0.92+0.08*p.progress,0.856)
        _ = run(p)
        var reduced = ShelfGesturePlayback(visibility:0.5)
        reduced.settle(to:1,velocity:10,reduced:true,releaseMotion:state(speed:10))
        XCTAssertEqual(reduced.progress,1); XCTAssertEqual(reduced.releasePath,"reduced")
    }

    func testActualContactPipelineFreezesOneReleaseStateForFullAndPartialLift() throws {
        func contacts(_ raw: Double, count: Int = 4) -> [ShelfPinchContact] {
            let scale = 1-0.30*raw
            return Array([(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)]
                .enumerated().map { ShelfPinchContact(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale) }.prefix(count))
        }
        for partial in [false,true] {
            let source = ShelfTrackpadSource(acceptingFrames:true)
            defer { source.stop() }
            func frame(_ raw: Double, _ time: Double, count: Int = 4) throws {
                let generation = try XCTUnwrap(source.beginCallback())
                source.receive(device:1,contacts:contacts(raw,count:count),time:time,expectedGeneration:generation)
                source.endCallback()
            }
            for i in 0...14 { try frame(Double(i)*0.008*10,Double(i)*0.008) }
            try frame(1.12,0.12,count:partial ? 3 : 0)
            let terminal = source.snapshot(), motion = try XCTUnwrap(terminal.releaseMotion)
            XCTAssertEqual(terminal.phase,.ended); XCTAssertTrue(terminal.commitsOnRelease)
            XCTAssertEqual(terminal.velocity,5,accuracy:1e-8,"Clipped decision speed remains independent of the release-motion estimate")
            XCTAssertEqual(motion.velocity,10,accuracy:1e-8)
            XCTAssertGreaterThan(motion.crossingSpeed,4)
            if partial { try frame(1.12,0.3,count:2); try frame(0,0.32,count:0) }
            XCTAssertEqual(source.snapshot().releaseMotion,motion)
        }
    }

    func testSmallInputOnlyProvidesAStretchCeilingNotARequiredPeak() {
        for raw in [ShelfGestureOverpull.fullTravel+0.001,ShelfGestureOverpull.fullTravel+0.01,
                    ShelfGestureOverpull.fullTravel+0.05,ShelfGestureOverpull.fullTravel+0.28,3] {
            var p = ShelfGesturePlayback(visibility:0)
            p.trackInward(rawAmount:raw,origin:0,velocity:13,limit:0.1,initializeHidden:true)
            let ceiling = p.requestedPose
            p.beginFreshInwardDisplay()
            p.settle(to:1,velocity:13,reduced:false,releaseMotion:state(speed:13))
            let result = run(p)
            XCTAssertLessThanOrEqual(result.peak,ceiling+0.0001)
        }
    }

    func testTinyNonzeroSpeedCannotCreateAnUnboundedOpeningDuration() {
        for speed in [0.0,0.00001,0.01,0.1,1] {
            for q in [0.8,0.95,0.999] {
                let p = release(speed:0,q:q,v:speed)
                XCTAssertEqual(p.velocity,speed)
                let result = run(p)
                XCTAssertLessThan(result.time,0.4)
                XCTAssertEqual(result.peak,1,accuracy:1e-9)
            }
        }
    }

    func testTightReturnDoesNotGenerateAnOppositeSideBounce() {
        for q in [0.995,0.999,1,1.0001,1.001,1.005] {
            var p = release(speed:0,q:q,v:-8)
            XCTAssertEqual(p.progress,q); XCTAssertEqual(p.velocity,-8)
            var minimum = q, maximum = q, done = false
            for _ in 0..<4000 {
                done = p.advance(seconds:0.0001)
                minimum = min(minimum,p.progress); maximum = max(maximum,p.progress)
                if done { break }
            }
            XCTAssertTrue(done)
            XCTAssertGreaterThanOrEqual(minimum,min(q,1)-0.003)
            XCTAssertLessThanOrEqual(maximum,max(q,1)+0.0001)
        }
        var minima: [Double] = []
        for q in [0.9939,0.9941] {
            var p = release(speed:0,q:q,v:-8), minimum = q
            for _ in 0..<1000 {
                let done = p.advance(seconds:0.0001)
                minimum = min(minimum,p.progress)
                if done { break }
            }
            minima.append(minimum)
        }
        XCTAssertLessThan(abs(minima[0]-minima[1]),0.001,
                          "Adjacent tight-return states must not select visibly different detours")
    }

    func testHardUpperEnvelopeAlsoHoldsBetweenDisplayFrames() {
        for q in [2.24,2.249,2.2499,2.24999,2.25] {
            for speed in [8,ShelfGesturePlayback.maximumDisplayedTrackingRate] {
                var p = release(speed:13,q:q,v:speed)
                for _ in 0..<500 {
                    _ = p.advance(seconds:0.00005)
                    XCTAssertLessThanOrEqual(p.progress,2.25+1e-10)
                    XCTAssertLessThanOrEqual(abs(p.velocity),ShelfGesturePlayback.maximumDisplayedTrackingRate+1e-6)
                }
            }
        }
        for speed in [0.00001,0.001,0.01] {
            let result = run(release(speed:13,q:2.249,v:speed))
            XCTAssertLessThan(result.time,1)
        }
    }

    func testPartialOpacityUsesOneMonotonicCurveThroughGeometryRest() {
        for q in [0.99,1,1.001] {
            var p = ShelfGesturePlayback(visibility:0.3,progress:q,velocity:0.01)
            p.trackInward(rawAmount:0.8,origin:q,velocity:0,limit:0.1,opacityOrigin:0.3)
            p.settle(to:1,velocity:0,reduced:false,releaseMotion:state(speed:0))
            var previous = p.visibility, done = false
            for _ in 0..<240 {
                done = p.advance(seconds:1.0/120)
                XCTAssertGreaterThanOrEqual(p.visibility,previous-1e-12)
                if q == 1 { XCTAssertLessThan(p.visibility-previous,0.1) }
                previous = p.visibility
                if done { break }
            }
            XCTAssertTrue(done); XCTAssertEqual(p.visibility,1)
        }
    }

    func testEstimatorAdaptsToCadenceAndJitterWithoutHidingBraking() {
        for hz in [30.0,60,125] {
            for jitter in [0.0,0.15] {
                var history = ShelfPinchMotionHistory(), time = 0.0
                for i in 0...18 {
                    history.observe(position:-time*10,time:time)
                    if i < 18 { time += (1+(i.isMultiple(of:2) ? jitter : -jitter))/hz }
                }
                let flick = history.release(at:time+0.5/hz,inward:true)
                XCTAssertEqual(flick.velocity,10,accuracy:1e-8)
                XCTAssertGreaterThan(flick.crossingSpeed,3)
                // Independent hold trace, with enough stationary intervals at
                // each cadence to replace its end window.
                var held = ShelfPinchMotionHistory(), stamp = 0.0
                for i in 0...18 {
                    held.observe(position:-min(stamp,10/hz)*10,time:stamp)
                    if i < 18 { stamp += 1/hz }
                }
                XCTAssertEqual(held.release(at:stamp+0.5/hz,inward:true).crossingSpeed,0,accuracy:1e-8)
            }
        }
    }
}
