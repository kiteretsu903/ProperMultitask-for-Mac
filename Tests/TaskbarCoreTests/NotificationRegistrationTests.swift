import XCTest
@testable import TaskbarCore

final class NotificationRegistrationTests: XCTestCase {
    func testTransientFailuresHaveFiniteBurstAndThenLowFrequencyRetry() throws {
        var state = NotificationRegistration()
        var now = 0.0
        for index in 0..<4 {
            XCTAssertTrue(state.shouldAttempt(now: now))
            state.completed(.transientFailure,now: now)
            XCTAssertFalse(state.shouldAttempt(now: now))
            XCTAssertEqual(state.fastRetry,index < 3)
            now = try XCTUnwrap(state.nextAttempt)
        }
        XCTAssertGreaterThan(now,30)
        XCTAssertTrue(state.shouldAttempt(now: now))
        state.completed(.registered,now: now)
        XCTAssertFalse(state.shouldAttempt(now: now+1000))
    }
    func testUnsupportedIsTerminalButReplacementGetsFreshPolicy() {
        var old = NotificationRegistration()
        old.completed(.unsupported,now: 0)
        XCTAssertFalse(old.shouldAttempt(now: 10000))
        let replacement = NotificationRegistration()
        XCTAssertTrue(replacement.shouldAttempt(now: 10000))
        XCTAssertEqual(replacement.attempts,0)
    }
}
