import XCTest
@testable import TaskbarCore

final class ShelfTests: XCTestCase {
    func testMixedOrganizationMaintainsEveryApplicationAndRollback() throws {
        var state = ShelfArrangement(root: (0..<12).map { "a\($0)" })
        let expected = Set(state.root)
        let edits: [ShelfArrangement.Change] = [
            .combine("a0","a1",folderID: "folder:one",name: "One"),
            .move("a0",folder: nil,index: 11),
            .combine("a2","a3",folderID: "folder:two",name: "Two"),
            .move("a4",folder: "folder:two",index: 1),
            .move("a1",folder: "folder:two",index: 0),
            .dissolve("folder:two"),
            .move("a0",folder: nil,index: 0)
        ]
        for edit in edits {
            try state.apply(edit); try state.validate()
            let active = state.root.flatMap { state.folders[$0]?.apps ?? [$0] }
            XCTAssertEqual(Set(active),expected); XCTAssertEqual(active.count,12)
        }
        let accepted = state
        XCTAssertThrowsError(try state.apply(.move("missing",folder: nil,index: 0)))
        XCTAssertEqual(state,accepted)
    }

    func testCategoryGridMetricsMixesOddRowsFallsBackWhenNarrowAndReordersGroups() throws {
        let narrow = ShelfCategoryGridMetrics(squareColumns:1,squareRows:3)
        XCTAssertFalse(narrow.supportsEighteen)
        XCTAssertEqual(narrow.effectiveSize(for:.eighteen),.nine)
        XCTAssertEqual(narrow.sizes(forAppCounts:[20,5,1],requested:.eighteen),[.nine,.nine,.nine])

        // Threshold > 9 applies uniformly to both even and odd widths >= 2 square columns.
        // Rows with >= 2 empty square columns stay left-aligned and unpromoted.
        for cols in [3,4,5] {
            let metrics = ShelfCategoryGridMetrics(squareColumns:cols,squareRows:3)
            XCTAssertTrue(metrics.supportsEighteen)
            XCTAssertEqual(metrics.sizes(forAppCounts:[9,10,4,12,2],requested:.eighteen),
                           cols == 4 ? [.nine,.eighteen,.nine,.twentySeven,.nine] : [.nine,.eighteen,.nine,.eighteen,.nine])
            XCTAssertEqual(metrics.sizes(forAppCounts:[9,10,4],requested:.nine),[.nine,.nine,.nine])
        }

        // Aggressive 1-column row-fill promotes the largest >9 card (rightmost on ties) when strictly 1 square column remains.
        let fiveCols = ShelfCategoryGridMetrics(squareColumns:5,squareRows:3)
        XCTAssertEqual(fiveCols.sizes(forAppCounts:[3,1,21,14,21],requested:.eighteen),
                       [.nine,.nine,.twentySeven,.eighteen,.twentySeven])
        XCTAssertEqual(fiveCols.sizes(forAppCounts:[11,14],requested:.eighteen),[.eighteen,.twentySeven])
        XCTAssertEqual(fiveCols.sizes(forAppCounts:[12,12],requested:.eighteen),[.eighteen,.twentySeven])
        XCTAssertEqual(fiveCols.sizes(forAppCounts:[14],requested:.eighteen),[.eighteen])
        XCTAssertEqual(fiveCols.sizes(forAppCounts:[3,21],requested:.eighteen),[.nine,.eighteen])
        XCTAssertEqual(fiveCols.sizes(forAppCounts:[3,1,4,2],requested:.eighteen),[.nine,.nine,.nine,.nine])

        let fourCols = ShelfCategoryGridMetrics(squareColumns:4,squareRows:3)
        XCTAssertEqual(fourCols.sizes(forAppCounts:[9,10,4,2],requested:.eighteen),[.nine,.eighteen,.nine,.nine])
        let threeCols = ShelfCategoryGridMetrics(squareColumns:3,squareRows:3)
        XCTAssertEqual(threeCols.sizes(forAppCounts:[14],requested:.eighteen),[.twentySeven])
        XCTAssertEqual(threeCols.sizes(forAppCounts:[14,2],requested:.eighteen),[.eighteen,.nine])
        let twoCols = ShelfCategoryGridMetrics(squareColumns:2,squareRows:3)
        XCTAssertEqual(twoCols.sizes(forAppCounts:[14,12],requested:.eighteen),[.eighteen,.eighteen])

        var homeState = ShelfArrangement(root:["folder:a"],folders:["folder:a":ShelfFolder(name:"A",apps:["app:1"],size:.four)])
        XCTAssertThrowsError(try homeState.apply(.resize("folder:a",.twentySeven)))

        // First-fit backfill: when a >9 wide card wraps at row end, a following <=9 card fills the 1-slot gap.
        let sizes: [ShelfFolderSize] = [.nine,.nine,.eighteen,.eighteen,.nine]
        let packed = ShelfGrid(footprints:sizes.map(\.footprint),columns:10,rows:6)
        XCTAssertEqual(packed.placements[3].position,ShelfGrid.Position(page:0,column:0,row:2))
        XCTAssertEqual(packed.placements[4].position,ShelfGrid.Position(page:0,column:8,row:0))

        let apps = [
            ShelfCategoryApplication(id:"a",categoryID:"category:Alpha",categoryName:"Alpha"),
            ShelfCategoryApplication(id:"b",categoryID:"category:Beta",categoryName:"Beta")
        ]
        var custom = ShelfCategoryLayout.baseline(apps,placement:.init(columns:10,rows:6,size:.nine,positions:["category:Alpha":.init(page:0,column:0,row:0),"category:Beta":.init(page:0,column:2,row:0),ShelfCategoryLayout.otherID:.init(page:0,column:4,row:0)]))
        // Empty Other is hidden from visible root projection, and must stay after reordered visible groups.
        XCTAssertTrue(try custom.apply(.reorderGroups(["category:Beta","category:Alpha"]),installed:apps))
        XCTAssertEqual(custom.groups.map(\.id),["category:Beta","category:Alpha",ShelfCategoryLayout.otherID])
        XCTAssertNil(custom.placement)
        XCTAssertThrowsError(try custom.apply(.reorderGroups(["category:Alpha"]),installed:apps))
        XCTAssertThrowsError(try custom.apply(.reorderGroups(["category:Alpha","category:Alpha"]),installed:apps))

        XCTAssertNil(AppBadgeAggregation.aggregate([]))
        XCTAssertNil(AppBadgeAggregation.aggregate(["  ", ""]))
        XCTAssertEqual(AppBadgeAggregation.aggregate(["3"]), "3")
        XCTAssertEqual(AppBadgeAggregation.aggregate(["2", "15", " 3 "]), "20")
        XCTAssertEqual(AppBadgeAggregation.aggregate(["•", "4"]), "4")
        XCTAssertEqual(AppBadgeAggregation.aggregate(["•", " "]), "•")
        XCTAssertEqual(AppBadgeAggregation.aggregate([String(Int.max), "1"]), "\(Int.max)+")
    }

