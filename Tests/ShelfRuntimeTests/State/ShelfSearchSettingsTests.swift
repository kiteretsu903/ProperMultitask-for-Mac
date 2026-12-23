import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfSearchSettingsTests: XCTestCase {
    @MainActor func testPanelBindingsPersistIndependentGridEditsAndDisplayUnits() {
        let suite = "app.mactaskbar.test.shelf-config."+UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let controller = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite)
        let settings = controller.settings
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        let model = SettingsPanelModel(settings:settings,controller:controller)
        settings.shelfConfiguration = .init(density:.compact,width:980,height:700)
        model.binding(\.shelfConfiguration.density).wrappedValue = .spacious
        model.binding(\.shelfConfiguration.width).wrappedValue = 1120
        model.scaled(\.backgroundOpacity,by:100).wrappedValue = 45
        model.scaled(\.fullscreenRevealDelay,by:1000).wrappedValue = 300

        XCTAssertEqual(model.binding(\.shelfConfiguration.density).wrappedValue,.spacious)
        XCTAssertEqual(model.binding(\.shelfConfiguration.width).wrappedValue,1120)
        XCTAssertEqual(model.scaled(\.backgroundOpacity,by:100).wrappedValue,45)
        XCTAssertEqual(model.scaled(\.fullscreenRevealDelay,by:1000).wrappedValue,300)
        let saved = Settings(suite:suite)
        XCTAssertEqual(saved.shelfConfiguration,.init(density:.spacious,width:1120,height:700))
        XCTAssertEqual(saved.backgroundOpacity,0.45)
        XCTAssertEqual(saved.fullscreenRevealDelay,0.3)

        settings.defaults.set("invalid-density",forKey:"shelfDensity")
        XCTAssertEqual(Settings(suite:suite).shelfConfiguration.density,.standard)

        XCTAssertTrue(settings.shelfShowMostUsed)
        XCTAssertTrue(model.binding(\.shelfShowMostUsed).wrappedValue)
        model.refresh()
        let beforeMostUsedRevision = model.revision
        model.binding(\.shelfShowMostUsed).wrappedValue = false
        model.refresh()
        XCTAssertNotEqual(model.revision, beforeMostUsedRevision)
        XCTAssertFalse(model.binding(\.shelfShowMostUsed).wrappedValue)
        XCTAssertFalse(Settings(suite:suite).shelfShowMostUsed)
        model.binding(\.shelfShowMostUsed).wrappedValue = true
        XCTAssertTrue(Settings(suite:suite).shelfShowMostUsed)

        model.resetGrid()
        XCTAssertEqual(Settings(suite:suite).shelfConfiguration,.init())
    }

    @MainActor func testSwiftUISearchKeepsCompositionOutOfQueryAndCommitsText() async throws {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:panel.frame.size)); panel.contentView = canvas
        panel.makeKeyAndOrderFront(nil)
        defer { panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil }
        canvas.layoutSubtreeIfNeeded()
        var queries: [String] = []; canvas.queryChanged = { queries.append($0) }
        canvas.focusSearch(explicit:false)
        try await Task.sleep(nanoseconds:30_000_000)
        let editor = try XCTUnwrap(canvas.search.activeEditor,"Current responder: \(String(describing:panel.firstResponder))")
        editor.insertText("Safari",replacementRange:NSRange(location:NSNotFound,length:0))
        try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertEqual(canvas.search.text,"Safari"); XCTAssertEqual(queries.last,"Safari")
        queries.removeAll()
        editor.setMarkedText("ni",selectedRange:NSRange(location:2,length:0),replacementRange:NSRange(location:0,length:6))
        try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertTrue(canvas.composing); XCTAssertTrue(queries.isEmpty)
        editor.insertText("你",replacementRange:NSRange(location:NSNotFound,length:0))
        try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertFalse(canvas.composing); XCTAssertEqual(canvas.search.text,"你")
        XCTAssertEqual(queries,["你"])
        XCTAssertTrue(canvas.search.activeEditor === editor)
    }

}
