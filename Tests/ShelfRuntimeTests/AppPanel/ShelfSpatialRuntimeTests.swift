import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfSpatialRuntimeTests: XCTestCase {
    @MainActor func testGrabOffsetAndPreviewMatchCommittedGridFromEveryCorner() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let items = [ShelfTileContent(id:"folder:f",name:"F",detail:"",folder:true,available:true,size:.nine)] + (0..<80).map { ShelfTileContent(id:"app:\($0)",name:"A",detail:"",folder:false,available:true) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        let cell = NSSize(width:canvas.pageLayout.geometry.gridWidth/8,height:canvas.pageLayout.geometry.height/5)
        for page in [0,1] { for grab in [NSPoint(x:10,y:10),NSPoint(x:2*cell.width-10,y:10),NSPoint(x:10,y:2*cell.height-10),NSPoint(x:2*cell.width-10,y:2*cell.height-10)] {
            canvas.targetPage = page; canvas.settledPage = page; canvas.setOffset(Double(page)); canvas.dragGrabOffset = grab
            let point = NSPoint(x:CGFloat(page)*canvas.pageLayout.geometry.width+canvas.pageLayout.geometry.horizontalInset+4*cell.width+grab.x,y:2*cell.height+grab.y)
            XCTAssertEqual(canvas.spatialDestination(source:0,point:point),.init(page:page,column:4,row:2))
            XCTAssertEqual(canvas.updateSpatialDrop(0,point:point),.move)
            let plan = try XCTUnwrap(canvas.spatialPlan)
            // Preview does not alter the geometry used to resolve the next pointer sample.
            XCTAssertEqual(canvas.pageLayout.geometry.page(for:0),0)
            canvas.rootPositions = Dictionary(uniqueKeysWithValues:zip(items.map(\.id),plan))
            canvas.clearDrop(); canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
            XCTAssertEqual(canvas.pageLayout.geometry.grid.placements.map(\.position),plan)
            let selectedFrame = try XCTUnwrap(canvas.pageLayout.frame(at:0))
            XCTAssertEqual(selectedFrame.minX,CGFloat(page)*canvas.pageLayout.geometry.width+canvas.pageLayout.geometry.horizontalInset+4*cell.width,accuracy:0.001)
            XCTAssertEqual(selectedFrame.minY,2*cell.height,accuracy:0.001)
            canvas.rootPositions = [:]; canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        } }
    }
    @MainActor func testDroppingSingleIntoTrailingEmptyCellPreviewsCompactLanding() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let items = (0..<5).map { ShelfTileContent(id:"app:\($0)",name:"A",detail:"",folder:false,available:true) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        let cell = NSSize(width:canvas.pageLayout.geometry.gridWidth/8,height:canvas.pageLayout.geometry.height/5)
        canvas.dragGrabOffset = .zero
        XCTAssertEqual(canvas.updateSpatialDrop(0,point:NSPoint(x:canvas.pageLayout.geometry.horizontalInset+6*cell.width,y:3*cell.height)),.move)
        let plan = try XCTUnwrap(canvas.spatialPlan)
        XCTAssertEqual(plan[0],.init(page:0,column:4,row:0))
        XCTAssertEqual(Array(plan.dropFirst()),(0..<4).map { .init(page:0,column:$0,row:0) })
        canvas.rootPositions = Dictionary(uniqueKeysWithValues:zip(items.map(\.id),plan))
        canvas.clearDrop(); canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements.map(\.position),plan)
    }
    @MainActor func testResizingStaysOnCurrentPageAndInsertsOverflowPage() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        var tree = ShelfArrangement(root:["folder:f"]+(0..<79).map { "app:\($0)" },folders:["folder:f":ShelfFolder(name:"F",apps:["child"])])
        tree.applePresetVersion = 1
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory.appendingPathComponent("launcher-layout.json")]))
        portal.start()
        try await Task.sleep(nanoseconds:150_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:TaskbarStyle())
        try await Task.sleep(nanoseconds:250_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        let old = canvas.pageLayout.geometry.grid
        canvas.activate?("folder:f")
        try await Task.sleep(nanoseconds:250_000_000)
        XCTAssertEqual(canvas.scope,"folder:f")
        XCTAssertTrue(portal.change(.resize("folder:f",.nine)))
        XCTAssertNil(canvas.scope)
        XCTAssertEqual(canvas.targetPage,0)
        XCTAssertEqual(canvas.offset,0,accuracy:0.001)
        XCTAssertEqual(canvas.pageLayout.geometry.page(for:0),0)
        let expected = try XCTUnwrap(old.resizing(0,to:.init(columns:2,rows:2),columns:canvas.rootGridColumns,rows:canvas.rootGridRows))
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements.map(\.position),expected)
        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:directory.appendingPathComponent("launcher-layout.json")))
        XCTAssertEqual(saved.positions?["folder:f"]?.page,0)
        XCTAssertEqual(saved.placementContext.folderSizes["folder:f"],.small,"Density retains its original canonical footprint")
        try await portal.stop()
    }
}
