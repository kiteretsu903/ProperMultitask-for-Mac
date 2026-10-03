import XCTest
@testable import TaskbarCore

final class ShelfVisibilityTests: XCTestCase {
    func testHiddenProjectionKeepsFolderMembershipAndRestoresOriginalOrder() throws {
        let tree = ShelfArrangement(root:["a","folder:work","d"],folders:["folder:work":.init(name:"Work",apps:["b","c"])])
        XCTAssertEqual(tree.visibleItems(in:nil,hiding:["a","b"]),["folder:work","d"])
        XCTAssertEqual(tree.visibleItems(in:"folder:work",hiding:["b"]),["c"])
        XCTAssertEqual(tree.visibleItems(in:nil,hiding:["a","b","c"]),["d"])
        XCTAssertEqual(tree.visibleItems(in:nil,hiding:[]),tree.root)
        XCTAssertEqual(tree.folders["folder:work"]?.apps,["b","c"])
        XCTAssertEqual(tree.insertionIndex(0,in:nil,hiding:["a"]),1)
        XCTAssertEqual(tree.insertionIndex(-1,in:nil,hiding:["a"]),1)
        XCTAssertEqual(tree.insertionIndex(-1,in:nil,hiding:["a","b","c","d"]),3)
    }
    func testVisibleRootReorderRetainsHiddenAppsWithoutOverlappingVisibleAnchors() throws {
        var tree = ShelfArrangement(root:["a","hidden","b"])
        tree.positions = ["a":.init(page:0,column:0,row:0),"hidden":.init(page:0,column:1,row:0),"b":.init(page:0,column:2,row:0)]
        let visible = ["b":ShelfGrid.Position(page:0,column:0,row:0),"a":.init(page:0,column:1,row:0)]
        let complete = try tree.includingHiddenPositions(visible,hiding:["hidden"],columns:6,rows:4)
        XCTAssertEqual(complete["a"],visible["a"]); XCTAssertEqual(complete["b"],visible["b"])
        XCTAssertEqual(complete.count,3); XCTAssertNotEqual(complete["hidden"],complete["a"])
        XCTAssertTrue(try tree.apply(.placeRoot(complete,columns:6,rows:4)))
        XCTAssertEqual(Set(tree.root),["a","b","hidden"])
        XCTAssertThrowsError(try tree.includingHiddenPositions([:],hiding:["hidden"],columns:6,rows:4))
    }
    func testLegacyCategoryFileDefaultsToNoHiddenApps() throws {
        let state = try JSONDecoder().decode(ShelfCategoryState.self,from:Data(#"{"version":1,"grouping":"automatic","newApplications":"metadata"}"#.utf8))
        XCTAssertTrue(state.hiddenApplications.isEmpty); try state.validate()
    }
}
