import XCTest
@testable import TaskbarCore

final class ShelfMotionTests: XCTestCase {
    func testSpringIsFrameRateIndependentAndSettlesWithoutOvershoot() {
        var slow = ShelfPageMotion(position: 0,target: 1), fast = slow
        for _ in 0..<30 { slow.advance(seconds: 1.0/60) }
        for _ in 0..<60 { fast.advance(seconds: 1.0/120); XCTAssertLessThanOrEqual(fast.position,1) }
        XCTAssertEqual(slow.position,fast.position,accuracy: 0.000001)
        XCTAssertTrue(slow.settled)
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
    func testOldLayoutLoadsWithoutPresetMetadataAndManualRootEditOwnsPaging() throws {
        let data = Data(#"{"version":1,"root":["a","b"],"folders":{}}"#.utf8)
        var layout = try JSONDecoder().decode(ShelfArrangement.self,from: data)
        XCTAssertNil(layout.applePresetVersion); XCTAssertNil(layout.pageBreakBefore)
        layout.applePresetVersion = 1; layout.pageBreakBefore = "b"
        try layout.apply(.move("b",folder: nil,index: 0))
        XCTAssertNil(layout.pageBreakBefore); XCTAssertEqual(layout.applePresetVersion,1)
    }
}
