import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfCategoryMotionTests: XCTestCase {
    private func image() -> CGImage {
        let context = CGContext(data:nil,width:32,height:32,bitsPerComponent:8,bytesPerRow:128,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red:0.2,green:0.5,blue:0.9,alpha:1)); context.fill(CGRect(x:3,y:3,width:26,height:26))
        return context.makeImage()!
    }
    private func category(_ size: ShelfFolderSize, count: Int, artwork: CGImage) -> ShelfTileContent {
        let previews = min(count,size.rawValue*size.rawValue+3)
        return ShelfTileContent(id:"category:Test",name:"Test",detail:"Folder",folder:true,available:true,
                                artwork:Array(repeating:artwork,count:previews),size:size,previewIDs:(0..<previews).map { "app:\($0)" },category:true)
    }
    @MainActor func testDensitySwitchRetainsCollectionCardAndCommonPreviewLayers() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        let art = image()
        canvas.configureBrowse(mode:.categories,size:.four,alphabet:false)
        canvas.project([category(.four,count:12,artwork:art)],scope:nil,title:"",searching:false,selection:nil)
        canvas.collection.layoutSubtreeIfNeeded()
        let collection = canvas.collection
        let tile = try XCTUnwrap(collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        let frame = tile.frame, plate = tile.visual.plate.path
        let common = tile.visual.icons
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project([category(.nine,count:12,artwork:art)],scope:nil,title:"",searching:false,selection:nil,animateCategoryDensity:true)
        XCTAssertTrue(canvas.collection === collection)
        XCTAssertTrue(collection.item(at:IndexPath(item:0,section:0))?.view === tile)
        XCTAssertEqual(tile.frame,frame); XCTAssertEqual(tile.visual.plate.path,plate)
        for index in common.indices {
            XCTAssertTrue(tile.visual.icons[index] === common[index],"The same app moves from its miniature/full slot")
            let animation = try XCTUnwrap(common[index].animation(forKey:"shelf-category-preview") as? CAAnimationGroup)
            XCTAssertEqual(animation.duration,ShelfInteractionMotion.reduced ? 0.10 : ShelfTileVisual.previewDuration)
        }
        XCTAssertEqual(tile.visual.icons.count,12)
        XCTAssertNil(canvas.scroll.layer?.animation(forKey:"shelf-browse-fade"))
    }
    @MainActor func testRepeatedReversalsKeepLayersBoundedAndRetireHiddenPreviews() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:190,height:220)), art = image()
        tile.configure(category(.nine,count:12,artwork:art),canvas:canvas)
        let first = try XCTUnwrap(tile.visual.icons.first)
        for _ in 0..<20 {
            tile.content = category(.four,count:12,artwork:art); tile.rebuildVisual(animatePreviewLayout:true)
            tile.content = category(.nine,count:12,artwork:art); tile.rebuildVisual(animatePreviewLayout:true)
            XCTAssertTrue(tile.visual.icons.first === first)
            XCTAssertLessThanOrEqual(tile.visual.root.sublayers?.count ?? 0,13)
        }
        tile.content = category(.four,count:12,artwork:art); tile.rebuildVisual(animatePreviewLayout:true)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(tile.visual.icons.count,7)
        XCTAssertEqual(tile.visual.root.sublayers?.count,8,"Retired previews must leave the layer tree")
        XCTAssertEqual(first.opacity,1)
    }
    @MainActor func testArtworkArrivalDoesNotReplaceOrInterruptMovingPreviews() throws {
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:190,height:220)), art = image()
        tile.configure(category(.four,count:12,artwork:ShelfTileContent.placeholder),canvas:canvas)
        tile.content = category(.nine,count:12,artwork:ShelfTileContent.placeholder)
        tile.rebuildVisual(animatePreviewLayout:true)
        let previews = tile.visual.icons
        tile.applyArtwork(Array(repeating:art,count:12))
        for index in previews.indices {
            XCTAssertTrue(tile.visual.icons[index] === previews[index])
            XCTAssertNotNil(previews[index].animation(forKey:"shelf-category-preview"))
            XCTAssertTrue((previews[index].contents as AnyObject?) === art)
        }
    }
}
