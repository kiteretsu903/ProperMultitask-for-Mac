import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class ShelfFolderControlsTests: XCTestCase {
    @MainActor func testHomeSizeMenuTargetsClickedFolderAndPersists() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = ["app:a","app:b"]
        var tree = ShelfArrangement(root:["folder:a","folder:b"],folders:[
            "folder:a":ShelfFolder(name:"First",apps:[ids[0]],size:.small),
            "folder:b":ShelfFolder(name:"Second",apps:[ids[1]],size:.four)])
        tree.applePresetVersion = 1
        let file = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:file)
        let apps = ids.map { ShelfApplication(id:$0,name:$0,url:directory.appendingPathComponent($0+".app"),alternatives:[],revision:"1",keys:[]) }
        try JSONEncoder().encode(apps).write(to:directory.appendingPathComponent("shelf-catalogue.json"))
        let badRoot = directory.appendingPathComponent("not-a-directory"); try Data().write(to:badRoot)
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[badRoot]))
        portal.start(); try await Task.sleep(for:.milliseconds(180))
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:30,height:30),on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(450))
        let canvas = try XCTUnwrap(portal.canvas)
        for size in [ShelfFolderSize.nine,.four,.small] {
            let menu = try XCTUnwrap(canvas.contextMenuForItem?("folder:a"))
            let sizes = try XCTUnwrap(menu.items.first { $0.title == "Folder size" }?.submenu)
            XCTAssertEqual(sizes.items.map(\.title),ShelfFolderSize.allCases.map(\.title))
            XCTAssertEqual(sizes.items.filter { $0.state == .on }.count,1)
            sizes.performActionForItem(at:try XCTUnwrap(ShelfFolderSize.allCases.firstIndex(of:size)))
            XCTAssertNil(canvas.scope,"Home resize must not open the folder")
            XCTAssertEqual(portal.persistenceState.layout.folders["folder:a"]?.size,size)
            XCTAssertEqual(portal.persistenceState.layout.folders["folder:b"]?.size,.four)
        }
        canvas.activate?("folder:a"); try await Task.sleep(for:.milliseconds(450))
        let expandedMenu = try XCTUnwrap(canvas.contextMenuForItem?(canvas.scope!))
        let sizes = try XCTUnwrap(expandedMenu.items.first { $0.title == "Folder size" }?.submenu)
        sizes.performActionForItem(at:2)
        XCTAssertNil(canvas.scope,"Expanded-folder resize reveals its new Home footprint")
        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:file))
        XCTAssertEqual(saved.folders["folder:a"]?.size,.nine)
        XCTAssertEqual(saved.folders["folder:b"],tree.folders["folder:b"])
        try await portal.stop()
    }

    @MainActor func testRenameStaysCenteredCompactAndTransparentAcrossMaterials() throws {
        _ = NSApplication.shared
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for appearance in [ShelfAppearance.dark,.light] {
                let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
                let panel = ShelfPanel(contentRect:canvas.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                panel.contentView = canvas
                defer { canvas.cancelRename(); panel.contentView = nil }
                canvas.style(.init(renderingMode:mode),appearance:appearance)
                canvas.project([],scope:"folder:f",title:"工具",searching:false,selection:nil)
                XCTAssertEqual(canvas.heading.frame.midX,canvas.folderSurface.frame.midX,accuracy:0.001)
                let backing = canvas.folderSurface.subviews.first { $0 is FolderGlassSurface }
                canvas.beginRename("工具")
                XCTAssertTrue(canvas.heading.isHidden)
                XCTAssertEqual(canvas.rename.font,canvas.heading.font)
                XCTAssertEqual(canvas.rename.alignment,.center)
                XCTAssertEqual(canvas.rename.frame.midX,canvas.heading.frame.midX,accuracy:0.001)
                XCTAssertLessThan(canvas.rename.frame.width,200)
                XCTAssertFalse(canvas.rename.isBezeled); XCTAssertFalse(canvas.rename.drawsBackground)
                let editor = try XCTUnwrap(canvas.rename.currentEditor() as? NSTextView)
                XCTAssertFalse(editor.drawsBackground)
                editor.string = String(repeating:"很长的文件夹名称",count:30)
                canvas.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:canvas.rename))
                XCTAssertEqual(canvas.rename.frame.width,420)
                XCTAssertTrue(canvas.folderSurface.frame.contains(canvas.rename.frame))
                if let backing { XCTAssertTrue(canvas.folderSurface.subviews.contains { $0 === backing }) }
                XCTAssertFalse(canvas.subviews.contains { $0.accessibilityIdentifier() == "shelf-folder-size" })
            }
        }
    }
}
