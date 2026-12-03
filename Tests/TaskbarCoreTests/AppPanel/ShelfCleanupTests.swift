import XCTest
@testable import TaskbarCore

final class ShelfCleanupTests: XCTestCase {
    func testCleanupPreservesOrderMetadataAndSurvivorPositions() throws {
        var tree = ShelfArrangement(root:["gone","folder:keep","keep","folder:gone","folder:empty"],folders:[
            "folder:keep":.init(name:"Tools",apps:["a","gone.child","b"],size:.nine),
            "folder:gone":.init(name:"Removed",apps:["gone.last"],size:.four),
            "folder:empty":.init(name:"Empty",apps:[])])
        tree.applePresetVersion = 1
        tree.positions = ["gone":.init(page:0,column:0,row:0),"keep":.init(page:3,column:1,row:2)]
        let cleaned = tree.removingUninstalled(keeping:["keep","a","b"])
        XCTAssertEqual(cleaned.root,["folder:keep","keep","folder:empty"])
        XCTAssertEqual(cleaned.folders["folder:keep"],.init(name:"Tools",apps:["a","b"],size:.nine))
        XCTAssertNil(cleaned.folders["folder:gone"])
        XCTAssertEqual(cleaned.positions,["keep":.init(page:3,column:1,row:2)])
        XCTAssertEqual(cleaned.applePresetVersion,1)
        XCTAssertEqual(cleaned.removingUninstalled(keeping:["keep","a","b"]),cleaned)
        try cleaned.validate()
    }
}
