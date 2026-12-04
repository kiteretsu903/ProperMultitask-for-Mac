import XCTest
@testable import TaskbarCore

final class ShelfRectangularGridTests: XCTestCase {
    func testWideFolderMovesAcrossPagesWithoutMovingUnintersectedItems() throws {
        let footprints = [ShelfFolderSize.eighteen.footprint,.init(columns:2,rows:2)]+Array(repeating:.unit,count:40)
        let grid = ShelfGrid(footprints:footprints,columns:6,rows:4)
        let target = ShelfGrid.Position(page:1,column:2,row:2)
        let plan = try XCTUnwrap(grid.moving(0,to:target,columns:6,rows:4))
        let rebuilt = ShelfGrid(footprints:footprints,columns:6,rows:4,anchors:plan.map(Optional.some))
        XCTAssertEqual(rebuilt.placements.map(\.position),plan)
        XCTAssertEqual(rebuilt.placements[0].footprint,.init(columns:4,rows:2))
        var occupied = Set<String>()
        for (index,p) in rebuilt.placements.enumerated() {
            for row in p.row..<p.row+p.footprint.rows { for column in p.column..<p.column+p.footprint.columns {
                XCTAssertTrue(occupied.insert("\(p.page):\(column):\(row)").inserted)
            } }
            if index != 0 {
                let old = grid.placements[index]
                let overlaps = old.page == target.page && old.column < target.column+4 && old.column+old.footprint.columns > target.column && old.row < target.row+2 && old.row+old.footprint.rows > target.row
                if !overlaps { XCTAssertEqual(p.position,old.position) }
            }
        }
    }
    func testWideExpansionInsertsOverflowAndCannotCommitToANarrowGrid() throws {
        let grid = ShelfGrid(footprints:Array(repeating:.unit,count:80),columns:8,rows:5)
        let plan = try XCTUnwrap(grid.resizing(35,to:ShelfFolderSize.eighteen.footprint,columns:8,rows:5))
        XCTAssertEqual(plan[35],.init(page:0,column:3,row:3))
        for index in 40..<80 {
            let old = grid.placements[index]
            XCTAssertEqual(plan[index],.init(page:2,column:old.column,row:old.row))
        }
        let ids = (0..<80).map { $0 == 35 ? "folder:wide" : "app:\($0)" }
        var tree = ShelfArrangement(root:ids,folders:["folder:wide":.init(name:"Wide",apps:["child"],size:.eighteen)])
        let positions = Dictionary(uniqueKeysWithValues:zip(ids,plan))
        XCTAssertTrue(try tree.apply(.placeRoot(positions,columns:8,rows:5)))
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:JSONEncoder().encode(tree))
        XCTAssertEqual(saved,tree)
        XCTAssertThrowsError(try tree.apply(.placeRoot(positions,columns:3,rows:5)))
        XCTAssertEqual(tree,saved)
        XCTAssertNil(grid.resizing(35,to:ShelfFolderSize.eighteen.footprint,columns:3,rows:5))
    }
}
