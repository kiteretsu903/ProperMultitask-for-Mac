import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfModernMotionTests: XCTestCase {
    @MainActor func fixture() -> (NSPanel,ShelfCanvas) {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas
        canvas.project((0..<80).map { ShelfTileContent(id:"a\($0)",name:"App \($0)",detail:"",folder:false,available:true,artwork:[artwork()]) },scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded(); canvas.collection.layoutSubtreeIfNeeded()
        return (panel,canvas)
    }
    func artwork() -> CGImage {
        let c = CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red:0.2,green:0.6,blue:1,alpha:1));c.fill(CGRect(x:8,y:8,width:48,height:48))
        c.setFillColor(CGColor(gray:1,alpha:1));c.fill(CGRect(x:17,y:38,width:10,height:10))
        return c.makeImage()!
    }
    @MainActor func testDragSnapshotKeepsAsymmetricArtworkUpright() throws {
        _ = NSApplication.shared
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:140))
        let source = artwork()
        tile.content = ShelfTileContent(id:"a",name:"A",detail:"",folder:false,available:true,artwork:[source])
        let snapshot = try XCTUnwrap(tile.snapshotArtwork())
        func whiteCenter(_ image:CGImage) throws -> CGPoint {
            let c = try XCTUnwrap(CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:128*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image,in:CGRect(x:0,y:0,width:128,height:128))
            let pixels = c.data!.assumingMemoryBound(to:UInt8.self)
            var xSum=0, ySum=0, count=0
            for y in 0..<128 { for x in 0..<128 {
                let k=(y*128+x)*4
                if pixels[k]>230 && pixels[k+1]>230 && pixels[k+2]>230 && pixels[k+3]>230 { xSum += x; ySum += y; count += 1 }
            } }
            XCTAssertGreaterThan(count,0)
            return CGPoint(x:Double(xSum)/Double(max(1,count)),y:Double(ySum)/Double(max(1,count)))
        }
        let expected = try whiteCenter(source), actual = try whiteCenter(snapshot)
        XCTAssertEqual(actual.x,expected.x,accuracy:3)
        XCTAssertEqual(actual.y,expected.y,accuracy:3,"The asymmetric marker must keep its vertical orientation during lift")
    }
    @MainActor func testLiftFollowsPointerWithoutLagAndReturnsThroughNativeEnd() async throws {
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil);panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        canvas.dragGrabOffset = NSPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY)
        let start = canvas.convert(canvas.dragGrabOffset!,from:tile)
        canvas.startLift(tile:tile,point:start)
        XCTAssertEqual(tile.alphaValue,0);XCTAssertEqual(canvas.dragLiftID,"a0")
        XCTAssertNotNil(canvas.liftLayer.animation(forKey:"shelf-shadowOpacity"))
        let moved = NSPoint(x:550,y:240)
        canvas.moveLift(to:moved)
        XCTAssertEqual(canvas.liftLayer.position,moved)
        XCTAssertNil(canvas.liftLayer.animation(forKey:"shelf-position"),"Pointer following has no interpolation lag")
        canvas.dragValid = { _,_ in true }
        let source = canvas.nativeDragSource(id:"a0",nonce:UUID())
        canvas.endDrag = {
            var reordered = canvas.items
            reordered.swapAt(0,1)
            canvas.project(reordered,scope:nil,title:"",searching:false,selection:nil)
        }
        source.finished()
        let landedTile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:1,section:0))?.view as? ShelfTile)
        XCTAssertEqual(landedTile.content?.id,"a0")
        XCTAssertNil(landedTile.layer?.animation(forKey:"shelf-transform"),"The hidden source must not run a second reflow under the lift")
        XCTAssertTrue(CATransform3DIsIdentity(landedTile.layer!.transform))
        let neighbor = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        let reflow = try XCTUnwrap(neighbor.layer?.animation(forKey:"shelf-transform"))
        XCTAssertEqual(reflow.duration,ShelfInteractionMotion.reduced ? 0.10 : 0.44,accuracy:0.001)
        XCTAssertNotNil(canvas.liftLayer.animation(forKey:"shelf-position"))
        XCTAssertEqual(canvas.dragLiftID,"a0","Real icon stays concealed until its lifted layer lands")
        try await Task.sleep(nanoseconds:320_000_000)
        XCTAssertNil(canvas.dragLiftID);XCTAssertNil(canvas.liftLayer.superlayer)
        XCTAssertTrue(canvas.collection.visibleItems().allSatisfy{$0.view.alphaValue == 1})
        XCTAssertNil(landedTile.layer?.animation(forKey:"shelf-caption"),"The actual icon must be fully visible in the same frame the lift disappears")
        XCTAssertEqual(landedTile.visual.root.opacity,1)
        XCTAssertNil(landedTile.layer?.animation(forKey:"shelf-transform"))
    }
    @MainActor func testImmediateLiftHandoffHasNoOpacityGap() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        canvas.startLift(tile:tile,point:NSPoint(x:80,y:120))
        XCTAssertNotNil(tile.layer?.animation(forKey:"shelf-caption"))
        canvas.finishLiftImmediately()
        XCTAssertNil(canvas.liftLayer.superlayer)
        XCTAssertEqual(tile.alphaValue,1)
        XCTAssertEqual(tile.visual.root.opacity,1)
        XCTAssertNil(tile.layer?.animation(forKey:"shelf-caption"),"Interrupting a lift must also remove the outgoing fade")
    }
    @MainActor func testOneHundredInterruptedPreviewsNeverDuplicateOrDimNeighbors() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let identities = canvas.items.map(\.id)
        for n in 0..<100 {
            let target = 1+n%31
            let rect = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:target,section:0))).frame
            XCTAssertEqual(canvas.updateSpatialDrop(0,point:NSPoint(x:rect.midX,y:rect.midY)),.move)
            XCTAssertEqual(canvas.items.map(\.id),identities)
            XCTAssertTrue(canvas.collection.visibleItems().allSatisfy{$0.view.alphaValue == 1})
            if n%3 == 0 { canvas.clearDrop() }
        }
        canvas.clearDrop()
        XCTAssertTrue(canvas.collection.visibleItems().allSatisfy{CATransform3DIsIdentity($0.view.layer!.transform)})
    }
    @MainActor func testFolderCandidateUsesAnimatedPlateAndPreservesCaption() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:1,section:0))?.view as? ShelfTile)
        let point = canvas.collection.convert(NSPoint(x:tile.visibleArtworkFrame.midX,y:tile.visibleArtworkFrame.midY),from:tile)
        _ = canvas.updateDrop(source:"a0",point:point,time:1)
        XCTAssertEqual(tile.visual.plate.opacity,1)
        _ = canvas.updateDrop(source:"a0",point:point,time:1.6)
        XCTAssertEqual(tile.visual.plate.opacity,1)
        XCTAssertNotNil(tile.visual.plate.animation(forKey:"shelf-opacity"))
        XCTAssertEqual(tile.content?.name,"App 1")
        _ = canvas.updateDrop(source:"a0",point:NSPoint(x:-100,y:-100),time:1.7)
        XCTAssertEqual(tile.visual.plate.opacity,0)
        XCTAssertNotNil(tile.visual.plate.animation(forKey:"shelf-opacity"))
        XCTAssertTrue(CATransform3DIsIdentity(tile.visual.icons[0].transform))
    }
    @MainActor func testInvalidatedNativeSessionRemovesLiftAndRestoresIcons() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        canvas.startLift(tile:tile,point:NSPoint(x:80,y:120))
        canvas.dragValid = { _,_ in false }
        canvas.nativeDragSource(id:"a0",nonce:UUID()).finished()
        XCTAssertNil(canvas.dragLiftID);XCTAssertNil(canvas.liftLayer.superlayer)
        XCTAssertTrue(canvas.collection.visibleItems().allSatisfy{$0.view.alphaValue == 1})
    }
    @MainActor func testSmallDisplacementNeverBecomesTailInsertion() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let rect = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:0,section:0))).frame
        var commits = 0
        canvas.commitSpatialDrop = { _,_,_,_ in commits += 1; return true }
        for delta in [NSPoint(x:8,y:0),NSPoint(x:-8,y:0),NSPoint(x:0,y:8),NSPoint(x:0,y:-8)] {
            canvas.clearDrop()
            let point = NSPoint(x:rect.midX+delta.x,y:rect.midY+delta.y)
            _ = canvas.updateDrop(source:"a0",point:point,time:1)
            _ = canvas.updateDrop(source:"a0",point:point,time:1.5)
            XCTAssertFalse(canvas.commitPreparedDrop(source:"a0"))
        }
        XCTAssertEqual(commits,0)
    }
    @MainActor func testRealRootCellsSurviveFolderCloseWithoutRecreation() async throws {
        let (panel,canvas) = fixture();defer { panel.orderOut(nil);panel.contentView = nil }
        let rootItems = canvas.items, root = canvas.collection, rootScroll = canvas.scroll
        let cell = try XCTUnwrap(root.item(at:IndexPath(item:0,section:0)))
        canvas.project(Array(rootItems.prefix(8)),scope:"folder:f",title:"F",searching:false,selection:nil)
        XCTAssertTrue(rootScroll.superview === canvas.rootBackdrop)
        XCTAssertFalse(canvas.collection === root)
        canvas.animateScopeChange()
        try await Task.sleep(nanoseconds:450_000_000)
        canvas.animateFolderClose { canvas.project(rootItems,scope:nil,title:"",searching:false,selection:nil) }
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds:16_000_000)
            XCTAssertTrue(rootScroll.superview === canvas.rootBackdrop)
            XCTAssertTrue(root.item(at:IndexPath(item:0,section:0)) === cell)
        }
        XCTAssertTrue(canvas.collection === root);XCTAssertTrue(canvas.scroll === rootScroll)
        XCTAssertFalse(canvas.rootBackdrop.isHidden);XCTAssertEqual(canvas.rootBackdrop.alphaValue,1)
    }
    @MainActor func testSearchInsideFolderDoesNotRevealRetainedRootBehindResults() {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let roots = canvas.items
        canvas.project(Array(roots.prefix(8)),scope:"folder:f",title:"F",searching:false,selection:nil)
        canvas.project(Array(roots.suffix(3)),scope:"folder:f",title:"F",searching:true,selection:nil)
        XCTAssertTrue(canvas.rootBackdrop.isHidden)
        XCTAssertFalse(canvas.scroll.isHidden)
        canvas.project(roots,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertFalse(canvas.rootBackdrop.isHidden)
    }
    @MainActor func testDragArtworkSurvivesScopeReplacementAndEveryLandingFrame() async throws {
        let (panel,canvas) = fixture();defer { panel.orderOut(nil);panel.contentView = nil }
        panel.orderFrontRegardless()
        let roots = canvas.items
        let child = ShelfTileContent(id:"child",name:"Child",detail:"",folder:false,available:true,artwork:[artwork()])
        canvas.project([child],scope:"folder:f",title:"F",searching:false,selection:nil)
        canvas.draggingProjection = true
        let tile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        canvas.startLift(tile:tile,point:NSPoint(x:500,y:350))
        let image = canvas.liftLayer.contents as AnyObject?
        canvas.project(roots,scope:nil,title:"",searching:false,selection:nil)
        canvas.moveLift(to:NSPoint(x:700,y:420))
        XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
        XCTAssertTrue(canvas.liftLayer.contents as AnyObject? === image)
        canvas.dragValid = { _,_ in true }
        canvas.endDrag = {
            canvas.draggingProjection = false
            canvas.project([child]+roots,scope:nil,title:"",searching:false,selection:nil)
        }
        canvas.nativeDragSource(id:"child",nonce:UUID()).finished()
        var movingFrames = 0, landedFrames = 0
        var positions: [CGPoint] = []
        for _ in 0..<35 {
            try await Task.sleep(nanoseconds:16_000_000)
            if canvas.dragLiftID != nil {
                movingFrames += 1
                XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
                XCTAssertTrue(canvas.liftOverlay.superview === canvas)
                XCTAssertFalse(canvas.liftOverlay.isHidden)
                XCTAssertEqual(canvas.liftLayer.presentation()?.opacity ?? canvas.liftLayer.opacity,1)
                XCTAssertNotNil(canvas.liftLayer.contents)
                if let presentation = canvas.liftLayer.presentation() { positions.append(presentation.position) }
            } else {
                landedFrames += 1
                let target = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
                XCTAssertEqual(target.content?.id,"child")
                XCTAssertEqual(target.layer?.presentation()?.opacity ?? Float(target.alphaValue),1)
                XCTAssertEqual(target.visual.root.opacity,1)
                XCTAssertNil(target.layer?.animation(forKey:"shelf-caption"))
            }
        }
        XCTAssertGreaterThan(movingFrames,3);XCTAssertGreaterThan(landedFrames,3)
        XCTAssertGreaterThan(Set(positions.map { Int($0.x) }).count,3,"The released artwork must travel continuously, not disappear and reappear")
    }

}
