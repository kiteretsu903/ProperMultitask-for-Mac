import XCTest
@testable import MacTaskbar

final class RefreshDiagnosticsTests: XCTestCase {
    func testDisabledDiagnosticsDoNotRecord() {
        let trace = RefreshDiagnostics(enabled: false)
        trace.record("event.metadata",fields: ["sample":1],elapsed: 0.01)
        XCTAssertTrue(trace.snapshot().isEmpty)
    }
    func testEnabledTraceWritesBoundedJsonLines() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("refresh.jsonl")
        let trace = RefreshDiagnostics(url: url,enabled: true)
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
    }
}
