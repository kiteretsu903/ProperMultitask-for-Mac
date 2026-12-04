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
    @MainActor func testTypingFromGridDeliversTheInitiatingKeyOnceToSwiftUISearch() async throws {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:panel.frame.size)); panel.contentView = canvas
        panel.makeKeyAndOrderFront(nil)
        defer { panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil }
        canvas.project([ShelfTileContent(id:"app",name:"Map",detail:"",folder:false,available:true)],scope:nil,title:"",searching:false,selection:nil)
        canvas.focusSearch(); try await Task.sleep(nanoseconds:30_000_000)
        panel.makeFirstResponder(canvas.content)
        XCTAssertNil(canvas.search.activeEditor)
        let event = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:panel.windowNumber,context:nil,characters:"m",charactersIgnoringModifiers:"m",isARepeat:false,keyCode:46))
        XCTAssertTrue(canvas.key(event))
        try await Task.sleep(nanoseconds:40_000_000)
        XCTAssertEqual(canvas.search.text,"m")
        XCTAssertEqual(canvas.search.activeEditor?.string,"m")
        // A fresh focus request must not replay the already consumed packet.
        canvas.focusSearch(); try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertEqual(canvas.search.text,"m")
    }
    @MainActor func testExplicitSearchFocusSelectsTheQueryAndProgrammaticClearInvalidatesPendingEdit() async throws {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:panel.frame.size)); panel.contentView = canvas
        panel.makeKeyAndOrderFront(nil)
        defer { panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil }
        canvas.layoutSubtreeIfNeeded(); canvas.focusSearch()
        try await Task.sleep(nanoseconds:30_000_000)
        let editor = try XCTUnwrap(canvas.search.activeEditor)
        editor.insertText("Aster",replacementRange:NSRange(location:NSNotFound,length:0))
        try await Task.sleep(nanoseconds:30_000_000)
        editor.setSelectedRange(NSRange(location:5,length:0)); canvas.focusSearch()
        try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertEqual(editor.selectedRange(),NSRange(location:0,length:5))
        var queries: [String] = []; canvas.queryChanged = { queries.append($0) }
        editor.insertText("old edit",replacementRange:NSRange(location:NSNotFound,length:0))
        canvas.search.text = ""
        try await Task.sleep(nanoseconds:30_000_000)
        XCTAssertEqual(canvas.search.text,""); XCTAssertEqual(editor.string,"")
        XCTAssertTrue(queries.isEmpty,"A newer programmatic value cancels earlier deferred publication")
    }
    @MainActor func testFolderSearchReturnKeepsVisiblePageAfterDeferredCollectionLayout() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        let panel = ShelfPanel(contentRect: canvas.frame,styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        panel.contentView = canvas
        defer { panel.contentView = nil }
        let apps = (0..<96).map { ShelfTileContent(id: "app-\($0)",name: "App \($0)",detail: "",folder: false,available: true) }
        for _ in 0..<2 {
            canvas.project(apps,scope: "folder",title: "Folder",searching: false,selection: nil)
            XCTAssertEqual(canvas.pages,(apps.count+canvas.capacity-1)/canvas.capacity)
            let secondPageIndex = canvas.pageLayout.geometry.indices(on:1)[0]
            canvas.settledPage = 1; canvas.targetPage = 1; canvas.setOffset(1)
            canvas.project(Array(apps.prefix(2)),scope: "folder",title: "Folder",searching: true,selection: nil)
            canvas.settledPage = 0; canvas.targetPage = 0; canvas.setOffset(0)
            canvas.project(apps,scope: "folder",title: "Folder",searching: false,selection: apps[secondPageIndex].id)
            canvas.settledPage = 1; canvas.targetPage = 1; canvas.setOffset(1); canvas.updatePages()
            // Inject the late clip reset observed after replacing the document
            // view. Navigation state is intentionally left on page two.
            canvas.scroll.contentView.scroll(to: .zero)
            canvas.content.needsLayout = true
            canvas.content.layoutSubtreeIfNeeded()
            canvas.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(canvas.scroll.contentView.bounds.minX,canvas.pageLayout.geometry.width,accuracy: 0.5)
            let visible = canvas.content.visibleRect
            let secondPage = try XCTUnwrap(canvas.pageLayout.frame(at:secondPageIndex))
            let firstPage = try XCTUnwrap(canvas.pageLayout.frame(at:0))
            XCTAssertTrue(visible.intersects(secondPage))
            XCTAssertFalse(visible.intersects(firstPage))
        }
    }

}
