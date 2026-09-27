import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfDragTransactionTests: XCTestCase {
    func testFolderAcceptsImmediatelyAndSpringOpeningDoesNotResetForJitter() {
        var hover = ShelfFolderHover()
        let art = NSRect(x:0,y:0,width:100,height:100)
        XCTAssertFalse(hover.contains(NSPoint(x:15,y:50),in:art,target:"a"))
        XCTAssertTrue(hover.update("a",point:NSPoint(x:35,y:50),time:0))
        XCTAssertTrue(hover.update("a",point:NSPoint(x:65,y:50),time:0.4))
        XCTAssertFalse(hover.shouldOpen(at:0.79))
        XCTAssertTrue(hover.shouldOpen(at:0.81))
        XCTAssertTrue(hover.contains(NSPoint(x:15,y:50),in:art,target:"a"))
        XCTAssertFalse(hover.update(nil,point:NSPoint(x:0,y:0),time:0.9))
        XCTAssertTrue(hover.update("a",point:NSPoint(x:50,y:50),time:1))
        XCTAssertFalse(hover.shouldOpen(at:1.7))
    }
    @MainActor func testEdgeInsertionWaitsButCenterAcceptsImmediately() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.project((0..<8).map { ShelfTileContent(id:"a\($0)",name:"A",detail:"",folder:false,available:true) },scope:nil,title:"",searching:false,selection:nil)
        let frame = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:4,section:0))).frame
        let tile = ShelfTile(frame:frame); tile.content = canvas.items[4]
        let art = tile.visibleArtworkFrame.offsetBy(dx:frame.minX,dy:frame.minY)
        let edge = NSPoint(x:frame.maxX-3,y:art.midY)
        var plan: [String:ShelfGrid.Position]?
        canvas.commitSpatialDrop = { _,p,_,_ in plan = p; return true }
        _ = canvas.updateDrop(source:"a0",point:edge,time:1)
        XCTAssertFalse(canvas.commitPreparedDrop(source:"a0"))
        _ = canvas.updateDrop(source:"a0",point:edge,time:2)
        _ = canvas.updateDrop(source:"a0",point:edge,time:2.21)
        // Move well into the opened gap: it must not retarget the page end.
        _ = canvas.updateDrop(source:"a0",point:NSPoint(x:frame.midX,y:art.midY),time:2.5)
        _ = canvas.updateDrop(source:"a0",point:NSPoint(x:frame.midX,y:art.midY),time:2.8)
        XCTAssertTrue(canvas.commitPreparedDrop(source:"a0"))
        XCTAssertEqual(plan?["a0"]?.column,4)
        XCTAssertEqual(plan?["a1"]?.column,0)
        canvas.clearDrop()
        var folders = 0
        canvas.commitDrop = { _,_,_,target in if target == "a4" { folders += 1 }; return true }
        _ = canvas.updateDrop(source:"a0",point:NSPoint(x:art.midX,y:art.midY),time:3)
        XCTAssertEqual(canvas.dropFolderTarget,"a4")
        XCTAssertTrue(canvas.commitPreparedDrop(source:"a0"))
        XCTAssertEqual(folders,1)
    }
    @MainActor func testInvalidRegionAndMovingPageCannotCommitStaleFolderTarget() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.project((0..<80).map { ShelfTileContent(id:"a\($0)",name:"A",detail:"",folder:false,available:true) },scope:nil,title:"",searching:false,selection:nil)
        let frame = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:1,section:0))).frame
        let p = NSPoint(x:frame.midX,y:frame.midY)
        var commits = 0
        canvas.commitDrop = { _,_,_,_ in commits += 1; return true }
        _ = canvas.updateDrop(source:"a0",point:p,time:1)
        XCTAssertEqual(canvas.dropFolderTarget,"a1")
        _ = canvas.updateDrop(source:"a0",point:p,time:1.5)
        XCTAssertEqual(canvas.dropFolderTarget,"a1")
        _ = canvas.updateDrop(source:"a0",point:NSPoint(x:-100,y:-100),time:1.6)
        XCTAssertNil(canvas.dropFolderTarget); XCTAssertFalse(canvas.commitPreparedDrop(source:"a0"))
        _ = canvas.updateDrop(source:"a0",point:p,time:2)
        _ = canvas.updateDrop(source:"a0",point:p,time:2.5)
        canvas.setOffset(0.3)
        _ = canvas.updateDrop(source:"a0",point:p,time:2.6)
        XCTAssertNil(canvas.dropFolderTarget); XCTAssertFalse(canvas.commitPreparedDrop(source:"a0"))
        XCTAssertEqual(commits,0)
        _ = canvas.updateSpatialDrop(0,point:p)
        let offscreenTile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:120))
        offscreenTile.configure(canvas.items[0],canvas:canvas)
        XCTAssertEqual(offscreenTile.alphaValue,1,"Reordering must never create dimmed ghost tiles")
        canvas.clearDrop()
        XCTAssertEqual(offscreenTile.alphaValue,1,"Even recycled or detached dimmed tiles must be restored")
        XCTAssertTrue(canvas.collection.visibleItems().allSatisfy { $0.view.alphaValue == 1 })
    }
    @MainActor func testReusedTileRestoresOpacityAndRejectsNestedFolder() {
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:120))
        let value = ShelfTileContent(id:"a",name:"A",detail:"",folder:false,available:true)
        tile.configure(value,canvas:canvas); tile.alphaValue = 0.18; tile.folderTarget = true
        tile.configure(value,canvas:canvas)
        XCTAssertEqual(tile.alphaValue,1); XCTAssertFalse(tile.folderTarget)
        canvas.project([value,ShelfTileContent(id:"folder:f",name:"F",detail:"",folder:true,available:true)],scope:nil,title:"",searching:false,selection:nil)
        canvas.dragSourceIsFolder = { _ in true }
        let p = NSPoint(x:80,y:50)
        _ = canvas.updateDrop(source:"folder:f",point:p,time:1)
        _ = canvas.updateDrop(source:"folder:f",point:p,time:2)
        XCTAssertNil(canvas.dropFolderTarget)
    }
    @MainActor func testNativePortalCreateJoinReorderExtractCancelSaveAndReload() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<12).map { "app:\($0)" }
        var tree = ShelfArrangement(root:ids); tree.applePresetVersion = 1
        let file = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:file)
        let apps = ids.map { ShelfApplication(id:$0,name:$0,url:directory.appendingPathComponent($0+".app"),alternatives:[],revision:"1",keys:[],category:"public.app-category.utilities") }
        try JSONEncoder().encode(apps).write(to:directory.appendingPathComponent("shelf-catalogue.json"))
        // An incomplete catalogue scan must preserve this disposable fixture.
        let badRoot = directory.appendingPathComponent("not-a-directory")
        try Data().write(to:badRoot)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[badRoot]))
        portal.start(); try await Task.sleep(nanoseconds:180_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:30,height:30),on:screen,style:.init())
        try await Task.sleep(nanoseconds:450_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        func center(_ id: String) throws -> NSPoint {
            let i = try XCTUnwrap(canvas.items.firstIndex(where:{$0.id == id}))
            let frame = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0))).frame
            return NSPoint(x:frame.midX,y:frame.midY)
        }
        func start(_ id: String) throws -> ShelfNativeDragSource {
            let nonce = try XCTUnwrap(canvas.beginDrag?(id))
            return canvas.nativeDragSource(id:id,nonce:nonce)
        }
        func hoverDrop(_ source:String,_ target:String) throws {
            let native = try start(source), p = try center(target)
            let oldCollection = canvas.collection
            _ = canvas.updateDrop(source:source,point:p,time:1)
            _ = canvas.updateDrop(source:source,point:p,time:1.5)
            XCTAssertEqual(canvas.dropFolderTarget,target)
            XCTAssertTrue(canvas.commitPreparedDrop(source:source))
            XCTAssertTrue(canvas.collection === oldCollection,"Do not replace native source before drag-ended")
            XCTAssertFalse(canvas.commitPreparedDrop(source:source),"One release commits once")
            native.finished()
            XCTAssertFalse(canvas.draggingProjection)
            XCTAssertTrue(canvas.collection.visibleItems().allSatisfy{$0.view.alphaValue == 1})
        }
        try hoverDrop(ids[0],ids[1])
        let folder = try XCTUnwrap(canvas.items.first(where:{$0.folder})?.id)
        XCTAssertEqual(canvas.items.first(where:{$0.id == folder})?.name,"Utilities")
        try hoverDrop(ids[2],folder)
        XCTAssertTrue(portal.change(.rename(folder,"My tools")))
        try hoverDrop(ids[3],folder)
        XCTAssertEqual(canvas.items.first(where:{$0.id == folder})?.name,"My tools")
        // Open, reorder children, then drag a child back out to the root.
        canvas.activate?(folder); try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(canvas.scope,folder)
        let reorder = try start(ids[0])
        let end = NSPoint(x:canvas.pageLayout.width-45,y:canvas.pageLayout.height-20)
        _ = canvas.updateDrop(source:ids[0],point:end,time:3)
        _ = canvas.updateDrop(source:ids[0],point:end,time:3.21)
        XCTAssertTrue(canvas.commitPreparedDrop(source:ids[0])); reorder.finished()
        let extract = try start(ids[0]); canvas.dragBack()
        XCTAssertNil(canvas.scope)
        let extractionIndex = try XCTUnwrap(canvas.items.firstIndex(where:{$0.id == ids[4]}))
        let extractionPosition = canvas.pageLayout.grid.placements[extractionIndex].position
        let extractionFrame = canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:extractionIndex,section:0))!.frame
        let extractionPoint = NSPoint(x:extractionFrame.minX+2,y:extractionFrame.midY)
        _ = canvas.updateDrop(source:ids[0],point:extractionPoint,time:4)
        _ = canvas.updateDrop(source:ids[0],point:extractionPoint,time:4.21)
        XCTAssertTrue(canvas.commitPreparedDrop(source:ids[0])); extract.finished()
        let extractedIndex = try XCTUnwrap(canvas.items.firstIndex(where:{$0.id == ids[0]}))
        XCTAssertEqual(canvas.pageLayout.grid.placements[extractedIndex].position,extractionPosition)
        // Repeated moves and cancels exercise cell reuse and opacity restoration.
        for n in 0..<20 {
            let native = try start(ids[4])
            let i = canvas.items.firstIndex(where:{$0.id == ids[5+n%6]})!
            let frame = canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0))!.frame
            let edge = NSPoint(x:frame.maxX-2,y:frame.midY)
            _ = canvas.updateDrop(source:ids[4],point:edge,time:Double(n+10))
            _ = canvas.updateDrop(source:ids[4],point:edge,time:Double(n+10)+0.21)
            if n%3 != 0 { XCTAssertTrue(canvas.commitPreparedDrop(source:ids[4])) }
            native.finished()
            XCTAssertTrue(canvas.collection.visibleItems().allSatisfy{$0.view.alphaValue == 1})
        }
        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:file))
        try saved.validate()
        let flattened = saved.root.flatMap { saved.folders[$0]?.apps ?? [$0] }
        XCTAssertEqual(flattened.count,ids.count); XCTAssertEqual(Set(flattened),Set(ids))
        XCTAssertEqual(saved.folders[folder]?.name,"My tools")
        XCTAssertTrue(saved.root.contains(ids[0]))
        try await portal.stop()
        let reopened = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[badRoot]))
        reopened.start(); try await Task.sleep(nanoseconds:180_000_000)
        reopened.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:30,height:30),on:screen,style:.init())
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(Set(reopened.canvas!.items.map(\.id)),Set(saved.root))
        try await reopened.stop()
    }
}
