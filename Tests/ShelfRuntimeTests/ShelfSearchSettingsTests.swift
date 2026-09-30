import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfSearchSettingsTests: XCTestCase {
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
    @MainActor func testBorderlessNativeSearchEditorDoesNotOverlapItsButtons() throws {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:panel.frame); panel.contentView = canvas
        defer { panel.makeFirstResponder(nil);panel.contentView = nil }
        canvas.layoutSubtreeIfNeeded();canvas.focusSearch()
        let editor = try XCTUnwrap(canvas.search.currentEditor())
        editor.insertText("Safari")
        let rect = editor.convert(editor.bounds,to:canvas.search)
        XCTAssertGreaterThanOrEqual(rect.minX,canvas.search.searchButtonBounds.maxX)
        XCTAssertLessThanOrEqual(rect.maxX,canvas.search.cancelButtonBounds.minX)
    }
    @MainActor func testSettingsControlSitsAfterSearchAndInvokesExistingAction() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        var opened = 0; canvas.openSettings = { opened += 1 }
        canvas.layoutSubtreeIfNeeded()
        let searchFrame = canvas.searchSurface?.frame ?? canvas.search.frame
        XCTAssertEqual(canvas.settingsButton.frame.minX,searchFrame.maxX+10)
        XCTAssertLessThan(canvas.settingsButton.frame.maxX,canvas.modePicker.frame.minX)
        XCTAssertEqual(canvas.settingsButton.frame.midY,searchFrame.midY)
        XCTAssertTrue(canvas.bounds.contains(canvas.settingsButton.frame))
        canvas.settingsButton.performClick(nil)
        XCTAssertEqual(opened,1)
    }
    @MainActor func testFolderSearchReturnKeepsVisiblePageAfterDeferredCollectionLayout() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        let panel = ShelfPanel(contentRect: canvas.frame,styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        panel.contentView = canvas
        defer { panel.contentView = nil }
        let apps = (0..<96).map { ShelfTileContent(id: "app-\($0)",name: "App \($0)",detail: "",folder: false,available: true) }
        for _ in 0..<20 {
            canvas.project(apps,scope: "folder",title: "Folder",searching: false,selection: nil)
            XCTAssertEqual(canvas.pages,(apps.count+canvas.capacity-1)/canvas.capacity)
            let secondPageIndex = canvas.pageLayout.indices(on:1)[0]
            canvas.settledPage = 1; canvas.targetPage = 1; canvas.setOffset(1)
            canvas.project(Array(apps.prefix(2)),scope: "folder",title: "Folder",searching: true,selection: nil)
            canvas.settledPage = 0; canvas.targetPage = 0; canvas.setOffset(0)
            canvas.project(apps,scope: "folder",title: "Folder",searching: false,selection: apps[secondPageIndex].id)
            canvas.settledPage = 1; canvas.targetPage = 1; canvas.setOffset(1); canvas.updatePages()
            // Inject the late clip reset observed after replacing the document
            // view. Navigation state is intentionally left on page two.
            canvas.scroll.contentView.scroll(to: .zero)
            canvas.collection.needsLayout = true
            canvas.collection.layoutSubtreeIfNeeded()
            canvas.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(canvas.scroll.contentView.bounds.minX,canvas.pageLayout.width,accuracy: 0.5)
            let visible = canvas.collection.visibleRect
            let secondPage = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: secondPageIndex,section: 0)))
            let firstPage = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 0,section: 0)))
            XCTAssertTrue(visible.intersects(secondPage.frame))
            XCTAssertFalse(visible.intersects(firstPage.frame))
        }
    }

}
