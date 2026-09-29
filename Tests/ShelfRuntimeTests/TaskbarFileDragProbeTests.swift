import AppKit
import XCTest
@testable import MacTaskbar

final class TaskbarFileDragProbeTests: XCTestCase {
    @MainActor func testOrdinaryClicksAndInternalDragsNeverQueryProviders() {
        var reads = 0
        let probe = TaskbarFileDragProbe(query: { _ in reads += 1 })
        probe.observe(event:.leftMouseDown,pressed:true)
        probe.observe(event:.mouseMoved,pressed:true)
        probe.observe(event:.leftMouseUp,pressed:false)
        probe.observe(event:.leftMouseDragged,pressed:true,internalDrag:true)
        XCTAssertEqual(reads,0)
    }

    @MainActor func testPendingReadDoesNotBlockAndIsBoundedAcrossGestures() async throws {
        var reads = 0
        var reply: (@Sendable (Bool) -> Void)?
        let probe = TaskbarFileDragProbe(query: { reads += 1; reply = $0 })
        probe.observe(event:.leftMouseDragged,pressed:true)
        for _ in 0..<100 { probe.observe(event:.leftMouseDragged,pressed:true) }
        probe.observe(event:.leftMouseUp,pressed:false)
        probe.observe(event:.leftMouseDown,pressed:true)
        probe.observe(event:.leftMouseDragged,pressed:true)
        XCTAssertEqual(reads,1)
        reply?(true)
        try await Task.sleep(nanoseconds:10_000_000)
        XCTAssertFalse(probe.containsFiles,"Late result from old gesture must not leak")
        probe.observe(event:.leftMouseDragged,pressed:true)
        XCTAssertEqual(reads,2)
    }

    @MainActor func testNegativeResultRetriesAfterThrottleThenCachesFiles() async throws {
        var time: TimeInterval = 1
        var reads = 0, changes = 0
        var reply: (@Sendable (Bool) -> Void)?
        let probe = TaskbarFileDragProbe(query: { reads += 1; reply = $0 },now: { time })
        probe.changed = { changes += 1 }
        probe.observe(event:.leftMouseDragged,pressed:true)
        reply?(false)
        try await Task.sleep(nanoseconds:10_000_000)
        time += 0.1
        probe.observe(event:.leftMouseDragged,pressed:true)
        XCTAssertEqual(reads,1)
        time += 0.1
        probe.observe(event:.leftMouseDragged,pressed:true)
        XCTAssertEqual(reads,2)
        reply?(true)
        try await Task.sleep(nanoseconds:10_000_000)
        XCTAssertTrue(probe.containsFiles)
        XCTAssertEqual(changes,1)
        time += 1
        probe.observe(event:.leftMouseDragged,pressed:true)
        XCTAssertEqual(reads,2)
        probe.observe(event:.leftMouseUp,pressed:false)
        XCTAssertFalse(probe.containsFiles)
    }

    @MainActor func testInternalReorderInvalidatesPendingExternalDragResult() async throws {
        var reply: (@Sendable (Bool) -> Void)?
        let probe = TaskbarFileDragProbe(query: { reply = $0 })
        probe.observe(event:.leftMouseDragged,pressed:true)
        probe.observe(event:.leftMouseDragged,pressed:true,internalDrag:true)
        reply?(true)
        try await Task.sleep(nanoseconds:10_000_000)
        XCTAssertFalse(probe.containsFiles)
    }
}
