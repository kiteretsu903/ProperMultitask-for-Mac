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


    @MainActor func testFailedWriteCallsFailureHandlerAndTheNextSubmissionRetries() async {
        enum Failure: Error { case disk }
        let values = WrittenValues()
        let writer = StateFileWriter<Int>(label: "test.state-writer.failure") { value in
            values.append(value)
            if values.values.count == 1 { throw Failure.disk }
        }
        var failures = 0
        writer.onFailure = { error in
            XCTAssertTrue(error is Failure)
            failures += 1
        }
        writer.submit(7)
        await writer.flush()
        XCTAssertEqual(failures,1)
        writer.submit(7)
        await writer.flush()
        XCTAssertEqual(values.values,[7,7])
    }

    @MainActor func testControllerFlushPersistsNewestOrder() async throws {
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
        await c.flushPendingStateWrites()
        XCTAssertEqual(try JSONDecoder().decode(TaskbarOrder.self,from: Data(contentsOf: c.orderURL)),c.windowOrder)
    }
}
