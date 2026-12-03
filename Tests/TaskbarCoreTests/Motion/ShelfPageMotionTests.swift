import XCTest
@testable import TaskbarCore

final class ShelfPageMotionTests: XCTestCase {
    func testSpringIsFrameRateIndependentAndSettlesWithoutOvershoot() {
        var slow = ShelfPageMotion(position: 0,target: 1), fast = slow, delayed = slow
        for _ in 0..<30 { slow.advance(seconds: 1.0/60); XCTAssertLessThanOrEqual(slow.position,1) }
        for _ in 0..<60 { fast.advance(seconds: 1.0/120); XCTAssertLessThanOrEqual(fast.position,1) }
        for _ in 0..<2 { delayed.advance(seconds: 0.25); XCTAssertLessThanOrEqual(delayed.position,1) }
        for result in [fast,delayed] {
            XCTAssertEqual(result.position,slow.position,accuracy: 1e-10)
            XCTAssertEqual(result.velocity,slow.velocity,accuracy: 1e-10)
            XCTAssertTrue(result.settled)
        }
        XCTAssertTrue(slow.settled)
        let before = delayed
        delayed.advance(seconds: .nan)
        XCTAssertEqual(delayed.position,before.position); XCTAssertEqual(delayed.velocity,before.velocity)
    }
    func testRetargetPreservesPositionAndVelocityThenReverses() {
        var motion = ShelfPageMotion(position: 0,target: 1)
        for _ in 0..<8 { motion.advance(seconds: 1.0/120) }
        let position = motion.position, velocity = motion.velocity
        motion.target = 0
        XCTAssertEqual(motion.position,position); XCTAssertEqual(motion.velocity,velocity)
        for _ in 0..<70 { motion.advance(seconds: 1.0/120) }
        XCTAssertTrue(motion.settled); XCTAssertLessThan(motion.position,position)
    }
}