    func testAppleIntelligenceNewAppReconcileAndConditionalAssignment() throws {
        let initial = [
            ShelfCategoryApplication(id: "a", categoryID: "category:Alpha", categoryName: "Alpha")
        ]
        var custom = ShelfCategoryLayout.baseline(initial)
        XCTAssertTrue(try custom.apply(.sortApps("category:Alpha", .custom), installed: initial))

        let expanded = initial + [
            ShelfCategoryApplication(id: "b", categoryID: "category:Music", categoryName: "Music"),
            ShelfCategoryApplication(id: "c", categoryID: "category:Music", categoryName: "Music")
        ]
        // Under Apple Intelligence policy, unseen apps land in Other synchronously without spawning new groups.
        XCTAssertTrue(custom.reconcile(expanded, policy: .appleIntelligence))
        XCTAssertEqual(custom.assignments["b"], ShelfCategoryLayout.otherID)
        XCTAssertEqual(custom.assignments["c"], ShelfCategoryLayout.otherID)
        XCTAssertFalse(custom.groups.contains { $0.id == "category:Music" })

        // Manual user move happens before AI finishes: AI must never override it.
        XCTAssertTrue(try custom.apply(.create("Custom", id: "category:custom:one"), installed: expanded))
        XCTAssertTrue(try custom.apply(.moveApps(["c"], to: "category:custom:one"), installed: expanded))

        let changed = custom.assignNewApplicationsFromOther(
            ["b": "category:Alpha", "c": "category:Alpha", "missing": "category:Alpha"],
            installed: expanded
        )
        XCTAssertTrue(changed)
        XCTAssertEqual(custom.assignments["b"], "category:Alpha")
        XCTAssertEqual(custom.assignments["c"], "category:custom:one")
        XCTAssertEqual(custom.groups.first(where: { $0.id == "category:Alpha" })?.appOrder, ["a", "b"])
        XCTAssertFalse(custom.assignNewApplicationsFromOther(["b": "category:nonexistent"], installed: expanded))
        try custom.validate()
    }

}

final class ShelfSnapshotTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-writer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true); return url
    }
    func testCorruptOrFutureFileNeverOverwritten() async throws {
        let categoryOnlyFolder = #"{"applePresetApplied":true,"root":["folder:a"],"folders":{"folder:a":{"name":"A","apps":["app:1"],"size":9}},"placementContext":{"columns":8,"rows":5,"folderSizes":{"folder:a":9}}}"#
        let categoryOnlyContext = #"{"applePresetApplied":true,"root":["folder:a"],"folders":{"folder:a":{"name":"A","apps":["app:1"],"size":2}},"placementContext":{"columns":8,"rows":5,"folderSizes":{"folder:a":9}}}"#
        for raw in ["not JSON", categoryOnlyFolder, categoryOnlyContext] {
            let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("launcher-layout.json"), bytes = Data(raw.utf8)
            try bytes.write(to: url)
            let writer = ShelfSnapshotWriter(url: url); let loaded = await writer.load(); XCTAssertNotNil(loaded.error)
            do { _ = try await writer.save(.init(root: ["new"]),sequence: 1); XCTFail("Must preserve original") } catch {}
            XCTAssertEqual(try Data(contentsOf: url),bytes)
        }
    }
}
