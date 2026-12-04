import XCTest
@testable import TaskbarCore

final class ShelfInsertionTests: XCTestCase {
    func order(_ plan: [ShelfGrid.Position], on page:Int) -> [Int] {
        plan.indices.filter { plan[$0].page == page }.sorted {
            let a = plan[$0], b = plan[$1]; return a.row == b.row ? a.column < b.column : a.row < b.row
        }
    }
    func testInsertsBeforeAndAfterWithoutSwapping() throws {
        let grid = ShelfGrid(footprints:Array(repeating:ShelfGrid.Footprint.unit,count:24),columns:4,rows:2)
        let before = try XCTUnwrap(grid.inserting(0,relativeTo:4,after:false,onPage:0,columns:4,rows:2))
        XCTAssertEqual(order(before,on:0),[1,2,3,0,4,5,6,7])
        let after = try XCTUnwrap(grid.inserting(0,relativeTo:4,after:true,onPage:0,columns:4,rows:2))
        XCTAssertEqual(order(after,on:0),[1,2,3,4,0,5,6,7])
        XCTAssertEqual(Array(after[8...]),Array(grid.placements[8...].map(\.position)))
        let backward = try XCTUnwrap(grid.inserting(6,relativeTo:1,after:false,onPage:0,columns:4,rows:2))
        XCTAssertEqual(order(backward,on:0),[0,6,1,2,3,4,5,7])
    }
    func testCrossPageInsertionReturnsOnlyTrailingItemToSourcePage() throws {
        let grid = ShelfGrid(footprints:Array(repeating:ShelfGrid.Footprint.unit,count:24),columns:4,rows:2)
        let plan = try XCTUnwrap(grid.inserting(2,relativeTo:10,after:false,onPage:1,columns:4,rows:2))
        XCTAssertEqual(order(plan,on:1),[8,9,2,10,11,12,13,14])
        XCTAssertEqual(order(plan,on:0),[0,1,15,3,4,5,6,7])
        XCTAssertEqual(Array(plan[16...]),Array(grid.placements[16...].map(\.position)))
    }
    func testSingleInsertionKeepsLargeFolderAnchored() throws {
        let grid = ShelfGrid(footprints:[ShelfGrid.Footprint(columns:2,rows:2)]+Array(repeating:ShelfGrid.Footprint.unit,count:12),columns:4,rows:4)
        let plan = try XCTUnwrap(grid.inserting(1,relativeTo:6,after:true,onPage:0,columns:4,rows:4))
        XCTAssertEqual(plan[0],grid.placements[0].position)
        XCTAssertEqual(order(plan,on:0).filter{$0 != 0},[2,3,4,5,6,1,7,8,9,10,11,12])
        let resolved = ShelfGrid(footprints:grid.placements.map(\.footprint),columns:4,rows:4,anchors:plan.map(Optional.some))
        XCTAssertEqual(resolved.placements.map(\.position),plan)
    }
    func testLargeFolderInsertionPreservesReadingOrderAndOtherPages() throws {
        let grid = ShelfGrid(footprints:[ShelfGrid.Footprint(columns:2,rows:2)]+Array(repeating:ShelfGrid.Footprint.unit,count:24),columns:6,rows:4)
        let plan = try XCTUnwrap(grid.inserting(0,relativeTo:3,after:true,onPage:0,columns:6,rows:4))
        XCTAssertEqual(Array(order(plan,on:0).prefix(5)),[1,2,3,0,4])
        for i in grid.indices(on:1) { XCTAssertEqual(plan[i],grid.placements[i].position) }
    }
    func testLargeFolderCrossPageOverflowCreatesNewPageWithoutFillingOldPages() throws {
        let grid = ShelfGrid(footprints:[ShelfGrid.Footprint(columns:2,rows:2)]+Array(repeating:ShelfGrid.Footprint.unit,count:36),columns:4,rows:3)
        let before = grid.placements.map(\.position)
        let target = try XCTUnwrap(grid.indices(on:1).first)
        let plan = try XCTUnwrap(grid.inserting(0,relativeTo:target,after:false,onPage:1,columns:4,rows:3))
        XCTAssertEqual(plan[0],.init(page:1,column:0,row:0))
        let tail = Array(grid.indices(on:1).suffix(4))
        XCTAssertEqual(order(plan,on:2),tail)
        for i in grid.indices(on:2) { XCTAssertEqual(plan[i],.init(page:3,column:before[i].column,row:before[i].row)) }
        XCTAssertEqual(order(plan,on:0),grid.indices(on:0).filter { $0 != 0 })
        let rebuilt = ShelfGrid(footprints:grid.placements.map(\.footprint),columns:4,rows:3,anchors:plan.map(Optional.some))
        XCTAssertEqual(rebuilt.placements.map(\.position),plan)
    }

}
