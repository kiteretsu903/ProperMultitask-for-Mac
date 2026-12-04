import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfProjectionLifecycleTests: XCTestCase {
    @MainActor func testSearchDiscardsObsoleteScenesAndDoesNotAccumulateAdapters() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let apps = (0..<40).map { ShelfTileContent(id:"a\($0)",name:"Application \($0)",detail:"",folder:false,available:true) }
        canvas.project(apps,scope:nil,title:"",searching:false,selection:"a0")
        let root = canvas.content
        // Unknown integration children must leave with an obsolete scene;
        // replacement owns exactly its prepared item identities.
        for _ in 0..<12 {
            let stale = ShelfTile(frame:NSRect(x:24,y:0,width:119,height:119))
            stale.configure(apps[0],canvas:canvas); root.addSubview(stale)
        }
        for cycle in 0..<12 {
            let searching = cycle%2 == 0
            let values = searching ? [apps[1]] : apps
            let previous = canvas.content
            canvas.project(values,scope:nil,title:"",searching:searching,selection:values[0].id)
            canvas.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds:10_000_000)
            XCTAssertFalse(previous === canvas.content)
            XCTAssertNil(previous.superview,"Old backing views must leave the render tree")
            let drawn = canvas.content.subviews.compactMap { $0 as? ShelfTile }.filter { !$0.isHidden && $0.alphaValue > 0 }
            let identities = drawn.compactMap { $0.content?.id }
            XCTAssertEqual(Set(identities).count,identities.count,"Only one drawn view per app")
            XCTAssertTrue(Set(identities).isSubset(of:Set(values.map(\.id))))
            XCTAssertEqual(canvas.selected,values[0].id)
        }
        XCTAssertNil(root.superview)
    }
    @MainActor func testPageHostsStayBoundedAcrossPagingAndBorrowedOpticsRestoreExactlyOnce() throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; defer { panel.contentView = nil }
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let items = (0..<120).map { ShelfTileContent(id:"folder:\($0)",name:"Folder \($0)",detail:"",folder:$0 % 2 == 0,available:true,size:.nine) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        let surface = canvas.content, hosts = surface.hostingViewIdentities
        func assertBadgeOrder() {
            let identities = surface.hostingViewIdentities
            let foregroundPlane = try! XCTUnwrap(surface.subviews.first { $0.layer === surface.foregroundLayer })
            let planeChildren = Set(foregroundPlane.subviews.map(ObjectIdentifier.init))
            let ranks = Dictionary(uniqueKeysWithValues:surface.subviews.enumerated().map { (ObjectIdentifier($0.element),$0.offset) })
            let optics = stride(from:0,to:identities.count,by:3).compactMap { ranks[identities[$0]] }
            let foregrounds = stride(from:1,to:identities.count,by:3).map { identities[$0] }
            let badges = stride(from:2,to:identities.count,by:3).compactMap { ranks[identities[$0]] }
            let foregroundRank = try! XCTUnwrap(ranks[ObjectIdentifier(foregroundPlane)])
            XCTAssertTrue(foregrounds.allSatisfy { planeChildren.contains($0) })
            XCTAssertLessThan(optics.max()!,foregroundRank,"Every folder optical plane stays below the foreground plane")
            XCTAssertLessThan(foregroundRank,badges.min()!,"Every badge plane stays above the foreground plane")
        }
        assertBadgeOrder()
        XCTAssertLessThanOrEqual(hosts.count,9,"Preparation is bounded by pages, not by the number of cards")
        XCTAssertLessThan(hosts.count,surface.preparedTiles.count)
        let destination = NSView(frame:canvas.bounds); destination.wantsLayer = true
        destination.appearance = NSAppearance(named:.aqua)
        canvas.addSubview(destination)
        canvas.removalKind = { _ in .ordinary }
        canvas.setEditingApps(true)
        let playbacks = surface.beginBadgeOpticalPlayback(in:destination,sourcePlane:canvas,sourceFrame:canvas.bounds)
        XCTAssertFalse(playbacks.isEmpty)
        XCTAssertEqual(surface.borrowedOpticalPageCount,playbacks.count)
        for playback in playbacks {
            XCTAssertEqual(playback.planes.map(\.aboveForeground),[true])
            for plane in playback.planes {
                XCTAssertTrue(plane.view.superview === destination)
                XCTAssertEqual(plane.view.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.darkAqua,"Optical borrowing preserves the explicit canvas theme")
            }
            playback.present(ShelfOpticalWarp(map:{ $0 },time:CACurrentMediaTime()),visible:true)
            playback.restore(); playback.restore()
            for plane in playback.planes {
                XCTAssertTrue(plane.view.superview === surface)
                XCTAssertNil(plane.view.layer?.mask)
                XCTAssertNil(plane.view.appearance,"Restoration returns the inherited canvas theme")
            }
        }
        XCTAssertEqual(surface.hostingViewIdentities,hosts)
        XCTAssertEqual(surface.borrowedOpticalPageCount,0)
        assertBadgeOrder()
        for page in 0..<canvas.pages {
            canvas.setOffset(Double(page))
            surface.prepareForDisplay()
            assertBadgeOrder()
            XCTAssertLessThanOrEqual(surface.hostingViewCount,9)
            XCTAssertTrue(surface.preparedIndices.contains { canvas.pageLayout.geometry.page(for:$0) == page })
            XCTAssertEqual(Set(surface.preparedTiles.compactMap { $0.content?.id }).count,surface.preparedTiles.count)
        }
        XCTAssertGreaterThanOrEqual(canvas.pages,3)
        canvas.setOffset(0); surface.prepareForDisplay()
        let retiring = surface.beginBadgeOpticalPlayback(in:destination,sourcePlane:canvas,sourceFrame:canvas.bounds)
        XCTAssertFalse(retiring.isEmpty)
        canvas.setOffset(Double(canvas.pages-1)); surface.prepareForDisplay()
        for playback in retiring {
            XCTAssertTrue(playback.planes.allSatisfy { $0.view.superview === destination },"Outstanding optical playback keeps its old planes until restore")
            playback.restore()
            XCTAssertTrue(playback.planes.allSatisfy { $0.view.superview == nil },"An evicted page must not be reattached as an untracked ghost host")
        }
        destination.removeFromSuperview()
    }
    @MainActor func testNativeDragRetainsItemAndNeighborMotionThroughFinalProjection() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let apps = (0..<4).map { ShelfTileContent(id:"a\($0)",name:"A",detail:"",folder:false,available:true) }
        canvas.project(apps,scope:nil,title:"",searching:false,selection:nil)
        let source = canvas.content
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; defer { canvas.finishLiftImmediately(); panel.contentView = nil }
        let input = source.tile(at:0)!, neighbor = source.tile(at:1)!
        canvas.setEditingApps(true)
        let neighborMotion = neighbor.visual.motion
        let witnessTime = CACurrentMediaTime()+0.4
        let neighborPose = neighborMotion.pose(at:witnessTime)
        let art = canvas.convert(input.artworkFrame,from:input)
        canvas.startLift(tile:input,point:CGPoint(x:art.midX,y:art.midY))
        canvas.draggingProjection = true
        canvas.project(Array(apps.reversed()),scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(source === canvas.content)
        XCTAssertNotNil(source.superview)
        XCTAssertTrue(source.tile(at:3) === input,"Reorder preserves the item adapter and its shared motion epoch")
        XCTAssertTrue(input.window === panel,"The original system-drag input view must remain attached after its item moves")
        canvas.draggingProjection = false
        canvas.finishLiftImmediately()
        canvas.project(Array(apps.reversed()),scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(source === canvas.content)
        XCTAssertTrue(source.tile(at:3) === input)
        XCTAssertTrue(source.tile(at:2) === neighbor)
        XCTAssertTrue(source.tile(at:2)?.visual.motion === neighborMotion)
        XCTAssertEqual(neighborMotion.pose(at:witnessTime).rotation,neighborPose.rotation,accuracy:0.00001,"Native drag completion must not restart the neighbor editing epoch")
        XCTAssertEqual(canvas.items.map(\.id),apps.reversed().map(\.id))

        let root = (0..<80).map { ShelfTileContent(id: "app:\($0)",name: "App \($0)",detail: "",folder: false,available: true) }
        canvas.project(root,scope: nil,title: "",searching: false,selection: root[0].id)
        let rootSource = canvas.content
        canvas.draggingProjection = true
        canvas.project(Array(root.prefix(2)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        // Opening a folder retains the root separately so closing can reuse its
        // prepared cells. The native drag source need not be the active list.
        XCTAssertFalse(canvas.content === rootSource)
        XCTAssertNotNil(rootSource.superview)
        let folder = canvas.content
        canvas.project(Array(root.prefix(1)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.content === folder)
        canvas.draggingProjection = false
        canvas.project(Array(root.prefix(1)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.content === folder)
        XCTAssertEqual(canvas.content.itemCount,1)
        canvas.project(root,scope: nil,title: "",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.content === rootSource)
        XCTAssertEqual(canvas.content.itemCount,80)
    }
}
