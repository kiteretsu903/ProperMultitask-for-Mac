import XCTest
@testable import TaskbarCore

final class ShelfSpatialTests: XCTestCase {
    func testExtremePersistedAnchorsReflowWithoutOverflow() throws {
        let anchors: [ShelfGrid.Position] = [
            .init(page: 0,column: .max,row: 0), .init(page: 0,column: 0,row: .max),
            .init(page: .max,column: 0,row: 0), .init(page: 0,column: .min,row: 0),
            .init(page: 0,column: 0,row: .min), .init(page: .min,column: 0,row: 0)
        ]
        var arrangement = ShelfArrangement(root: anchors.indices.map { "app:\($0)" })
        arrangement.positions = Dictionary(uniqueKeysWithValues: zip(arrangement.root,anchors))
        let restored = try JSONDecoder().decode(ShelfArrangement.self,from: JSONEncoder().encode(arrangement))
        try restored.validate()
        let grid = ShelfGrid(footprints: Array(repeating:ShelfGrid.Footprint.unit,count: anchors.count),columns: 4,rows: 3,
                             anchors: restored.root.map { restored.positions?[$0] })
        XCTAssertEqual(grid.placements.map(\.position),ShelfGrid(footprints: Array(repeating:ShelfGrid.Footprint.unit,count: anchors.count),columns: 4,rows: 3).placements.map(\.position))
        for destination in anchors { XCTAssertNil(grid.moving(0,to: destination,columns: 4,rows: 3)) }
    }
    func testEveryFolderDropPreservesUnaffectedCellsAndSurvivesReload() throws {
        for columns in [6,8,12] {
            let footprints = (0..<110).map { $0%9 == 0 ? ShelfGrid.Footprint(columns:2,rows:2) : .unit }
            let grid = ShelfGrid(footprints:footprints,columns:columns,rows:5)
            for source in footprints.indices where !footprints[source].isUnit {
                for page in 0..<grid.pageCount { for row in 0..<4 { for column in 0..<columns-1 {
                    let target = ShelfGrid.Position(page:page,column:column,row:row)
                    guard let plan = grid.moving(source,to:target,columns:columns,rows:5) else { continue }
                    XCTAssertEqual(plan[source],target)
                    let rebuilt = ShelfGrid(footprints:footprints,columns:columns,rows:5,anchors:plan.map(Optional.some))
                    XCTAssertEqual(rebuilt.placements.map(\.position),plan)
                    XCTAssertEqual(rebuilt.pageCount,grid.pageCount)
                    for i in footprints.indices where i != source {
                        let old = grid.placements[i]
                        let overlaps = old.page == page && old.column < column+2 && old.column+old.footprint.columns > column && old.row < row+2 && old.row+old.footprint.rows > row
                        if !overlaps { XCTAssertEqual(plan[i],old.position) }
                    }
                } } }
            }
        }
    }
    func testImpossibleDropIsRejectedRatherThanMovingOtherPages() {
        // A single app cannot displace a 2x2 folder when its former cell is the only hole.
        let grid = ShelfGrid(footprints:[.unit,.init(columns:2,rows:2)]+Array(repeating:ShelfGrid.Footprint.unit,count:7),columns:4,rows:3)
        let folder = grid.placements[1]
        XCTAssertNil(grid.moving(0,to:folder.position,columns:4,rows:3))
        XCTAssertNil(grid.moving(1,to:.init(page:0,column:3,row:2),columns:4,rows:3))
        XCTAssertNil(grid.moving(1,to:.init(page:2,column:0,row:0),columns:4,rows:3))
    }
    func testSavedSpatialPositionsAndNewAppsDoNotCompactPages() throws {
        var layout = ShelfArrangement(root:["folder:f"]+(0..<45).map { "app:\($0)" },folders:["folder:f":ShelfFolder(name:"F",apps:["child"],size:.nine)])
        let grid = ShelfGrid(footprints:layout.root.map { layout.folders[$0]?.size.footprint ?? .unit },columns:8,rows:5)
        let plan = try XCTUnwrap(grid.moving(0,to:.init(page:1,column:4,row:2),columns:8,rows:5))
        try layout.apply(.placeRoot(Dictionary(uniqueKeysWithValues:zip(layout.root,plan)),columns:8,rows:5))
        let restored = try JSONDecoder().decode(ShelfArrangement.self,from:JSONEncoder().encode(layout))
        XCTAssertEqual(restored,layout)
        let appended = restored.browsing(appending:["new:1","new:2"])
        let rebuilt = ShelfGrid(footprints:appended.root.map { appended.folders[$0]?.size.footprint ?? .unit },columns:8,rows:5,anchors:appended.root.map { appended.positions?[$0] })
        XCTAssertEqual(Array(rebuilt.placements.prefix(plan.count)).map(\.position),plan)
        XCTAssertEqual(Set((0..<rebuilt.pageCount).flatMap { rebuilt.indices(on:$0) }),Set(appended.root.indices))
        var bad = layout.positions!; bad["app:0"] = bad["folder:f"]
        XCTAssertThrowsError(try layout.apply(.placeRoot(bad,columns:8,rows:5)))
    }
    func testExpansionInsertsOverflowPageBeforeExistingNextPage() throws {
        let grid = ShelfGrid(footprints:Array(repeating:ShelfGrid.Footprint.unit,count:48),columns:8,rows:5)
        let plan = try XCTUnwrap(grid.resizing(0,to:.init(columns:2,rows:2),columns:8,rows:5))
        XCTAssertEqual(plan[0],.init(page:0,column:0,row:0))
        XCTAssertEqual((37..<40).map { plan[$0] },(0..<3).map { .init(page:1,column:$0,row:0) })
        for i in 40..<48 {
            let old = grid.placements[i]
            XCTAssertEqual(plan[i],.init(page:2,column:old.column,row:old.row))
        }
        let rebuilt = ShelfGrid(footprints:[ShelfGrid.Footprint(columns:2,rows:2)]+Array(repeating:ShelfGrid.Footprint.unit,count:47),columns:8,rows:5,anchors:plan.map(Optional.some))
        XCTAssertEqual(rebuilt.placements.map(\.position),plan)
    }
    func testExpansionClampsAtBottomAndPreservesFollowingPage() throws {
        let grid = ShelfGrid(footprints:Array(repeating:ShelfGrid.Footprint.unit,count:80),columns:8,rows:5)
        let plan = try XCTUnwrap(grid.resizing(35,to:.init(columns:2,rows:2),columns:8,rows:5))
        XCTAssertEqual(plan[35],.init(page:0,column:3,row:3))
        XCTAssertEqual(plan.filter { $0.page == 1 }.count,3)
        for i in 40..<80 {
            let old = grid.placements[i]
            XCTAssertEqual(plan[i],.init(page:2,column:old.column,row:old.row))
        }
        let small = ShelfGrid(footprints:[.unit],columns:8,rows:5)
        XCTAssertEqual(small.resizing(0,to:.init(columns:2,rows:2),columns:8,rows:5),small.placements.map(\.position))
    }
    func testEdgeDwellFiresOnlyOnceUntilPointerLeaves() {
        var edge = ShelfDragEdge()
        XCTAssertNil(edge.update(direction:1,time:1))
        XCTAssertNil(edge.update(direction:1,time:1.79))
        XCTAssertEqual(edge.update(direction:1,time:1.81),1)
        XCTAssertNil(edge.update(direction:1,time:20))
        XCTAssertNil(edge.update(direction:0,time:21))
        XCTAssertNil(edge.update(direction:1,time:22))
        XCTAssertEqual(edge.update(direction:1,time:23),1)
    }
}
