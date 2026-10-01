import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfIconGeometryTests: XCTestCase {
    @MainActor func testBodyCalibrationMatchesActualWorkspaceOpaquePixels() throws {
        _ = NSApplication.shared
        let image = try XCTUnwrap(ArtworkQueue.prepare(URL(fileURLWithPath:"/System/Applications/Photos.app"),pixels:128))
        let bitmap = NSBitmapImageRep(cgImage:image)
        var samples = [Int](repeating:0,count:4), minX = 128, maxX = -1
        for x in 0..<128 {
            bitmap.getPixel(&samples,atX:x,y:64)
            if samples[3] >= 240 { minX = min(minX,x); maxX = max(maxX,x) }
        }
        XCTAssertGreaterThan(maxX,minX)
        let body = ShelfIconGeometry.body(in:CGRect(x:0,y:0,width:128,height:128))
        XCTAssertEqual(body.minX,CGFloat(minX),accuracy:0.001)
        XCTAssertEqual(body.width,CGFloat(maxX-minX+1),accuracy:0.001)
    }
    @MainActor func testNeutralShadowRetainsWorkspaceAlphaAndHasNoOpaqueOrColoredFill() throws {
        _ = NSApplication.shared
        let source = NSBitmapImageRep(cgImage:try XCTUnwrap(ArtworkQueue.prepare(URL(fileURLWithPath:"/System/Applications/Photos.app"),pixels:128)))
        let image = try XCTUnwrap(ShelfIconGeometry.shadowImage)
        XCTAssertTrue(image === ShelfIconGeometry.shadowImage)
        let shadow = NSBitmapImageRep(cgImage:image)
        var a = [Int](repeating:0,count:4), b = a
        var mismatches = 0, nonzero = 0, opaque = 0, colored = 0
        for y in 0..<128 { for x in 0..<128 {
            source.getPixel(&a,atX:x,y:y); shadow.getPixel(&b,atX:x,y:y)
            let expected = a[3] > 0 && a[3] < 128 && a.prefix(3).allSatisfy { $0 == 0 } ? a[3] : 0
            if b[3] != expected { mismatches += 1 }
            if b[3] > 0 { nonzero += 1 }
            if b[3] >= 128 { opaque += 1 }
            if b.prefix(3).contains(where:{$0 != 0}) { colored += 1 }
        } }
        XCTAssertEqual(mismatches,0); XCTAssertGreaterThan(nonzero,100)
        XCTAssertEqual(opaque,0); XCTAssertEqual(colored,0)
        shadow.getPixel(&b,atX:64,y:64); XCTAssertEqual(b[3],0)
    }
    @MainActor func testFolderAndAppShareBodyAndShadowCanvasInBothMaterials() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let app = ShelfTile(frame:NSRect(x:0,y:0,width:119,height:112))
        app.content = .init(id:"app",name:"App",detail:"",folder:false,available:true)
        for glass in [false,true] {
            canvas.style(.init(renderingMode:glass ? .liquidGlass : .normal))
            for size in ShelfFolderSize.allCases {
                let span = CGFloat(size.span)
                let tile = ShelfTile(frame:NSRect(x:0,y:0,width:119*span,height:112*span)); canvas.addSubview(tile)
                tile.configure(.init(id:"folder",name:"Folder",detail:"",folder:true,available:true,size:size),canvas:canvas)
                XCTAssertFalse(tile.folderShadow.isHidden)
                XCTAssertEqual(tile.folderShadow.opacity,ShelfIconGeometry.shadowOpacity(liquidGlass:glass,large:size != .small))
                XCTAssertLessThan(tile.folderShadow.opacity,1,"Folder visual weight must compensate neutral fill/native optical shadow")
                XCTAssertTrue(tile.folderShadow.contents as AnyObject? === ShelfIconGeometry.shadowImage)
                XCTAssertGreaterThan(tile.folderShadow.frame.width,tile.visibleArtworkFrame.width)
                XCTAssertEqual(tile.folderShadow.contentsScale,128*ShelfIconGeometry.bodyFraction/tile.folderCornerReferenceSize,accuracy:0.00001)
                if size == .small {
                    XCTAssertEqual(tile.visibleArtworkFrame,app.visibleArtworkFrame)
                    XCTAssertEqual(tile.folderShadow.frame,app.artworkFrame)
                } else {
                    let union = app.visibleArtworkFrame.union(app.visibleArtworkFrame.offsetBy(dx:119,dy:112))
                    XCTAssertEqual(tile.visibleArtworkFrame,union,"The card must align with the outer edges of four neighboring app bodies")
                    XCTAssertEqual(tile.folderCornerReferenceSize,app.visibleArtworkFrame.width*1.1,accuracy:0.00001)
                    let first = tile.previewFrame(0), last = tile.previewFrame(size.rawValue*size.rawValue-1)
                    XCTAssertEqual(first.minX-tile.visibleArtworkFrame.minX,tile.visibleArtworkFrame.maxX-last.maxX,accuracy:0.00001)
                    XCTAssertEqual(first.minY-tile.visibleArtworkFrame.minY,tile.visibleArtworkFrame.maxY-last.maxY,accuracy:0.00001)
                }
                tile.configure(.init(id:"app",name:"App",detail:"",folder:false,available:true),canvas:canvas)
                XCTAssertTrue(tile.folderShadow.isHidden,"Reused app cells must not acquire a second shadow")
                tile.removeFromSuperview()
            }
        }
    }
}
