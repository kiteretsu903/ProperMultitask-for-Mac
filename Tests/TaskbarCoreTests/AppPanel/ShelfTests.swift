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

    func testShelfDensityResolutionAcrossPanelSizes() throws {
        let defaults = ShelfConfiguration()
        XCTAssertEqual(defaults.density, .standard)
        XCTAssertEqual(defaults.width, 1000)
        XCTAssertEqual(defaults.height, 720)
        XCTAssertEqual(defaults.defaultGridDimensions.columns, 8)
        XCTAssertEqual(defaults.defaultGridDimensions.rows, 5)

        let clampedLow = ShelfConfiguration(density: .compact, width: 100, height: 100)
        XCTAssertEqual(clampedLow.width, 760)
        XCTAssertEqual(clampedLow.height, 570)
        let clampedHigh = ShelfConfiguration(density: .spacious, width: 4000, height: 4000)
        XCTAssertEqual(clampedHigh.width, 1440)
        XCTAssertEqual(clampedHigh.height, 1000)
        let nonFinite = ShelfConfiguration(width: .nan, height: .infinity)
        XCTAssertEqual(nonFinite.width, 1000)
        XCTAssertEqual(nonFinite.height, 720)
        let nonFiniteGrid = defaults.gridDimensions(for: CGSize(width: CGFloat.nan, height: CGFloat.infinity))
        XCTAssertEqual(nonFiniteGrid.columns, 8)
        XCTAssertEqual(nonFiniteGrid.rows, 5)

        let matrix: [(CGSize, ShelfDensity, Int, Int)] = [
            (CGSize(width: 760, height: 570), .compact, 7, 5),
            (CGSize(width: 760, height: 570), .standard, 6, 4),
            (CGSize(width: 760, height: 570), .spacious, 5, 3),
            (CGSize(width: 1000, height: 720), .compact, 10, 6),
            (CGSize(width: 1000, height: 720), .standard, 8, 5),
            (CGSize(width: 1000, height: 720), .spacious, 6, 4),
            (CGSize(width: 1200, height: 820), .compact, 12, 7),
            (CGSize(width: 1200, height: 820), .standard, 10, 6),
            (CGSize(width: 1200, height: 820), .spacious, 8, 5),
            (CGSize(width: 1440, height: 1000), .compact, 14, 9),
            (CGSize(width: 1440, height: 1000), .standard, 12, 7),
            (CGSize(width: 1440, height: 1000), .spacious, 9, 6),
            (CGSize(width: 1440, height: 570), .compact, 14, 5),
            (CGSize(width: 1440, height: 570), .standard, 12, 4),
            (CGSize(width: 1440, height: 570), .spacious, 9, 3),
            (CGSize(width: 760, height: 1000), .compact, 7, 9),
            (CGSize(width: 760, height: 1000), .standard, 6, 7),
            (CGSize(width: 760, height: 1000), .spacious, 5, 6),
        ]
        for (size, density, expectedCols, expectedRows) in matrix {
            let config = ShelfConfiguration(density: density, width: size.width, height: size.height)
            let dims = config.gridDimensions(for: size)
            XCTAssertEqual(dims.columns, expectedCols, "columns for \(density) at \(size)")
            XCTAssertEqual(dims.rows, expectedRows, "rows for \(density) at \(size)")
            XCTAssertEqual(config.defaultGridDimensions.columns, expectedCols)
            XCTAssertEqual(config.defaultGridDimensions.rows, expectedRows)
        }

        // Readability floor keeps compact rows >= 84pt when raw rounding would choose 3 rows in 240pt.
        let compact = ShelfConfiguration(density: .compact)
        XCTAssertEqual(compact.gridDimensions(for: CGSize(width: 1000, height: 372)).rows, 2)
        let tiny = compact.gridDimensions(for: CGSize(width: 200, height: 200))
        XCTAssertEqual(tiny.columns, 4)
        XCTAssertEqual(tiny.rows, 2)

        for density in ShelfDensity.allCases {
            let encoded = try JSONEncoder().encode(density)
            XCTAssertEqual(try JSONDecoder().decode(ShelfDensity.self, from: encoded), density)
        }
        XCTAssertEqual(ShelfDensity.allCases.map(\.title), [L10n.tr("Compact"), L10n.tr("Standard"), L10n.tr("Spacious")])
    }

    func testProjectedGridPreservesExactSameGridAndMergesOverflow() {
        // Same-grid projection keeps exact saved sparse positions verbatim.
        var sparse = ShelfArrangement(root: ["a", "b", "c"], columns: 8, rows: 5)
        let saved: [String: ShelfGrid.Position] = [
            "a": .init(page: 0, column: 2, row: 1),
            "b": .init(page: 0, column: 7, row: 4),
            "c": .init(page: 2, column: 3, row: 0),
        ]
        sparse.recordPlacement(saved, columns: 8, rows: 5)
        XCTAssertEqual(sparse.projectedGrid(columns: 8, rows: 5).positions, saved)

        // Full page overflow (45 apps on 8x5) merges into 1 page on 10x6 and flows smoothly on 6x4.
        let ids = (0..<45).map { "app.\($0)" }
        let full = ShelfArrangement(root: ids, columns: 8, rows: 5).projectedGrid(columns: 8, rows: 5)
        let denser = full.projectedGrid(columns: 10, rows: 6)
        XCTAssertEqual(Set(denser.positions?.values.map(\.page) ?? []), [0])
        XCTAssertEqual(denser.positions?["app.44"], ShelfGrid.Position(page: 0, column: 4, row: 4))
        let sparser = full.projectedGrid(columns: 6, rows: 4)
        XCTAssertEqual(Set(sparser.positions?.values.map(\.page) ?? []), [0, 1])
        XCTAssertEqual(sparser.positions?["app.23"], ShelfGrid.Position(page: 0, column: 5, row: 3))
        XCTAssertEqual(sparser.positions?["app.24"], ShelfGrid.Position(page: 1, column: 0, row: 0))

        // Bottom-row uninstalled gaps still occupy row 4, so page 1 merges as overflow.
        let removed: Set<String> = ["app.33", "app.35", "app.38"]
        let withGaps = full.removingUninstalled(keeping: Set(ids).subtracting(removed))
        let mergedGaps = withGaps.projectedGrid(columns: 10, rows: 6)
        XCTAssertEqual(Set(mergedGaps.positions?.values.map(\.page) ?? []), [0])
        XCTAssertEqual(mergedGaps.positions?["app.44"], ShelfGrid.Position(page: 0, column: 1, row: 4))

        // 2x2 folder on page 1 after rows 0..3 of page 0 (1 remaining row) is natural overflow and merges.
        let prefixApps = (0..<32).map { "p.\($0)" }
        var folderOverflow = ShelfArrangement(
            root: prefixApps + ["folder:big", "tail.0", "tail.1"],
            folders: ["folder:big": ShelfFolder(name: "Big", apps: ["x.0", "x.1"], size: .nine)],
            columns: 8,
            rows: 5
        )
        var folderPositions: [String: ShelfGrid.Position] = [:]
        for (i, id) in prefixApps.enumerated() {
            folderPositions[id] = ShelfGrid.Position(page: 0, column: i % 8, row: i / 8)
        }
        folderPositions["folder:big"] = ShelfGrid.Position(page: 1, column: 0, row: 0)
        folderPositions["tail.0"] = ShelfGrid.Position(page: 1, column: 2, row: 0)
        folderPositions["tail.1"] = ShelfGrid.Position(page: 1, column: 3, row: 0)
        folderOverflow.recordPlacement(folderPositions, columns: 8, rows: 5)
        let mergedFolder = folderOverflow.projectedGrid(columns: 10, rows: 6)
        XCTAssertEqual(Set(mergedFolder.positions?.values.map(\.page) ?? []), [0])
        XCTAssertEqual(mergedFolder.positions?["folder:big"], ShelfGrid.Position(page: 0, column: 2, row: 3))
        // Non-destructive: stored canonical layout is unchanged.
        XCTAssertEqual(folderOverflow.placementContext.columns, 8)
        XCTAssertEqual(folderOverflow.positions?["folder:big"], ShelfGrid.Position(page: 1, column: 0, row: 0))
    }

    func testProjectedGridPreservesIntentionalPageBreaks() {
        let page0 = (0..<8).map { "p0.\($0)" }
        let page1 = (0..<12).map { "p1.\($0)" }
        let page2 = (0..<4).map { "p2.\($0)" }
        var layout = ShelfArrangement(root: page0 + page1 + page2, columns: 8, rows: 5)
        var positions: [String: ShelfGrid.Position] = [:]
        for (i, id) in page0.enumerated() { positions[id] = .init(page: 0, column: i, row: 0) }
        for (i, id) in page1.enumerated() { positions[id] = .init(page: 1, column: i % 8, row: i / 8) }
        for (i, id) in page2.enumerated() { positions[id] = .init(page: 2, column: i, row: 0) }
        layout.recordPlacement(positions, columns: 8, rows: 5)

        // Denser grid must keep intentional page breaks intact.
        let denser = layout.projectedGrid(columns: 10, rows: 6)
        XCTAssertTrue(page0.allSatisfy { denser.positions?[$0]?.page == 0 })
        XCTAssertTrue(page1.allSatisfy { denser.positions?[$0]?.page == 1 })
        XCTAssertTrue(page2.allSatisfy { denser.positions?[$0]?.page == 2 })

        // Sparser 4x2 grid (capacity 8): page 1 spills onto continuation page 2 before page 2's items on page 3.
        let sparser = layout.projectedGrid(columns: 4, rows: 2)
        XCTAssertTrue(page0.allSatisfy { sparser.positions?[$0]?.page == 0 })
        XCTAssertTrue(page1.prefix(8).allSatisfy { sparser.positions?[$0]?.page == 1 })
        XCTAssertTrue(page1.dropFirst(8).allSatisfy { sparser.positions?[$0]?.page == 2 })
        XCTAssertTrue(page2.allSatisfy { sparser.positions?[$0]?.page == 3 })

        // Empty intermediate page prevents merging even when page 0 is full.
        let fullPage0 = (0..<40).map { "f0.\($0)" }
        var skipped = ShelfArrangement(root: fullPage0 + ["after.0"], columns: 8, rows: 5)
        var skippedPos: [String: ShelfGrid.Position] = [:]
        for (i, id) in fullPage0.enumerated() { skippedPos[id] = .init(page: 0, column: i % 8, row: i / 8) }
        skippedPos["after.0"] = .init(page: 2, column: 0, row: 0)
        skipped.recordPlacement(skippedPos, columns: 8, rows: 5)
        let projectedSkipped = skipped.projectedGrid(columns: 10, rows: 6)
        XCTAssertTrue(fullPage0.allSatisfy { projectedSkipped.positions?[$0]?.page == 0 })
        XCTAssertEqual(projectedSkipped.positions?["after.0"], ShelfGrid.Position(page: 1, column: 0, row: 0))
    }

    func testProjectedGridLargeFoldersMonotonicBackfillAndReversibleResize() throws {
        // Reading-order packing keeps large folders monotonic across pages while allowing page-local 1x1 backfill.
        let root = ["a0", "a1", "a2", "a3", "folder:nine", "a4", "folder:wide", "a5", "a6"]
        var layout = ShelfArrangement(
            root: root,
            folders: [
                "folder:nine": ShelfFolder(name: "Nine", apps: ["n0", "n1"], size: .nine),
                "folder:wide": ShelfFolder(name: "Wide", apps: ["w0", "w1"], size: .eighteen),
            ],
            columns: 8,
            rows: 5
        )
        let saved: [String: ShelfGrid.Position] = [
            "a0": .init(page: 0, column: 0, row: 0),
            "a1": .init(page: 0, column: 1, row: 0),
            "a2": .init(page: 0, column: 2, row: 0),
            "a3": .init(page: 0, column: 3, row: 0),
            "folder:nine": .init(page: 0, column: 4, row: 0),
            "a4": .init(page: 0, column: 6, row: 0),
            "folder:wide": .init(page: 0, column: 0, row: 2),
            "a5": .init(page: 0, column: 4, row: 2),
            "a6": .init(page: 0, column: 5, row: 2),
        ]
        layout.recordPlacement(saved, columns: 8, rows: 5)

        let narrow = layout.projectedGrid(columns: 5, rows: 3)
        XCTAssertEqual(narrow.positions?["folder:nine"], ShelfGrid.Position(page: 0, column: 0, row: 1))
        XCTAssertEqual(narrow.positions?["a4"], ShelfGrid.Position(page: 0, column: 4, row: 0))
        XCTAssertEqual(narrow.positions?["folder:wide"], ShelfGrid.Position(page: 1, column: 0, row: 0))
        XCTAssertEqual(narrow.positions?["a5"], ShelfGrid.Position(page: 1, column: 4, row: 0))
        XCTAssertEqual(narrow.positions?["a6"], ShelfGrid.Position(page: 1, column: 4, row: 1))

        // Footprint guard prevents precondition failure on grids narrower than 4x2.
        let threeByTwo = layout.projectedGrid(columns: 3, rows: 2)
        XCTAssertEqual(threeByTwo.positions?.count, root.count)
        let twoByOne = layout.projectedGrid(columns: 2, rows: 1)
        XCTAssertEqual(twoByOne.positions?.count, root.count)

        // Reversible folder resize replays onto projected grid and restores exact layout when reverted.
        let resizableIDs = ["folder:grow"] + (1..<30).map { "item.\($0)" }
        var resizable = ShelfArrangement(
            root: resizableIDs,
            folders: ["folder:grow": ShelfFolder(name: "Grow", apps: ["g0", "g1"], size: .small)],
            columns: 8,
            rows: 5
        ).projectedGrid(columns: 8, rows: 5)
        let canonicalPositions = resizable.positions
        let baselineSixByFour = resizable.projectedGrid(columns: 6, rows: 4).positions

        try resizable.apply(.resize("folder:grow", .nine))
        XCTAssertEqual(resizable.placementContext.folderSizes["folder:grow"], .small)
        let grown = resizable.projectedGrid(columns: 6, rows: 4)
        XCTAssertEqual(grown.positions?["folder:grow"], ShelfGrid.Position(page: 0, column: 0, row: 0))
        XCTAssertEqual(grown.positions?["item.23"]?.page, 1)
        XCTAssertEqual(grown.positions?["item.24"]?.page, 2)

        try resizable.apply(.resize("folder:grow", .small))
        XCTAssertEqual(resizable.projectedGrid(columns: 6, rows: 4).positions, baselineSixByFour)
        XCTAssertEqual(resizable.projectedGrid(columns: 8, rows: 5).positions, canonicalPositions)
    }

    @MainActor func testShelfContentLayoutNeighborUsesVisualOrderAndClampsVertically() {
        let layout = ShelfContentLayout()
        layout.width = 900
        layout.height = 600
        layout.columns = 3
        layout.rows = 2
        layout.count = 8
        // Visual reading order is [5, 2, 7, 1, 4, 0] on page 0 and [6, 3] on page 1.
        layout.anchors = [
            ShelfGrid.Position(page: 0, column: 2, row: 1), // 0
            ShelfGrid.Position(page: 0, column: 0, row: 1), // 1
            ShelfGrid.Position(page: 0, column: 1, row: 0), // 2
            ShelfGrid.Position(page: 1, column: 1, row: 0), // 3
            ShelfGrid.Position(page: 0, column: 1, row: 1), // 4
            ShelfGrid.Position(page: 0, column: 0, row: 0), // 5
            ShelfGrid.Position(page: 1, column: 0, row: 0), // 6
            ShelfGrid.Position(page: 0, column: 2, row: 0), // 7
        ]

        // Horizontal wrap across rows and pages follows visual reading order, not raw array index.
        XCTAssertEqual(layout.neighbor(of: 7, key: 124), 1)
        XCTAssertEqual(layout.neighbor(of: 1, key: 123), 7)
        XCTAssertEqual(layout.neighbor(of: 0, key: 124), 6)
        XCTAssertEqual(layout.neighbor(of: 6, key: 123), 0)
        XCTAssertEqual(layout.neighbor(of: 5, key: 123), 5)
        XCTAssertEqual(layout.neighbor(of: 3, key: 124), 3)

        // Vertical navigation moves within the grid and clamps at top/bottom without jumping columns.
        XCTAssertEqual(layout.neighbor(of: 5, key: 125), 1)
        XCTAssertEqual(layout.neighbor(of: 2, key: 126), 2)
        XCTAssertEqual(layout.neighbor(of: 1, key: 125), 1)
        XCTAssertEqual(layout.neighbor(of: 0, key: 125), 0)

        // Vertical list mode skips section headers and clamps cleanly at ends.
        let list = ShelfContentLayout()
        list.verticalList = true
        list.width = 1000
        list.height = 600
        list.count = 7
        list.listHeaders = [0, 4]
        XCTAssertEqual(list.neighbor(of: 1, key: 126), 1)
        XCTAssertEqual(list.neighbor(of: 1, key: 123), 1)
        XCTAssertEqual(list.neighbor(of: 3, key: 125), 5)
        XCTAssertEqual(list.neighbor(of: 5, key: 126), 3)
        XCTAssertEqual(list.neighbor(of: 5, key: 123), 3)
        XCTAssertEqual(list.neighbor(of: 2, key: 124), 3)
        XCTAssertEqual(list.neighbor(of: 5, key: 125), 5)
        XCTAssertEqual(list.neighbor(of: 6, key: 124), 6)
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
