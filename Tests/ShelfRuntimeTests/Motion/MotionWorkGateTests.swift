import AppKit
import XCTest
@testable import MacTaskbar

final class MotionWorkGateTests: XCTestCase {
    @MainActor func testBurstCoalescesToLatestAndDrainsOnlyOneKindPerTurn() {
        let gate = MotionWorkGate()
        var motion = true, seen: [Int] = []
        gate.shouldDefer = { motion }
        defer { gate.stop() }
        for value in 0..<1000 {
            XCTAssertTrue(gate.deferIfNeeded(.render,{ seen.append(value) }))
            XCTAssertTrue(gate.deferIfNeeded(.status,{ seen.append(1000+value) }))
        }
        XCTAssertEqual(gate.pendingCount,2)
        gate.drainIfReady(); XCTAssertTrue(seen.isEmpty)
        motion = false; gate.drainIfReady()
        XCTAssertEqual(seen,[999]); XCTAssertEqual(gate.pendingCount,1)
        // A new animation starts before the second batch gets a turn.
        motion = true; gate.drainIfReady(); XCTAssertEqual(seen,[999])
        motion = false; gate.drainIfReady()
        XCTAssertEqual(seen,[999,1999]); XCTAssertEqual(gate.pendingCount,0)
    }
    @MainActor func testIdleDoesNotQueueAndStopReleasesPendingClosures() {
        final class Lifetime {}
        let gate = MotionWorkGate()
        XCTAssertFalse(gate.deferIfNeeded(.status,{}))
        gate.shouldDefer = { true }
        var object: Lifetime? = Lifetime()
        weak var retained = object
        gate.deferIfNeeded(.refresh,{ [object] in _ = object; XCTFail("Stopped work must not run") })
        object = nil; XCTAssertNotNil(retained)
        gate.stop(); XCTAssertNil(retained)
        gate.shouldDefer = { false }; gate.drainIfReady()
        XCTAssertEqual(gate.pendingCount,0)
        XCTAssertTrue(gate.deferIfNeeded(.status,{ XCTFail("Late work must be rejected") }))
    }
    @MainActor func testDeferredWorkAutomaticallyResumesAfterMotion() async throws {
        let gate = MotionWorkGate()
        var motion = true, count = 0
        gate.shouldDefer = { motion }; defer { gate.stop() }
        gate.deferIfNeeded(.status,{ count += 1 })
        try await Task.sleep(nanoseconds:80_000_000)
        XCTAssertEqual(count,0)
        motion = false
        for _ in 0..<100 {
            if count == 1 { break }
            try await Task.sleep(nanoseconds:5_000_000)
        }
        XCTAssertEqual(count,1); XCTAssertEqual(gate.pendingCount,0)
    }
    @MainActor func testControllerDefersScanSetupRenderAndStatusBeforeDoingWork() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.motion-work-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,writeStatusFile:true,readActiveSpaces:{ [:] })
        c.motionWork.shouldDefer = { true }
        defer {
            c.stopInventoryRefresh(); c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        for _ in 0..<100 {
            c.refresh(); c.render(); c.writeStatus()
        }
        XCTAssertFalse(c.scanInFlight)
        XCTAssertEqual(c.scanCount,0)
        XCTAssertEqual(c.motionWork.pendingCount,3)
        XCTAssertEqual(c.motionWork.deferredCount,300)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent("status.json").path))
    }
    @MainActor func testNormalControllerDoesNotWriteStatusFile() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.no-status-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,readActiveSpaces:{ [:] })
        defer {
            c.stopInventoryRefresh(); c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        c.writeStatus()
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent("status.json").path))
    }
}
