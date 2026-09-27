import XCTest
@testable import TaskbarCore

final class ShelfGestureLimitTests: XCTestCase {
    func testHugeEventCannotConsumeThePageAndStillCommitsAnAnimatedFlick() {
        for direction in [-1.0,1.0] {
            var input = ShelfGestureInput(timestamp: 1)
            let delta = input.update(dx: -direction*100_000,dy: 0,width: 1000,timestamp: 1)
            XCTAssertLessThanOrEqual(abs(delta),0.051)
            var state = ShelfIntent(); let token = state.beginGesture(visual: 3)
            state.updateGesture(token,offset: 3+delta,pages: 8)
            let velocity = input.releaseVelocity(timestamp: 1.01)
            state.endGesture(token,velocity: velocity,cancelled: false,pages: 8)
            XCTAssertEqual(state.target,3+Int(direction))
            var motion = ShelfPageMotion(position: state.offset,velocity: velocity,target: Double(state.target),bounds: 2...4)
            motion.advance(seconds: 1.0/60)
            XCTAssertGreaterThan(abs(motion.target-motion.position),0.5,"Release still has a visible transition")
            XCTAssertFalse(motion.settled)
        }
    }
    func testFastBurstHasSameLimitAt60_120_240Hz() {
        for rate in [60.0,120.0,240.0] {
            var input = ShelfGestureInput(timestamp: 1)
            _ = input.update(dx: 0,dy: 0,width: 1000,timestamp: 1)
            var position = 0.0
            for step in 1...Int(rate/10) { position += input.update(dx: -50_000,dy: 0,width: 1000,timestamp: 1+Double(step)/rate) }
            XCTAssertEqual(position,0.3,accuracy: 1e-8)
            XCTAssertLessThanOrEqual(abs(input.releaseVelocity(timestamp: 1.1)),ShelfGestureInput.maximumPagesPerSecond)
        }
    }
    func testDiscardedOvershootDoesNotDelayReversal() {
        var input = ShelfGestureInput(timestamp: 0)
        _ = input.update(dx: -100_000,dy: 0,width: 1000,timestamp: 0.01)
        XCTAssertLessThan(input.update(dx: 10,dy: 0,width: 1000,timestamp: 0.02),0)
    }
    func testStallAndDuplicateTimeDoNotAccumulateBurstCredit() {
        var input = ShelfGestureInput(timestamp: 1)
        let first = input.update(dx: -100_000,dy: 0,width: 1000,timestamp: 2)
        XCTAssertLessThanOrEqual(first,0.1)
        for _ in 0..<100 { XCTAssertEqual(input.update(dx: -100_000,dy: 0,width: 1000,timestamp: 2),0) }
        XCTAssertEqual(input.update(dx: -100_000,dy: 0,width: 1000,timestamp: 1.9),0)
    }
    func testVeryShortLimitedFlickStillNavigatesAndOppositeInputIsNotBuried() {
        var input = ShelfGestureInput(timestamp: 1)
        _ = input.update(dx: 0,dy: 0,width: 1000,timestamp: 1)
        let delta = input.update(dx: -100_000,dy: 0,width: 1000,timestamp: 1.01)
        var state = ShelfIntent(); let token = state.beginGesture(visual: 3)
        state.updateGesture(token,offset: 3+delta,pages: 8)
        state.endGesture(token,velocity: input.releaseVelocity(timestamp: 1.011),cancelled: false,pages: 8,allowShortFlick: input.wasLimited)
        XCTAssertEqual(state.target,4)
        for step in 2...10 { _ = input.update(dx: 100,dy: 0,width: 1000,timestamp: 1+Double(step)*0.01) }
        XCTAssertLessThan(input.releaseVelocity(timestamp: 1.1),0)
    }
    func testNormalDragRemainsLinearAcrossPanelWidths() {
        for width in [712.0,952.0,1392.0] {
            var input = ShelfGestureInput(timestamp: 1)
            var distance = 0.0
            for step in 1...20 { distance += input.update(dx: -3,dy: 0,width: width,timestamp: 1+Double(step)*0.01) }
            XCTAssertEqual(distance,60/width,accuracy: 1e-10)
        }
    }
}
