import AppKit
import XCTest
@testable import MacTaskbar

final class DiagnosticSettingsTests: XCTestCase {
    func testIndependentCategoriesAndReenable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let log = RuntimeDiagnostics(directory:dir,automatic:false)
        log.configure(windows:false,animation:true)
        log.record("window.candidate"); log.record("inventory.accepted"); log.record("bar.layout")
        log.record("animation.begin",fields:["step":1])
        log.flush(wait:true)
        log.configure(windows:true,animation:false)
        log.beginMotion(["step":2]); log.endMotion(fields:[:])
        log.record("input.pointer-slow"); log.record("runtime.panels")
        log.record("window.candidate",fields:["step":3])
        log.flush(wait:true)
        log.configure(windows:false,animation:false)
        log.record("desktop.change"); log.record("window.capture"); log.record("animation.end")
        log.flush(wait:true)
        log.configure(windows:true,animation:true)
        log.record("animation.end",fields:["step":4]); log.flush(wait:true)
        let rows = try String(contentsOf:dir.appendingPathComponent("runtime.jsonl")).split(separator:"\n").map {
            try JSONSerialization.jsonObject(with:Data($0.utf8)) as! [String:Any]
        }
        XCTAssertEqual(rows.compactMap { $0["step"] as? Int },[1,3,4])
        XCTAssertEqual(rows.compactMap { $0["event"] as? String },["session.start","animation.begin","window.candidate","animation.end"])
    }
    func testOffOnInvalidatesPendingScreenshot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let log = RuntimeDiagnostics(directory:dir,automatic:false)
        let token = try XCTUnwrap(log.windowCaptureToken)
        log.configure(windows:false,animation:true)
        XCTAssertNil(log.windowCaptureToken)
        var saved = false
        XCTAssertNil(log.withWindowCapture(token,prepare:{ 1 },publish:{ saved = true; return $0 },discard:{ _ in }))
        log.configure(windows:true,animation:true)
        XCTAssertNil(log.withWindowCapture(token,prepare:{ 1 },publish:{ saved = true; return $0 },discard:{ _ in }))
        XCTAssertFalse(saved)
        let fresh = try XCTUnwrap(log.windowCaptureToken)
        XCTAssertEqual(log.withWindowCapture(fresh,prepare:{ 2 },publish:{ $0 },discard:{ _ in }),2)
    }
    func testCaptureFileWorkDoesNotBlockProducersAndRevokedResultIsDiscarded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let temporary = dir.appendingPathComponent("pending.tmp"), published = dir.appendingPathComponent("capture.png")
        let log = RuntimeDiagnostics(directory:dir,automatic:false)
        let token = try XCTUnwrap(log.windowCaptureToken)
        let entered = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        let finished = expectation(description:"Capture finishes")
        DispatchQueue.global().async {
            do {
                let result = try log.withWindowCapture(token,prepare: {
                    entered.signal()
                    _ = release.wait(timeout:.now()+2)
                    try Data([1,2,3]).write(to:temporary)
                    return temporary
                },publish: { file in
                    try FileManager.default.moveItem(at:file,to:published)
                    return published
                },discard: { try? FileManager.default.removeItem(at:$0) })
                XCTAssertNil(result,"Off/on during preparation must reject final publication")
            } catch { XCTFail("Unexpected capture error: \(error)") }
            finished.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout:.now()+1),.success)
        let responsive = expectation(description:"Producer and settings remain responsive")
        DispatchQueue.global().async {
            log.record("input.pointer-slow")
            log.configure(windows:false,animation:true)
            log.configure(windows:true,animation:true)
            responsive.fulfill()
        }
        wait(for:[responsive],timeout:0.5)
        release.signal()
        wait(for:[finished],timeout:2)
        XCTAssertFalse(FileManager.default.fileExists(atPath:published.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:temporary.path))
    }
    func testReenableRecordsUnchangedInventoryAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let log = RuntimeDiagnostics(directory:dir,automatic:false)
        log.record("bar.layout",fields:["count":1],changedKey:"bar"); log.flush(wait:true)
        log.configure(windows:false,animation:true)
        log.configure(windows:true,animation:true)
        log.record("bar.layout",fields:["count":1],changedKey:"bar"); log.flush(wait:true)
        let rows = try String(contentsOf:dir.appendingPathComponent("runtime.jsonl")).split(separator:"\n")
        XCTAssertEqual(rows.filter { $0.contains("bar.layout") }.count,2)
    }
    @MainActor func testSettingsControlsPersistAndReflectIndependentState() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.diagnostic-settings-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite)
        let ui = SettingsWindow(controller:c)
        defer {
            ui.window.orderOut(nil)
            c.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        let windows = ui.model.binding(\Settings.windowDiagnosticLogging)
        let animation = ui.model.binding(\Settings.animationDiagnosticLogging)
        XCTAssertTrue(windows.wrappedValue); XCTAssertTrue(animation.wrappedValue)
        windows.wrappedValue = false
        XCTAssertFalse(Settings(suite:suite).windowDiagnosticLogging)
        XCTAssertTrue(Settings(suite:suite).animationDiagnosticLogging)
        animation.wrappedValue = false
        XCTAssertFalse(Settings(suite:suite).animationDiagnosticLogging)
        windows.wrappedValue = true
        XCTAssertTrue(Settings(suite:suite).windowDiagnosticLogging)
        XCTAssertFalse(animation.wrappedValue)
    }
}
