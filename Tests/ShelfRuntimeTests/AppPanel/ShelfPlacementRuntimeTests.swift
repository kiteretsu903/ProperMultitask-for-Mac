import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor final class ShelfPlacementRuntimeTests: XCTestCase {
    private func withPortal(_ tree:ShelfArrangement,body:(ShelfPortal,ShelfCanvas) async throws -> Void) async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var saved = tree; saved.applePresetVersion = 1
        try JSONEncoder().encode(saved).write(to:dir.appendingPathComponent("launcher-layout.json"))
        let ids = saved.root.flatMap { saved.folders[$0]?.apps ?? [$0] }
        let apps = ids.map { ShelfApplication(id:$0,name:$0,url:dir.appendingPathComponent($0+".app"),alternatives:[],revision:"1",keys:[$0]) }
        try JSONEncoder().encode(apps).write(to:dir.appendingPathComponent("shelf-catalogue.json"))
        let badRoot = dir.appendingPathComponent("bad-root"); try Data().write(to:badRoot)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[badRoot]))
        portal.configure(.init(),alignment:.center,animation:.scale); portal.start()
        do {
            for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(5)) }
            let screen = try XCTUnwrap(NSScreen.main)
            portal.toggle(at:CGRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
            for _ in 0..<200 where portal.presentationAnimating { try await Task.sleep(for:.milliseconds(5)) }
            try await body(portal,XCTUnwrap(portal.canvas))
        } catch {
            try? await portal.stop(); throw error
        }
        try await portal.stop()
    }
    func testNarrowHomeKeepsTheWholeRectangularFootprint() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:300,height:360))
        canvas.project([],scope:nil,title:"",searching:false,selection:nil)
        let fits = canvas.pageLayout.geometry.columns >= 4 && canvas.pageLayout.geometry.rows >= 2
        XCTAssertTrue(fits,"Actual packing dimensions must fit a4×2 card")
        guard fits else { return } // Preserve the failing assertion without trapping the process.
        canvas.project([.init(id:"folder:wide",name:"Wide",detail:"",folder:true,available:true,size:.eighteen)],scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements.first?.footprint,.init(columns:4,rows:2))
        XCTAssertEqual(canvas.pageLayout.geometry.columns,canvas.rootGridColumns)
    }
    func testNarrowCategoryDensityUpdatesDimensionsBeforePackingWideCards() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:300,height:500))
        for size in [ShelfFolderSize.nine,.eighteen,.nine] {
            canvas.configureBrowse(mode:.categories,size:size,alphabet:false)
            canvas.project([.init(id:"category:wide",name:"Wide",detail:"",folder:true,available:true,size:size,category:true)],scope:nil,title:"",searching:false,selection:nil)
            XCTAssertEqual(canvas.pageLayout.geometry.columns,canvas.categoryGridDimensions.columns)
            XCTAssertEqual(canvas.pageLayout.geometry.grid.placements.first?.footprint,size.footprint)
        }
    }
    func testChildReorderDoesNotCommitTheTemporaryRootDensity() async throws {
        var tree = ShelfArrangement(root:["folder:wide"]+(0..<52).map { "app:\($0)" },folders:["folder:wide":.init(name:"Folder",apps:["child:a","child:b"],size:.nine)])
        let grid = ShelfGrid(footprints:tree.root.map { tree.folders[$0]?.size.footprint ?? .unit },columns:8,rows:5)
        let plan = try XCTUnwrap(grid.moving(0,to:.init(page:1,column:6,row:3),columns:8,rows:5))
        try tree.apply(.placeRoot(Dictionary(uniqueKeysWithValues:zip(tree.root,plan)),columns:8,rows:5))
        let original = tree
        try await withPortal(tree) { portal,canvas in
            XCTAssertTrue(portal.change(.resize("folder:wide",.eighteen)))
            canvas.activate?("folder:wide")
            for _ in 0..<100 where canvas.contentMotionActive { try await Task.sleep(for:.milliseconds(5)) }
            XCTAssertEqual(canvas.scope,"folder:wide")
            XCTAssertTrue(portal.change(.move("child:a",folder:"folder:wide",index:2)))
            XCTAssertEqual(portal.persistenceState.layout.folders["folder:wide"]?.apps,["child:b","child:a"])
            XCTAssertEqual(portal.persistenceState.layout.positions,original.positions)
            XCTAssertEqual(portal.persistenceState.layout.placementContext,original.placementContext)
            XCTAssertTrue(portal.change(.resize("folder:wide",.nine)))
            XCTAssertEqual(canvas.rootPositions["folder:wide"],original.positions?["folder:wide"])
            await portal.drainSaves()
            XCTAssertEqual(portal.persistenceState.layout.positions,original.positions)
        }
    }
    func testLiveGeometryUsesTheSameProjectionAsTheNextControllerRefresh() async throws {
        var tree = ShelfArrangement(root:(0..<41).map { "app:\($0)" })
        let grid = ShelfGrid(footprints:Array(repeating:.unit,count:41),columns:8,rows:5)
        tree.recordPlacement(Dictionary(uniqueKeysWithValues:zip(tree.root,grid.placements.map(\.position))),columns:8,rows:5)
        try await withPortal(tree) { portal,canvas in
            let original = portal.persistenceState.layout
            let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
            for size in [CGSize(width:1000,height:570),CGSize(width:1000,height:424),CGSize(width:520,height:570)] {
                host.logicalSize = size; host.present(CGRect(origin:.zero,size:size)); canvas.layoutSubtreeIfNeeded()
                try await Task.sleep(for:.milliseconds(30))
                let columns = canvas.rootGridColumns, rows = canvas.rootGridRows
                let expected = original.projectedGrid(columns:columns,rows:rows).positions
                let before = Dictionary(uniqueKeysWithValues:zip(canvas.items.map(\.id),canvas.pageLayout.geometry.grid.placements.map(\.position)))
                XCTAssertEqual(before,expected,"Live dimensions must consume the mapped canonical projection")
                XCTAssertEqual(canvas.rootPositions,expected)
                canvas.queryChanged?("")
                try await Task.sleep(for:.milliseconds(40))
                let after = Dictionary(uniqueKeysWithValues:zip(canvas.items.map(\.id),canvas.pageLayout.geometry.grid.placements.map(\.position)))
                XCTAssertEqual(after,before,"A later controller refresh must not jump the same live geometry")
                XCTAssertEqual(portal.persistenceState.layout,original)
            }
        }
    }
    func testCategoryDensityRoundTripRestoresTheManualPageAndVisibleSelection() async throws {
        try await withPortal(ShelfArrangement(root:["app:0","app:1"])) { portal,canvas in
            portal.switchBrowseMode(.categories)
            for _ in 0..<200 where canvas.contentMotionActive { try await Task.sleep(for:.milliseconds(5)) }
            let id = try XCTUnwrap(canvas.items.first?.id)
            let dimensions = canvas.categoryGridDimensions
            let saved = [id:ShelfGrid.Position(page:1,column:dimensions.columns-2,row:0)]
            XCTAssertTrue(portal.reorderCategories(saved,columns:dimensions.columns,rows:dimensions.rows))
            canvas.navigate?(1)
            for _ in 0..<200 where canvas.settledPage != 1 { try await Task.sleep(for:.milliseconds(5)) }
            XCTAssertEqual(canvas.settledPage,1)
            portal.setCategorySize(.eighteen)
            XCTAssertEqual(canvas.rootPositions,[:])
            XCTAssertEqual(canvas.targetPage,0)
            portal.setCategorySize(.nine)
            XCTAssertEqual(portal.browsePreferences.categoryPlacement?.positions,saved)
            XCTAssertEqual(canvas.rootPositions,saved)
            XCTAssertEqual(canvas.targetPage,1,"Restored manual anchors must not leave the selection on an empty page")
            XCTAssertEqual(canvas.offset,1,accuracy:0.001)
        }
    }

    func testLiveGeometryDuringFolderCloseCompletesThePendingNavigation() async throws {
        let tree = ShelfArrangement(root:["folder:test"],folders:["folder:test":.init(name:"Folder",apps:["child:a","child:b"],size:.nine)])
        try await withPortal(tree) { portal,canvas in
            canvas.activate?("folder:test")
            for _ in 0..<200 where canvas.contentMotionActive { try await Task.sleep(for:.milliseconds(5)) }
            XCTAssertEqual(canvas.scope,"folder:test")
            let before = portal.persistenceState.layout
            canvas.goBack?(); XCTAssertTrue(canvas.closingFolder)
            let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
            let size = CGSize(width:520,height:570)
            host.logicalSize = size; host.present(CGRect(origin:.zero,size:size)); canvas.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(400))
            XCTAssertNil(portal.intent.folder); XCTAssertNil(canvas.scope)
            XCTAssertFalse(canvas.closingFolder)
            XCTAssertEqual(portal.persistenceState.layout,before)
        }
    }

}
