import AppKit
import SwiftUI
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
            canvas.configureBrowse(mode:category ? .categories : .custom,size:size == .twentySeven ? .eighteen : size)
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
            if !ShelfInteractionMotion.reduced {
                let track = try XCTUnwrap(canvas.folderPlate.animation(forKey:"shelf-folder-bounds") as? CAKeyframeAnimation)
                let sizes = try XCTUnwrap(track.values as? [NSValue])
                XCTAssertEqual(sizes.first?.rectValue.size,canvas.folderMorph?.anchor.size)
                XCTAssertEqual(sizes.last?.rectValue.size,canvas.folderFrame.size)
            }
            if category { canvas.applyArtwork([0:[decoded]]) }
            XCTAssertTrue(tile.content?.artwork.first === decoded,"Retaining the root must preserve early and late artwork")
            window.layoutIfNeeded(); canvas.displayIfNeeded(); CATransaction.flush()
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { $0.content?.folder == false })
            try await waitForFolder(canvas)
            for index in canvas.pageLayout.indices(in:canvas.scroll.documentVisibleRect) {
                XCTAssertEqual(canvas.content.tile(at:index)?.content?.id,apps[index].id)
            }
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
                canvas.configuration.density = .spacious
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
        portal.configure(.init(),alignment:.center,animation:.scale,showMostUsed:false)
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
        XCTAssertFalse(canvas.contextMenuForItem?("category:Music").items.contains(where:{$0.title == L10n.tr("Rename Folder…")}) ?? true)
        portal.setCategorySize(.four)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .four })
        let crossPage: [String:ShelfGrid.Position] = ["category:Utilities":.init(page:0,column:0,row:0),"category:Music":.init(page:1,column:0,row:0)]
        XCTAssertTrue(portal.reorderCategories(crossPage,columns:canvas.pageLayout.geometry.columns,rows:canvas.pageLayout.geometry.rows))
        XCTAssertEqual(canvas.pageLayout.geometry.page(for:1),1,"Cross-page placement must not be packed back into page zero")
        if !ShelfInteractionMotion.reduced {
            canvas.navigate?(1)
            let midDeadline = CACurrentMediaTime()+1
            while canvas.offset <= 0.05 && CACurrentMediaTime() < midDeadline {
                try await Task.sleep(for:.milliseconds(5))
            }
            if canvas.offset > 0 && canvas.offset < 1 {
                portal.setCategorySize(.nine)
                XCTAssertEqual(canvas.offset,canvas.offset.rounded(),accuracy:0.001,"Density switch must settle interrupted paging before morphing")
                portal.setCategorySize(.four)
                canvas.cancelCategoryDensityMotion()
            }
        }
        canvas.activate?("category:Music")
        XCTAssertEqual(portal.intent.folder,"category:Music")
        XCTAssertEqual(canvas.items.count,16)
        XCTAssertNil(canvas.beginDrag?(canvas.items[0].id))
        XCTAssertFalse(canvas.editingApps)
        // Switch directly out of an expanded category, including an active transition.
        let folderContent = canvas.content
        portal.switchBrowseMode(.list)
        XCTAssertTrue(canvas.browseTransition.active)
        let outgoing = try XCTUnwrap(folderContent.superview?.superview)
        XCTAssertTrue(outgoing.superview === canvas.rootBackdrop)
        XCTAssertFalse(outgoing.isHiddenOrHasHiddenAncestor)
        let transition = try XCTUnwrap(outgoing.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)
        let fade = try XCTUnwrap(transition.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "opacity" })
        let opacity = try XCTUnwrap(fade.values as? [NSNumber])
        XCTAssertGreaterThan(try XCTUnwrap(opacity.first).doubleValue,0)
        XCTAssertEqual(try XCTUnwrap(opacity.last).doubleValue,ShelfInteractionMotion.reduced ? 0 : ShelfBrowseMotion.edgeOpacity,accuracy:0.001)
        if !ShelfInteractionMotion.reduced {
            let transformTrack = try XCTUnwrap(transition.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "sublayerTransform" })
            let endTransform = try XCTUnwrap((transformTrack.values?.last as? NSValue)?.caTransform3DValue)
            let endX = endTransform.m41-outgoing.bounds.width*0.5*(1-endTransform.m11)
            XCTAssertGreaterThanOrEqual(abs(endX),canvas.bounds.width)
        }
        XCTAssertNil(portal.intent.folder); XCTAssertTrue(canvas.verticalList)
        XCTAssertEqual(canvas.items.filter { $0.presentation == .list }.count,32)
        let settleDeadline = CACurrentMediaTime() + 1.5
        while canvas.browseTransition.active && CACurrentMediaTime() < settleDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(canvas.browseTransition.active)
        canvas.scrollToListItem("section:Z")
        let savedY = canvas.listScrollY; XCTAssertGreaterThan(savedY,0)
        XCTAssertFalse(canvas.letterIndex.available.contains(ShelfLibrary.mostUsedSectionKey))
        XCTAssertFalse(canvas.letterIndex.available.contains("B"))
        XCTAssertTrue(canvas.letterIndex.available.contains("A"))
        // Section headers are static and non-interactive.
        canvas.activate?("section:A")
        XCTAssertTrue(canvas.verticalList)
        XCTAssertEqual(canvas.listScrollY,savedY,accuracy:1)
        canvas.letterIndex.jump?("A")
        XCTAssertEqual(canvas.listScrollY,0,accuracy:1)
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
        portal.configure(.init(),alignment:.center,animation:.scale)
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
        XCTAssertEqual(menu.items.map(\.title),[L10n.tr("Four-grid"),L10n.tr("Nine-grid"),L10n.tr("Adaptive wide")])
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
        canvas.configureBrowse(mode:.list,size:.nine)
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
        portal.configure(.init(),alignment:.center,animation:.scale)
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
        canvas.configureBrowse(mode: .categories, size: .nine)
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

    @MainActor func testFourNineDensityMorphUsesPureIconLayersAndPreservesPlate() async throws {
        try XCTSkipIf(ShelfInteractionMotion.reduced, "Per-icon morph assertions require normal motion")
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
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let icon = try XCTUnwrap(context.makeImage())

        func makeCategory(_ id: String, count: Int, size: ShelfFolderSize, badge: String? = nil) -> ShelfTileContent {
            let members = (0..<count).map { "\(id):app:\($0)" }
            var content = ShelfTileContent(id: id, name: id, detail: "", folder: true, available: true,
                                           size: size, category: true, notificationBadge: badge)
            content.projectPreview(members: members, limits: canvas.folderLimits)
            content.artwork = Array(repeating: icon, count: content.previewIDs.count)
            return content
        }

        let fourCards = [makeCategory("category:Six", count: 6, size: .four),
                         makeCategory("category:Twelve", count: 12, size: .four, badge: "9")]
        let nineCards = [makeCategory("category:Six", count: 6, size: .nine),
                         makeCategory("category:Twelve", count: 12, size: .nine, badge: "9")]

        canvas.configureBrowse(mode: .categories, size: .four)
        canvas.project(fourCards, scope: nil, title: "", searching: false, selection: nil)
        window.layoutIfNeeded()
        canvas.displayIfNeeded()

        canvas.configureBrowse(mode: .categories, size: .nine)
        canvas.project(nineCards, scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)

        let morph = try XCTUnwrap(canvas.categoryDensityMorph)
        XCTAssertTrue(morph.isPreviewMorph)
        XCTAssertFalse(morph.isFullCardMorph)
        XCTAssertTrue(canvas.previewDensityAnimating)
        XCTAssertTrue(morph.overlay.superview === canvas.rootBackdrop)
        XCTAssertEqual(canvas.scroll.layer?.opacity, 1)

        let tile0 = try XCTUnwrap(canvas.content.tile(at: 0))
        let tile1 = try XCTUnwrap(canvas.content.tile(at: 1))
        XCTAssertTrue(tile0.visual.motion.value.hidePreviews)
        XCTAssertTrue(tile1.visual.motion.value.hidePreviews)
        XCTAssertNotNil(tile0.visual.state.folderPlate(liquidGlass: false).layer.animation(forKey: "shelf-density-contour"))

        // 6 shared icons (card 0) + 7 shared icons & 5 entering icons (card 1) + 1 static badge layer = 19 layers.
        let sublayers = try XCTUnwrap(morph.overlay.layer?.sublayers)
        XCTAssertEqual(sublayers.count, 19)
        XCTAssertEqual(sublayers.filter { $0.animation(forKey: "shelf-density-opacity") != nil }.count, 5)
        XCTAssertEqual(sublayers.filter { $0.animation(forKey: "shelf-density-position") != nil }.count, 18)

        // Interrupt mid-flight back to 4-grid.
        try await Task.sleep(for: .milliseconds(80))
        canvas.configureBrowse(mode: .categories, size: .four)
        canvas.project(fourCards, scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)
        let reversedMorph = try XCTUnwrap(canvas.categoryDensityMorph)
        XCTAssertTrue(reversedMorph.isPreviewMorph)
        let reversedSublayers = try XCTUnwrap(reversedMorph.overlay.layer?.sublayers)
        XCTAssertEqual(reversedSublayers.filter { $0.animation(forKey: "shelf-density-opacity") != nil }.count, 5,
                       "Interrupting 4 -> 9 mid-flight must fade the 5 newly exposed icons back out")

        let deadline = CACurrentMediaTime() + 1
        while (canvas.categoryDensityMotionActive || canvas.previewDensityAnimating) && CACurrentMediaTime() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(canvas.categoryDensityMorph)
        XCTAssertFalse(canvas.previewDensityAnimating)
        XCTAssertFalse(tile0.visual.motion.value.hidePreviews)
        XCTAssertFalse(tile1.visual.motion.value.hidePreviews)
        XCTAssertNil(reversedMorph.overlay.superview)
        XCTAssertNil(tile0.visual.state.folderPlate(liquidGlass: false).layer.animation(forKey: "shelf-density-contour"))

        if #available(macOS 26.0, *) {
            canvas.style(.init(renderingMode: .liquidGlass))
            canvas.configureBrowse(mode: .categories, size: .four)
            canvas.project(fourCards, scope: nil, title: "", searching: false, selection: nil)
            window.layoutIfNeeded()
            canvas.displayIfNeeded()

            canvas.configureBrowse(mode: .categories, size: .nine)
            canvas.project(nineCards, scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)
            let plateLayer = tile0.visual.state.folderPlate(liquidGlass: true).layer
            let slotLayers = try XCTUnwrap(plateLayer.superlayer?.sublayers)
            XCTAssertEqual(slotLayers.count, 2)
            let oldPlateLayer = try XCTUnwrap(slotLayers.first { $0 !== plateLayer })
            XCTAssertNotNil(plateLayer.animation(forKey: "shelf-density-plate-opacity"))
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                XCTAssertEqual(oldPlateLayer.opacity, 1)
                XCTAssertNil(oldPlateLayer.animation(forKey: "shelf-density-plate-opacity"))
            } else {
                let fade = try XCTUnwrap(oldPlateLayer.animation(forKey: "shelf-density-plate-opacity") as? CAKeyframeAnimation)
                let values = try XCTUnwrap(fade.values as? [NSNumber]).map(\.doubleValue)
                let ease = UnitCurve.bezier(startControlPoint: .init(x: 0.2, y: 0.8), endControlPoint: .init(x: 0.2, y: 1))
                let fillAlpha = 0.345
                for (step, oldAlpha) in values.enumerated() where step > 0 && step < values.count - 1 {
                    let fraction = Double(step) / Double(values.count - 1)
                    let t = ease.value(at: fraction)
                    XCTAssertGreaterThan(oldAlpha, 1 - t)
                    let combined = 1 - (1 - t * fillAlpha) * (1 - oldAlpha * fillAlpha)
                    XCTAssertEqual(combined, fillAlpha, accuracy: 0.002)
                }
            }
            canvas.cancelCategoryDensityMotion()
        }

        // Editing mode keeps moving plates and skips the static icon overlay.
        canvas.setEditingApps(true)
        XCTAssertNil(canvas.captureCategoryPreviewDensitySnapshot())
        canvas.configureBrowse(mode: .categories, size: .nine)
        canvas.project(nineCards, scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)
        XCTAssertNil(canvas.categoryDensityMorph)
        canvas.setEditingApps(false)
    }

    @MainActor func testDecoupledFolderPopupAndSquareHomeFoldersAcrossDensities() throws {
        _ = NSApplication.shared
        let limits1000x720 = ShelfCanvas.folderLimits(for: NSSize(width: 1000, height: 720))
        XCTAssertEqual(limits1000x720.columns, 8)
        XCTAssertEqual(limits1000x720.rows, 4)
        XCTAssertEqual(limits1000x720.wideColumns, 9)
        let limits700x720 = ShelfCanvas.folderLimits(for: NSSize(width: 700, height: 720))
        XCTAssertEqual(limits700x720.wideColumns, 8)
        XCTAssertGreaterThanOrEqual(limits700x720.rows, 3)
        XCTAssertEqual(ShelfCanvas.folderLimits(for: NSSize(width: 1000, height: 500)).rows, 2)
        let limits1440x720 = ShelfCanvas.folderLimits(for: NSSize(width: 1440, height: 720))
        XCTAssertEqual(limits1440x720.columns, 8)
        XCTAssertGreaterThanOrEqual(limits1440x720.rows, 3)

        let apps = (0..<24).map { ShelfTileContent(id: "app:\($0)", name: "App \($0)", detail: "", folder: false, available: true) }
        var popupFrames: [NSRect] = []
        var popupGrids: [(Int, Int)] = []
        var rootGrids: [(Int, Int)] = []
        for density in ShelfDensity.allCases {
            let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
            canvas.configuration = ShelfConfiguration(density: density)
            var folderFour = ShelfTileContent(id: "folder:four", name: "Four", detail: "", folder: true, available: true, size: .four)
            var folderNine = ShelfTileContent(id: "folder:nine", name: "Nine", detail: "", folder: true, available: true, size: .nine)
            folderFour.projectPreview(members: apps.map(\.id), limits: canvas.folderLimits)
            folderNine.projectPreview(members: apps.map(\.id), limits: canvas.folderLimits)
            canvas.project([folderFour, folderNine], scope: nil, title: "", searching: false, selection: nil)
            canvas.layoutSubtreeIfNeeded()
            rootGrids.append((canvas.rootGridColumns, canvas.rootGridRows))
            for index in 0..<2 {
                let tile = try XCTUnwrap(canvas.content.tile(at: index))
                let art = tile.visibleArtworkFrame
                XCTAssertEqual(art.width, art.height, accuracy: 0.001, "Home 2x2 folder must stay 1:1 square in \(density)")
            }
            _ = try XCTUnwrap(canvas.folderAnchor(folderNine.id))
            canvas.project(apps, scope: folderNine.id, title: folderNine.name, searching: false, selection: nil)
            canvas.layoutSubtreeIfNeeded()
            popupFrames.append(canvas.folderFrame)
            popupGrids.append((canvas.pageLayout.geometry.columns, canvas.pageLayout.geometry.rows))
        }
        XCTAssertEqual(rootGrids.map(\.0), [10, 8, 6])
        XCTAssertEqual(rootGrids.map(\.1), [6, 5, 4])
        for frame in popupFrames.dropFirst() { XCTAssertEqual(frame, popupFrames[0]) }
        for grid in popupGrids.dropFirst() {
            XCTAssertEqual(grid.0, popupGrids[0].0)
            XCTAssertEqual(grid.1, popupGrids[0].1)
        }

        // Tiny display footprint guard must pack an oversized wide folder without crashing across projection and scene builders.
        let tiny = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 320, height: 310))
        let wide = ShelfTileContent(id: "category:Wide", name: "Wide", detail: "", folder: true, available: true, size: .eighteen, category: true)
        tiny.configureBrowse(mode: .categories, size: .eighteen)
        tiny.project([wide], scope: nil, title: "", searching: false, selection: nil)
        tiny.layoutSubtreeIfNeeded()
        XCTAssertEqual(tiny.pageLayout.geometry.grid.placements.count, 1)
        var projection = ShelfContentProjection()
        projection.items = [wide]
        let scene = tiny.makeBrowseScene(mode: .categories, page: 0, listScrollY: 0, categorySize: .eighteen, projection: projection, revision: 1)
        XCTAssertEqual(scene.pageLayout.geometry.grid.placements.count, 1)
    }

    @MainActor func testEmptySearchKeyboardPagingAndTileSelectionStateMachine() async throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ids = (0..<80).map { "app:\($0)" }
        var tree = ShelfArrangement(root: ids); tree.applePresetApplied = true
        try JSONEncoder().encode(tree).write(to: directory.appendingPathComponent("launcher-layout.json"))
        let records = ids.enumerated().map { index, id -> ShelfApplication in
            let name = index < 40 ? "Alpha \(String(format: "%02d", index))" : "Zulu \(String(format: "%02d", index))"
            let category = index % 2 == 0 ? "public.app-category.utilities" : "public.app-category.music"
            return ShelfApplication(id: id, name: name, url: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                                    alternatives: [], revision: "1", keys: [ShelfSearch.normalize(name)], category: category)
        }
        let cache = directory.appendingPathComponent("shelf-catalogue.json")
        try JSONEncoder().encode(records).write(to: cache)
        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: [cache]))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start()
        defer { Task { try? await portal.stop() } }
        func waitUntil(_ message: String, timeout: TimeInterval = 2.0, _ predicate: () -> Bool) async throws {
            let deadline = CACurrentMediaTime() + timeout
            while !predicate() {
                if CACurrentMediaTime() >= deadline { XCTFail(message); return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await waitUntil("Initial scan did not finish") { portal.persistenceState.loaded && portal.categoryApplications.count == 80 }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        NSApp.activate(ignoringOtherApps: true)
        let panel = try XCTUnwrap(portal.panel)
        panel.makeKey()
        let canvas = try XCTUnwrap(portal.canvas)
        func sendKey(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
        }

        // Cold reveal: plain Right Arrow immediately advances pages without revealing caret or entering tile focus.
        XCTAssertGreaterThanOrEqual(canvas.pages, 2)
        try sendKey(124, "\u{f703}")
        XCTAssertEqual(canvas.targetPage, 1)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        try await waitUntil("Cold reveal did not settle with search editor") {
            !portal.presentationAnimating && canvas.settledPage == 1 && canvas.search.activeEditor != nil
        }
        let editor = try XCTUnwrap(canvas.search.activeEditor)
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(editor.insertionPointColor, .clear)
        XCTAssertFalse(canvas.keyboardFocusVisible)

        // Settled live search field editor: Left/Right turn pages and cross Home <-> Categories <-> List without revealing caret.
        try sendKey(123, "\u{f702}")
        XCTAssertEqual(canvas.targetPage, 0)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.insertionPointColor, .clear)

        for _ in 0..<canvas.pages { try sendKey(124, "\u{f703}") }
        XCTAssertEqual(canvas.browseMode, .categories)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.insertionPointColor, .clear)
        try await waitUntil("Categories transition did not settle") { !canvas.browseTransition.active }

        for _ in 0..<canvas.pages { try sendKey(124, "\u{f703}") }
        XCTAssertEqual(canvas.browseMode, .list)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.insertionPointColor, .clear)
        try await waitUntil("List transition did not settle") { !canvas.browseTransition.active }

        try sendKey(121, "\u{f72d}")
        XCTAssertEqual(canvas.browseMode, .list)
        XCTAssertGreaterThan(canvas.listScrollY, 0)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        XCTAssertEqual(editor.insertionPointColor, .clear)

        try sendKey(123, "\u{f702}")
        XCTAssertEqual(canvas.browseMode, .categories)
        try await waitUntil("Return to Categories did not settle") { !canvas.browseTransition.active }
        try sendKey(123, "\u{f702}")
        XCTAssertEqual(canvas.browseMode, .custom)
        try await waitUntil("Return to Home did not settle") { !canvas.browseTransition.active }
        canvas.navigate?(0)
        try await waitUntil("Home page 0 did not settle") { canvas.settledPage == 0 }

        // Down Arrow enters tile-selection mode; Left/Right move tile-by-tile and PageDown turns pages.
        try sendKey(125, "\u{f701}")
        XCTAssertTrue(canvas.keyboardFocusVisible)
        XCTAssertTrue(panel.firstResponder === canvas.content)
        let firstSelected = try XCTUnwrap(canvas.selected)
        try sendKey(124, "\u{f703}")
        XCTAssertNotEqual(canvas.selected, firstSelected)
        XCTAssertEqual(canvas.targetPage, 0)
        XCTAssertTrue(canvas.keyboardFocusVisible)
        try sendKey(121, "\u{f72d}")
        XCTAssertEqual(canvas.targetPage, 1)
        XCTAssertTrue(canvas.keyboardFocusVisible)
        try await waitUntil("PageDown did not settle on page 1") { canvas.settledPage == 1 }

        // Clicking back into the empty search box clears tile focus and immediately restores Left/Right paging.
        let searchPoint = canvas.search.convert(NSPoint(x: canvas.search.bounds.midX, y: canvas.search.bounds.midY), to: nil)
        let searchDown = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: searchPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let searchUp = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: searchPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        NSApp.sendEvent(searchDown)
        NSApp.sendEvent(searchUp)
        try await waitUntil("Clicking search box did not focus editor") { canvas.search.activeEditor != nil }
        XCTAssertFalse(canvas.keyboardFocusVisible)
        try sendKey(123, "\u{f702}")
        XCTAssertEqual(canvas.targetPage, 0)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        try await waitUntil("Left Arrow after clicking search did not settle on page 0") { canvas.settledPage == 0 }

        // Non-focused reflow keeps selection on the displayed page when the prior selection moves to another page.
        let originalFrame = canvas.frame
        canvas.frame = NSRect(x: 0, y: 0, width: 760, height: 570)
        canvas.layoutSubtreeIfNeeded()
        canvas.navigate?(1)
        try await waitUntil("Navigate to page 1 before reflow did not settle") { canvas.settledPage == 1 }
        let selectedBeforeReflow = try XCTUnwrap(canvas.selected)
        let indexBeforeReflow = try XCTUnwrap(canvas.items.firstIndex { $0.id == selectedBeforeReflow })
        XCTAssertEqual(canvas.pageLayout.geometry.page(for: indexBeforeReflow), 1)
        XCTAssertLessThan(indexBeforeReflow, 40)
        canvas.frame = NSRect(x: 0, y: 0, width: 1000, height: 720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.settledPage, 1)
        XCTAssertEqual(canvas.pageLayout.geometry.page(for: indexBeforeReflow), 0)
        let firstOnPage1 = try XCTUnwrap(canvas.pageLayout.geometry.indices(on: 1).first)
        let expectedSelected = canvas.items[firstOnPage1].id
        XCTAssertEqual(expectedSelected, "app:40")
        XCTAssertEqual(canvas.selected, expectedSelected)
        XCTAssertEqual(portal.intent.focus, expectedSelected)
        XCTAssertEqual(portal.contentProjection.selection, expectedSelected)
        if canvas.frame != originalFrame {
            canvas.frame = originalFrame
            canvas.layoutSubtreeIfNeeded()
        }

        // Cmd+F returns to search; non-empty search keeps Left/Right cursor movement inside the text field.
        try sendKey(125, "\u{f701}")
        XCTAssertTrue(canvas.keyboardFocusVisible)
        try sendKey(3, "f", modifiers: .command)
        try await waitUntil("Search editor did not refocus") { canvas.search.activeEditor != nil }
        try await Task.sleep(for: .milliseconds(30))
        let searchEditor = try XCTUnwrap(canvas.search.activeEditor)
        XCTAssertFalse(canvas.keyboardFocusVisible)
        searchEditor.insertText("Alpha", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil("Search query did not project") { canvas.searching && canvas.search.text == "Alpha" }
        let caretAtEnd = searchEditor.selectedRange().location
        XCTAssertEqual(caretAtEnd, 5)
        try sendKey(123, "\u{f702}")
        XCTAssertTrue(canvas.searching)
        XCTAssertEqual(canvas.browseMode, .custom)
        XCTAssertEqual(searchEditor.selectedRange().location, caretAtEnd - 1)

        // Dismissing while search header shrinks back cleans up searchResizePulse so modePicker cannot stay hidden.
        canvas.search.text = ""; canvas.queryChanged?("")
        try await waitUntil("Search clear did not project") { !canvas.searching }
        portal.dismiss(.settings)
        XCTAssertFalse(canvas.searchHeaderAnimating)
        XCTAssertFalse(canvas.modePicker.isHidden)

        try await portal.stop()
    }

    @MainActor func testListKeyboardNavigationPreservesTopHeaderVisibleSelectionAndColumns() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 480))
        var style = TaskbarStyle()
        style.renderingMode = .liquidGlass
        canvas.style(style, appearance: .dark)
        window.contentView = canvas
        canvas.configureBrowse(mode: .list, size: .nine)
        var items: [ShelfTileContent] = [
            ShelfTileContent(id: "section:A", name: "A", detail: "", folder: false, available: true, presentation: .letterHeader)
        ]
        for i in 0..<24 {
            items.append(ShelfTileContent(id: "app:a\(i)", name: String(format: "Alpha %02d", i), detail: "Application", folder: false, available: true, presentation: .list))
        }
        items.append(ShelfTileContent(id: "section:Z", name: "Z", detail: "", folder: false, available: true, presentation: .letterHeader))
        for i in 0..<24 {
            items.append(ShelfTileContent(id: "app:z\(i)", name: String(format: "Zeta %02d", i), detail: "Application", folder: false, available: true, presentation: .list))
        }
        canvas.project(items, scope: nil, title: "", searching: false, selection: "app:a0")
        canvas.layoutSubtreeIfNeeded()
        canvas.content.prepare()
        canvas.content.layoutSubtreeIfNeeded()

        XCTAssertEqual(canvas.pageLayout.geometry.listColumns, 2)
        XCTAssertEqual(canvas.selected, "app:a0")
        XCTAssertEqual(canvas.listScrollY, 0, accuracy: 1)

        func keyEvent(_ code: UInt16, _ text: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        }

        // PageDown while empty search is focused scrolls List, then moveDown selects a visible app (not offscreen app:a0).
        XCTAssertTrue(canvas.handleEmptySearchPageKey(try keyEvent(121, "\u{f72d}")))
        XCTAssertGreaterThan(canvas.listScrollY, 100)
        canvas.search.moveDown?()
        let visibleSelected = try XCTUnwrap(canvas.selected)
        XCTAssertNotEqual(visibleSelected, "app:a0")
        let visibleIndex = try XCTUnwrap(canvas.items.firstIndex { $0.id == visibleSelected })
        XCTAssertNotEqual(canvas.items[visibleIndex].presentation, .letterHeader)
        let visibleFrame = try XCTUnwrap(canvas.pageLayout.frame(at: visibleIndex))
        XCTAssertTrue(visibleFrame.intersects(canvas.scroll.documentVisibleRect))

        // Home and Up on the first row keep listScrollY at 0 so the leading section header stays visible.
        XCTAssertTrue(canvas.key(try keyEvent(115, "\u{f729}")))
        XCTAssertEqual(canvas.selected, "app:a0")
        XCTAssertEqual(canvas.listScrollY, 0, accuracy: 1)
        XCTAssertTrue(canvas.key(try keyEvent(126, "\u{f700}")))
        XCTAssertEqual(canvas.selected, "app:a0")
        XCTAssertEqual(canvas.listScrollY, 0, accuracy: 1)

        // Right moves to col 1 of row 0; Up there also keeps listScrollY at 0.
        XCTAssertTrue(canvas.key(try keyEvent(124, "\u{f703}")))
        XCTAssertEqual(canvas.selected, "app:a1")
        XCTAssertEqual(canvas.listScrollY, 0, accuracy: 1)
        XCTAssertTrue(canvas.key(try keyEvent(126, "\u{f700}")))
        XCTAssertEqual(canvas.selected, "app:a1")
        XCTAssertEqual(canvas.listScrollY, 0, accuracy: 1)

        // In 2-column List mode, Down arrow moves to the next row in the same column instead of jumping sideways.
        let col1Row0 = try XCTUnwrap(canvas.pageLayout.frame(at: try XCTUnwrap(canvas.items.firstIndex { $0.id == "app:a1" })))
        XCTAssertTrue(canvas.key(try keyEvent(125, "\u{f701}")))
        XCTAssertEqual(canvas.selected, "app:a3")
        let col1Row1 = try XCTUnwrap(canvas.pageLayout.frame(at: try XCTUnwrap(canvas.items.firstIndex { $0.id == "app:a3" })))
        XCTAssertEqual(col1Row1.midX, col1Row0.midX, accuracy: 1)
        XCTAssertGreaterThan(col1Row1.midY, col1Row0.midY)

        // End jumps outside the prepared band and materializes the Liquid Glass selection plate at the last app.
        XCTAssertTrue(canvas.key(try keyEvent(119, "\u{f72b}")))
        XCTAssertEqual(canvas.selected, "app:z23")
        XCTAssertGreaterThan(canvas.listScrollY, 500)
        if canvas.rendersLiquidGlass {
            XCTAssertTrue(canvas.listSelection.surface.superview === canvas.content)
            XCTAssertEqual(canvas.listSelection.surface.layer?.opacity ?? 0, 1, accuracy: 0.01)
        }
    }

    @MainActor func testReopenAlwaysLandsOnHomePageZeroAndSelectsVisualFirstItem() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ids = (0..<80).map { "app:\($0)" }
        // Anchor layout.root[0] ("app:0") on the last page while "app:1" sits visually first on page 0.
        var positions: [String: ShelfGrid.Position] = [
            "app:0": .init(page: 2, column: 0, row: 0),
            "app:1": .init(page: 0, column: 0, row: 0)
        ]
        var slot = 1
        for id in ids.dropFirst(2) {
            positions[id] = .init(page: slot / 40, column: (slot % 40) % 8, row: (slot % 40) / 8)
            slot += 1
        }
        var tree = ShelfArrangement(root: ids)
        tree.recordPlacement(positions, columns: 8, rows: 5)
        tree.applePresetApplied = true
        try JSONEncoder().encode(tree).write(to: directory.appendingPathComponent("launcher-layout.json"))
        let records = ids.enumerated().map { index, id in
            ShelfApplication(id: id, name: "App \(String(format: "%02d", index))",
                             url: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                             alternatives: [], revision: "1", keys: [],
                             category: index % 2 == 0 ? "public.app-category.utilities" : "public.app-category.music")
        }
        let cache = directory.appendingPathComponent("shelf-catalogue.json")
        try JSONEncoder().encode(records).write(to: cache)
        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: [cache]))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start()
        defer { Task { try? await portal.stop() } }
        func waitUntil(_ message: String, timeout: TimeInterval = 2.0, _ predicate: () -> Bool) async throws {
            let deadline = CACurrentMediaTime() + timeout
            while !predicate() {
                if CACurrentMediaTime() >= deadline { XCTFail(message); return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await waitUntil("Initial scan did not finish") { portal.persistenceState.loaded && portal.categoryApplications.count == 80 }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)

        // Fresh open when layout.root[0] is on the last page stays on page 0 and selects the visual first item ("app:1").
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Initial open did not settle") { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertGreaterThanOrEqual(canvas.pages, 3)
        XCTAssertEqual(canvas.settledPage, 0)
        XCTAssertEqual(canvas.targetPage, 0)
        XCTAssertEqual(canvas.selected, "app:1")

        // Density/geometry change while open on page 0 does not jump to layout.root[0]'s page.
        portal.configure(.init(density: .compact), alignment: .center, animation: .scale)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Compact reopen did not settle") { !portal.presentationAnimating }
        XCTAssertEqual(canvas.settledPage, 0)
        XCTAssertEqual(canvas.selected, "app:1")

        // Cross into Categories and step backward into Home's last page (via edgeEntryPage), then dismiss.
        portal.configure(.init(density: .standard), alignment: .center, animation: .scale)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Standard reopen did not settle") { !portal.presentationAnimating }
        portal.switchBrowseMode(.categories)
        try await waitUntil("Categories switch did not settle") { canvas.browseMode == .categories && !canvas.browseTransition.active }
        canvas.stepPage?(-1)
        try await waitUntil("Edge return to Home did not settle") { canvas.browseMode == .custom && !canvas.browseTransition.active }
        let lastPage = canvas.pages - 1
        XCTAssertEqual(canvas.targetPage, lastPage)

        // Shortcut reopen after landing on Home's last page must open Home on page 0.
        portal.dismiss(.settings)
        portal.toggleFromShortcut(at: anchor, on: screen, style: .init())
        try await waitUntil("Shortcut reopen did not settle") { !portal.presentationAnimating }
        XCTAssertEqual(canvas.browseMode, .custom)
        XCTAssertEqual(canvas.settledPage, 0)
        XCTAssertEqual(canvas.targetPage, 0)
        XCTAssertEqual(canvas.selected, "app:1")

        // Pinch-in reopen after landing on Home's last page and pinching out must also open Home on page 0.
        portal.switchBrowseMode(.categories)
        try await waitUntil("Categories switch for pinch did not settle") { canvas.browseMode == .categories && !canvas.browseTransition.active }
        canvas.stepPage?(-1)
        try await waitUntil("Edge return for pinch did not settle") { canvas.browseMode == .custom && !canvas.browseTransition.active }
        XCTAssertEqual(canvas.targetPage, lastPage)
        let closeSample = ShelfPinchSnapshot(token: 1, direction: .outward, ownsGesture: true, amount: 1, velocity: 2, phase: .ended)
        XCTAssertTrue(portal.trackGesture(closeSample, at: anchor, on: screen, style: .init()))
        try await waitUntil("Outward pinch did not close") { !portal.occupied }
        let openSample = ShelfPinchSnapshot(token: 2, direction: .inward, ownsGesture: true, amount: 1, velocity: 2, phase: .ended, openingConfirmed: true)
        XCTAssertTrue(portal.trackGesture(openSample, at: anchor, on: screen, style: .init()))
        try await waitUntil("Inward pinch did not settle") { portal.occupied && !portal.presentationAnimating }
        XCTAssertEqual(canvas.browseMode, .custom)
        XCTAssertEqual(canvas.settledPage, 0)
        XCTAssertEqual(canvas.targetPage, 0)
        XCTAssertEqual(canvas.selected, "app:1")

        try await portal.stop()
    }

    @MainActor func testListMostUsedSectionJumpGridContextMenuFreezeAndToggle() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let runningApp = try XCTUnwrap(NSWorkspace.shared.runningApplications.first {
            ($0.bundleIdentifier?.isEmpty == false) && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        })
        let liveBundleID = try XCTUnwrap(runningApp.bundleIdentifier)

        var specs: [(id: String, name: String)] = [
            ("test.most.0", "Alpha Zero"),
            ("test.most.1", "Alpha One"),
            ("test.most.2", "Bravo Two"),
            ("test.most.3", "Charlie Three"),
            ("test.most.4", "Delta Four"),
            ("test.most.5", "Echo Five"),
            ("test.most.6", "Foxtrot Six"),
            (liveBundleID, "Golf Live"),
        ]
        for i in 0..<24 {
            specs.append(("test.most.zulu.\(i)", "Zulu \(String(format: "%02d", i))"))
        }
        var urlsByID: [String: URL] = [:]
        for spec in specs {
            let bundleURL = root.appendingPathComponent(spec.name + ".app")
            let contents = bundleURL.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let plist = ["CFBundleIdentifier": spec.id, "CFBundleName": spec.name, "CFBundlePackageType": "APPL", "CFBundleExecutable": "fixture"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            let executable = contents.appendingPathComponent("MacOS/fixture")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            urlsByID[spec.id] = bundleURL
        }

        let now = Date().timeIntervalSince1970
        let usageURL = directory.appendingPathComponent("shelf-usage.json")
        let seededHistory = ShelfUsageHistory(entries: [
            "test.most.0": .init(score: 0.70, lastUsed: now - 60),
            "test.most.1": .init(score: 0.60, lastUsed: now - 60),
            "test.most.2": .init(score: 0.50, lastUsed: now - 60),
            "test.most.3": .init(score: 0.40, lastUsed: now - 60),
            "test.most.4": .init(score: 0.30, lastUsed: now - 60),
            "test.most.5": .init(score: 0.20, lastUsed: now - 60),
            "test.most.6": .init(score: 0.10, lastUsed: now - 60),
        ])
        try seededHistory.save(to: usageURL)

        var launchedURLs: [URL] = []
        let portal = ShelfPortal(
            directory: directory,
            catalogueProvider: ApplicationIndex(directory: directory, roots: [root]),
            applicationLauncher: { url, done in
                launchedURLs.append(url)
                done(nil)
            },
            requiresSpaceSwitch: { _ in false }
        )
        portal.configure(.init(), alignment: .center, animation: .scale, showMostUsed: true)
        portal.start()
        defer { Task { try? await portal.stop() } }

        func waitUntil(_ message: String, timeout: TimeInterval = 2.0, _ predicate: () -> Bool) async throws {
            let deadline = CACurrentMediaTime() + timeout
            while !predicate() {
                if CACurrentMediaTime() >= deadline { XCTFail(message); return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await waitUntil("Initial scan did not finish") {
            portal.persistenceState.loaded && portal.categoryControlsReady && portal.categoryApplications.count == specs.count
        }

        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Open did not settle") { portal.occupied && !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        portal.switchBrowseMode(.list)
        try await waitUntil("List mode did not settle") { canvas.browseMode == .list && !canvas.browseTransition.active }

        // Most used prepends header + max 6 frequent rows while keeping all apps in A-Z below.
        XCTAssertEqual(canvas.items.first?.id, ShelfLibrary.mostUsedSectionID)
        XCTAssertEqual(canvas.items.first?.name, ShelfLibrary.mostUsedHeaderTitle)
        XCTAssertEqual(canvas.items.first?.presentation, .letterHeader)
        let expectedTop6 = (0..<6).map { ShelfLibrary.mostUsedRowID(for: "test.most.\($0)") }
        XCTAssertEqual(Array(canvas.items.dropFirst().prefix(6).map(\.id)), expectedTop6)
        XCTAssertEqual(canvas.items[7].id, "section:A")
        for i in 0..<6 {
            XCTAssertTrue(canvas.items.contains(where: { $0.id == "test.most.\(i)" }), "App must remain in A-Z below")
        }

        // Right-side index rail starts with most-used star and highlights it at top.
        XCTAssertEqual(canvas.letterIndex.letters.first, ShelfLibrary.mostUsedSectionKey)
        XCTAssertEqual(canvas.letterIndex.letters.count, 28)
        XCTAssertTrue(canvas.letterIndex.available.contains(ShelfLibrary.mostUsedSectionKey))
        XCTAssertEqual(canvas.letterIndex.currentLetter, ShelfLibrary.mostUsedSectionKey)

        // Section headers are pure static headers; activating them is a no-op and the index rail jumps to Most used.
        canvas.scrollToListItem("section:Z")
        let scrolledY = canvas.listScrollY
        XCTAssertGreaterThan(scrolledY, 0)
        canvas.activate?(ShelfLibrary.mostUsedSectionID)
        XCTAssertTrue(canvas.verticalList)
        XCTAssertEqual(canvas.listScrollY, scrolledY, accuracy: 1)
        canvas.activate?("section:A")
        XCTAssertTrue(canvas.verticalList)
        XCTAssertEqual(canvas.listScrollY, scrolledY, accuracy: 1)
        let headerTile = try XCTUnwrap(canvas.content.preparedTiles.first { $0.content?.id == "section:Z" })
        XCTAssertFalse(headerTile.containsPointerTarget(NSPoint(x: headerTile.bounds.midX, y: headerTile.bounds.midY)))
        XCTAssertFalse(headerTile.activateItem())
        canvas.letterIndex.jump?(ShelfLibrary.mostUsedSectionKey)
        XCTAssertEqual(canvas.listScrollY, 0, accuracy: 1)
        XCTAssertEqual(canvas.letterIndex.currentLetter, ShelfLibrary.mostUsedSectionKey)

        // Right-click menu on frequent row includes "Remove from Most used"; A-Z row does not.
        let frequentMenu = try XCTUnwrap(canvas.contextMenuForItem?(ShelfLibrary.mostUsedRowID(for: "test.most.0")))
        let removeItem = try XCTUnwrap(frequentMenu.items.first(where: { $0.title == L10n.tr("Remove from Most used") }))
        let normalMenu = try XCTUnwrap(canvas.contextMenuForItem?("test.most.0"))
        XCTAssertFalse(normalMenu.items.contains(where: { $0.title == L10n.tr("Remove from Most used") }))
        removeItem.perform()
        await portal.drainSaves()
        let expectedAfterRemove = (1..<7).map { ShelfLibrary.mostUsedRowID(for: "test.most.\($0)") }
        XCTAssertEqual(Array(canvas.items.dropFirst().prefix(6).map(\.id)), expectedAfterRemove)
        XCTAssertTrue(canvas.items.contains(where: { $0.id == "test.most.0" }), "Removed app stays in A-Z")
        let persistedAfterRemove = try XCTUnwrap(try ShelfUsageHistory.load(from: usageURL))
        XCTAssertNil(persistedAfterRemove.entries["test.most.0"])

        // Live activation while panel is open records to disk without reshuffling rows until next open.
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: runningApp]
        )
        await portal.drainSaves()
        let persistedAfterLive = try XCTUnwrap(try ShelfUsageHistory.load(from: usageURL))
        XCTAssertNotNil(persistedAfterLive.entries[liveBundleID])
        XCTAssertEqual(Array(canvas.items.dropFirst().prefix(6).map(\.id)), expectedAfterRemove, "Most used stays frozen while open")
        // Dock badge updates while open must refresh badges without unfreezing Most used order.
        portal.updateNotificationBadges(["test.most.1": "3"])
        XCTAssertEqual(Array(canvas.items.dropFirst().prefix(6).map(\.id)), expectedAfterRemove, "Badge update while open must keep Most used frozen")
        XCTAssertEqual(canvas.items.first(where: { $0.id == ShelfLibrary.mostUsedRowID(for: "test.most.1") })?.notificationBadge, "3")

        // Closing and reopening reflects the newly recorded top app.
        portal.dismiss(.settings)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Reopen did not settle") { portal.occupied && !portal.presentationAnimating }
        XCTAssertEqual(canvas.items[1].id, ShelfLibrary.mostUsedRowID(for: liveBundleID))

        // Sparse state (2 apps) shows only those 2 rows under Most used.
        for id in [liveBundleID, "test.most.1", "test.most.4", "test.most.5", "test.most.6"] {
            if let item = canvas.contextMenuForItem?(ShelfLibrary.mostUsedRowID(for: id)).items.first(where: { $0.title == L10n.tr("Remove from Most used") }) {
                item.perform()
            }
        }
        await portal.drainSaves()
        XCTAssertEqual(canvas.items.first?.id, ShelfLibrary.mostUsedSectionID)
        XCTAssertEqual(canvas.items[1].id, ShelfLibrary.mostUsedRowID(for: "test.most.2"))
        XCTAssertEqual(canvas.items[2].id, ShelfLibrary.mostUsedRowID(for: "test.most.3"))
        XCTAssertEqual(canvas.items[3].id, "section:A")

        // Clicking a frequent row launches the underlying app URL.
        canvas.activate?(ShelfLibrary.mostUsedRowID(for: "test.most.2"))
        try await waitUntil("Launch departure did not finish") { !portal.occupied }
        XCTAssertEqual(launchedURLs.last?.standardizedFileURL, urlsByID["test.most.2"]?.standardizedFileURL)

        // Toggling showMostUsed OFF hides section, disables star index, and deletes shelf-usage.json.
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Reopen before toggle OFF did not settle") { portal.occupied && !portal.presentationAnimating }
        XCTAssertEqual(canvas.items.first?.id, ShelfLibrary.mostUsedSectionID)
        portal.configure(.init(), alignment: .center, animation: .scale, showMostUsed: false)
        await portal.drainSaves()
        XCTAssertEqual(canvas.items.first?.id, "section:A")
        XCTAssertFalse(canvas.items.contains(where: { $0.id == ShelfLibrary.mostUsedSectionID }))
        XCTAssertFalse(canvas.letterIndex.available.contains(ShelfLibrary.mostUsedSectionKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: usageURL.path))

        // Re-enabling showMostUsed re-triggers Spotlight seeding cleanly.
        portal.configure(.init(), alignment: .center, animation: .scale, showMostUsed: true)
        try await waitUntil("Re-enabling showMostUsed did not recreate shelf-usage.json via Spotlight seed") {
            FileManager.default.fileExists(atPath: usageURL.path)
        }
        try await portal.stop()

        // Corrupt shelf-usage.json is preserved on subsequent usage events until user toggles Most used OFF.
        let corruptPayload = Data("{corrupt-usage-payload".utf8)
        try corruptPayload.write(to: usageURL)
        var failNextLaunch = true
        let corruptPortal = ShelfPortal(
            directory: directory,
            catalogueProvider: ApplicationIndex(directory: directory, roots: [root]),
            applicationLauncher: { _, done in
                done(failNextLaunch ? CocoaError(.fileNoSuchFile) : nil)
            },
            requiresSpaceSwitch: { _ in false }
        )
        corruptPortal.configure(.init(), alignment: .center, animation: .scale, showMostUsed: true)
        corruptPortal.start()
        defer { Task { try? await corruptPortal.stop() } }
        try await waitUntil("Corrupt-file portal scan did not finish") {
            corruptPortal.persistenceState.loaded && corruptPortal.categoryControlsReady && corruptPortal.categoryApplications.count == specs.count
        }
        corruptPortal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Corrupt-file portal open did not settle") { corruptPortal.occupied && !corruptPortal.presentationAnimating }
        let corruptCanvas = try XCTUnwrap(corruptPortal.canvas)
        XCTAssertFalse(corruptCanvas.items.contains(where: { $0.id == ShelfLibrary.mostUsedSectionID }))

        // Launch failure and subsequent live activation must not overwrite the corrupt file.
        corruptCanvas.activate?("test.most.0")
        try await waitUntil("Failed launch departure did not finish") { !corruptPortal.occupied }
        failNextLaunch = false
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: NSWorkspace.shared,
            userInfo: [NSWorkspace.applicationUserInfoKey: runningApp]
        )
        await corruptPortal.drainSaves()
        XCTAssertEqual(try Data(contentsOf: usageURL), corruptPayload, "Corrupt shelf-usage.json must not be clobbered by usage writes")

        // Turning Most used OFF deletes the corrupt file and clears save protection; re-enabling seeds cleanly.
        corruptPortal.configure(.init(), alignment: .center, animation: .scale, showMostUsed: false)
        await corruptPortal.drainSaves()
        XCTAssertFalse(FileManager.default.fileExists(atPath: usageURL.path))
        corruptPortal.configure(.init(), alignment: .center, animation: .scale, showMostUsed: true)
        try await waitUntil("Re-enabling after corrupt delete did not recreate valid shelf-usage.json") {
            FileManager.default.fileExists(atPath: usageURL.path)
        }
        let recovered = try XCTUnwrap(try ShelfUsageHistory.load(from: usageURL))

        // Failed launch does not record usage; successful launch does.
        corruptPortal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Reopen after recovery did not settle") { corruptPortal.occupied && !corruptPortal.presentationAnimating }
        // Spotlight can seed even a freshly created fixture before its first launch.
        if recovered.entries["test.most.0"] != nil {
            let menu = try XCTUnwrap(corruptCanvas.contextMenuForItem?(ShelfLibrary.mostUsedRowID(for: "test.most.0")))
            try XCTUnwrap(menu.items.first { $0.title == L10n.tr("Remove from Most used") }).perform()
            await corruptPortal.drainSaves()
            XCTAssertNil(try ShelfUsageHistory.load(from: usageURL)?.entries["test.most.0"])
        }
        failNextLaunch = true
        corruptCanvas.activate?("test.most.0")
        try await waitUntil("Failed launch departure did not close") { !corruptPortal.occupied }
        await corruptPortal.drainSaves()
        XCTAssertNil(try ShelfUsageHistory.load(from: usageURL)?.entries["test.most.0"])

        corruptPortal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Reopen for successful launch did not settle") { corruptPortal.occupied && !corruptPortal.presentationAnimating }
        failNextLaunch = false
        corruptCanvas.activate?("test.most.0")
        try await waitUntil("Successful launch departure did not close") { !corruptPortal.occupied }
        await corruptPortal.drainSaves()
        XCTAssertNotNil(try ShelfUsageHistory.load(from: usageURL)?.entries["test.most.0"])
        try await corruptPortal.stop()
    }
}
