import XCTest
@testable import MacTaskbar

final class RuntimeDiagnosticsTests: XCTestCase {
    func testBoundedBufferAndChangedRows() throws {
        try withLog { log,directory in
            for _ in 0..<20 { log.record("bar.layout",fields:["windows":[1,2]],changedKey:"bar") }
            log.record("bar.layout",fields:["windows":[1,2,3]],changedKey:"bar")
            log.flush(wait:true)
            let rows = try read(directory)
            XCTAssertEqual(rows.filter { $0["event"] as? String == "bar.layout" }.count,2)
            XCTAssertNotNil(rows[0]["session"])
            XCTAssertNotNil(rows[0]["uptime"])
            for _ in 0..<700 { log.record("bounded") }
            log.flush(wait:true)
            let next = try read(directory)
            XCTAssertEqual(next.filter { $0["event"] as? String == "bounded" }.count,512)
            XCTAssertEqual(next.last?["count"] as? Int,188)
        }
    }
    func testRotatesIntoAtMostFourBoundedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let log = RuntimeDiagnostics(directory:directory,limit:2048,automatic:false)
        for i in 0..<100 { log.record("rotation",fields:["index":i,"padding":String(repeating:"x",count:180)]) }
        log.flush(wait:true)
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.fileSizeKey])
        XCTAssertEqual(files.count,4)
        for file in files { XCTAssertLessThanOrEqual(try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0,2048) }
        XCTAssertEqual(try read(directory).last?["index"] as? Int,99)
    }
    @MainActor func testMotionIdentityAndMainStallAreRecordedWithoutUIAutomation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let log = RuntimeDiagnostics(directory:directory,automatic:false)
        log.beginMotion(["opening":true,"animation":"fixture"])
        // Deliberate fixture-only block lets the background probe queue one main response.
        blockMainForFixture()
        try await Task.sleep(nanoseconds:80_000_000)
        log.endMotion(fields:["maxCallbackGap":0.04])
        log.flush(wait:true)
        let rows = try read(directory)
        let begin = try XCTUnwrap(rows.first { $0["event"] as? String == "animation.begin" })
        let end = try XCTUnwrap(rows.first { $0["event"] as? String == "animation.end" })
        XCTAssertEqual(begin["motionID"] as? String,end["motionID"] as? String)
        XCTAssertGreaterThan(end["maxMainResponseDelay"] as? Double ?? 0,0.025)
        XCTAssertTrue(rows.contains { $0["event"] as? String == "main.response-delay" })
    }
    @MainActor private func blockMainForFixture() { Thread.sleep(forTimeInterval:0.3) }
    func testConcurrentProducersPreserveValidJSON() throws {
        try withLog { log,directory in
            DispatchQueue.concurrentPerform(iterations:200) { i in log.record("parallel",fields:["i":i]) }
            log.flush(wait:true)
            XCTAssertEqual(try read(directory).filter { $0["event"] as? String == "parallel" }.count,200)
        }
    }
    private func read(_ directory: URL) throws -> [[String:Any]] {
        try String(contentsOf:directory.appendingPathComponent("runtime.jsonl")).split(separator:"\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any])
        }
    }
    private func withLog(_ body: (RuntimeDiagnostics,URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        try body(RuntimeDiagnostics(directory:directory,automatic:false),directory)
    }
}
