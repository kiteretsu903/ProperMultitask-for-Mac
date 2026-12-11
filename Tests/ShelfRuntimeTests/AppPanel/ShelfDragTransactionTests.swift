import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfDragTransactionTests: XCTestCase {
    @MainActor func testNativePortalCreateJoinReorderExtractCancelSaveAndReload() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<12).map { "app:\($0)" }
        var tree = ShelfArrangement(root:ids); tree.applePresetApplied = true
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
            let frame = try XCTUnwrap(canvas.pageLayout.frame(at:i))
            return NSPoint(x:frame.midX,y:frame.midY)
        }
        func start(_ id: String) throws -> ShelfNativeDragSource {
            let nonce = try XCTUnwrap(canvas.beginDrag?(id))
            return canvas.nativeDragSource(id:id,nonce:nonce)
        }
        func hoverDrop(_ source:String,_ target:String) throws {
            let native = try start(source), p = try center(target)
            let oldCollection = canvas.content
            _ = canvas.updateDrop(source:source,point:p,time:1)
            _ = canvas.updateDrop(source:source,point:p,time:1.5)
            XCTAssertEqual(canvas.dropFolderTarget,target)
            XCTAssertTrue(canvas.commitPreparedDrop(source:source))
            XCTAssertTrue(canvas.content === oldCollection,"Do not replace native source before drag-ended")
            XCTAssertFalse(canvas.commitPreparedDrop(source:source),"One release commits once")
            native.finished()
            XCTAssertFalse(canvas.draggingProjection)
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy{$0.alphaValue == 1})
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
        let end = NSPoint(x:canvas.pageLayout.geometry.width-45,y:canvas.pageLayout.geometry.height-20)
        _ = canvas.updateDrop(source:ids[0],point:end,time:3)
        _ = canvas.updateDrop(source:ids[0],point:end,time:3.21)
        XCTAssertTrue(canvas.commitPreparedDrop(source:ids[0])); reorder.finished()
        let extract = try start(ids[0]); canvas.dragBack()
        XCTAssertNil(canvas.scope)
        let extractionIndex = try XCTUnwrap(canvas.items.firstIndex(where:{$0.id == ids[4]}))
        let extractionPosition = canvas.pageLayout.geometry.grid.placements[extractionIndex].position
        let extractionFrame = canvas.pageLayout.frame(at:extractionIndex)!
        let extractionPoint = NSPoint(x:extractionFrame.minX+2,y:extractionFrame.midY)
        _ = canvas.updateDrop(source:ids[0],point:extractionPoint,time:4)
        _ = canvas.updateDrop(source:ids[0],point:extractionPoint,time:4.21)
        XCTAssertTrue(canvas.commitPreparedDrop(source:ids[0])); extract.finished()
        let extractedIndex = try XCTUnwrap(canvas.items.firstIndex(where:{$0.id == ids[0]}))
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements[extractedIndex].position,extractionPosition)
        // Repeated moves and cancels exercise cell reuse and opacity restoration.
        for n in 0..<3 {
            let native = try start(ids[4])
            let i = canvas.items.firstIndex(where:{$0.id == ids[5+n%6]})!
            let frame = canvas.pageLayout.frame(at:i)!
            let edge = NSPoint(x:frame.maxX-2,y:frame.midY)
            _ = canvas.updateDrop(source:ids[4],point:edge,time:Double(n+10))
            _ = canvas.updateDrop(source:ids[4],point:edge,time:Double(n+10)+0.21)
            if n%3 != 0 { XCTAssertTrue(canvas.commitPreparedDrop(source:ids[4])) }
            native.finished()
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy{$0.alphaValue == 1})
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
