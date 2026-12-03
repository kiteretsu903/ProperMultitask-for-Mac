import XCTest
@testable import TaskbarCore

final class RefreshScheduleTests: XCTestCase {
    func testContinuousEventsCannotMoveDeadlinePastFirstMaximum() throws {
        var schedule = RefreshSchedule()
        for index in 0..<18 { schedule.enqueue(.init(.metadata,pid: 10),now: Double(index)*0.04) }
        XCTAssertEqual(try XCTUnwrap(schedule.deadline),0.15,accuracy: 0.0001)
        let batch = try XCTUnwrap(schedule.begin())
        XCTAssertEqual(batch.eventCount,18); XCTAssertEqual(batch.firstPendingAt,0)
        XCTAssertTrue(schedule.isEmpty)
    }
    func testQuietBurstTrailsButUrgentOtherAppCannotBeDemoted() throws {
        var schedule = RefreshSchedule()
        schedule.enqueue(.init(.metadata,pid: 1),now: 0)
        schedule.enqueue(.init(.metadata,pid: 1),now: 0.02)
        XCTAssertEqual(try XCTUnwrap(schedule.deadline),0.14,accuracy: 0.0001)
        schedule.enqueue(.init(.termination,pid: 2),now: 0.03)
        schedule.enqueue(.init(.metadata,pid: 1),now: 0.1)
        XCTAssertEqual(try XCTUnwrap(schedule.deadline),0.03,accuracy: 0.0001)
        XCTAssertEqual(schedule.begin()?.events.count,2)
    }
    func testWorkBeginningConsumesOnlyExistingEvents() throws {
        var schedule = RefreshSchedule()
        schedule.enqueue(.init(.created,pid: 1),now: 0)
        let first = try XCTUnwrap(schedule.begin())
        schedule.enqueue(.init(.metadata,pid: 1),now: 0.02)
        schedule.enqueue(.init(.destroyed,pid: 2),now: 0.04)
        XCTAssertEqual(first.eventCount,1)
        // A scan ending at 0.4 must run this batch immediately, not add 120ms.
        XCTAssertLessThan(try XCTUnwrap(schedule.deadline),0.4)
        let next = try XCTUnwrap(schedule.begin())
        XCTAssertEqual(next.eventCount,2)
        XCTAssertEqual(next.firstPendingAt,0.02)
    }
    func testEarlyFullCalibrationCanConsumeFutureMetadataWithoutLosingNextBatch() throws {
        var schedule = RefreshSchedule()
        schedule.enqueue(.init(.metadata,pid: 1),now: 1)
        schedule.enqueue(.init(.calibration),now: 1.01)
        XCTAssertEqual(schedule.begin()?.eventCount,2)
        schedule.enqueue(.init(.created,pid: 1),now: 1.02)
        XCTAssertEqual(try XCTUnwrap(schedule.deadline),1.036,accuracy: 0.0001)
    }
    func testImmediateSpaceOverrideSurvivesFurtherEvents() throws {
        var schedule = RefreshSchedule()
        schedule.enqueue(.init(.manual),now: 1,immediate: true)
        schedule.enqueue(.init(.manual),now: 1.1)
        XCTAssertEqual(try XCTUnwrap(schedule.deadline),1,accuracy: 0.0001)
    }
    func testFullIdentitySeparatesGenerationsAndWindows() {
        var schedule = RefreshSchedule()
        for generation: Double in [1,2] {
            for window: UInt32 in [1,2] {
                schedule.enqueue(.init(.content,window: .init(pid: 10,launched: generation,windowID: window)),now: 0)
            }
        }
        XCTAssertEqual(schedule.begin()?.events.count,4)
    }
}
