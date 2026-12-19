import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor func waitForFolder(_ canvas:ShelfCanvas) async throws {
    let deadline = CACurrentMediaTime()+2
    while canvas.contentMotionActive && CACurrentMediaTime() < deadline { try await Task.sleep(for:.milliseconds(10)) }
    XCTAssertFalse(canvas.contentMotionActive)
}

final class ShelfDragInfoStub: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    var draggingLocation: NSPoint
    @MainActor init(id: String, nonce: UUID, location: NSPoint) {
        let board = NSPasteboard(name:.init("shelf.browse.drag.\(UUID().uuidString)"))
        board.clearContents()
        board.setString(id,forType:ShelfCanvas.dragType)
        board.setString(nonce.uuidString,forType:ShelfCanvas.nonceType)
        pasteboard = board; draggingLocation = location
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    var draggingFormation: NSDraggingFormation { get { .default } set {} }
    var animatesToDestination: Bool { get { false } set {} }
    var numberOfValidItemsForDrop: Int { get { 1 } set {} }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey:Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

final class ShelfBrowseTests: XCTestCase {
    @MainActor func testLargeFolderOutlineTracksCornerPreviews() {
        for size in ShelfFolderSize.allCases where size != .small {
            for category in [false,true] {
                let item = ShelfTileContent(id:"folder:sample",name:"",detail:"",folder:true,available:true,size:size,category:category)
                let tile = ShelfTileGeometry(content:item,bounds:CGRect(x:0,y:0,width:228*size.squareColumnSpan,height:198))
                let art = tile.artworkFrame
                let first = tile.previewFrame(0), last = tile.previewFrame(size.previewCapacity-1)
                let margin = first.minX-art.minX
                XCTAssertGreaterThan(margin,0)
                XCTAssertEqual(first.minY-art.minY,margin,accuracy:0.001)
                XCTAssertEqual(art.maxX-last.maxX,margin,accuracy:0.001)
                XCTAssertEqual(art.maxY-last.maxY,margin,accuracy:0.001)
                let outer = tile.folderContour.path(in:art)
                let icon = TemplateCapsule.path(in:first)
                let border = icon.copy(strokingWithWidth:margin*2,lineCap:.round,lineJoin:.round,miterLimit:1)
                for x in stride(from:art.minX+0.5,to:first.midX,by:1) {
                    for y in stride(from:art.minY+0.5,to:first.midY,by:1) {
                        let point = CGPoint(x:x,y:y)
                        XCTAssertEqual(outer.contains(point),icon.contains(point) || border.contains(point))
                    }
                }
            }
        }
    }

    @MainActor func testFolderMatchesHomeIconSizeAndScrollsVertically() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let sampleApp = ShelfTileContent(id:"app:home",name:"Home App",detail:"",folder:false,available:true)
        canvas.project([sampleApp],scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        let homeTile = try XCTUnwrap(canvas.content.tile(at:0))
        let homeArt = homeTile.artworkFrame.size

        let sparseApps = (0..<2).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        canvas.project(sparseApps,scope:"folder:sparse",title:"Games",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        let sparseFirst = try XCTUnwrap(canvas.content.tile(at:0))
        let sparseSecond = try XCTUnwrap(canvas.content.tile(at:1))
        XCTAssertEqual(sparseFirst.artworkFrame.width,homeArt.width,accuracy:0.1)
        XCTAssertEqual(sparseFirst.artworkFrame.height,homeArt.height,accuracy:0.1)
        let sparseBounds = canvas.convert(sparseFirst.artworkFrame,from:sparseFirst)
            .union(canvas.convert(sparseSecond.artworkFrame,from:sparseSecond))
        XCTAssertGreaterThan(sparseBounds.minX,canvas.bounds.width*0.25)
        XCTAssertLessThan(sparseBounds.maxX,canvas.bounds.width*0.75)
        XCTAssertEqual(canvas.scroll.bounds.height,canvas.pageLayout.geometry.rowHeight,accuracy:0.5)
        XCTAssertLessThan(canvas.heading.frame.maxY,canvas.scroll.frame.minY)
        XCTAssertTrue(canvas.pageIndicators.isHidden)

        // Spring-loaded sparse folder waits for pointer entry before dismissing on exit,
        // including after content.draggingExited clears drop feedback on handoff.
        let nonce = UUID()
        var backedOut = 0
        canvas.dragValid = { id, token in id == "app:incoming" && token == nonce }
        canvas.dragBackAction = { backedOut += 1 }
        let outside = NSPoint(x:max(1,canvas.folderFrame.minX/2),y:canvas.folderFrame.midY)
        let inside = NSPoint(x:canvas.folderFrame.midX,y:canvas.folderFrame.midY)
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:outside))
        XCTAssertEqual(backedOut,0)
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:inside))
        XCTAssertEqual(backedOut,0)
        canvas.dragExited(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:outside))
        XCTAssertEqual(backedOut,0)
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:outside))
        XCTAssertEqual(backedOut,1)
        canvas.clearDrop()

        // Incoming drag into a 3-app folder reserves a fourth slot and shifts tile 2 right.
        let incoming = ShelfTileContent(id:"app:incoming",name:"Incoming",detail:"",folder:false,available:true)
        canvas.project([incoming],scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        let incomingTile = try XCTUnwrap(canvas.content.tile(at:0))
        let threeApps = (0..<3).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        let dragSource = canvas.nativeDragSource(id:"app:incoming",nonce:nonce)
        canvas.draggingProjection = true
        canvas.startLift(tile:incomingTile,point:NSPoint(x:incomingTile.frame.midX,y:incomingTile.frame.midY))
        canvas.project(threeApps,scope:"folder:three",title:"Media",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.pageLayout.geometry.columns,4)
        let tileTwo = try XCTUnwrap(canvas.content.tile(at:2))
        let originalMaxX = tileTwo.frame.maxX
        let insertFrame = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        _ = canvas.updateDrop(source:"app:incoming",point:NSPoint(x:insertFrame.minX+2,y:insertFrame.midY),time:10)
        _ = canvas.updateDrop(source:"app:incoming",point:NSPoint(x:insertFrame.minX+2,y:insertFrame.midY),time:10.25)
        XCTAssertEqual(canvas.pageLayout.geometry.pageCount,1)
        let tileTwoShift = tileTwo.layer?.transform.m41 ?? 0
        XCTAssertGreaterThan(tileTwo.frame.maxX+tileTwoShift,originalMaxX+10)
        XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { (tile: ShelfTile) in
            let transform = tile.layer?.transform ?? CATransform3DIdentity
            let shifted = tile.frame.offsetBy(dx:transform.m41,dy:transform.m42)
            return shifted.maxX <= canvas.content.bounds.width+0.5
        })

        // Incoming drag into a 40-app folder reserves row 6 in scrollable content extent.
        let fortyApps = (0..<40).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        canvas.project(fortyApps,scope:"folder:forty",title:"Many",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        let rowHeight = canvas.pageLayout.geometry.rowHeight
        XCTAssertEqual(canvas.content.bounds.height,rowHeight*6,accuracy:0.5)
        dragSource.finished()
        canvas.finishLiftImmediately()
        canvas.draggingProjection = false

        // Measure the real root list viewport bottom edge so folder overflow alignment tracks the panel inset.
        canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
        canvas.project([sampleApp],scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertFalse(canvas.folderPresented)
        let listMaxY = canvas.scroll.frame.maxY
        canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)

        // Overflowing folders flush to the bottom inner edge, peek the next row, hide page dots, and PageDown steps by full rows.
        let fullApps = (0..<88).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        canvas.project(fullApps,scope:"folder:full",title:"Productivity",searching:false,selection:"app:0")
        canvas.layoutSubtreeIfNeeded()
        let fullTile = try XCTUnwrap(canvas.content.tile(at:0))
        XCTAssertEqual(fullTile.artworkFrame.width,homeArt.width,accuracy:0.1)
        XCTAssertEqual(fullTile.artworkFrame.height,homeArt.height,accuracy:0.1)
        XCTAssertEqual(canvas.pageLayout.geometry.columns,8)
        XCTAssertEqual(canvas.pages,1)
        XCTAssertTrue(canvas.pageLayout.geometry.verticalGrid)
        XCTAssertTrue(canvas.pageIndicators.isHidden)
        XCTAssertEqual(canvas.scroll.frame.maxY,listMaxY,accuracy:0.5)
        let fullRowHeight = canvas.pageLayout.geometry.rowHeight
        let fullRows = canvas.pageLayout.geometry.rows
        let initialVisible = canvas.scroll.contentView.bounds
        let peekFrame = try XCTUnwrap(canvas.pageLayout.frame(at:fullRows*canvas.pageLayout.geometry.columns))
        XCTAssertLessThan(peekFrame.minY,initialVisible.maxY)
        XCTAssertGreaterThan(peekFrame.maxY,initialVisible.maxY)
        XCTAssertGreaterThan(canvas.content.bounds.height,canvas.scroll.bounds.height)
        XCTAssertLessThan(canvas.heading.frame.maxY,canvas.scroll.frame.minY)
        let pageDown = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:121))
        XCTAssertTrue(canvas.key(pageDown))
        let maxScroll = max(0,canvas.content.bounds.height-canvas.scroll.bounds.height)
        XCTAssertLessThan(canvas.listScrollY,maxScroll)
        XCTAssertEqual(canvas.listScrollY,CGFloat(fullRows)*fullRowHeight,accuracy:0.5)
        XCTAssertEqual(canvas.listScrollY,peekFrame.minY,accuracy:0.5)
        XCTAssertNotEqual(canvas.selected,"app:0")

        // Free-scrolling partway down before PageDown still snaps to the partially visible row without skipping it.
        canvas.scroll.contentView.scroll(to:NSPoint(x:0,y:20))
        canvas.scroll.reflectScrolledClipView(canvas.scroll.contentView)
        canvas.select("app:0")
        XCTAssertTrue(canvas.key(pageDown))
        XCTAssertEqual(canvas.listScrollY,peekFrame.minY,accuracy:0.5)
        XCTAssertEqual(canvas.selected,"app:40")

        // Dragging down past the bottom strip or out of the panel window dismisses an overflowing folder.
        let beforeBottomDrag = backedOut
        let insideFolder = canvas.convert(NSPoint(x:canvas.folderFrame.midX,y:canvas.folderFrame.midY),to:nil)
        let bottomStrip = canvas.convert(NSPoint(x:canvas.folderFrame.midX,y:canvas.bounds.height-2),to:nil)
        let belowWindow = canvas.convert(NSPoint(x:canvas.folderFrame.midX,y:canvas.bounds.height+10),to:nil)
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:insideFolder))
        XCTAssertEqual(backedOut,beforeBottomDrag)
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:bottomStrip))
        XCTAssertEqual(backedOut,beforeBottomDrag+1)
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:insideFolder))
        XCTAssertEqual(backedOut,beforeBottomDrag+1)
        canvas.content.draggingExited(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:belowWindow))
        XCTAssertEqual(backedOut,beforeBottomDrag+2)
        // A drag originating inside an open folder dismisses immediately even without a prior inside-folder callback.
        canvas.startLift(tile:fullTile,point:NSPoint(x:fullTile.frame.midX,y:fullTile.frame.midY))
        _ = canvas.draggingEntered(ShelfDragInfoStub(id:"app:incoming",nonce:nonce,location:bottomStrip))
        XCTAssertEqual(backedOut,beforeBottomDrag+3)
        canvas.finishLiftImmediately()
        canvas.clearDrop()

        // At row-aligned keyboard stops, the edge fade leaves the focused bottom row's caption fully opaque.
        let endKey = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:119))
        let pageUp = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:116))
        XCTAssertTrue(canvas.key(endKey))
        XCTAssertTrue(canvas.key(pageUp))
        let edgeMask = try XCTUnwrap(canvas.scroll.layer?.mask as? CAGradientLayer)
        let maskColors = try XCTUnwrap(edgeMask.colors as? [CGColor])
        XCTAssertEqual(maskColors.first?.alpha ?? 1,0,accuracy:0.001)
        XCTAssertEqual(maskColors.last?.alpha ?? 0,1,accuracy:0.001)

        // At 1000×600 with 48 apps, partially clipped rows stay excluded from PageUp focus and closing flights.
        window.setContentSize(NSSize(width:1000,height:600))
        window.layoutIfNeeded()
        canvas.project(Array(fullApps.prefix(48)),scope:"folder:short",title:"Compact",searching:false,selection:"app:0")
        canvas.needsLayout = true; canvas.layoutSubtreeIfNeeded()
        XCTAssertTrue(canvas.key(endKey))
        XCTAssertEqual(canvas.selected,"app:47")
        XCTAssertTrue(canvas.key(pageUp))
        XCTAssertNotEqual(canvas.selected,"app:47")
        let focusedIndex = try XCTUnwrap(canvas.items.firstIndex(where:{ $0.id == canvas.selected }))
        let focusedFrame = try XCTUnwrap(canvas.pageLayout.frame(at:focusedIndex))
        let topVisible = canvas.scroll.contentView.bounds
        XCTAssertGreaterThanOrEqual(focusedFrame.minY,topVisible.minY-0.5)
        XCTAssertLessThanOrEqual(focusedFrame.maxY,topVisible.maxY+0.5)
        XCTAssertTrue(canvas.key(endKey))
        let bottomVisible = canvas.scroll.contentView.bounds
        let clippedTopFrame = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        XCTAssertLessThan(clippedTopFrame.minY,bottomVisible.minY)
        let sourceItem = ShelfTileContent(id:"folder:short",name:"Compact",detail:"",folder:true,available:true,artwork:[ShelfTileContent.placeholder],size:.nine,previewIDs:["app:0","app:1","app:2","app:3"])
        let sourceTile = ShelfTile(frame:NSRect(x:0,y:0,width:144,height:144))
        sourceTile.configure(sourceItem,canvas:canvas)
        let morph = ShelfFolderMorph(tile:sourceTile,anchor:NSRect(x:100,y:100,width:64,height:64),canvas:canvas)
        morph.prepare(in:canvas,closing:true)
        defer { morph.restoreSource() }
        XCTAssertEqual(canvas.content.tile(at:0)?.inFolderFlight,false)
        let flyingTiles = canvas.content.preparedTiles.filter { $0.inFolderFlight }
        XCTAssertFalse(flyingTiles.isEmpty)
        for tile in flyingTiles {
            XCTAssertGreaterThanOrEqual(tile.frame.minY,bottomVisible.minY-0.5)
            XCTAssertLessThanOrEqual(tile.frame.maxY,bottomVisible.maxY+0.5)
        }
    }

    @MainActor func testFolderPreservesRootAndInputAcrossResizeCancellationAndClose() async throws {
        _ = NSApplication.shared
        let context = try XCTUnwrap(CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemBlue.cgColor); context.fill(CGRect(x:0,y:0,width:2,height:2))
        let decoded = try XCTUnwrap(context.makeImage())
        let cases: [(ShelfFolderSize,Bool)] = [(.nine,false),(.nine,true)]
        for (size,category) in cases {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
            let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false; window.contentView = canvas
            defer { window.contentView = nil; window.close() }
            canvas.style(.init())
            canvas.configureBrowse(mode:category ? .categories : .custom,size:size == .twentySeven ? .eighteen : size,alphabet:false)
            let folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,artwork:[ShelfTileContent.placeholder],size:size,previewIDs:["app:0"],category:category)
            let apps = (0..<20).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
            canvas.rootPositions = [folder.id:.init(page:1,column:0,row:0)]
            canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
            canvas.setOffset(1)
            let tile = try XCTUnwrap(canvas.content.tile(at:0))
            if !category { canvas.applyArtwork([0:[decoded]]) }
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            let root = canvas.content
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            canvas.animateScopeChange()
            if category { canvas.applyArtwork([0:[decoded]]) }
            XCTAssertTrue(tile.content?.artwork.first === decoded,"Retaining the root must preserve early and late artwork")
            window.layoutIfNeeded(); canvas.displayIfNeeded(); CATransaction.flush()
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { $0.content?.folder == false })
            try await waitForFolder(canvas)
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { !$0.inFolderFlight })
            XCTAssertEqual(canvas.content.alphaValue,1)
            XCTAssertFalse(canvas.content.isHidden)
            window.setContentSize(NSSize(width:760,height:600))
            window.layoutIfNeeded()
            canvas.needsLayout = true; canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(try XCTUnwrap(root.enclosingScrollView).contentView.bounds.minX,760,accuracy:0.01,"The retained root keeps its page across resize")
            let resizedTile = try XCTUnwrap(root.tile(at:0))
            XCTAssertTrue(resizedTile.content?.artwork.first === decoded,"Retained-root relayout must preserve decoded artwork")
            let point = NSPoint(x:canvas.heading.frame.midX,y:canvas.heading.frame.midY)
            let headingHit = try XCTUnwrap(canvas.hitTest(canvas.convert(point,to:canvas.superview)))
            XCTAssertTrue(headingHit === canvas.heading || headingHit.isDescendant(of:canvas.heading),"The reparented heading retains input routing")
            func hit(at point: NSPoint) -> NSView? {
                canvas.hitTest(canvas.convert(point,to:canvas.superview))
            }
            let member = try XCTUnwrap(canvas.content.tile(at:0))
            let memberPoint = canvas.convert(NSPoint(x:member.bounds.midX,y:member.bounds.midY),from:member)
            XCTAssertTrue(hit(at:memberPoint) === member,"Populated cells retain geometry-based tile routing")
            let emptyPoint = NSPoint(x:canvas.scroll.frame.minX+2,y:canvas.scroll.frame.midY)
            let emptyHit = try XCTUnwrap(hit(at:emptyPoint))
            XCTAssertTrue(emptyHit === canvas.content || emptyHit.isDescendant(of:canvas.content),"Empty folder space must reach the content")
            var destination: NSView? = emptyHit
            while let view = destination, !view.registeredDraggedTypes.contains(ShelfCanvas.dragType) { destination = view.superview }
            XCTAssertTrue(destination === canvas.content,"Empty folder space must reach the registered content drag destination")
            let outsidePoint = NSPoint(x:canvas.folderFrame.minX/2,y:canvas.folderFrame.midY)
            XCTAssertTrue(hit(at:outsidePoint) === canvas,"Empty space outside the folder must close it through the canvas")
            var cancelledCloseCompleted = false
            if category {
                canvas.animateFolderClose(badgeText: nil) { cancelledCloseCompleted = true }
                canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
                let headingLayer = try XCTUnwrap(canvas.heading.layer)
                XCTAssertNil(headingLayer.animation(forKey:"shelf-folder-opacity"),"Reprojection must clear animations even from controls mid-close")
                XCTAssertNil(headingLayer.animation(forKey:"shelf-folder-transform"))
                XCTAssertTrue(CATransform3DIsIdentity(headingLayer.transform))
            } else {
                canvas.setEditingApps(true)
                XCTAssertTrue(hit(at:emptyPoint) === canvas,"Empty editing space must still exit editing")
                canvas.setEditingApps(false)
                canvas.configuration.columns -= 1
                canvas.layoutSubtreeIfNeeded()
                let source = try XCTUnwrap(root.tile(at:0))
                XCTAssertEqual(try XCTUnwrap(canvas.folderMorph).anchor,canvas.convert(source.visibleArtworkFrame,from:source),"A grid-only change must refresh the closing anchor")
            }
            // Drag cancellation can restore the scope directly, without another anchor request.
            let restoredFolder = try XCTUnwrap(root.tile(at:0)?.content)
            canvas.project([restoredFolder],scope:nil,title:"",searching:false,selection:nil)
            canvas.setOffset(1)
            XCTAssertNil(canvas.folderMorph)
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            XCTAssertNotNil(canvas.folderMorph,"Restoring a scope must recreate its closing morph")
            canvas.animateFolderClose(badgeText: nil) {
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
                canvas.setOffset(1)
            }
            if !ShelfInteractionMotion.reduced { XCTAssertNotNil(canvas.folderMorph?.overlay.superview,"Restored scopes must animate their close") }
            try await waitForFolder(canvas)
            XCTAssertFalse(cancelledCloseCompleted,"Reprojection must cancel the previous close completion")
            XCTAssertFalse(canvas.contentMotionActive)
            XCTAssertNil(canvas.folderMorph)
            XCTAssertFalse(canvas.rootBackdrop.isHidden)
            XCTAssertEqual(canvas.rootBackdrop.alphaValue,1)
            XCTAssertFalse(canvas.rootBackdrop.layer?.shouldRasterize ?? true)
            XCTAssertFalse(try XCTUnwrap(canvas.content.tile(at:0)).inFolderFlight)
            if size == .nine && !category {
                canvas.style(.init())
                canvas.rootPositions = [folder.id:.init(page:3,column:0,row:0)]
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
                canvas.setOffset(0)
                XCTAssertNil(canvas.content.tile(at:0))
                _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
                canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
                canvas.animateScopeChange()
                if !ShelfInteractionMotion.reduced {
                    XCTAssertTrue(canvas.folderMorph?.overlay.superview === canvas)
                    XCTAssertGreaterThan(try XCTUnwrap(canvas.folderMorph).anchor.minX,canvas.bounds.width)
                }
                canvas.cancelContentMotion()
            }
        }
    }

    private func app(_ id:String,_ name:String,_ category:String? = nil) -> ShelfApplication {
        ShelfApplication(id:id,name:name,url:URL(fileURLWithPath:"/Applications/"+name+".app"),alternatives:[],revision:"1",keys:[ShelfSearch.normalize(name)],category:category)
    }
    @MainActor func testModeSearchAlphabetAndCategoryNavigationPreserveCustomLayout() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let root = directory.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let values = (0..<32).map { i in app("test.app.\(i)",i < 16 ? "Alpha \(i)" : "Zulu \(i)",i%2 == 0 ? "public.app-category.music" : "public.app-category.utilities") }
        for value in values {
            let contents = root.appendingPathComponent(value.name+".app/Contents")
            try FileManager.default.createDirectory(at:contents,withIntermediateDirectories:true)
            let plist = ["CFBundleIdentifier":value.id,"CFBundleName":value.name,"CFBundlePackageType":"APPL","CFBundleExecutable":"fixture","LSApplicationCategoryType":value.category!]
            try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
            try FileManager.default.createDirectory(at:contents.appendingPathComponent("MacOS"),withIntermediateDirectories:true)
            let executable = contents.appendingPathComponent("MacOS/fixture")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to:executable)
            try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        }
        var tree = ShelfArrangement(root:["folder:owned"]+values.dropFirst(3).map(\.id),folders:["folder:owned":ShelfFolder(name:"My order",apps:Array(values.prefix(3).map(\.id)),size:.four)])
        tree.applePresetApplied = true
        let layoutURL = directory.appendingPathComponent("launcher-layout.json")
        let original = try JSONEncoder().encode(tree); try original.write(to:layoutURL)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[root]))
        portal.configure(.init(),alignment:.center,animation:.scale)
        portal.start(); try await Task.sleep(nanoseconds:350_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(nanoseconds:500_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        let initial = portal.persistenceState.layout
        let accepted = portal.persistenceState.accepted
        portal.switchBrowseMode(.categories)
        XCTAssertEqual(canvas.items.count,2)
        XCTAssertTrue(canvas.items.allSatisfy { $0.folder && $0.size == .nine })
        XCTAssertNil(canvas.beginDrag?("category:Music"),"Body input is blocked until the mode transition settles")
        let transitionDeadline = CACurrentMediaTime()+2
        while canvas.browseTransition.active && CACurrentMediaTime() < transitionDeadline { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertFalse(canvas.browseTransition.active)
        let nonce = canvas.beginDrag?("category:Music")
        XCTAssertNotNil(nonce)
        let beforeMembers = Dictionary(uniqueKeysWithValues:canvas.items.map { ($0.id,$0.previewIDs) })
        let positions: [String:ShelfGrid.Position] = ["category:Utilities":.init(page:0,column:0,row:0),"category:Music":.init(page:0,column:2,row:0)]
        XCTAssertTrue(canvas.commitSpatialDrop?("category:Music",positions,canvas.pageLayout.geometry.columns,canvas.pageLayout.geometry.rows) == true)
        canvas.endDrag?()
        XCTAssertEqual(canvas.items.map(\.id),["category:Utilities","category:Music"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues:canvas.items.map { ($0.id,$0.previewIDs) }),beforeMembers)
        XCTAssertFalse(portal.reorderCategories(["category:Music":.init(page:0,column:0,row:0)],columns:10,rows:6))
        XCTAssertFalse(portal.reorderCategories(["category:Music":.init(page:0,column:0,row:0),"category:Utilities":.init(page:0,column:0,row:0)],columns:10,rows:6))
        XCTAssertFalse(portal.change(.dissolve("category:Music")))
        XCTAssertFalse(canvas.contextMenuForItem?("category:Music").items.contains(where:{$0.title == "Rename Folder…"}) ?? true)
        portal.setCategorySize(.four)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .four })
        let crossPage: [String:ShelfGrid.Position] = ["category:Utilities":.init(page:0,column:0,row:0),"category:Music":.init(page:1,column:0,row:0)]
        XCTAssertTrue(portal.reorderCategories(crossPage,columns:canvas.pageLayout.geometry.columns,rows:canvas.pageLayout.geometry.rows))
        XCTAssertEqual(canvas.pageLayout.geometry.page(for:1),1,"Cross-page placement must not be packed back into page zero")
        canvas.activate?("category:Music")
        XCTAssertEqual(portal.intent.folder,"category:Music")
        XCTAssertEqual(canvas.items.count,16)
        XCTAssertNil(canvas.beginDrag?(canvas.items[0].id))
        XCTAssertFalse(canvas.editingApps)
        // Switch directly out of an expanded category, including an active transition.
        let folderContent = canvas.content
        portal.switchBrowseMode(.list)
        XCTAssertTrue(canvas.browseTransition.active)
        let outgoing = try XCTUnwrap(folderContent.superview)
        XCTAssertTrue(outgoing.superview === canvas.rootBackdrop)
        XCTAssertFalse(outgoing.isHiddenOrHasHiddenAncestor)
        let transition = try XCTUnwrap(outgoing.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)
        let fade = try XCTUnwrap(transition.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "opacity" })
        let opacity = try XCTUnwrap(fade.values as? [NSNumber])
        XCTAssertGreaterThan(try XCTUnwrap(opacity.first).doubleValue,0)
        XCTAssertEqual(opacity.last?.doubleValue,0)
        XCTAssertNil(portal.intent.folder); XCTAssertTrue(canvas.verticalList)
        XCTAssertEqual(canvas.items.filter { $0.presentation == .list }.count,32)
        canvas.scrollToListItem("section:Z")
        let savedY = canvas.listScrollY; XCTAssertGreaterThan(savedY,0)
        portal.toggleAlphabet()
        XCTAssertTrue(portal.alphabetPresented); XCTAssertEqual(canvas.items.count,27)
        XCTAssertFalse(canvas.items.first(where:{$0.id == "letter:B"})!.available)
        canvas.activate?("letter:B"); XCTAssertTrue(portal.alphabetPresented)
        canvas.activate?("letter:A"); XCTAssertFalse(portal.alphabetPresented); XCTAssertEqual(canvas.listScrollY,0,accuracy:1)
        canvas.scrollToListItem("section:Z")
        canvas.search.text = "Alpha"; canvas.queryChanged?("Alpha")
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertFalse(canvas.verticalList); XCTAssertTrue(canvas.items.allSatisfy { $0.name.hasPrefix("Alpha") })
        canvas.search.text = ""; canvas.queryChanged?("")
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertTrue(canvas.verticalList); XCTAssertEqual(canvas.listScrollY,savedY,accuracy:1)
        for mode in [ShelfBrowseMode.custom,.categories] {
            portal.switchBrowseMode(mode)
            try await Task.sleep(nanoseconds:300_000_000)
            portal.switchBrowseMode(.list)
            try await Task.sleep(nanoseconds:300_000_000)
            XCTAssertEqual(canvas.listScrollY,savedY,accuracy:1,"Switching views within one opening retains List position")
        }
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32)
        // Test both a settled close and a reversal before the close finishes.
        for closeDelay: UInt64 in [600_000_000,0] {
            canvas.restoreListScroll(savedY)
            portal.toggle(at:anchor,on:screen,style:.init())
            if closeDelay > 0 { try await Task.sleep(nanoseconds:closeDelay) }
            portal.toggle(at:anchor,on:screen,style:.init())
            try await Task.sleep(nanoseconds:600_000_000)
            XCTAssertEqual(canvas.listScrollY,0,accuracy:1,"A fresh opening starts List at the top")
        }
        canvas.restoreListScroll(savedY)
        portal.switchBrowseMode(.custom)
        XCTAssertEqual(canvas.items.first?.id,"folder:owned")
        XCTAssertEqual(portal.persistenceState.layout,initial)
        XCTAssertEqual(portal.persistenceState.accepted,accepted)
        XCTAssertEqual(try Data(contentsOf:layoutURL),original)
        portal.dismiss(.settings)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:600_000_000)
        portal.switchBrowseMode(.list)
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertEqual(canvas.listScrollY,0,accuracy:1,"Reopening in Home also clears the previous List position")
        portal.switchBrowseMode(.categories)
        try await portal.stop()
        let preferences = ShelfBrowsePreferences.load(from:directory.appendingPathComponent("shelf-browse.json"))
        XCTAssertEqual(preferences.mode,.categories); XCTAssertEqual(preferences.categorySize,.four)
        XCTAssertEqual(preferences.categoryOrder,["category:Utilities","category:Music"])
        XCTAssertEqual(preferences.categoryPlacement?.positions["category:Music"]?.page,1)
        XCTAssertNil(preferences.categoryPlacement?.positions(for:["category:Music"],columns:4,rows:4,size:.four))
    }

    @MainActor func testCategoriesMixedEighteenLayoutNarrowFallbackShadowBleedAndPopupMenu() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let root = directory.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let categorySpecs: [(String,Int)] = [
            ("public.app-category.business",4),
            ("public.app-category.developer-tools",11),
            ("public.app-category.education",2),
            ("public.app-category.entertainment",6),
            ("public.app-category.finance",1),
            ("public.app-category.music",12)
        ]
        var index = 0
        for (category,count) in categorySpecs {
            for _ in 0..<count {
                let name = "App \(String(format:"%02d",index))"
                let id = "test.mix.\(index)"
                index += 1
                let contents = root.appendingPathComponent(name+".app/Contents")
                try FileManager.default.createDirectory(at:contents.appendingPathComponent("MacOS"),withIntermediateDirectories:true)
                let plist = ["CFBundleIdentifier":id,"CFBundleName":name,"CFBundlePackageType":"APPL","CFBundleExecutable":"fixture","LSApplicationCategoryType":category]
                try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
                let executable = contents.appendingPathComponent("MacOS/fixture")
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to:executable)
                try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
            }
        }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[root]))
        portal.configure(.init(columns:8,rows:5,width:1000,height:720),alignment:.center,animation:.scale)
        portal.start(); try await Task.sleep(nanoseconds:350_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init(renderingMode:.liquidGlass))
        try await Task.sleep(nanoseconds:500_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        portal.switchBrowseMode(.categories)
        let deadline = CACurrentMediaTime()+2
        while canvas.browseTransition.active && CACurrentMediaTime() < deadline { try await Task.sleep(for:.milliseconds(5)) }

        let densityPoint = canvas.convert(NSPoint(x:canvas.densityPicker.frame.midX,y:canvas.densityPicker.frame.midY),to:canvas.superview)
        let densityHit = try XCTUnwrap(canvas.hitTest(densityPoint))
        XCTAssertTrue(densityHit === canvas.densityPicker || densityHit.isDescendant(of:canvas.densityPicker))

        // Save manual 9-grid placement, switch to 18-grid via popup menu, verify 5-column mixed rows, then restore 9-grid.
        let ninePlacement: [String:ShelfGrid.Position] = [
            "category:Music":.init(page:0,column:0,row:0),
            "category:Business":.init(page:0,column:2,row:0),
            "category:Developer Tools":.init(page:0,column:4,row:0),
            "category:Education":.init(page:0,column:6,row:0),
            "category:Entertainment":.init(page:0,column:8,row:0),
            "category:Finance":.init(page:0,column:0,row:2)
        ]
        XCTAssertTrue(portal.reorderCategories(ninePlacement,columns:10,rows:6))

        let menu = try XCTUnwrap(canvas.densityPicker.popupMenu)
        XCTAssertEqual(menu.items.map(\.title),["Four-grid","Nine-grid","Adaptive wide"])
        XCTAssertEqual(menu.items.map(\.checked),[false,true,false])
        let eighteenItem = try XCTUnwrap(menu.items.last)
        XCTAssertTrue(eighteenItem.enabled)
        eighteenItem.perform()

        // 9 -> Adaptive 18 starts the pure-CA per-card morph overlay and hides resting scroll until settlement.
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        XCTAssertEqual(canvas.scroll.layer?.opacity ?? 1,0,accuracy:0.001)
        let bodyCenterPoint = canvas.convert(NSPoint(x:canvas.scroll.frame.midX,y:canvas.scroll.frame.midY),to:canvas.superview)
        XCTAssertTrue(canvas.hitTest(bodyCenterPoint) === canvas)
        let densityDuringMorph = try XCTUnwrap(canvas.hitTest(densityPoint))
        XCTAssertTrue(densityDuringMorph === canvas.densityPicker || densityDuringMorph.isDescendant(of:canvas.densityPicker))
        let densityWindowPoint = canvas.densityPicker.convert(NSPoint(x:canvas.densityPicker.bounds.midX,y:canvas.densityPicker.bounds.midY),to:nil)
        XCTAssertFalse(canvas.handlePointerDownDuringCategoryDensityMotion(at:densityWindowPoint))
        XCTAssertTrue(canvas.categoryDensityMotionActive)

        XCTAssertEqual(canvas.categoryGridMetrics.squareColumns,5)
        // Strictly <= 9 apps -> 9-grid, > 9 apps -> 18-grid (Music=12, Developer Tools=11).
        XCTAssertEqual(canvas.items.map(\.size),[.eighteen,.nine,.eighteen,.nine,.nine,.nine])
        let updatedMenu = try XCTUnwrap(canvas.densityPicker.popupMenu)
        XCTAssertEqual(updatedMenu.items.map(\.checked),[false,false,true])

        // Rapid mid-flight interruption (Adaptive 18 -> Four-grid -> Nine-grid) preserves morph across beforePointerHit and settles cleanly.
        try XCTUnwrap(updatedMenu.items[0]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        canvas.beforePointerHit?()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[1]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)

        // Clicking the grid body during an active morph cancels and consumes the click instead of hitting a settled tile.
        let tileFrame = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        let settledFirstTilePoint = canvas.convert(NSPoint(x:tileFrame.midX,y:tileFrame.midY),from:canvas.content)
        let bodyWindowPoint = canvas.convert(settledFirstTilePoint,to:nil)
        XCTAssertTrue(canvas.handlePointerDownDuringCategoryDensityMotion(at:bodyWindowPoint))
        XCTAssertFalse(canvas.categoryDensityMotionActive)
        XCTAssertFalse(canvas.folderPresented)
        XCTAssertEqual(canvas.scroll.layer?.opacity ?? 0,1,accuracy:0.001)
        XCTAssertEqual(canvas.rootPositions,ninePlacement,"Returning to Nine-grid without dragging preserves manual 9-grid positions")

        // Four -> Adaptive 18 interrupted by Nine keeps morph active rather than short-circuiting matching <=9 geometry.
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[0]).perform()
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[2]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[1]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(canvas.categoryDensityMotionActive)
        XCTAssertEqual(canvas.scroll.layer?.opacity ?? 0,1,accuracy:0.001)

        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[2]).perform()
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(canvas.categoryDensityMotionActive)

        // Adaptive wide sizing and narrow width fallback preserve adaptive state.
        XCTAssertEqual(canvas.items.map(\.size),[.eighteen,.nine,.eighteen,.nine,.nine,.nine])
        canvas.frame = NSRect(x:0,y:0,width:900,height:720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.categoryGridMetrics.squareColumns,4)
        XCTAssertEqual(canvas.items.map(\.size),[.eighteen,.nine,.eighteen,.nine,.nine,.nine])

        // Narrow width (<2 wide columns) falls back to 9-grid and disables Adaptive wide without losing the saved preference.
        canvas.frame = NSRect(x:0,y:0,width:320,height:720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertFalse(canvas.categoryEighteenAvailable)
        XCTAssertEqual(canvas.categoryGridMetrics.squareColumns,1)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .nine })
        let narrowMenu = try XCTUnwrap(canvas.densityPicker.popupMenu)
        XCTAssertFalse(narrowMenu.items[2].enabled)
        XCTAssertEqual(narrowMenu.items.map(\.checked),[false,true,false])

        // Widening back restores Adaptive wide automatically.
        canvas.frame = NSRect(x:0,y:0,width:1000,height:720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertTrue(canvas.categoryEighteenAvailable)
        XCTAssertEqual(canvas.items.map(\.size),[.eighteen,.nine,.eighteen,.nine,.nine,.nine])

        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[1]).perform()
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(canvas.categoryDensityMotionActive)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .nine })
        XCTAssertEqual(portal.browsePreferences.categorySize,.nine)

        try await portal.stop()
    }

    @MainActor func testTileHitRestrictedToIconBodyNoToolTipAndFocusResetOnClose() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        canvas.style(.init())
        let app = ShelfTileContent(id:"app:0",name:"Calculator",detail:"Application",folder:false,available:true)
        canvas.project([app],scope:nil,title:"",searching:false,selection:nil)
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        XCTAssertNil(tile.toolTip)

        func hit(inTile point: NSPoint) -> NSView? {
            let canvasPoint = canvas.convert(point,from:tile)
            return canvas.hitTest(canvas.convert(canvasPoint,to:canvas.superview))
        }
        let artCenter = NSPoint(x:tile.visibleArtworkFrame.midX,y:tile.visibleArtworkFrame.midY)
        let marginPoint = NSPoint(x:2,y:tile.visibleArtworkFrame.midY)
        let labelPoint = NSPoint(x:tile.bounds.midX,y:tile.labelY+6)
        XCTAssertTrue(hit(inTile:artCenter) === tile)
        XCTAssertTrue(hit(inTile:marginPoint) === canvas.content)
        XCTAssertTrue(hit(inTile:labelPoint) === canvas.content)

        canvas.removalKind = { _ in .storeReceipt }
        canvas.setEditingApps(true)
        XCTAssertTrue(hit(inTile:artCenter) === tile)
        XCTAssertTrue(hit(inTile:marginPoint) === canvas.content)
        XCTAssertTrue(hit(inTile:labelPoint) === canvas.content)
        let removeCenter = NSPoint(x:tile.removeButton.frame.midX,y:tile.removeButton.frame.midY)
        XCTAssertTrue(hit(inTile:removeCenter) === tile.removeButton)
        canvas.setEditingApps(false)

        var armedIDs: [String] = []
        var releasedEvents: [(String,Bool)] = []
        canvas.armInput = { armedIDs.append($0) }
        canvas.releaseInput = { releasedEvents.append(($0,$1)) }
        func mouseEvent(_ type: NSEvent.EventType, inTile point: NSPoint) throws -> NSEvent {
            let windowPoint = tile.convert(point,to:nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with:type,location:windowPoint,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1))
        }
        tile.mouseDown(with:try mouseEvent(.leftMouseDown,inTile:marginPoint))
        tile.mouseUp(with:try mouseEvent(.leftMouseUp,inTile:marginPoint))
        XCTAssertTrue(armedIDs.isEmpty)
        XCTAssertTrue(releasedEvents.isEmpty)

        tile.mouseDown(with:try mouseEvent(.leftMouseDown,inTile:artCenter))
        tile.mouseUp(with:try mouseEvent(.leftMouseUp,inTile:marginPoint))
        XCTAssertEqual(armedIDs,["app:0"])
        XCTAssertEqual(releasedEvents.count,1)
        XCTAssertEqual(releasedEvents.first?.0,"app:0")
        XCTAssertEqual(releasedEvents.first?.1,false)

        // Open folders must preserve drag destination routing over tile labels and padding.
        canvas.project([app],scope:"folder:0",title:"Tools",searching:false,selection:nil)
        let folderTile = try XCTUnwrap(canvas.content.tile(at:0))
        let folderLabelHit = canvas.hitTest(canvas.convert(canvas.convert(NSPoint(x:folderTile.bounds.midX,y:folderTile.labelY+6),from:folderTile),to:canvas.superview))
        XCTAssertTrue(folderLabelHit === canvas.content)
        XCTAssertTrue(folderLabelHit?.registeredDraggedTypes.contains(ShelfCanvas.dragType) == true)

        let listApp = ShelfTileContent(id:"app:0",name:"Calculator",detail:"Application",folder:false,available:true,presentation:.list)
        canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
        canvas.project([listApp],scope:nil,title:"",searching:false,selection:nil)
        let listTile = try XCTUnwrap(canvas.content.tile(at:0))
        let listHitPoint = NSPoint(x:listTile.listSelectionFrame.midX,y:listTile.listSelectionFrame.midY)
        let listTrailingPoint = NSPoint(x:listTile.bounds.maxX-4,y:listTile.bounds.midY)
        let listHitView = canvas.hitTest(canvas.convert(canvas.convert(listHitPoint,from:listTile),to:canvas.superview))
        let listTrailingView = canvas.hitTest(canvas.convert(canvas.convert(listTrailingPoint,from:listTile),to:canvas.superview))
        XCTAssertTrue(listHitView === listTile)
        XCTAssertTrue(listTrailingView === canvas.content)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(columns:8,rows:5,width:1000,height:720),alignment:.center,animation:.scale)
        portal.start(); try await Task.sleep(nanoseconds:150_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        let portalCanvas = try XCTUnwrap(portal.canvas)
        portalCanvas.keyboardFocusVisible = true
        portal.dismiss(.settings)
        XCTAssertFalse(portalCanvas.keyboardFocusVisible)
        try await portal.stop()
    }

    @MainActor func testFolderAndDensityMorphsTransitionNotificationBadgesOutsideMasks() async throws {
        try XCTSkipIf(ShelfInteractionMotion.reduced, "Morph badge assertions require normal motion")
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        canvas.style(.init())

        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemRed.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let icon = try XCTUnwrap(context.makeImage())

        let folder = ShelfTileContent(id: "category:Social", name: "Social", detail: "", folder: true,
                                      available: true, artwork: [icon], size: .nine,
                                      previewIDs: ["app:0"], category: true, notificationBadge: "3")
        let apps = [ShelfTileContent(id: "app:0", name: "Messages", detail: "", folder: false,
                                     available: true, artwork: [icon], notificationBadge: "3")]
        canvas.configureBrowse(mode: .categories, size: .nine, alphabet: false)
        canvas.project([folder], scope: nil, title: "", searching: false, selection: nil)
        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps, scope: folder.id, title: folder.name, searching: false, selection: nil)
        canvas.animateScopeChange()

        let openingMorph = try XCTUnwrap(canvas.folderMorph)
        XCTAssertTrue(openingMorph.sourceBadgeLayer.superlayer === openingMorph.overlay.layer)
        XCTAssertNotNil(openingMorph.sourceBadgeLayer.contents)
        let openingBadgeWidth = openingMorph.sourceBadgeLayer.bounds.width
        XCTAssertNotNil(openingMorph.sourceBadgeLayer.animation(forKey: "shelf-folder-opacity"))
        XCTAssertNotNil(openingMorph.sourceBadgeLayer.animation(forKey: "shelf-folder-transform"))
        XCTAssertNotNil(openingMorph.sourceBadgeLayer.animation(forKey: "shelf-folder-position"))

        try await waitForFolder(canvas)
        canvas.animateFolderClose(badgeText: "88") {
            canvas.project([folder], scope: nil, title: "", searching: false, selection: nil)
        }
        let closingMorph = try XCTUnwrap(canvas.folderMorph)
        XCTAssertTrue(closingMorph.sourceBadgeLayer.superlayer === closingMorph.overlay.layer)
        XCTAssertNotNil(closingMorph.sourceBadgeLayer.contents)
        XCTAssertGreaterThan(closingMorph.sourceBadgeLayer.bounds.width, openingBadgeWidth)
        XCTAssertNotNil(closingMorph.sourceBadgeLayer.animation(forKey: "shelf-folder-opacity"))
        try await waitForFolder(canvas)

        // Closing a folder whose unread count cleared to nil removes the closing corner badge.
        _ = canvas.folderAnchor(folder.id)
        canvas.project(apps, scope: folder.id, title: folder.name, searching: false, selection: nil)
        canvas.animateScopeChange()
        try await waitForFolder(canvas)
        canvas.animateFolderClose(badgeText: nil) {
            canvas.project([folder], scope: nil, title: "", searching: false, selection: nil)
        }
        let clearedMorph = try XCTUnwrap(canvas.folderMorph)
        XCTAssertNil(clearedMorph.sourceBadgeLayer.superlayer)
        XCTAssertNil(clearedMorph.sourceBadgeLayer.contents)
        try await waitForFolder(canvas)

        // Density morph (9 <-> 18) must include badge layers outside artworkContainer masks and preserve them across interruptions.
        canvas.setEditingApps(false)
        let wideFolder = ShelfTileContent(id: "category:Social", name: "Social", detail: "", folder: true,
                                          available: true, artwork: [icon], size: .eighteen,
                                          previewIDs: ["app:0"], category: true, notificationBadge: "7")
        canvas.project([folder], scope: nil, title: "", searching: false, selection: nil)
        let before = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        XCTAssertEqual(before.cards.first?.badgeText, "3")
        let beforeBadgeRect = try XCTUnwrap(before.cards.first?.badgeRect)
        let expectedBadgeHeight = beforeBadgeRect.height + 2 * NotificationBadgeStyle.snapshotShadowPad

        canvas.project([wideFolder], scope: nil, title: "", searching: false, selection: nil)
        canvas.animateCategoryDensityTransition(from: before)
        let crossfadeMorph = try XCTUnwrap(canvas.categoryDensityMorph)
        let crossfadeBadgeLayers = crossfadeMorph.overlay.layer?.sublayers?.filter {
            $0.mask == nil &&
            abs($0.bounds.height - expectedBadgeHeight) < 1 &&
            $0.animation(forKey: "shelf-density-opacity") != nil &&
            $0.animation(forKey: "shelf-density-position") != nil
        } ?? []
        XCTAssertEqual(crossfadeBadgeLayers.count, 2, "Changing badge count should crossfade old and new unmasked badge layers")

        let interrupted = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        XCTAssertNotNil(interrupted.cards.first?.badgeText)
        XCTAssertNotNil(interrupted.cards.first?.badgeImage)
        canvas.cancelCategoryDensityMotion()

        // Same-badge density morph should glide a single unmasked badge layer smoothly.
        let nineFolderWith7 = ShelfTileContent(id: "category:Social", name: "Social", detail: "", folder: true,
                                               available: true, artwork: [icon], size: .nine,
                                               previewIDs: ["app:0"], category: true, notificationBadge: "7")
        let wideSnapshot = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        XCTAssertEqual(wideSnapshot.cards.first?.badgeText, "7")
        canvas.project([nineFolderWith7], scope: nil, title: "", searching: false, selection: nil)
        canvas.animateCategoryDensityTransition(from: wideSnapshot)
        let glideMorph = try XCTUnwrap(canvas.categoryDensityMorph)
        let glideBadgeLayers = glideMorph.overlay.layer?.sublayers?.filter {
            $0.mask == nil &&
            abs($0.bounds.height - expectedBadgeHeight) < 1 &&
            $0.animation(forKey: "shelf-density-position") != nil &&
            $0.animation(forKey: "shelf-density-opacity") == nil
        } ?? []
        XCTAssertEqual(glideBadgeLayers.count, 1, "Same-badge density morph must glide a single badge layer outside artwork masks")
        canvas.cancelCategoryDensityMotion()

        // Interrupting a disappearing-badge transition after the old badge fades out keeps badge state nil.
        let unbadgedWide = ShelfTileContent(id: "category:Social", name: "Social", detail: "", folder: true,
                                            available: true, artwork: [icon], size: .eighteen,
                                            previewIDs: ["app:0"], category: true, notificationBadge: nil)
        let fadeOutStart = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        canvas.project([unbadgedWide], scope: nil, title: "", searching: false, selection: nil)
        canvas.animateCategoryDensityTransition(from: fadeOutStart)
        try await Task.sleep(for: .milliseconds(210))
        let lateInterrupted = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        XCTAssertNil(lateInterrupted.cards.first?.badgeImage)
        XCTAssertNil(lateInterrupted.cards.first?.badgeText)
        canvas.cancelCategoryDensityMotion()
    }

}
