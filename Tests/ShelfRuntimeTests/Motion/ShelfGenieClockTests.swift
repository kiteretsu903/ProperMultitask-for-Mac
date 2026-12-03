import XCTest
@testable import GenieWarpMesh

final class ShelfGenieClockTests: XCTestCase {
    func testFirstCallbackDelayedBeyondDurationDoesNotConsumeOpening() {
        var clock = GenieAnimationClock()
        clock.start()
        // The animation was requested at 100, but its first callback arrives late.
        XCTAssertEqual(clock.advance(to:102,duration:0.5),0)
        XCTAssertEqual(clock.advance(to:102.125,duration:0.5),0.25,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:102.25,duration:0.5),0.5,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:102.5,duration:0.5),1)
    }

    func testNormalCadenceRetainsFullDurationAndDoesNotCapLaterGaps() {
        var clock = GenieAnimationClock()
        clock.start()
        XCTAssertEqual(clock.advance(to:20,duration:0.5),0)
        XCTAssertEqual(clock.advance(to:20+1.0/60,duration:0.5),1.0/30,accuracy:0.000001)
        // A later gap still uses presentation time, rather than slowing the curve.
        XCTAssertEqual(clock.advance(to:20.35,duration:0.5),0.7,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:20.5,duration:0.5),1)
    }

    func testReversalUsesLastPresentedPoseRatherThanElapsedUnpresentedTime() {
        var clock = GenieAnimationClock()
        clock.start()
        _ = clock.advance(to:10,duration:0.5)
        _ = clock.advance(to:10.2,duration:0.5)
        let openingPose = 1-clock.rawTime
        clock.reverse(at:10.4)
        XCTAssertEqual(clock.rawTime,openingPose,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:10.45,duration:0.5),0.7,accuracy:0.000001)
        let closingPose = clock.rawTime
        clock.reverse(at:10.45)
        XCTAssertEqual(1-clock.rawTime,closingPose,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:10.8,duration:0.5),1,accuracy:0.000001)
    }

    func testReverseBeforeFirstCallbackKeepsCollapsedPoseAndCompletesClose() {
        var clock = GenieAnimationClock()
        clock.start()
        clock.reverse(at:100.1)
        XCTAssertEqual(clock.rawTime,1)
        // Reversing an unopened panel closes at the already-collapsed pose.
        XCTAssertEqual(clock.advance(to:102,duration:0.5),1)
    }

    func testDoubleReverseBeforeFirstCallbackStillReceivesFullOpening() {
        var clock = GenieAnimationClock()
        clock.start()
        clock.reverse(at:100.1)
        clock.reverse(at:100.2)
        XCTAssertEqual(clock.advance(to:102,duration:0.5),0)
        XCTAssertEqual(clock.advance(to:102.25,duration:0.5),0.5)
        XCTAssertEqual(clock.advance(to:102.5,duration:0.5),1)
    }

    func testBackwardOrInvalidTimestampsCannotRewindPresentedPose() {
        var clock = GenieAnimationClock()
        clock.start()
        _ = clock.advance(to:10,duration:0.5)
        XCTAssertEqual(clock.advance(to:10.2,duration:0.5),0.4,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:10.1,duration:0.5),0.4,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:.nan,duration:0.5),0.4,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:.infinity,duration:0.5),0.4,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:10.3,duration:0.5),0.6,accuracy:0.000001)
    }

    func testNewSessionResetsOldClockAndPreservesConfiguredCutoff() {
        var clock = GenieAnimationClock()
        clock.start()
        _ = clock.advance(to:10,duration:0.5)
        _ = clock.advance(to:10.5,duration:0.5)
        clock.start(at:0.2)
        XCTAssertEqual(clock.advance(to:99,duration:0.5),0.2)
        XCTAssertEqual(clock.advance(to:99.2,duration:0.5),0.6,accuracy:0.000001)
        XCTAssertEqual(clock.advance(to:99.4,duration:0.5),1,accuracy:0.000001)
    }
}
