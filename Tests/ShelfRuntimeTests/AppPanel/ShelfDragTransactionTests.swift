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
        XCTAssertEqual(canvas.items.first(where:{$0.id == folder})?.name,L10n.tr("Utilities"))
        try hoverDrop(ids[2],folder)
        XCTAssertTrue(portal.change(.rename(folder,"My tools")))
        try hoverDrop(ids[3],folder)
        XCTAssertEqual(canvas.items.first(where:{$0.id == folder})?.name,"My tools")
        // Open, reorder children, then drag a child back out to the root.
        canvas.activate?(folder); try await waitForFolder(canvas)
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

    @MainActor private func withFolder(_ count:Int, run:(ShelfCanvas,String,String) async throws -> Void) async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0...count).map { "app:\($0)" }
        let folderID = "folder:scroll"
        var tree = ShelfArrangement(root:[folderID,ids[count]],folders:[folderID:ShelfFolder(name:"Many",apps:Array(ids.prefix(count)))])
        tree.applePresetApplied = true
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let apps = ids.map { ShelfApplication(id:$0,name:$0,url:directory.appendingPathComponent($0+".app"),alternatives:[],revision:"1",keys:[],category:"public.app-category.utilities") }
        try JSONEncoder().encode(apps).write(to:directory.appendingPathComponent("shelf-catalogue.json"))
        let badRoot = directory.appendingPathComponent("not-a-directory")
        try Data().write(to:badRoot)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[badRoot]))
        portal.start(); try await Task.sleep(nanoseconds:180_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:30,height:30),on:screen,style:.init())
        try await Task.sleep(nanoseconds:450_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        // Keep page capacity independent of the screen hosting the panel.
        canvas.setFrameSize(NSSize(width:1000,height:720))
        canvas.layoutSubtreeIfNeeded()
        do { try await run(canvas,folderID,ids[count]) }
        catch { try await portal.stop(); throw error }
        try await portal.stop()
    }

    @MainActor func testMoveOutKeepsTheSameGridAsReopening() async throws {
        try await withFolder(8) { canvas,folderID,_ in
            canvas.activate?(folderID)
            try await waitForFolder(canvas)
            let member = try XCTUnwrap(canvas.items.first)
            let move = try XCTUnwrap(canvas.contextMenuForItem?(member.id).items.first { $0.title == L10n.tr("Move Out of Folder") })
            move.perform()
            XCTAssertEqual(canvas.items.count,7)
            let columns = canvas.pageLayout.geometry.columns
            canvas.goBack?()
            try await waitForFolder(canvas)
            canvas.activate?(folderID)
            try await waitForFolder(canvas)
            XCTAssertEqual(canvas.pageLayout.geometry.columns,columns)
        }
    }

    @MainActor func testFolderTailInputKeepsSelectionSmoothAndRoutesRootShortcuts() async throws {
        try await withFolder(40) { canvas,folderID,_ in
            let panel = try XCTUnwrap(canvas.window)
            @MainActor func key(_ code:UInt16,_ text:String = "",_ modifiers:NSEvent.ModifierFlags = []) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:panel.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code))
            }
            canvas.activate?(folderID)
            if !ShelfInteractionMotion.reduced {
                XCTAssertTrue(canvas.content.preparedTiles.isEmpty,"Opening must not build tiles synchronously")
            }
            try await Task.sleep(for:.milliseconds(600))
            let next = try XCTUnwrap(canvas.pageLayout.geometry.indices(on:1).first)
            XCTAssertEqual(canvas.content.tile(at:next)?.content?.id,canvas.items[next].id,"The next page must warm before paging")
            let blank = canvas.convert(NSPoint(x:canvas.folderFrame.minX+20,y:canvas.folderFrame.minY+30),to:nil)
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseDown,location:blank,modifierFlags:[],timestamp:0,
                windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)))
            XCTAssertTrue(canvas.key(try key(124)))
            XCTAssertEqual(canvas.selected,canvas.items[1].id)
            if !ShelfInteractionMotion.reduced { XCTAssertTrue(canvas.contentMotionActive) }
            XCTAssertTrue(canvas.key(try key(121)))
            XCTAssertEqual(canvas.targetPage,1)
            XCTAssertFalse(canvas.contentMotionActive)
            canvas.goBack?()
            try await Task.sleep(for:.milliseconds(600))
            if !ShelfInteractionMotion.reduced { XCTAssertTrue(canvas.closingFolder) }
            NSApp.sendEvent(try key(3,"f",.command))
            XCTAssertNil(canvas.scope)
            try await Task.sleep(for:.milliseconds(100))
            XCTAssertNotNil(canvas.search.activeEditor)
            canvas.activate?(folderID)
            try await waitForFolder(canvas)
            XCTAssertEqual(canvas.rootBackdrop.alphaValue,0)
            XCTAssertNil(canvas.rootBackdrop.hitTest(NSPoint(x:canvas.bounds.midX,y:canvas.bounds.midY)))
            canvas.goBack?()
            try await Task.sleep(for:.milliseconds(600))
            if !ShelfInteractionMotion.reduced { XCTAssertTrue(canvas.closingFolder) }
            NSApp.sendEvent(try key(53,"\u{1b}"))
            XCTAssertNil(canvas.scope)
            let deadline = CACurrentMediaTime()+2
            while panel.isVisible, CACurrentMediaTime() < deadline { try await Task.sleep(for:.milliseconds(10)) }
            XCTAssertFalse(panel.isVisible)
        }
    }

    @MainActor func testDropIntoFullFolderRevealsNewPage() async throws {
        try await withFolder(32) { canvas,folderID,source in
            let nonce = try XCTUnwrap(canvas.beginDrag?(source))
            let native = canvas.nativeDragSource(id:source,nonce:nonce)
            let index = try XCTUnwrap(canvas.items.firstIndex { $0.id == source })
            let tile = try XCTUnwrap(canvas.content.tile(at:index))
            canvas.startLift(tile:tile,point:canvas.convert(tile.artworkFrame,from:tile).origin)
            canvas.activate?(folderID)
            try await Task.sleep(for:.milliseconds(600))
            if !ShelfInteractionMotion.reduced { XCTAssertTrue(canvas.contentMotionActive) }
            XCTAssertEqual(canvas.pages,1)
            let last = try XCTUnwrap(canvas.pageLayout.frame(at:canvas.items.count-1))
            let point = NSPoint(x:last.maxX-4,y:last.midY)
            _ = canvas.updateDrop(source:source,point:point,time:1)
            _ = canvas.updateDrop(source:source,point:point,time:1.21)
            XCTAssertTrue(canvas.commitPreparedDrop(source:source))
            native.finished()
            XCTAssertEqual(canvas.pages,2)
            XCTAssertEqual(canvas.items.last?.id,source)
            XCTAssertEqual(canvas.settledPage,1)
            let frame = try XCTUnwrap(canvas.pageLayout.frame(at:canvas.items.count-1))
            XCTAssertTrue(canvas.scroll.documentVisibleRect.contains(frame))
            let deadline = CACurrentMediaTime()+2
            while canvas.dragOpacity(for:source) == 0, CACurrentMediaTime() < deadline {
                try await Task.sleep(for:.milliseconds(10))
            }
            XCTAssertEqual(canvas.dragOpacity(for:source),1)
            XCTAssertEqual(canvas.content.tile(at:canvas.items.count-1)?.content?.id,source)
        }
    }

    @MainActor func testFolderDropDuringEdgePagingSettlesOnMovedItem() async throws {
        try await withFolder(64) { canvas,folderID,_ in
            canvas.activate?(folderID)
            try await waitForFolder(canvas)
            let source = try XCTUnwrap(canvas.items.first?.id)
            let nonce = try XCTUnwrap(canvas.beginDrag?(source))
            let native = canvas.nativeDragSource(id:source,nonce:nonce)
            let edge = NSPoint(x:canvas.scroll.bounds.width-5,y:canvas.scroll.bounds.midY)
            _ = canvas.updateDrop(source:source,point:edge,time:1)
            _ = canvas.updateDrop(source:source,point:edge,time:1.81)
            XCTAssertEqual(canvas.targetPage,1)
            let last = try XCTUnwrap(canvas.pageLayout.frame(at:canvas.items.count-1))
            let point = NSPoint(x:last.maxX-4,y:last.midY)
            _ = canvas.updateDrop(source:source,point:point,time:2)
            try await Task.sleep(for:.milliseconds(210))
            _ = canvas.updateDrop(source:source,point:point,time:2.21)
            if !ShelfInteractionMotion.reduced { XCTAssertEqual(canvas.settledPage,0) }
            XCTAssertTrue(canvas.commitPreparedDrop(source:source))
            native.finished()
            XCTAssertEqual(canvas.items.last?.id,source)
            XCTAssertEqual(canvas.settledPage,1)
            XCTAssertEqual(canvas.offset,1)
            XCTAssertTrue(canvas.scroll.documentVisibleRect.contains(last))
        }
    }

    @MainActor func testCancelledDragOutRestoresFolderPage() async throws {
        try await withFolder(64) { canvas,folderID,_ in
            canvas.activate?(folderID); try await waitForFolder(canvas)
            XCTAssertEqual(canvas.scope,folderID)
            let plate = canvas.folderPlate.frame
            XCTAssertGreaterThan(canvas.pages,1)
            canvas.navigate?(canvas.pages-1)
            let deadline = CACurrentMediaTime()+2
            while canvas.pageLayout.preparedPageRange != nil, CACurrentMediaTime() < deadline {
                try await Task.sleep(for:.milliseconds(10))
            }
            XCTAssertEqual(canvas.offset,Double(canvas.pages-1))
            let scrolledX = canvas.scroll.contentView.bounds.minX
            XCTAssertGreaterThan(scrolledX,0)
            XCTAssertEqual(canvas.folderPlate.frame,plate)
            let draggedID = try XCTUnwrap(canvas.items.last?.id)
            let nonce = try XCTUnwrap(canvas.beginDrag?(draggedID))
            let native = canvas.nativeDragSource(id:draggedID,nonce:nonce)
            let inside = canvas.convert(NSPoint(x:canvas.folderFrame.midX,y:canvas.folderFrame.midY),to:nil)
            let belowWindow = canvas.convert(NSPoint(x:canvas.folderFrame.midX,y:canvas.bounds.height+10),to:nil)
            _ = canvas.content.draggingEntered(ShelfDragInfoStub(id:draggedID,nonce:nonce,location:inside))
            canvas.content.draggingExited(ShelfDragInfoStub(id:draggedID,nonce:nonce,location:belowWindow))
            XCTAssertNil(canvas.scope)
            native.finished()
            XCTAssertEqual(canvas.scope,folderID)
            XCTAssertEqual(canvas.scroll.contentView.bounds.minX,scrolledX,accuracy:0.5)
            XCTAssertNotNil(canvas.content.tile(at:canvas.items.count-1))
            XCTAssertTrue(canvas.window?.firstResponder === canvas.content)
        }
    }
}
