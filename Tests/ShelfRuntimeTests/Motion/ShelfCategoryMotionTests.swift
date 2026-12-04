import AppKit
import ScreenCaptureKit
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
        let previews = min(count,size.previewCapacity+3)
        return ShelfTileContent(id:"category:Test",name:"Test",detail:"Folder",folder:true,available:true,
                                artwork:Array(repeating:artwork,count:previews),size:size,previewIDs:(0..<previews).map { "app:\($0)" },category:true)
    }
    @MainActor func testDensitySwitchRetainsCardAndIdentifiedSwiftUIPreviews() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        let art = image()
        canvas.configureBrowse(mode:.categories,size:.four,alphabet:false)
        canvas.project([category(.four,count:12,artwork:art)],scope:nil,title:"",searching:false,selection:nil)
        canvas.content.layoutSubtreeIfNeeded()
        let collection = canvas.content
        let tile = try XCTUnwrap(collection.tile(at:0))
        let frame = tile.frame, plate = tile.visual.plateOutline
        let common = tile.visual.previews
        let hosts = canvas.content.hostingViewIdentities
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project([category(.nine,count:12,artwork:art)],scope:nil,title:"",searching:false,selection:nil,animateCategoryDensity:true)
        XCTAssertTrue(canvas.content === collection)
        XCTAssertTrue(collection.tile(at:0) === tile)
        XCTAssertEqual(canvas.content.hostingViewIdentities,hosts)
        XCTAssertEqual(tile.frame,frame); XCTAssertEqual(tile.visual.plateOutline,plate)
        for (before,after) in zip(common,tile.visual.previews) {
            XCTAssertEqual(before.id,after.id,"The same app keeps SwiftUI identity while its slot moves")
            XCTAssertTrue(before.image === after.image)
        }
        XCTAssertNotEqual(common.last?.frame,tile.visual.previews[common.count-1].frame)
        XCTAssertEqual(tile.visual.previews.count,12)
        XCTAssertNil(canvas.scroll.layer?.animation(forKey:"shelf-browse-fade"))
    }
    @MainActor func testRepeatedDensityChangesAndArtworkKeepTheHostingBoundary() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let art = image()
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project([category(.nine,count:12,artwork:ShelfTileContent.placeholder)],scope:nil,title:"",searching:false,selection:nil)
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        XCTAssertGreaterThan(canvas.content.hostingViewCount,0)
        let hosts = canvas.content.hostingViewIdentities
        for _ in 0..<20 {
            tile.content = category(.four,count:12,artwork:ShelfTileContent.placeholder); tile.rebuildVisual(animatePreviewLayout:true)
            tile.content = category(.nine,count:12,artwork:ShelfTileContent.placeholder); tile.rebuildVisual(animatePreviewLayout:true)
            XCTAssertEqual(canvas.content.hostingViewIdentities,hosts)
        }
        let previews = tile.visual.previews
        tile.applyArtwork(Array(repeating:art,count:12))
        XCTAssertEqual(tile.visual.previews.map(\.id),previews.map(\.id))
        XCTAssertEqual(tile.visual.previews.map(\.frame),previews.map(\.frame))
        XCTAssertTrue(tile.visual.previews.allSatisfy { $0.image === art })
        tile.content = category(.four,count:12,artwork:art); tile.rebuildVisual(animatePreviewLayout:true)
        XCTAssertEqual(tile.visual.previews.count,7)
        XCTAssertLessThanOrEqual(canvas.content.hostingViewCount,9,"Artwork updates retain bounded page hosts")
    }
    @MainActor func testOptInRenderedDensityMotionAndReducedGeometry() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_CATEGORY_SWIFTUI_CAPTURE"], CGPreflightScreenCaptureAccess() else { throw XCTSkip("Owned category motion capture requires opt-in and existing capture permission") }
        let directory = URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        canvas.configureBrowse(mode:.categories,size:.four,alphabet:false)
        canvas.project([category(.four,count:12,artwork:ShelfTileContent.placeholder)],scope:nil,title:"",searching:false,selection:nil)
        let panel = NSPanel(contentRect:CGRect(x:200,y:180,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas;
        canvas.layoutSubtreeIfNeeded(); canvas.content.prepareForDisplay()
        let tile = try XCTUnwrap(canvas.content.tile(at:0)), size = tile.bounds.size; panel.hasShadow = false; panel.isOpaque = true; panel.backgroundColor = .darkGray
        panel.level = .screenSaver; NSApp.activate(ignoringOtherApps:true); panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        func image(_ marker:Bool) throws -> CGImage {
            let c = try XCTUnwrap(CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:256,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(marker ? CGColor(red:1,green:0,blue:1,alpha:1) : CGColor(gray:0.4,alpha:1)); c.fill(marker ? CGRect(x:24,y:24,width:16,height:16) : CGRect(x:10,y:10,width:44,height:44))
            return try XCTUnwrap(c.makeImage())
        }
        let gray = try image(false), marker = try image(true)
        func face(_ density:ShelfFolderSize, markerIndex:Int, reduced:Bool) -> ShelfTileFace {
            var value = category(density,count:12,artwork:gray)
            if value.artwork.indices.contains(markerIndex) { value.artwork[markerIndex] = marker }
            return ShelfTileFace(item:value,size:size,reduced:reduced)
        }
        tile.content = face(.four,markerIndex:2,reduced:false).item; tile.rebuildVisual()
        try await Task.sleep(for:.milliseconds(100))
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let config = SCStreamConfiguration(); config.width = Int(canvas.bounds.width*2); config.height = Int(canvas.bounds.height*2); config.showsCursor = false; config.colorSpaceName = CGColorSpace.sRGB
        var observations = [[String:Any]]()
        func capture(_ name:String, started:Double) async throws -> CGPoint {
            let image = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
            let elapsed = CACurrentMediaTime()-started
            let bitmap = NSBitmapImageRep(cgImage:image)
            try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:directory.appendingPathComponent(name+".png"))
            let c = try XCTUnwrap(CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
            let pixels = c.data!.assumingMemoryBound(to:UInt8.self)
            var total = 0.0, yTotal = 0.0, count = 0
            for y in 0..<image.height { for x in 0..<image.width {
                let k = (y*image.width+x)*4
                if Int(pixels[k])-Int(pixels[k+1]) > 25 && Int(pixels[k+2])-Int(pixels[k+1]) > 25 { total += Double(x); yTotal += Double(y); count += 1 }
            } }
            XCTAssertGreaterThan(count,8,"The unique magenta preview must be visible")
            let center = CGPoint(x:total/Double(max(1,count))/2,y:yTotal/Double(max(1,count))/2)
            observations.append(["name":name,"seconds":elapsed,"x":center.x,"y":center.y,"pixels":count])
            return center
        }
        func apply(_ value:ShelfTileFace, animated:Bool) {
            tile.visual.present(value,animateLayout:animated)
            tile.layoutSubtreeIfNeeded(); canvas.content.prepareForDisplay(); panel.displayIfNeeded(); CATransaction.flush()
        }
        for reduced in [false,true] {
            let old = face(.four,markerIndex:2,reduced:reduced), new = face(.nine,markerIndex:2,reduced:reduced)
            apply(old,animated:false); try await Task.sleep(for:.milliseconds(350))
            let expected = canvas.convert(CGPoint(x:new.geometry.previewFrame(2).midX,y:new.geometry.previewFrame(2).midY),from:tile).x, source = canvas.convert(CGPoint(x:old.geometry.previewFrame(2).midX,y:old.geometry.previewFrame(2).midY),from:tile).x
            let start = CACurrentMediaTime(); apply(new,animated:true)
            let x = try await capture(reduced ? "reduced-common" : "normal-common",started:start)
            if reduced {
                XCTAssertLessThan(try XCTUnwrap(observations.last?["seconds"] as? Double),0.1,"The observation must occur before the retired reduced animation would finish")
                XCTAssertEqual(x.x,expected,accuracy:2,"Reduced motion must change geometry immediately")
            } else {
                XCTAssertGreaterThan(x.x,min(source,expected)+2)
                XCTAssertLessThan(x.x,max(source,expected)-2,"Normal density must show a visible intermediate frame")
            }
            try await Task.sleep(for:.milliseconds(350))
            let end = try await capture(reduced ? "reduced-end" : "normal-end",started:start)
            XCTAssertEqual(end.x,expected,accuracy:2)
        }
        for entering in [true,false] {
            let old = face(entering ? .four : .nine,markerIndex:7,reduced:false)
            let new = face(entering ? .nine : .four,markerIndex:7,reduced:false)
            apply(old,animated:false); try await Task.sleep(for:.milliseconds(350))
            let oldRect = old.geometry.previewFrame(entering ? 3 : 7), newRect = new.geometry.previewFrame(entering ? 7 : 3)
            let source = canvas.convert(oldRect,from:tile), target = canvas.convert(newRect,from:tile)
            let start = CACurrentMediaTime(); apply(new,animated:true)
            try await Task.sleep(for:.milliseconds(30))
            let point = try await capture(entering ? "normal-entering" : "normal-retiring",started:start)
            XCTAssertGreaterThan(point.x,min(source.midX,target.midX)+2)
            XCTAssertLessThan(point.x,max(source.midX,target.midX)-2,"Previews must travel between their slot and the entrance")
            let xProgress = (point.x-source.midX)/(target.midX-source.midX)
            let yProgress = (point.y-source.midY)/(target.midY-source.midY)
            XCTAssertEqual(xProgress,yProgress,accuracy:0.15,"Both axes must follow the same trajectory; scaling must stay centered on the preview")
            try await Task.sleep(for:.milliseconds(350))
            XCTAssertTrue(tile.visual.face?.retiredPreviews.isEmpty == true,"The completed transition must retire its old previews")
        }
        try JSONSerialization.data(withJSONObject:observations,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("observations.json"))
    }

}
