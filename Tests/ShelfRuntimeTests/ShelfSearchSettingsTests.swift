import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfSearchSettingsTests: XCTestCase {
    @MainActor func testSquarePanelFitsDisplaysAndSharesPreviewCornerSize() {
        for visible in [NSRect(x: 0,y: 0,width: 1440,height: 900),NSRect(x: -1600,y: -900,width: 1600,height: 900),NSRect(x: 0,y: 0,width: 650,height: 500)] {
            let anchor = NSRect(x: visible.minX+30,y: visible.minY+3,width: 32,height: 32)
            let frame = ShelfPortal.frame(anchor: anchor,visible: visible)
            XCTAssertEqual(frame.width,frame.height)
            XCTAssertTrue(visible.contains(frame))
            XCTAssertEqual(frame.midX,visible.midX,accuracy: 0.001)
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 720,height: 720))
        canvas.style(.init()); canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.layer?.cornerRadius,TaskbarStyle.panelCornerRadius)
        XCTAssertEqual(canvas.layer?.cornerCurve,.continuous)
    }
    @MainActor func testTypingRevealsCaretAndPreservesNativeComposition() throws {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect: NSRect(x: 0,y: 0,width: 1000,height: 720),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        let canvas = ShelfCanvas(frame: NSRect(origin: .zero,size: panel.frame.size))
        panel.contentView = canvas
        defer { panel.makeFirstResponder(nil); panel.contentView = nil }
        canvas.focusSearch(explicit: false)
        let editor = try XCTUnwrap(panel.firstResponder as? ShelfSearchEditor)
        XCTAssertFalse(editor.revealsCaret)
        XCTAssertFalse(editor.shouldDrawInsertionPoint)
        editor.insertText("Safari",replacementRange: NSRange(location: NSNotFound,length: 0))
        XCTAssertEqual(canvas.search.stringValue,"Safari")
        XCTAssertTrue(editor.revealsCaret,"Typing must reveal the caret without a field click")
        editor.revealsCaret = false
        editor.setMarkedText("ni",selectedRange: NSRange(location: 2,length: 0),replacementRange: NSRange(location: 0,length: 6))
        XCTAssertTrue(editor.revealsCaret,"Starting composition must reveal the caret too")
        XCTAssertTrue(canvas.composing)
        editor.insertText("你",replacementRange: NSRange(location: NSNotFound,length: 0))
        XCTAssertFalse(canvas.composing)
        XCTAssertEqual(canvas.search.stringValue,"你")
        canvas.focusSearch()
        XCTAssertTrue(editor.revealsCaret,"Explicit keyboard focus enables the normal caret")
        canvas.focusSearch(explicit: false)
        XCTAssertFalse(editor.revealsCaret,"Reopening resets explicit focus")
        XCTAssertTrue(canvas.search.accessibilityPerformPress())
        XCTAssertTrue(editor.revealsCaret,"Assistive selection is explicit focus too")
    }
    @MainActor func testSettingsControlSitsBesideSearchAndInvokesExistingAction() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        var opened = 0; canvas.openSettings = { opened += 1 }
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.search.frame.midX,canvas.bounds.midX)
        XCTAssertEqual(canvas.settingsButton.frame.minX,canvas.search.frame.maxX+8)
        XCTAssertEqual(canvas.settingsButton.frame.midY,canvas.search.frame.midY)
        XCTAssertTrue(canvas.bounds.contains(canvas.settingsButton.frame))
        canvas.settingsButton.performClick(nil)
        XCTAssertEqual(opened,1)
    }
}
