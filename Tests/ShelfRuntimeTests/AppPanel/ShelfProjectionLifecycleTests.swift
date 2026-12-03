import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfProjectionLifecycleTests: XCTestCase {
    @MainActor func testSearchDiscardsAttachedRecycledViewsAndDoesNotAccumulateCells() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let apps = (0..<40).map { ShelfTileContent(id:"a\($0)",name:"Application \($0)",detail:"",folder:false,available:true) }
        canvas.project(apps,scope:nil,title:"",searching:false,selection:"a0")
        let root = canvas.collection
        let reusable = ShelfCell(), tile = try XCTUnwrap(reusable.view as? ShelfTile)
        var pictured = apps[0]; pictured.artwork = [ShelfTileContent.placeholder]
        tile.configure(pictured,canvas:canvas)
        reusable.prepareForReuse()
        XCTAssertTrue(tile.isHidden,"A recycled cell must not display its previous bitmap before configuration")
        tile.configure(pictured,canvas:canvas)
        XCTAssertFalse(tile.isHidden,"Reusing the same app identity must reveal its configured tile")
        // Reproduce the observed runtime state: obsolete reusable views remain
        // attached and visible but are not owned by any current collection item.
        for _ in 0..<12 {
            let stale = ShelfTile(frame:NSRect(x:24,y:0,width:119,height:119))
            stale.configure(apps[0],canvas:canvas); root.addSubview(stale)
        }
        for cycle in 0..<12 {
            let searching = cycle%2 == 0
            let values = searching ? [apps[1]] : apps
            let previous = canvas.collection
            canvas.project(values,scope:nil,title:"",searching:searching,selection:values[0].id)
            canvas.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds:10_000_000)
            XCTAssertFalse(previous === canvas.collection)
            XCTAssertNil(previous.superview,"Old backing views must leave the render tree")
            let drawn = canvas.collection.subviews.compactMap { $0 as? ShelfTile }.filter { !$0.isHidden && $0.alphaValue > 0 }
            let identities = drawn.compactMap { $0.content?.id }
            XCTAssertEqual(Set(identities).count,identities.count,"Only one drawn view per app")
            XCTAssertTrue(Set(identities).isSubset(of:Set(values.map(\.id))))
            XCTAssertEqual(canvas.selected,values[0].id)
        }
        XCTAssertNil(root.superview)
    }
    @MainActor func testNativeDragRetainsSourceUntilEndThenReplacesProjection() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let apps = (0..<4).map { ShelfTileContent(id:"a\($0)",name:"A",detail:"",folder:false,available:true) }
        canvas.project(apps,scope:nil,title:"",searching:false,selection:nil)
        let source = canvas.collection
        canvas.draggingProjection = true
        canvas.project(Array(apps.reversed()),scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(source === canvas.collection)
        XCTAssertNotNil(source.superview)
        canvas.draggingProjection = false
        canvas.project(Array(apps.reversed()),scope:nil,title:"",searching:false,selection:nil)
        XCTAssertFalse(source === canvas.collection)
        XCTAssertNil(source.superview)
        XCTAssertEqual(canvas.items.map(\.id),apps.reversed().map(\.id))

        let root = (0..<80).map { ShelfTileContent(id: "app:\($0)",name: "App \($0)",detail: "",folder: false,available: true) }
        canvas.project(root,scope: nil,title: "",searching: false,selection: root[0].id)
        let rootSource = canvas.collection
        canvas.draggingProjection = true
        canvas.project(Array(root.prefix(2)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        // Opening a folder retains the root separately so closing can reuse its
        // prepared cells. The native drag source need not be the active list.
        XCTAssertFalse(canvas.collection === rootSource)
        XCTAssertNotNil(rootSource.superview)
        let folder = canvas.collection
        canvas.project(Array(root.prefix(1)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.collection === folder)
        canvas.draggingProjection = false
        canvas.project(Array(root.prefix(1)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        XCTAssertFalse(canvas.collection === folder)
        XCTAssertEqual(canvas.collection.numberOfItems(inSection: 0),1)
        canvas.project(root,scope: nil,title: "",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.collection === rootSource)
        XCTAssertEqual(canvas.collection.numberOfItems(inSection: 0),80)
    }
}
