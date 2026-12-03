import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class ContentCaptureBrokerTests: XCTestCase {
    func testHungCallsKeepPhysicalSlotsAndQueuedTimeoutsAreRemoved() async {
        var continuations: [CheckedContinuation<WindowContentEvidence,Never>] = []
        let broker = ContentCaptureBroker(maximumWaiting: 2) { _ in
            await withCheckedContinuation { continuations.append($0) }
        }
        var completions = 0
        let tokens = (0..<5).map { _ in UUID() }
        for index in 0..<5 {
            broker.enqueue(.init(pid: 1,launched: 1,windowID: UInt32(index)),token: tokens[index]) { _ in completions += 1 }
        }
        XCTAssertEqual(broker.activeCount,2)
        XCTAssertEqual(broker.waitingCount,2)
        XCTAssertEqual(completions,1,"Fifth request must fail open instead of growing the queue")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(continuations.count,2)
        for token in tokens { broker.expire(token) }
        XCTAssertEqual(completions,5)
        XCTAssertEqual(broker.activeCount,2,"Timeout cannot pretend SDK work terminated")
        XCTAssertEqual(broker.waitingCount,0)
        for continuation in continuations { continuation.resume(returning: .clear) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(broker.activeCount,0)
        XCTAssertEqual(completions,5,"Late callbacks cannot deliver a second result")
    }
    func testClosedIdentityCannotPublishLateResult() async {
        var continuation: CheckedContinuation<WindowContentEvidence,Never>?
        let broker = ContentCaptureBroker { _ in await withCheckedContinuation { continuation = $0 } }
        var completed = false
        broker.enqueue(.init(pid: 1,launched: 1,windowID: 1),token: UUID()) { _ in completed = true }
        for _ in 0..<20 { await Task.yield() }
        broker.retain([])
        XCTAssertEqual(broker.activeCount,1)
        continuation?.resume(returning: .visible)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(completed)
        XCTAssertEqual(broker.activeCount,0)
    }
}
