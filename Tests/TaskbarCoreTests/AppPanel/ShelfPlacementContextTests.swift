import XCTest
@testable import TaskbarCore

final class ShelfPlacementContextTests: XCTestCase {
    private func manualLayout() throws -> ShelfArrangement {
        var tree = ShelfArrangement(root:["folder:wide"]+(0..<52).map { "app:\($0)" },folders:["folder:wide":.init(name:"Folder",apps:["child"],size:.nine)])
        let grid = ShelfGrid(footprints:tree.root.map { tree.folders[$0]?.size.footprint ?? .unit },columns:8,rows:5)
        let plan = try XCTUnwrap(grid.moving(0,to:.init(page:1,column:6,row:3),columns:8,rows:5))
        try tree.apply(.placeRoot(Dictionary(uniqueKeysWithValues:zip(tree.root,plan)),columns:8,rows:5))
        return tree
    }
    func testDensityRoundTripRestoresManualAnchorsAfterReload() throws {
        let original = try manualLayout()
        var tree = original
        try tree.apply(.resize("folder:wide",.eighteen))
        XCTAssertEqual(tree.positions,original.positions)
        XCTAssertEqual(tree.placementContext,original.placementContext)
        let wide = tree.projectedGrid(columns:8,rows:5)
        XCTAssertEqual(wide.positions?["folder:wide"],.init(page:1,column:4,row:3))
        XCTAssertEqual(wide.placementContext.folderSizes["folder:wide"],.eighteen)
        var restored = try JSONDecoder().decode(ShelfArrangement.self,from:JSONEncoder().encode(tree))
        try restored.apply(.resize("folder:wide",.nine))
        XCTAssertEqual(restored,original)
        XCTAssertEqual(restored.projectedGrid(columns:8,rows:5).positions,original.positions)
    }
    func testViewportProjectionIsTemporaryAndExplicitReorderCreatesANewContext() throws {
        let original = try manualLayout()
        let narrow = original.projectedGrid(columns:6,rows:4)
        XCTAssertNotEqual(narrow.positions,original.positions)
        XCTAssertEqual(original.placementContext.columns,8)
        var positions = try XCTUnwrap(narrow.positions)
        let first = try XCTUnwrap(positions["app:0"]), second = try XCTUnwrap(positions["app:1"])
        positions["app:0"] = second; positions["app:1"] = first
        var committed = original
        try committed.apply(.placeRoot(positions,columns:6,rows:4))
        XCTAssertEqual(committed.placementContext.columns,6); XCTAssertEqual(committed.placementContext.rows,4)
        XCTAssertEqual(committed.positions,positions)
        _ = committed.projectedGrid(columns:8,rows:5)
        XCTAssertEqual(committed.positions,positions)
        try committed.apply(.resize("folder:wide",.eighteen)); try committed.apply(.resize("folder:wide",.nine))
        XCTAssertEqual(committed.projectedGrid(columns:6,rows:4).positions,positions)
    }
    func testBackgroundAdmissionKeepsCanonicalGridDuringATemporaryWideProjection() throws {
        var tree = try manualLayout()
        let saved = tree.positions
        try tree.apply(.resize("folder:wide",.eighteen))
        _ = tree.projectedGrid(columns:6,rows:4)
        let observed = tree.root.filter { tree.folders[$0] == nil }+["child","new"]
        let admitted = tree.admittingApplications(observed,columns:6,rows:4)
        for (id,position) in saved ?? [:] { XCTAssertEqual(admitted.positions?[id],position) }
        XCTAssertEqual(admitted.placementContext.columns,8); XCTAssertEqual(admitted.placementContext.rows,5)
        XCTAssertEqual(admitted.placementContext.folderSizes["folder:wide"],.nine)
        XCTAssertEqual(admitted.folders["folder:wide"]?.size,.eighteen)
        XCTAssertEqual(admitted.positions?["new"],.init(page:0,column:0,row:0))
        var restored = try JSONDecoder().decode(ShelfArrangement.self,from:JSONEncoder().encode(admitted))
        try restored.apply(.resize("folder:wide",.nine))
        let visible = restored.projectedGrid(columns:8,rows:5)
        for (id,position) in saved ?? [:] { XCTAssertEqual(visible.positions?[id],position) }
    }
    func testCatalogueCompactionUsesTheStoredFootprints() throws {
        var tree = try manualLayout()
        try tree.apply(.resize("folder:wide",.eighteen))
        let installed = Set(tree.root.filter { tree.folders[$0] == nil && $0 != "app:8" }+["child"])
        let cleaned = tree.removingUninstalled(keeping:installed).fillingCanonicalGaps()
        try cleaned.validate()
        XCTAssertEqual(cleaned.placementContext,tree.placementContext)
        XCTAssertEqual(cleaned.positions?["folder:wide"],tree.positions?["folder:wide"])
        XCTAssertNil(cleaned.positions?["app:8"])
    }
    func testFirstAdmissionRecordsTheActualFootprintsWhenThereAreNoManualAnchors() throws {
        var tree = ShelfArrangement(root:["folder:wide","old"],folders:["folder:wide":.init(name:"Folder",apps:["child"])])
        try tree.apply(.resize("folder:wide",.eighteen))
        XCTAssertNil(tree.positions)
        let admitted = tree.admittingApplications(["old","child","new"],columns:6,rows:4)
        try admitted.validate()
        XCTAssertEqual(admitted.placementContext.folderSizes["folder:wide"],.eighteen)
        XCTAssertEqual(admitted.projectedGrid(columns:6,rows:4).positions,admitted.positions)
        XCTAssertEqual(admitted.root,["folder:wide","old","new"])
    }
    func testCurrentFormatRequiresAndValidatesPlacementContext() throws {
        let original = try manualLayout()
        let encoded = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        object.removeValue(forKey:"placementContext")
        XCTAssertThrowsError(try JSONDecoder().decode(ShelfArrangement.self,from:JSONSerialization.data(withJSONObject:object)))
        var malformed = original
        malformed.placementContext = .init(columns:3,rows:2,folderSizes:["folder:wide":.eighteen])
        XCTAssertThrowsError(try malformed.validate())
    }
}
