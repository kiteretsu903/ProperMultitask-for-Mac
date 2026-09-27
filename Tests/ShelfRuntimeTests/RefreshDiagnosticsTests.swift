import XCTest
@testable import MacTaskbar

final class RefreshDiagnosticsTests: XCTestCase {
    func testTraceBufferBoundedAndBatchOutputRetainsMonotonicTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("refresh.jsonl")
        let trace = RefreshDiagnostics(url: url)
        for index in 0..<700 { trace.record("event.metadata",fields: ["sample":index],elapsed: 0.01) }
        let state = trace.snapshot()
        XCTAssertEqual(state["bufferedTraceRows"] as? Int,512)
        XCTAssertEqual(state["droppedTraceRows"] as? Int,188)
        XCTAssertEqual((state["counts"] as? [String:Int])?["event.metadata"],700)
        trace.flush(wait: true)
        let lines = try String(contentsOf: url).split(separator: "\n")
        XCTAssertEqual(lines.count,512)
        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String:Any])
        XCTAssertEqual(first["sample"] as? Int,188)
        XCTAssertNotNil(first["uptime"] as? Double)
    }
    func testConcurrentSummaryUpdatesAreNotLost() {
        let trace = RefreshDiagnostics()
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in trace.record("capture.completed") }
        XCTAssertEqual((trace.snapshot()["counts"] as? [String:Int])?["capture.completed"],1000)
    }
}
