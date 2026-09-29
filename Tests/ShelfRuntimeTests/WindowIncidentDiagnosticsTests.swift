import AppKit
import ScreenCaptureKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class WindowIncidentDiagnosticsTests: XCTestCase {
    func testOnlySuspiciousWindowsAndCooldownPreserveNormalPath() {
        var gate = WindowIncidentGate()
        let id = WindowIdentity(pid:1,launched:1,windowID:112)
        XCTAssertFalse(gate.reserve(id,frame:CGRect(x:0,y:0,width:1000,height:800),layer:0,now:0))
        let small = CGRect(x:0,y:0,width:84,height:77)
        XCTAssertTrue(gate.reserve(id,frame:small,layer:3,now:0))
        XCTAssertFalse(gate.reserve(id,frame:small,layer:3,now:59))
        XCTAssertTrue(gate.reserve(id,frame:small,layer:3,now:60))
        XCTAssertTrue(gate.reserve(.init(pid:1,launched:2,windowID:112),frame:small,layer:3,now:60))
    }
    func testCaptureRetentionAgeCountAndUnrelatedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let now = Date()
        for i in 0..<30 {
            let file = directory.appendingPathComponent("\(i).png")
            try Data([1]).write(to:file)
            try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-Double(i))],ofItemAtPath:file.path)
        }
        let old = directory.appendingPathComponent("old.png")
        try Data([1]).write(to:old)
        try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-90000)],ofItemAtPath:old.path)
        let unrelated = directory.appendingPathComponent("notes.txt"); try Data().write(to:unrelated)
        let abandoned = directory.appendingPathComponent(".capture-abandoned.tmp")
        let recent = directory.appendingPathComponent(".capture-recent.tmp")
        try Data([1]).write(to:abandoned); try Data([1]).write(to:recent)
        try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-90000)],ofItemAtPath:abandoned.path)
        WindowIncidentDiagnostics.prune(directory,now:now)
        XCTAssertFalse(FileManager.default.fileExists(atPath:abandoned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:recent.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:unrelated.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:directory.path).filter{$0.hasSuffix(".png")}.count,24)
    }
    @MainActor func testOwnedFloatingWindowCaptureAndIncidentCorrelation() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let logger = RuntimeDiagnostics(directory:directory,automatic:false)
        let screenshots = directory.appendingPathComponent("window-captures")
        let diagnostics = WindowIncidentDiagnostics(directory:screenshots,logger:logger)
        let panel = NSPanel(contentRect:NSRect(x:150,y:150,width:84,height:77),styleMask:.borderless,backing:.buffered,defer:false)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.contentView = NSView(frame:NSRect(x:0,y:0,width:84,height:77))
        panel.backgroundColor = .systemRed; panel.isOpaque = true; panel.level = .floating
        panel.orderFrontRegardless(); panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(nanoseconds:100_000_000)
        defer { panel.orderOut(nil) }
        let id = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(panel.windowNumber))
        let contents = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
        print("fixture catalogue",contents.windows.filter { $0.owningApplication?.processID == getpid() }.map { "\($0.windowID) \($0.frame) screen=\($0.isOnScreen)" })
        print("fixture server",(CGWindowListCopyWindowInfo(.optionIncludingWindow,id.windowID) as? [[String:Any]]) ?? [])
        let incident = try XCTUnwrap(diagnostics.reserve(id,frame:panel.frame,layer:3))
        diagnostics.record(id,incident:incident,fields:["decision":"included","fixture":true],capture:true)
        let file = screenshots.appendingPathComponent(incident+".png")
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath:file.path) && Date() < deadline { try await Task.sleep(nanoseconds:30_000_000) }
        logger.flush(wait:true)
        print("incident fixture",try String(contentsOf:directory.appendingPathComponent("runtime.jsonl")))
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path),"Owned single-window screenshot must be saved")
        let rows = try String(contentsOf:directory.appendingPathComponent("runtime.jsonl")).split(separator:"\n").map { try JSONSerialization.jsonObject(with:Data($0.utf8)) as! [String:Any] }
        XCTAssertTrue(rows.contains { $0["event"] as? String == "window.candidate" && $0["incident"] as? String == incident })
        XCTAssertTrue(rows.contains { $0["outcome"] as? String == "saved" && $0["file"] as? String == file.lastPathComponent })
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:Data(contentsOf:file)))
        XCTAssertLessThanOrEqual(bitmap.pixelsWide,1024); XCTAssertLessThanOrEqual(bitmap.pixelsHigh,1024)
        let color = try XCTUnwrap(bitmap.colorAt(x:bitmap.pixelsWide/2,y:bitmap.pixelsHigh/2)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(color.redComponent,0.7); XCTAssertLessThan(color.greenComponent,0.5)
        if let path = ProcessInfo.processInfo.environment["TASKBAR_WINDOW_EVIDENCE_VISUAL"] { try Data(contentsOf:file).write(to:URL(fileURLWithPath:path)) }
        diagnostics.record(id,incident:"hidden-fixture",fields:[:],capture:false)
        logger.flush(wait:true)
        XCTAssertTrue(try String(contentsOf:directory.appendingPathComponent("runtime.jsonl")).contains("not-visible"))
    }
}
