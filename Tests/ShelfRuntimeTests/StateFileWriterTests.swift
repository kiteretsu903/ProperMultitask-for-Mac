import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class StateFileWriterTests: XCTestCase {
    private final class WrittenValues: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int] = []
        func append(_ value: Int) { lock.lock(); stored.append(value); lock.unlock() }
        var values: [Int] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    @MainActor func testSlowDiskKeepsMainLoopResponsiveAndBoundsOrdinaryUpdates() async {
        let entered = expectation(description: "Disk write started")
        let heartbeat = expectation(description: "Main loop remains responsive")
        let release = DispatchSemaphore(value: 0), values = WrittenValues()
        let writer = StateFileWriter<Int>(label: "test.state-writer.slow") { value in
            XCTAssertFalse(Thread.isMainThread)
            if value == 0 {
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now()+5),.success)
            }
            values.append(value)
        }
        writer.submit(0)
        await fulfillment(of: [entered],timeout: 2)
        for value in 1...1000 { writer.submit(value) }
        XCTAssertEqual(writer.pendingCount,1)
        DispatchQueue.main.async { heartbeat.fulfill() }
        await fulfillment(of: [heartbeat],timeout: 1)
        XCTAssertTrue(values.values.isEmpty)
        release.signal()
        await writer.flush()
        XCTAssertEqual(values.values,[0,1000])
        writer.submit(1000)
        await writer.flush()
        XCTAssertEqual(values.values,[0,1000],"Unchanged scan snapshots must not rewrite disk")
    }

    @MainActor func testAwaitedWriteIsNotReplacedByLaterMaintenanceAndFlushKeepsFinalValue() async throws {
        let entered = expectation(description: "First write started")
        let release = DispatchSemaphore(value: 0), values = WrittenValues()
        let writer = StateFileWriter<Int>(label: "test.state-writer.barrier") { value in
            if value == 0 {
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now()+5),.success)
            }
            values.append(value)
        }
        writer.submit(0)
        await fulfillment(of: [entered],timeout: 2)
        writer.submit(1); writer.submit(2)
        let queued = expectation(description: "Durable write enqueued")
        let durable = Task { queued.fulfill(); try await writer.write(3) }
        await fulfillment(of: [queued],timeout: 1)
        writer.submit(4); writer.submit(5)
        XCTAssertEqual(writer.pendingCount,3,"Latest maintenance on either side must not replace the durable barrier")
        release.signal()
        try await durable.value
        XCTAssertTrue(values.values.contains(3),"A window move may begin only after its recovery record is written")
        await writer.flush()
        XCTAssertEqual(values.values,[0,2,3,5])
    }

    @MainActor func testFailedDurableWriteThrowsAndTheNextSubmissionRetries() async {
        enum Failure: Error { case disk }
        let values = WrittenValues()
        let writer = StateFileWriter<Int>(label: "test.state-writer.failure") { value in
            values.append(value)
            if values.values.count == 1 { throw Failure.disk }
        }
        var failures = 0, mutationAllowed = false
        writer.onFailure = { _ in failures += 1 }
        do { try await writer.write(7); mutationAllowed = true }
        catch { XCTAssertTrue(error is Failure) }
        XCTAssertFalse(mutationAllowed)
        XCTAssertEqual(failures,1)
        writer.submit(7)
        await writer.flush()
        XCTAssertEqual(values.values,[7,7])
    }

    @MainActor func testControllerFlushPersistsNewestOrderAndRecoveryRemoval() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.persistence-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,shelfProof: true,
                                  readActiveSpaces: { [:] })
        defer {
            c.stopInventoryRefresh(); c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        c.windowOrder.reconcile([LayoutItem(app: "one",windows: ["1"])])
        c.persistWindowOrder()
        c.windowOrder.reconcile([LayoutItem(app: "one",windows: ["1"]),LayoutItem(app: "two",windows: ["2"])])
        c.persistWindowOrder()
        let id = WindowIdentity(pid: 123,launched: 1,windowID: 1)
        c.parked[id] = ParkedWindow(identity: id,original: .zero,parked: .zero,displayID: 1,spaces: [],title: "Fixture")
        let saved = await c.persistJournal()
        XCTAssertTrue(saved)
        XCTAssertEqual(RecoveryJournal.read(c.journalURL)?.windows.count,1)
        c.parked.removeAll()
        await c.flushPendingStateWrites()
        XCTAssertEqual(RecoveryJournal.read(c.journalURL)?.windows,[])
        XCTAssertEqual(try JSONDecoder().decode(TaskbarOrder.self,from: Data(contentsOf: c.orderURL)),c.windowOrder)
    }
}
