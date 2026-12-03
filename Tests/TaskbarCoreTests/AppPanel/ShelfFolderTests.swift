import XCTest
@testable import TaskbarCore

final class ShelfFolderTests: XCTestCase {
    func testFolderSizesDefaultToSmallAndRoundTrip() throws {
        var layout = ShelfArrangement(root:["folder:a","folder:b"],folders:[
            "folder:a":.init(name:"A",apps:["app:a"]),"folder:b":.init(name:"B",apps:["app:b"])])
        XCTAssertEqual(layout.folders["folder:a"]?.size,.small)
        XCTAssertTrue(try layout.apply(.resize("folder:a",.nine)))
        XCTAssertEqual(layout.folders["folder:b"]?.size,.small)
        XCTAssertFalse(try layout.apply(.resize("folder:a",.nine)))
        try layout.apply(.rename("folder:a","Renamed"))
        try layout.apply(.move("folder:a",folder: nil,index: 2))
        XCTAssertEqual(layout.folders["folder:a"]?.size,.nine)
        let decoded = try JSONDecoder().decode(ShelfArrangement.self,from: JSONEncoder().encode(layout))
        XCTAssertEqual(decoded,layout)
        XCTAssertThrowsError(try layout.apply(.resize("missing",.four)))
    }
    func testMixedSpansPackWithoutOverlapOrLosingReadingOrderAcrossGridSizes() {
        for (columns,rows) in [(1,1),(2,2),(6,4),(8,5),(12,7)] {
            let spans = (0..<96).map { $0%7 == 0 ? 2 : 1 }
            let grid = ShelfGrid(spans: spans,columns: columns,rows: rows)
            var occupied = Set<String>()
            XCTAssertEqual((0..<grid.pageCount).flatMap { grid.indices(on:$0) },Array(spans.indices))
            for (index,p) in grid.placements.enumerated() {
                XCTAssertTrue(grid.indices(on:p.page).contains(index))
                XCTAssertLessThanOrEqual(p.column+p.span,columns); XCTAssertLessThanOrEqual(p.row+p.span,rows)
                for y in p.row..<p.row+p.span { for x in p.column..<p.column+p.span {
                    XCTAssertTrue(occupied.insert("\(p.page):\(x):\(y)").inserted)
                } }
            }
        }
    }
}
