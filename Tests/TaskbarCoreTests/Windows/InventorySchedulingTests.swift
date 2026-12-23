import XCTest
@testable import TaskbarCore

final class InventorySchedulingTests: XCTestCase {
    func testNotificationRegistrationFrontLoadedBackoffAndReset() throws {
        var registration = NotificationRegistration()
        XCTAssertTrue(registration.shouldAttempt(now: 0))

        var now: TimeInterval = 10.0
        var fastDelays: [TimeInterval] = []
        for step in 1...20 {
            registration.completed(.transientFailure, now: now)
            XCTAssertEqual(registration.attempts, step)
            let next = try XCTUnwrap(registration.nextAttempt)
            let delay = next - now
            XCTAssertGreaterThan(delay, 0)
            XCTAssertFalse(registration.shouldAttempt(now: next - 0.001))
            XCTAssertTrue(registration.shouldAttempt(now: next))
            if registration.fastRetry {
                if let previous = fastDelays.last {
                    XCTAssertGreaterThanOrEqual(delay, previous)
                }
                fastDelays.append(delay)
                now = next
            } else {
                // Exhausting the fast-retry phase falls back to a much slower bounded cadence.
                let firstFast = try XCTUnwrap(fastDelays.first)
                let lastFast = try XCTUnwrap(fastDelays.last)
                XCTAssertGreaterThanOrEqual(fastDelays.count, 2)
                XCTAssertLessThan(firstFast, 0.1)
                XCTAssertGreaterThanOrEqual(fastDelays.reduce(0, +), 5.0)
                XCTAssertGreaterThan(delay, lastFast)
                XCTAssertGreaterThanOrEqual(delay, 10.0)
                break
            }
        }
        XCTAssertFalse(registration.fastRetry, "Fast-retry ladder must terminate in bounded steps")

        // Waking an observer resets backoff immediately and restores the fast ladder.
        let wakeAt = now + 0.5
        registration.resetBackoff(now: wakeAt)
        XCTAssertEqual(registration.attempts, 0)
        XCTAssertFalse(registration.fastRetry)
        XCTAssertEqual(registration.nextAttempt, wakeAt)
        XCTAssertTrue(registration.shouldAttempt(now: wakeAt))

        registration.completed(.transientFailure, now: wakeAt)
        XCTAssertEqual(registration.attempts, 1)
        XCTAssertTrue(registration.fastRetry)
        let restartedDelay = try XCTUnwrap(registration.nextAttempt) - wakeAt
        XCTAssertEqual(restartedDelay, try XCTUnwrap(fastDelays.first), accuracy: 0.0001)

        // Completed and unsupported registrations are terminal; resetBackoff does not revive them.
        registration.completed(.registered, now: wakeAt + 0.05)
        XCTAssertNil(registration.nextAttempt)
        XCTAssertFalse(registration.shouldAttempt(now: wakeAt + 100))
        registration.resetBackoff(now: wakeAt + 1)
        XCTAssertNil(registration.nextAttempt)
        XCTAssertFalse(registration.shouldAttempt(now: wakeAt + 1))

        var unsupported = NotificationRegistration()
        unsupported.completed(.unsupported, now: 1)
        unsupported.resetBackoff(now: 2)
        XCTAssertNil(unsupported.nextAttempt)
    }

    func testRefreshScheduleImmediateDispatchAndBurstCoalescing() throws {
        var schedule = RefreshSchedule()
        XCTAssertTrue(schedule.isEmpty)
        XCTAssertNil(schedule.deadline)

        for kind in [InventoryEvent.Kind.launch, .created, .destroyed] {
            schedule.enqueue(.init(kind, pid: 42), now: 100.0, immediate: true)
            XCTAssertEqual(schedule.deadline, 100.0)
            let batch = try XCTUnwrap(schedule.begin())
            XCTAssertEqual(batch.firstPendingAt, 100.0)
            XCTAssertEqual(batch.deadline, 100.0)
            XCTAssertEqual(batch.eventCount, 1)
            XCTAssertEqual(batch.events, [.init(kind, pid: 42)])
            XCTAssertTrue(schedule.isEmpty)
        }

        // Burst coalescing when non-immediate caps wait at first + maximumWait.
        let event = InventoryEvent(.created, pid: 42)
        schedule.enqueue(event, now: 10.0, immediate: false)
        XCTAssertEqual(schedule.deadline ?? -1, 10.016, accuracy: 0.0001)
        schedule.enqueue(event, now: 10.012, immediate: false)
        XCTAssertEqual(schedule.deadline ?? -1, 10.028, accuracy: 0.0001)
        schedule.enqueue(event, now: 10.045, immediate: false)
        XCTAssertEqual(schedule.deadline ?? -1, 10.050, accuracy: 0.0001)
        // Upgrading a pending burst to immediate pulls the deadline to now.
        schedule.enqueue(event, now: 10.046, immediate: true)
        XCTAssertEqual(schedule.deadline ?? -1, 10.046, accuracy: 0.0001)
        // A later non-immediate duplicate cannot push back an immediate deadline.
        schedule.enqueue(event, now: 10.049, immediate: false)
        XCTAssertEqual(schedule.deadline ?? -1, 10.046, accuracy: 0.0001)
        let coalesced = try XCTUnwrap(schedule.begin())
        XCTAssertEqual(coalesced.eventCount, 5)

        // Metadata events preserve longer coalescing without delaying 0 ms events.
        schedule.enqueue(.init(.metadata, pid: 42), now: 20.0)
        XCTAssertEqual(schedule.deadline ?? -1, 20.12, accuracy: 0.0001)
        schedule.enqueue(.init(.termination, pid: 42), now: 20.01)
        XCTAssertEqual(schedule.deadline ?? -1, 20.01, accuracy: 0.0001)
    }
}
