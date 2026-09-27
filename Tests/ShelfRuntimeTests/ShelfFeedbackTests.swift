import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfFeedbackTests: XCTestCase {
    private func artwork() -> CGImage {
        let c = CGContext(data:nil,width:32,height:32,bitsPerComponent:8,bytesPerRow:128,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red:1,green:0.4,blue:0.1,alpha:1));c.fill(CGRect(x:8,y:8,width:16,height:16));return c.makeImage()!
    }
    @MainActor func testPressUsesInterruptibleLayersWithoutChangingArtwork() throws {
        _ = NSApplication.shared
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:120)), image = artwork()
        tile.content = ShelfTileContent(id:"a",name:"A",detail:"",folder:false,available:true,artwork:[image])
        tile.rebuildVisual()
        let icon = try XCTUnwrap(tile.visual.icons.first)
        tile.pressed = true
        XCTAssertNotNil(icon.animation(forKey:"shelf-transform"))
        XCTAssertEqual(icon.transform.m11,NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0.96,accuracy:0.001)
        XCTAssertTrue((icon.contents as AnyObject?) === image)
        tile.pressed = false
        XCTAssertEqual(icon.transform.m11,1,accuracy:0.001)
        XCTAssertNotNil(icon.animation(forKey:"shelf-transform"))
    }
    @MainActor func testFolderPreviewPressAnimatesOnlyTheTargetIcon() throws {
        _ = NSApplication.shared
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:238,height:238))
        let panel = NSPanel(contentRect:tile.frame,styleMask:.borderless,backing:.buffered,defer:false); panel.contentView = tile
        defer { panel.contentView = nil }
        tile.content = ShelfTileContent(id:"folder:f",name:"Folder",detail:"",folder:true,available:true,artwork:Array(repeating:artwork(),count:12),size:.nine,previewIDs:(0..<12).map { "app:\($0)" })
        tile.rebuildVisual()
        let body = tile.previewFrame(0), point = tile.convert(NSPoint(x:body.midX,y:body.midY),to:nil)
        tile.mouseDown(with:NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:1,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
        XCTAssertNotNil(tile.visual.icons[0].animation(forKey:"shelf-transform"))
        XCTAssertTrue(tile.visual.icons.dropFirst().allSatisfy { $0.animation(forKey:"shelf-transform") == nil })
        XCTAssertEqual(tile.visual.plate.opacity,1)
        XCTAssertTrue(CATransform3DIsIdentity(tile.visual.root.transform))
    }
    @MainActor func testRootRetreatEndsInvisibleAndOverlayIsTranslucentMaterial() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let items = (0..<10).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) }
        canvas.style(.init(),appearance:.dark)
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        canvas.project(items,scope:"folder:f",title:"F",searching:false,selection:nil)
        canvas.animateScopeChange(anchor:NSRect(x:40,y:80,width:70,height:70))
        XCTAssertNotNil(canvas.rootBackdrop.layer?.animation(forKey:"shelf-root-retreat"))
        XCTAssertEqual(canvas.folderSurface.blendingMode,.behindWindow)
        XCTAssertEqual(canvas.folderSurface.alphaValue,NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.8,accuracy:0.001)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertTrue(canvas.rootBackdrop.isHidden);XCTAssertEqual(canvas.rootBackdrop.alphaValue,0)
        XCTAssertFalse(canvas.contentMotionActive)
    }
    @MainActor func testNativeWheelEventsAndShortTrackpadFlickReachPagingController() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        var tree = ShelfArrangement(root:(0..<200).map { "app:\($0)" });tree.applePresetVersion = 1
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory.appendingPathComponent("launcher-layout.json")]))
        portal.start();try await Task.sleep(nanoseconds:100_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:TaskbarStyle())
        try await Task.sleep(nanoseconds:450_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        for (delta,target) in [(Int32(-1),1),(Int32(1),0)] {
            let cg = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0)!
            canvas.scrollWheel(with:NSEvent(cgEvent:cg)!)
            XCTAssertEqual(canvas.targetPage,target)
            canvas.layoutSubtreeIfNeeded()
            XCTAssertFalse(canvas.scroll.hasVerticalScroller); XCTAssertFalse(canvas.scroll.hasHorizontalScroller)
            try await Task.sleep(nanoseconds:450_000_000)
        }
        let start = ProcessInfo.processInfo.systemUptime
        for (time,dx,phase) in [(0.0,Int32(0),Int64(1)),(0.01,Int32(-9),Int64(2)),(0.02,Int32(-9),Int64(2)),(0.021,Int32(0),Int64(4))] {
            let cg = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:0,wheel2:dx,wheel3:0)!
            cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:phase);cg.timestamp = UInt64((start+time)*1e9)
            canvas.scrollWheel(with:NSEvent(cgEvent:cg)!)
        }
        XCTAssertEqual(canvas.targetPage,1,"18-point flick should commit on the default grid")
        try await Task.sleep(nanoseconds:450_000_000)
        for (delta,target) in [(Int32(-1),2),(Int32(-1),3),(Int32(1),2),(Int32(1),1)] {
            let cg = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0)!
            canvas.scrollWheel(with:NSEvent(cgEvent:cg)!)
            XCTAssertEqual(canvas.targetPage,target,"Every wheel notch must update the destination without waiting for the animation")
        }
        try await portal.stop()
    }

}
