import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfSearchSettingsTests: XCTestCase {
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
        XCTAssertEqual(editor.insertionPointColor.alphaComponent,0)
        editor.insertText("Safari",replacementRange:NSRange(location:NSNotFound,length:0))
        try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertGreaterThan(editor.insertionPointColor.alphaComponent,0)
        XCTAssertEqual(canvas.search.text,"Safari"); XCTAssertEqual(queries.last,"Safari")
        let editorFrame = editor.convert(editor.bounds,to:canvas.search)
        XCTAssertGreaterThanOrEqual(editorFrame.minX,24)
        XCTAssertLessThanOrEqual(editorFrame.maxX,canvas.search.bounds.maxX-12)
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
