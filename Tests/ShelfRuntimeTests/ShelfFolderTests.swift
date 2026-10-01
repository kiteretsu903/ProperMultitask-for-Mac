import XCTest
import AppKit
import TaskbarCore
@testable import MacTaskbar

final class ShelfFolderTests: XCTestCase {
    @MainActor func testNineSmallPreviewsAndUnframedEntranceMatchIconBounds() {
        _ = NSApplication.shared
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:120))
        tile.content = ShelfTileContent(id:"folder:f",name:"F",detail:"",folder:true,available:true)
        let small = (0..<9).map { tile.previewFrame($0) }
        XCTAssertEqual(Set(small.map { $0.minX }).count,3)
        XCTAssertEqual(Set(small.map { $0.minY }).count,3)
        XCTAssertTrue(small.allSatisfy { tile.artworkFrame.contains($0) })
        for size in [ShelfFolderSize.four,.nine] {
            tile.frame.size = NSSize(width:240,height:240);tile.content?.size = size
            let last = tile.previewFrame(size.rawValue*size.rawValue-1)
            let mini = (0..<4).map { tile.entrancePreviewFrame($0) }
            let union = mini.reduce(NSRect.null) { $0.union($1) }
            XCTAssertEqual(union.minX,last.minX,accuracy:0.000001);XCTAssertEqual(union.minY,last.minY,accuracy:0.000001)
            XCTAssertEqual(union.maxX,last.maxX,accuracy:0.000001);XCTAssertEqual(union.maxY,last.maxY,accuracy:0.000001)
            XCTAssertTrue(mini.allSatisfy { last.insetBy(dx:-0.000001,dy:-0.000001).contains($0) })
            XCTAssertEqual(tile.target(at:NSPoint(x:last.midX,y:last.midY)),"folder:f")
        }
    }
    @MainActor func testFolderOwnsCanvasAndRestoresRootHeaderWithoutMovingIt() throws {
        _ = NSApplication.shared
        for mode in [ShelfBrowseMode.custom,.categories] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
            let panel = ShelfPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
            panel.contentView = canvas
            defer { panel.makeFirstResponder(nil); panel.contentView = nil }
            canvas.configureBrowse(mode:mode,size:.nine,alphabet:false)
            let roots = [ShelfTileContent(id:"folder:f",name:"F",detail:"",folder:true,available:true,category:mode == .categories)]
            let apps = [ShelfTileContent(id:"app",name:"App",detail:"",folder:false,available:true)]
            canvas.project(roots,scope:nil,title:"",searching:false,selection:nil)
            let search = try XCTUnwrap(canvas.searchSurface)
            let originalSearch = search.frame, originalModes = canvas.modePicker.frame
            for _ in 0..<3 {
                canvas.project(apps,scope:"folder:f",title:"F",searching:false,selection:nil)
                XCTAssertTrue(search.isHidden); XCTAssertTrue(canvas.search.isHidden)
                XCTAssertTrue(canvas.settingsButton.isHidden); XCTAssertTrue(canvas.modePicker.isHidden)
                XCTAssertTrue(canvas.densityPicker.isHidden); XCTAssertTrue(canvas.letterButton.isHidden)
                XCTAssertFalse(canvas.heading.isHidden); XCTAssertFalse(canvas.folderSurface.isHidden)
                XCTAssertEqual(canvas.folderSurface.frame.midY,canvas.bounds.midY,accuracy:0.01)
                panel.makeFirstResponder(canvas.collection)
                canvas.focusSearch()
                XCTAssertTrue(panel.firstResponder === canvas.collection,"Hidden search must not take keyboard focus")
                canvas.project(roots,scope:nil,title:"",searching:false,selection:nil)
                XCTAssertFalse(search.isHidden); XCTAssertFalse(canvas.search.isHidden)
                XCTAssertFalse(canvas.settingsButton.isHidden); XCTAssertFalse(canvas.modePicker.isHidden)
                XCTAssertEqual(search.frame,originalSearch); XCTAssertEqual(canvas.modePicker.frame,originalModes)
                XCTAssertEqual(canvas.densityPicker.isHidden,mode != .categories)
            }
        }
    }
    @MainActor func testFolderCloseReversesOpeningAndFinishesBeforeProjectionChanges() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let items = (0..<48).map { ShelfTileContent(id:"app:\($0)",name:"A",detail:"",folder:false,available:true) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        canvas.project(items,scope:"folder:f",title:"F",searching:false,selection:nil)
        canvas.animateScopeChange(anchor:NSRect(x:40,y:80,width:75,height:75))
        let opening = try XCTUnwrap(canvas.scroll.layer?.animation(forKey:"shelf-folder-opacity") as? CABasicAnimation)
        let contracted = try XCTUnwrap(canvas.scroll.layer).transform
        XCTAssertLessThan(contracted.m11,1)
        XCTAssertEqual(canvas.folderSurface.frame,NSRect(x:40,y:80,width:75,height:75))
        try await Task.sleep(nanoseconds:450_000_000)
        var completed = false
        canvas.animateFolderClose { completed = true; canvas.project(items,scope:nil,title:"",searching:false,selection:nil) }
        XCTAssertEqual(canvas.scope,"folder:f");XCTAssertTrue(canvas.closingFolder);XCTAssertFalse(completed)
        XCTAssertFalse(canvas.modePicker.isHidden,"Header returns while the folder is retreating")
        let headerFade = try XCTUnwrap(canvas.modePicker.layer?.animation(forKey:"shelf-header-return") as? CABasicAnimation)
        XCTAssertEqual(headerFade.fromValue as? Float,0); XCTAssertEqual(headerFade.toValue as? Float,1)
        XCTAssertEqual(headerFade.duration,opening.duration)
        let closing = try XCTUnwrap(canvas.scroll.layer?.animation(forKey:"shelf-folder-opacity") as? CABasicAnimation)
        XCTAssertTrue(canvas.folderSurfaceMotion.active)
        XCTAssertEqual(opening.duration,closing.duration)
        for index in 1...2 {
            var forward: [Float] = [0,0], backward: [Float] = [0,0]
            opening.timingFunction?.getControlPoint(at:index,values:&forward)
            closing.timingFunction?.getControlPoint(at:index,values:&backward)
            XCTAssertEqual(forward,backward)
        }
        XCTAssertEqual(closing.toValue as? Float,0)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertTrue(completed);XCTAssertNil(canvas.scope);XCTAssertFalse(canvas.contentMotionActive)
        XCTAssertNil(canvas.scroll.layer?.animation(forKey:"shelf-folder-transform"))
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.scroll.layer).transform))
        XCTAssertFalse(canvas.modePicker.isHidden)
        XCTAssertNil(canvas.modePicker.layer?.animation(forKey:"shelf-header-return"))
    }
    @MainActor func testCancelledCloseCannotApplyStaleRootProjection() async throws {
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.project([],scope:"folder:f",title:"F",searching:false,selection:nil)
        var completed = false
        canvas.animateScopeChange(anchor:.init(x:20,y:20,width:70,height:70))
        canvas.animateFolderClose { completed = true }
        canvas.cancelContentMotion()
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertFalse(completed);XCTAssertFalse(canvas.closingFolder)
        XCTAssertTrue(canvas.modePicker.isHidden,"Cancelling a close must restore the folder-only state")
        XCTAssertNil(canvas.modePicker.layer?.animation(forKey:"shelf-header-return"))
    }
    @MainActor func testPortalLoadsNineSmallPreviewsAndClosesToRootAfterAnimation() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        var tree = ShelfArrangement(root:["folder:f"],folders:["folder:f":.init(name:"F",apps:(0..<48).map { "app:\($0)" })])
        tree.applePresetVersion = 1
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[url]))
        portal.start();try await Task.sleep(nanoseconds:150_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(nanoseconds:450_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertEqual(canvas.items.first?.artwork.count,9)
        canvas.activate?("folder:f")
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(canvas.pageLayout.rows,4);XCTAssertEqual(canvas.pages,2)
        canvas.goBack?()
        XCTAssertEqual(portal.intent.folder,"folder:f");XCTAssertTrue(canvas.closingFolder)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertNil(portal.intent.folder);XCTAssertNil(canvas.scope)
        XCTAssertEqual(canvas.items.first?.artwork.count,9)
        try await portal.stop()
    }
    @MainActor func testPreviewHitTargetsAndReservedEntranceRemainStableWithoutArtwork() {
        _ = NSApplication.shared
        for size in [ShelfFolderSize.four,.nine] {
            let tile = ShelfTile(frame: NSRect(x: 0,y: 0,width: size.span*100,height: size.span*110))
            tile.content = ShelfTileContent(id: "folder:a",name: "Folder",detail: "",folder: true,available: true,size: size,previewIDs: (0..<12).map { "app:\($0)" })
            let last = size.rawValue*size.rawValue-1
            for index in 0..<last {
                let rect = tile.previewFrame(index)
                XCTAssertEqual(tile.target(at: NSPoint(x: rect.midX,y: rect.midY)),"app:\(index)")
            }
            let more = tile.previewFrame(last)
            XCTAssertEqual(tile.target(at: NSPoint(x: more.midX,y: more.midY)),"folder:a")
            XCTAssertEqual(tile.target(at: NSPoint(x: 2,y: 2)),"folder:a")
        }
    }
    @MainActor func testMouseHitsFolderTilesOnLaterHorizontalPages() {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect:NSRect(x:100,y:100,width:1000,height:720),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas);panel.contentView = host
        var items = (0..<140).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) }
        for index in [2,42,82] { items[index] = ShelfTileContent(id:"folder:\(index)",name:"Folder",detail:"",folder:true,available:true) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        host.present(NSRect(origin:.zero,size:canvas.bounds.size));panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        for index in [2,42,82] {
            canvas.setOffset(Double(canvas.pageLayout.page(for:index)))
            canvas.layoutSubtreeIfNeeded();panel.displayIfNeeded()
            let path=IndexPath(item:index,section:0)
            guard let tile=canvas.collection.item(at:path)?.view as? ShelfTile else { XCTFail("Missing visible tile");continue }
            let point=host.convert(NSPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY),from:tile)
            XCTAssertTrue(canvas.hitTest(point) === tile,"Later-page folder must receive the mouse event, not the clip view")
            var armed: String?, released: String?, inside = false
            canvas.armInput = { armed = $0 };canvas.releaseInput = { released = $0;inside = $1 }
            let location=tile.convert(NSPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY),to:nil)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                panel.sendEvent(NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0)!)
            }
            XCTAssertEqual(armed,items[index].id)
            XCTAssertEqual(released,items[index].id)
            XCTAssertTrue(inside)

        }
    }
    @MainActor func testFolderBodyMatchesOneOrFourAppBodiesIncludingCellSpacing() {
        _ = NSApplication.shared
        for cell in [NSSize(width:119,height:119.2),NSSize(width:100,height:104)] {
            let app = ShelfTile(frame:NSRect(origin:.zero,size:cell))
            app.content = ShelfTileContent(id:"app",name:"App",detail:"",folder:false,available:true)
            let visible = app.artworkFrame.insetBy(dx:app.artworkFrame.width*100/1024,dy:app.artworkFrame.height*100/1024)
            for size in ShelfFolderSize.allCases {
                let folder = ShelfTile(frame:NSRect(x:0,y:0,width:cell.width*CGFloat(size.span),height:cell.height*CGFloat(size.span)))
                folder.content = ShelfTileContent(id:"folder",name:"Folder",detail:"",folder:true,available:true,size:size)
                let expected = size == .small ? visible : visible.union(visible.offsetBy(dx:cell.width,dy:cell.height))
                XCTAssertEqual(folder.artworkFrame.minX,expected.minX,accuracy:0.001)
                XCTAssertEqual(folder.artworkFrame.minY,expected.minY,accuracy:0.001)
                XCTAssertEqual(folder.artworkFrame.width,expected.width,accuracy:0.001)
                XCTAssertEqual(folder.artworkFrame.height,expected.height,accuracy:0.001)
                XCTAssertEqual(folder.labelY,app.labelY+CGFloat(size.span-1)*cell.height,accuracy:0.001)
            }
        }
    }
    @MainActor func testResizeWithIdenticalIDsUpdatesFramesAndScopeAnimationCancelsCleanly() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        var items = (0..<50).map { ShelfTileContent(id: "app:\($0)",name: "App",detail: "",folder: false,available: true) }
        items[0] = ShelfTileContent(id: "folder:a",name: "Folder",detail: "",folder: true,available: true)
        canvas.project(items,scope: nil,title: "",searching: false,selection: "folder:a")
        let small = canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 0,section: 0))!.frame
        items[0].size = .nine
        canvas.project(items,scope: nil,title: "",searching: false,selection: "folder:a")
        let large = canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 0,section: 0))!.frame
        XCTAssertEqual(large.width,small.width*2,accuracy: 0.01)
        XCTAssertEqual(large.height,small.height*2,accuracy: 0.01)
        items[0].size = .four
        canvas.project(items,scope: nil,title: "",searching: false,selection: nil)
        XCTAssertEqual(canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 0,section: 0))!.frame,large)
        items[0].previewIDs = ["app:preview"]
        canvas.project(items,scope: nil,title: "",searching: false,selection: nil)
        var armed: String?
        canvas.armInput = { armed = $0 }
        canvas.arm("app:preview")
        XCTAssertEqual(armed,"app:preview")
        XCTAssertEqual(canvas.selected,"folder:a")
        canvas.folderSize = .nine
        let menu = canvas.folderSizeMenu()
        XCTAssertEqual(menu.items.map(\.state),[.off,.off,.on])
        var resized: ShelfFolderSize?
        canvas.resizeFolder = { resized = $0 }
        menu.performActionForItem(at: 1)
        XCTAssertEqual(resized,.four)
        let anchor = canvas.folderAnchor("folder:a")
        canvas.project(Array(items.dropFirst()),scope: "folder:a",title: "Folder",searching: false,selection: nil)
        XCTAssertFalse(canvas.folderSettingsButton.isHidden)
        XCTAssertGreaterThan(canvas.folderSettingsButton.frame.minX,canvas.heading.frame.maxX)
        canvas.animateScopeChange(anchor: anchor)
        XCTAssertTrue(canvas.contentMotionActive)
        canvas.cancelContentMotion()
        XCTAssertFalse(canvas.contentMotionActive)
        XCTAssertNil(canvas.scroll.layer?.animation(forKey: "shelf-folder-transform"))
        canvas.project(items,scope: nil,title: "",searching: false,selection: nil)
        XCTAssertTrue(canvas.folderSettingsButton.isHidden)
    }
}
