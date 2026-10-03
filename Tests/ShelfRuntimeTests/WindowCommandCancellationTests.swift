import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowCommandCancellationTests: XCTestCase {
    private final class Calls {
        private let lock = NSLock()
        private var ids: [UInt32] = []
        func append(_ id: UInt32) { lock.lock(); ids.append(id); lock.unlock() }
        var values: [UInt32] { lock.lock(); defer { lock.unlock() }; return ids }
    }

    @MainActor func testCancelledQueuedHoverLookupsNeverEnterAX() async {
        let entered = expectation(description:"first lookup holds worker")
        let released = DispatchSemaphore(value:0), calls = Calls()
        defer { released.signal() }
        let service = WindowService(commandLookup: { id,_ in
            XCTAssertFalse(Thread.isMainThread)
            calls.append(id.windowID)
            if id.windowID == 1 { entered.fulfill(); _ = released.wait(timeout:.now()+2) }
            return true
        })
        func identity(_ id: UInt32) -> WindowIdentity { .init(pid:42,launched:1,windowID:id) }
        let first = Task { await service.canCreateWindow(identity(1)) }
        await fulfillment(of:[entered],timeout:1)
        let cancelled = expectation(description:"retired lookups complete while worker is held")
        cancelled.expectedFulfillmentCount = 24
        for id in 2...25 {
            let request = service.canCreateWindow(identity(UInt32(id))) { result in
                XCTAssertFalse(result); cancelled.fulfill()
            }
            request.cancel()
        }
        first.cancel()
        let firstResult = await first.value
        XCTAssertFalse(firstResult,"Cancellation must release the continuation before the blocked worker returns")
        await fulfillment(of:[cancelled],timeout:0.5)
        XCTAssertEqual(calls.values,[1])
        let replacement = Task { await service.canCreateWindow(identity(26)) }
        released.signal()
        let result = await replacement.value
        XCTAssertTrue(result)
        XCTAssertEqual(calls.values,[1,26])
    }

    @MainActor func testCancellationBeforeContinuationInstallationCompletesExactlyOnce() async {
        let completed = expectation(description:"cancelled before continuation")
        completed.assertForOverFulfill = true
        let request = WindowCommandRequest()
        request.cancel()
        request.setCompletion { result in XCTAssertFalse(result); completed.fulfill() }
        request.complete(true)
        request.cancel()
        await fulfillment(of:[completed],timeout:0.5)
        XCTAssertTrue(request.isCancelled)
    }
}
