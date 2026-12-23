import XCTest
@testable import MacTaskbar

final class MotionWorkGateTests: XCTestCase {
    @MainActor func testInventoryAndBackgroundDeferralPredicatesDecoupleWithoutHeadOfLineBlocking() async throws {
        let gate = MotionWorkGate()
        var deferBackground = true
        var deferInventory = false
        gate.shouldDefer = { deferBackground }
        gate.shouldDeferInventory = { deferInventory }

        // Launch departure state: background maintenance defers while inventory runs immediately.
        var executed: [String] = []
        XCTAssertFalse(gate.deferIfNeeded(.refresh) { executed.append("refresh-deferred") })
        XCTAssertFalse(gate.deferIfNeeded(.render) { executed.append("render-deferred") })
        XCTAssertTrue(gate.deferIfNeeded(.status) { executed.append("status-1") })
        XCTAssertTrue(gate.deferIfNeeded(.artwork) { executed.append("artwork-1") })
        XCTAssertEqual(gate.pendingCount, 2)
        XCTAssertTrue(executed.isEmpty)

        // When both are deferred, queueing .status ahead of .refresh/.render must not
        // head-of-line block inventory work once shouldDeferInventory clears.
        deferInventory = true
        XCTAssertTrue(gate.deferIfNeeded(.refresh) { executed.append("refresh-1") })
        XCTAssertTrue(gate.deferIfNeeded(.render) { executed.append("render-1") })
        XCTAssertEqual(gate.pendingCount, 4)

        deferInventory = false
        gate.drainIfReady()
        XCTAssertEqual(executed, ["refresh-1"])
        XCTAssertEqual(gate.pendingCount, 3)

        gate.drainIfReady()
        XCTAssertEqual(executed, ["refresh-1", "render-1"])
        XCTAssertEqual(gate.pendingCount, 2)

        // Remaining background work stays parked until shouldDefer clears.
        gate.drainIfReady()
        XCTAssertEqual(executed, ["refresh-1", "render-1"])
        XCTAssertEqual(gate.pendingCount, 2)

        deferBackground = false
        gate.drainIfReady()
        XCTAssertEqual(executed, ["refresh-1", "render-1", "status-1"])
        gate.drainIfReady()
        XCTAssertEqual(executed, ["refresh-1", "render-1", "status-1", "artwork-1"])
        XCTAssertEqual(gate.pendingCount, 0)

        // A follow-up inventory call arriving after inventory deferral clears while an older
        // entry is still queued supersedes it and drains on the next turn without a 50 ms wait.
        deferInventory = true
        XCTAssertTrue(gate.deferIfNeeded(.refresh) { executed.append("stale-refresh") })
        deferInventory = false
        XCTAssertTrue(gate.deferIfNeeded(.refresh) { executed.append("latest-refresh") })
        try await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertEqual(executed.last, "latest-refresh")
        XCTAssertFalse(executed.contains("stale-refresh"))
        XCTAssertEqual(gate.pendingCount, 0)

        gate.stop()
    }
}
