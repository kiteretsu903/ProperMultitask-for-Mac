import XCTest
@testable import TaskbarCore

final class ShelfGapTests: XCTestCase {
    func testScreenshotGapFillsWithinPageWithoutPullingFromNextPage() throws {
        let slots = Array(0..<27)+Array(28..<80)
        let anchors = slots.map { ShelfGrid.Position(page:$0/40,column:$0%8,row:($0%40)/8) }
        let grid = ShelfGrid(spans:Array(repeating:1,count:slots.count),columns:8,rows:5,anchors:anchors.map(Optional.some))
        let plan = grid.fillingGaps(columns:8,rows:5)
        for i in slots.indices {
            if slots[i] < 40 { XCTAssertEqual(plan[i],.init(page:0,column:i%8,row:i/8)) }
            else { XCTAssertEqual(plan[i],anchors[i]) }
        }
        let again = ShelfGrid(spans:grid.placements.map(\.span),columns:8,rows:5,anchors:plan.map(Optional.some))
        XCTAssertEqual(again.fillingGaps(columns:8,rows:5),plan)
    }
    func testLargeFolderKeepsLastPositionWhileSinglesFillInVisualOrder() throws {
        var tree = ShelfArrangement(root:["late","folder:f","early","next"],folders:["folder:f":.init(name:"F",apps:["child"],size:.nine)])
        tree.positions = ["late":.init(page:0,column:4,row:3),"folder:f":.init(page:0,column:6,row:3),"early":.init(page:0,column:5,row:0),"next":.init(page:1,column:0,row:0)]
        let compact = tree.fillingRootGaps(columns:8,rows:5)
        XCTAssertEqual(compact.root,tree.root)
        XCTAssertEqual(compact.positions?["folder:f"],tree.positions?["folder:f"])
        XCTAssertEqual(compact.positions?["next"],tree.positions?["next"])
        XCTAssertEqual(compact.positions?["early"],.init(page:0,column:0,row:0))
        XCTAssertEqual(compact.positions?["late"],.init(page:0,column:1,row:0))
        XCTAssertEqual(try JSONDecoder().decode(ShelfArrangement.self,from:JSONEncoder().encode(compact)),compact)
        XCTAssertEqual(compact.fillingRootGaps(columns:8,rows:5),compact)
    }
    func testCompactionSkipsEveryLargeFolderCellWithoutOverlap() {
        let spans = [2]+Array(repeating:1,count:12)
        let anchors: [ShelfGrid.Position?] = [.init(page:0,column:0,row:0)]+(4..<16).map { .init(page:0,column:$0%4,row:$0/4) }
        let grid = ShelfGrid(spans:spans,columns:4,rows:5,anchors:anchors)
        let plan = grid.fillingGaps(columns:4,rows:5)
        var used = Set<String>()
        for (i,p) in plan.enumerated() {
            XCTAssertEqual(p.page,grid.placements[i].page)
            for row in p.row..<p.row+spans[i] { for col in p.column..<p.column+spans[i] {
                XCTAssertTrue(used.insert("\(p.page):\(row):\(col)").inserted)
            } }
        }
        XCTAssertEqual(plan[0],grid.placements[0].position)
        let visualSingles = grid.indices(on:0).filter { spans[$0] == 1 }
        XCTAssertEqual(visualSingles.map { plan[$0].row*4+plan[$0].column },[2,3,6,7,8,9,10,11,12,13,14,15])
    }
    func testSparseSurvivingPageIsNotRenumberedAfterRemoval() {
        let grid = ShelfGrid(spans:[1],columns:8,rows:5,anchors:[.init(page:2,column:3,row:1)])
        XCTAssertEqual(grid.fillingGaps(columns:8,rows:5),[.init(page:2,column:0,row:0)])
    }
}
