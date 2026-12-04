import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfLetterIndexTests: XCTestCase {
    @MainActor func testFeedbackUsesContinuousCornersAndSwitchesNativeMaterialWhileHeld() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
        canvas.project(["A","P","Z"].flatMap { letter in
            [ShelfTileContent(id:"section:"+letter,name:letter,detail:"",folder:false,available:true,presentation:.letterHeader),
             ShelfTileContent(id:letter,name:letter,detail:"",folder:false,available:true,presentation:.list)]
        },scope:nil,title:"",searching:false,selection:nil)
        let rail = canvas.letterIndex
        rail.frame = NSRect(x:0,y:0,width:26,height:513)
        rail.isHidden = false; rail.configure(available:["A","P","Z"]); rail.layout()
        rail.beginScrubbing(at:NSPoint(x:13,y:rail.frame(for:rail.letters[15]).midY))
        XCTAssertEqual(rail.currentLetter,"P")
        XCTAssertEqual(rail.bubble.cornerCurve,.continuous)
        XCTAssertEqual(rail.marker.cornerCurve,.continuous)
        XCTAssertEqual(rail.bubble.opacity,1)
        XCTAssertFalse(rail.bubbleSurface.backdropVisible)
        XCTAssertFalse(rail.bubbleSurface.usesLiquidGlass)
        XCTAssertFalse(rail.clipsToBounds,"Feedback extends left of the narrow index rail")
        let originalFrame = rail.bubbleSurface.frame
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        if #available(macOS 26.0, *) {
            XCTAssertTrue(rail.bubbleSurface.usesLiquidGlass)
            XCTAssertTrue(rail.markerSurface.usesLiquidGlass)
            XCTAssertTrue(rail.bubbleSurface.backdropVisible)
            XCTAssertEqual(rail.bubbleSurface.tintColor.alphaComponent,0)
            XCTAssertEqual(rail.markerSurface.tintColor.alphaComponent,0)
        }
        XCTAssertEqual(rail.bubble.opacity,1)
        XCTAssertEqual(rail.currentLetter,"P")
        XCTAssertTrue(rail.scrubbing)
        rail.continueScrubbing(at:NSPoint(x:13,y:rail.frame(for:rail.letters[25]).midY))
        XCTAssertEqual(rail.currentLetter,"Z")
        canvas.style(.init(renderingMode:.normal),appearance:.light)
        XCTAssertFalse(rail.bubbleSurface.usesLiquidGlass)
        XCTAssertFalse(rail.markerSurface.usesLiquidGlass)
        XCTAssertFalse(rail.bubbleSurface.backdropVisible)
        XCTAssertGreaterThan(rail.bubbleSurface.tintColor.alphaComponent,0)
        XCTAssertEqual(rail.bubbleSurface.frame.size,originalFrame.size)
        rail.endScrubbing(animated:false)
        XCTAssertEqual(rail.bubble.opacity,0)
    }

    @MainActor func testCompactTailTracksBottomAndKeepsExplicitIndexTargetsUntilScrolling() throws {
        _ = NSApplication.shared
        for mode: SurfaceRenderingMode in [.normal,.liquidGlass] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
            canvas.style(.init(renderingMode:mode),appearance:.dark)
            canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
            let values = ["A","W","X","Y","Z","#"].flatMap { letter -> [ShelfTileContent] in
                [ShelfTileContent(id:"section:"+letter,name:letter,detail:"",folder:false,available:true,presentation:.letterHeader)] +
                (0..<(letter == "A" ? 40 : 2)).map { ShelfTileContent(id:letter+String($0),name:letter+String($0),detail:"",folder:false,available:true,presentation:.list) }
            }
            canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
            canvas.layoutSubtreeIfNeeded()
            let originalHeight = canvas.content.bounds.height
            canvas.restoreListScroll(.greatestFiniteMagnitude)
            let bottom = canvas.listScrollY
            XCTAssertGreaterThan(bottom,0)
            XCTAssertNotEqual(canvas.items[try XCTUnwrap(canvas.pageLayout.geometry.listHeader(at:bottom))].name,"#","Fixture must have multiple short sections visible at the bottom")
            XCTAssertEqual(canvas.letterIndex.currentLetter,"#")
            for letter in ["X","Y","Z","#"] {
                canvas.scrollToListItem("section:"+letter,animated:true)
                XCTAssertEqual(canvas.listScrollY,bottom,accuracy:1)
                for _ in 0..<3 { canvas.verticalScrolled() }
                XCTAssertEqual(canvas.letterIndex.currentLetter,letter,"Clamped offsets must not overwrite the chosen letter")
            }
            let rail = canvas.letterIndex
            rail.beginScrubbing(at:NSPoint(x:13,y:rail.frame(for:rail.letters[23]).midY))
            rail.continueScrubbing(at:NSPoint(x:13,y:rail.frame(for:rail.letters[25]).midY))
            rail.endScrubbing(animated:false)
            canvas.verticalScrolled()
            XCTAssertEqual(rail.currentLetter,"Z")
            canvas.beginListScrolling(); canvas.verticalScrolled()
            XCTAssertEqual(rail.currentLetter,"#","Even a wheel event at the lower boundary hands control back to the list")
            canvas.restoreListScroll(0)
            XCTAssertEqual(rail.currentLetter,"A")
            XCTAssertEqual(canvas.content.bounds.height,originalHeight,"Do not add bottom whitespace")
            canvas.scrollToListItem("section:Y")
            canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)
            canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
            canvas.verticalScrolled()
            XCTAssertEqual(rail.currentLetter,"#","A previous index target must not survive leaving List")
            let short = ["A","Z"].flatMap { letter in
                [ShelfTileContent(id:"section:"+letter,name:letter,detail:"",folder:false,available:true,presentation:.letterHeader),
                 ShelfTileContent(id:letter,name:letter,detail:"",folder:false,available:true,presentation:.list)]
            }
            canvas.project(short,scope:nil,title:"",searching:false,selection:nil)
            canvas.restoreListScroll(0)
            XCTAssertEqual(rail.currentLetter,"A","A short list's top is not its bottom")
            canvas.scrollToListItem("section:Z"); canvas.verticalScrolled()
            XCTAssertEqual(rail.currentLetter,"Z")
            canvas.beginListScrolling(); canvas.verticalScrolled()
            XCTAssertEqual(rail.currentLetter,"A")
        }
    }


    @MainActor func testHeldDragUsesTheWholeRailAndOnlyChangesSectionOnce() throws {
        _ = NSApplication.shared
        let rail = ShelfLetterIndex(frame:NSRect(x:30,y:30,width:26,height:513))
        rail.configure(available:["A","C","M","Z","#"]); rail.layout()
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:200,height:600),styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView?.addSubview(rail); panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        var visited:[String] = []; rail.jump = { visited.append($0) }
        func event(_ type:NSEvent.EventType, _ letter:String, _ x:CGFloat = 13) -> NSEvent {
            let frame = rail.frame(for:letter)
            let point = rail.convert(NSPoint(x:x,y:frame.midY),to:nil)
            return NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        let source = rail
        let a = rail.convert(NSPoint(x:13,y:rail.frame(for:"A").midY),to:nil)
        XCTAssertTrue(panel.contentView?.hitTest(a) === rail,"One public adapter must retain the whole held pointer gesture")
        source.mouseDown(with:event(.leftMouseDown,"B"))
        source.mouseUp(with:event(.leftMouseUp,"B"))
        XCTAssertTrue(visited.isEmpty,"Disabled section presses must not choose a nearby section")
        source.mouseDown(with:event(.leftMouseDown,"A"))
        XCTAssertTrue(rail.scrubbing); XCTAssertEqual(rail.bubble.opacity,1)
        for _ in 0..<8 { source.mouseDragged(with:event(.leftMouseDragged,"M",-20)) }
        source.mouseDragged(with:event(.leftMouseDragged,"Z"))
        source.mouseDragged(with:event(.leftMouseDragged,"#"))
        source.mouseDragged(with:event(.leftMouseDragged,"A"))
        XCTAssertEqual(visited,["A","M","Z","#","A"])
        source.mouseUp(with:event(.leftMouseUp,"A",-80))
        XCTAssertFalse(rail.scrubbing); XCTAssertEqual(rail.bubble.opacity,0)
        source.mouseDown(with:event(.leftMouseDown,"A")); source.mouseUp(with:event(.leftMouseUp,"A"))
        XCTAssertEqual(visited.last,"A"); XCTAssertEqual(visited.count,6,"A new press must still work on the same letter")
        XCTAssertEqual(rail.letter(at:NSPoint(x:13,y:-100)),"A")
        XCTAssertEqual(rail.letter(at:NSPoint(x:13,y:1000)),"#")
        XCTAssertFalse(rail.available.contains("B"))
        source.mouseDown(with:event(.leftMouseDown,"A"))
        rail.configure(available:[])
        XCTAssertFalse(rail.scrubbing); XCTAssertEqual(rail.bubble.opacity,0)
        XCTAssertNil(rail.letter(at:.zero))
        let count = visited.count
        rail.choose("A")
        XCTAssertEqual(visited.count,count,"Queued AX activation cannot reopen a removed section")
    }
    @MainActor func testIndexJumpKeepsCollectionVirtualizedAndCancelsOnModeChange() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        let values = ["A","M","Z","#"].flatMap { letter -> [ShelfTileContent] in
            [ShelfTileContent(id:"section:"+letter,name:letter,detail:"",folder:false,available:true,presentation:.letterHeader)] +
            (0..<30).map { ShelfTileContent(id:letter+String($0),name:letter+String($0),detail:"",folder:false,available:true,presentation:.list) }
        }
        canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
        canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
        let collection = canvas.content
        XCTAssertFalse(canvas.letterIndex.isHidden); XCTAssertTrue(canvas.letterButton.isHidden)
        XCTAssertEqual(canvas.letterIndex.available,["A","M","Z","#"])
        XCTAssertTrue(canvas.bounds.contains(canvas.letterIndex.frame))
        let rail = canvas.letterIndex
        rail.beginScrubbing(at:NSPoint(x:13,y:rail.frame(for:rail.letters[0]).midY))
        let target = rail.frame(for:"M").midY
        rail.continueScrubbing(at:NSPoint(x:13,y:target))
        XCTAssertEqual(canvas.listScrollY,canvas.pageLayout.frame(at:31)!.minY,accuracy:1)
        XCTAssertEqual(rail.currentLetter,"M")
        XCTAssertTrue(canvas.content === collection)
        XCTAssertLessThan(canvas.pageLayout.indices(in:canvas.scroll.documentVisibleRect).count,36)
        if !ShelfInteractionMotion.reduced {
            let motion = try XCTUnwrap(collection.layer?.animation(forKey:"shelf-letter-jump") as? CABasicAnimation)
            XCTAssertEqual(motion.duration,0.16)
            XCTAssertLessThanOrEqual(abs((motion.fromValue as? NSNumber)?.doubleValue ?? 99),18)
        }
        canvas.restoreListScroll(500)
        XCTAssertNil(collection.layer?.animation(forKey:"shelf-letter-jump"))
        canvas.setEditingApps(true)
        XCTAssertTrue(rail.isHidden); XCTAssertFalse(rail.scrubbing); XCTAssertEqual(rail.bubble.opacity,0)
        canvas.setEditingApps(false)
        XCTAssertFalse(rail.isHidden)
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project([],scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(rail.isHidden); XCTAssertTrue(rail.available.isEmpty)
    }
    @MainActor func testTapLingersAndNewGestureCancelsPreviousHide() async throws {
        _ = NSApplication.shared
        let rail = ShelfLetterIndex(frame:NSRect(x:0,y:0,width:26,height:513))
        rail.configure(available:["A","Z"]); rail.layout()
        rail.beginScrubbing(at:.zero); rail.endScrubbing()
        XCTAssertEqual(rail.bubble.opacity,1)
        try await Task.sleep(nanoseconds:350_000_000)
        rail.beginScrubbing(at:NSPoint(x:13,y:500)); rail.endScrubbing()
        try await Task.sleep(nanoseconds:350_000_000)
        XCTAssertEqual(rail.bubble.opacity,1,"The earlier tap must not hide the new feedback")
        XCTAssertEqual(rail.currentLetter,"Z")
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertEqual(rail.bubble.opacity,0)
        rail.beginScrubbing(at:.zero); rail.endScrubbing()
        rail.endScrubbing(animated:false)
        XCTAssertEqual(rail.bubble.opacity,0,"Closing the panel cancels lingering immediately")
        rail.beginScrubbing(at:.zero)
        try await Task.sleep(nanoseconds:650_000_000)
        XCTAssertEqual(rail.bubble.opacity,1,"A cancelled timer must not hide a held gesture")
        rail.configure(available:[])
        XCTAssertEqual(rail.bubble.opacity,0)
    }
    @MainActor func testResponsiveRowsKeepSectionsAndKeyboardOrder() throws {
        let layout = ShelfPageLayout()
        layout.geometry.verticalList = true; layout.geometry.width = 1000; layout.geometry.height = 500
        layout.geometry.count = 8; layout.geometry.listHeaders = [0,4]
        func frame(_ index:Int) -> NSRect { layout.frame(at:index)! }
        XCTAssertEqual(layout.geometry.listColumns,2)
        XCTAssertEqual(frame(1).minY,frame(2).minY)
        XCTAssertLessThan(frame(1).maxX,frame(2).minX)
        XCTAssertEqual(frame(3).minX,frame(1).minX)
        XCTAssertGreaterThan(frame(4).minY,frame(3).maxY)
        XCTAssertEqual(frame(0).width,layout.geometry.listBodyWidth)
        XCTAssertEqual(layout.geometry.listHeader(at:frame(5).minY),4)
        XCTAssertEqual(layout.geometry.neighbor(of:1,key:124),2)
        XCTAssertEqual(layout.geometry.neighbor(of:1,key:125),3)
        layout.geometry.height = 0
        let wideHeight = layout.geometry.contentSize.height
        layout.geometry.width = 700
        XCTAssertEqual(layout.geometry.listColumns,1)
        XCTAssertGreaterThan(frame(2).minY,frame(1).minY)
        XCTAssertEqual(frame(2).minX,frame(1).minX)
        layout.geometry.height = 0
        XCTAssertGreaterThan(layout.geometry.contentSize.height,wideHeight)
        layout.geometry.listHeaders = [0,5]
        XCTAssertEqual(frame(5).height,34,"Header metadata invalidates the cached packing")
        layout.geometry.count = 0
        XCTAssertEqual(layout.geometry.contentSize.height,0)
    }

}
