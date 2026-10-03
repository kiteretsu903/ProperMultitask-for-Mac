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
    func testSlowTraceDestinationRetainsOneBoundedBufferAndAutomaticallyDrainsIt() async {
        let entered = expectation(description: "First trace batch started")
        let drained = expectation(description: "Pending trace batch drained without another flush")
        let release = DispatchSemaphore(value: 0)
        let trace = RefreshDiagnostics(url: URL(fileURLWithPath: "/unused-test-trace")) { rows,_ in
            if rows.first?["sample"] as? Int == 0 {
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now()+5),.success)
            } else {
                XCTAssertEqual(rows.count,512)
                XCTAssertEqual(rows.first?["sample"] as? Int,489)
                XCTAssertEqual(rows.last?["sample"] as? Int,1000)
                drained.fulfill()
            }
        }
        trace.record("sample",fields: ["sample":0]); trace.flush()
        await fulfillment(of: [entered],timeout: 2)
        for sample in 1...1000 { trace.record("sample",fields: ["sample":sample]); trace.flush() }
        XCTAssertEqual(trace.snapshot()["bufferedTraceRows"] as? Int,512)
        XCTAssertEqual(trace.snapshot()["droppedTraceRows"] as? Int,488)
        release.signal()
        await fulfillment(of: [drained],timeout: 2)
    }
}
