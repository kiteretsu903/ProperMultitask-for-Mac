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
        XCTAssertNil(log.withWindowCapture(token) { saved = true; return 1 })
        log.configure(windows:true,animation:true)
        XCTAssertNil(log.withWindowCapture(token) { saved = true; return 1 })
        XCTAssertFalse(saved)
        let fresh = try XCTUnwrap(log.windowCaptureToken)
        XCTAssertEqual(log.withWindowCapture(fresh) { 2 },2)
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
