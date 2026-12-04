import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor final class ShelfWideFolderTests: XCTestCase {
    func testWidePreviewKeepsNineGridIconSizeRhythmAndOuterInsets() {
        _ = NSApplication.shared
        for category in [false,true] {
            func tile(_ size:ShelfFolderSize) -> ShelfTile {
                let value = ShelfTile(frame:CGRect(x:0,y:0,width:CGFloat(size.footprint.columns)*100,height:CGFloat(size.footprint.rows)*110))
                value.content = .init(id:"folder",name:"Folder",detail:"",folder:true,available:true,size:size,category:category)
                return value
            }
            let nine = tile(.nine), wide = tile(.eighteen)
            XCTAssertEqual(wide.folderCornerReferenceSize,nine.folderCornerReferenceSize,accuracy:0.00001)
            for row in 0..<3 { for column in 0..<6 {
                let actual = wide.previewFrame(row*6+column), reference = nine.previewFrame(row*3)
                XCTAssertEqual(actual.size,reference.size)
                XCTAssertEqual(actual.minY,reference.minY,accuracy:0.00001)
                XCTAssertTrue(wide.artworkFrame.contains(actual))
            } }
            XCTAssertEqual(wide.previewFrame(0).minX-wide.artworkFrame.minX,nine.previewFrame(0).minX-nine.artworkFrame.minX,accuracy:0.00001)
            XCTAssertEqual(wide.artworkFrame.maxX-wide.previewFrame(5).maxX,nine.artworkFrame.maxX-nine.previewFrame(2).maxX,accuracy:0.00001)
            XCTAssertGreaterThan(wide.previewFrame(1).minX-wide.previewFrame(0).maxX,0)
        }
    }
    func testEighteenGridDirectTargetsAndMoreEntranceUseTheSharedCapacity() {
        _ = NSApplication.shared
        for category in [false,true] { for members in [17,18,19,40] {
            let ids = (0..<min(21,members)).map { "app:\($0)" }
            let tile = ShelfTile(frame:CGRect(x:0,y:0,width:400,height:220))
            tile.content = .init(id:"folder",name:"Folder",detail:"",folder:true,available:true,size:.eighteen,previewIDs:ids,category:category)
            let direct = category && members <= 18 ? members : 17
            XCTAssertEqual(tile.content?.directPreviewCount,direct)
            for index in 0..<direct {
                let frame = tile.previewFrame(index)
                XCTAssertEqual(tile.target(at:CGPoint(x:frame.midX,y:frame.midY)),ids[index])
            }
            let last = tile.previewFrame(17)
            XCTAssertEqual(tile.target(at:CGPoint(x:last.midX,y:last.midY)),category && members == 18 ? ids[17] : "folder")
            XCTAssertTrue((0..<4).allSatisfy { last.insetBy(dx:-0.00001,dy:-0.00001).contains(tile.entrancePreviewFrame($0)) })
        } }
    }
    func testDragLiftReturnsToLateDirectPreviewSlotsIncludingTheLastCategorySlot() throws {
        _ = NSApplication.shared
        for (category,index) in [(false,16),(true,17)] {
            let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
            if category { canvas.configureBrowse(mode:.categories,size:.eighteen,alphabet:false) }
            let ids = (0..<18).map { "app:\($0)" }, id = "app:\(index)"
            let source = ShelfTile(frame:CGRect(x:20,y:200,width:100,height:110))
            source.configure(.init(id:id,name:"App",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]),canvas:canvas)
            canvas.addSubview(source)
            let origin = canvas.convert(CGPoint(x:source.artworkFrame.midX,y:source.artworkFrame.midY),from:source)
            canvas.startLift(tile:source,point:origin)
            defer { canvas.finishLiftImmediately() }
            XCTAssertEqual(canvas.dragLiftID,id)
            canvas.project([.init(id:"folder:wide",name:"Wide",detail:"",folder:true,available:true,size:.eighteen,previewIDs:ids,category:category)],scope:nil,title:"",searching:false,selection:nil)
            canvas.dragValid = { _,_ in true }
            let nativeSource = canvas.nativeDragSource(id:id,nonce:UUID())
            nativeSource.finished()
            let frame = try XCTUnwrap(canvas.pageLayout.geometry.frame(at:0))
            let tile = ShelfTile(frame:frame); tile.content = canvas.items[0]
            let preview = tile.previewFrame(index).offsetBy(dx:frame.minX,dy:frame.minY)
            let expected = canvas.convert(CGPoint(x:preview.midX,y:preview.midY),from:canvas.content)
            XCTAssertEqual(canvas.liftLayer.position.x,expected.x,accuracy:0.00001)
            XCTAssertEqual(canvas.liftLayer.position.y,expected.y,accuracy:0.00001)
        }
    }

}
