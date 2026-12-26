import Darwin
import Foundation
import XCTest
@testable import TaskbarCore

final class ShelfModelTests: XCTestCase {
    func testArrangementEditsRollbackAndCorruptSnapshotProtection() async throws {
        var state = ShelfArrangement(root: (0..<12).map { "a\($0)" })
        let expected = Set(state.root)
        let edits: [ShelfArrangement.Change] = [
            .combine("a0", "a1", folderID: "folder:one", name: "One"),
            .move("a0", folder: nil, index: 11),
            .combine("a2", "a3", folderID: "folder:two", name: "Two"),
            .move("a4", folder: "folder:two", index: 1),
            .move("a1", folder: "folder:two", index: 0),
            .dissolve("folder:two"),
            .move("a0", folder: nil, index: 0),
        ]
        for edit in edits {
            try state.apply(edit); try state.validate()
            let active = state.root.flatMap { state.folders[$0]?.apps ?? [$0] }
            XCTAssertEqual(Set(active), expected); XCTAssertEqual(active.count, 12)
        }
        let accepted = state
        XCTAssertThrowsError(try state.apply(.move("missing", folder: nil, index: 0)))
        XCTAssertEqual(state, accepted)

        var homeState = ShelfArrangement(root: ["folder:a"], folders: ["folder:a": ShelfFolder(name: "A", apps: ["app:1"], size: .four)])
        XCTAssertThrowsError(try homeState.apply(.resize("folder:a", .twentySeven)))

        // Corrupt or category-only payloads on disk must return a load error and never be overwritten.
        let categoryOnlyFolder = #"{"applePresetApplied":true,"root":["folder:a"],"folders":{"folder:a":{"name":"A","apps":["app:1"],"size":9}},"placementContext":{"columns":8,"rows":5,"folderSizes":{"folder:a":9}}}"#
        for raw in ["not JSON", categoryOnlyFolder] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-writer-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("shelf-layout.json"), bytes = Data(raw.utf8)
            try bytes.write(to: url)
            let writer = ShelfSnapshotWriter(url: url)
            let loaded = await writer.load()
            XCTAssertNotNil(loaded.error)
            do { _ = try await writer.save(.init(root: ["new"]), sequence: 1); XCTFail("Must preserve original") } catch {}
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testCategoryGridMetricsPackingReorderAndAIReconciliation() throws {
        XCTAssertEqual(ShelfCategoryGridMetrics(squareColumns: 1, squareRows: 3).sizes(forAppCounts: [20, 5], requested: .eighteen), [.nine, .nine])
        let fiveCols = ShelfCategoryGridMetrics(squareColumns: 5, squareRows: 3)
        XCTAssertEqual(fiveCols.sizes(forAppCounts: [3, 1, 21, 14, 21], requested: .eighteen), [.nine, .nine, .twentySeven, .eighteen, .twentySeven])
        XCTAssertEqual(fiveCols.sizes(forAppCounts: [12, 12], requested: .eighteen), [.eighteen, .twentySeven])
        XCTAssertEqual(fiveCols.sizes(forAppCounts: [3, 21], requested: .eighteen), [.nine, .eighteen])

        let packed = ShelfGrid(footprints: [ShelfFolderSize.nine, .nine, .eighteen, .eighteen, .nine].map(\.footprint), columns: 10, rows: 6)
        XCTAssertEqual(packed.placements[3].position, ShelfGrid.Position(page: 0, column: 0, row: 2))
        XCTAssertEqual(packed.placements[4].position, ShelfGrid.Position(page: 0, column: 8, row: 0))

        let apps = [
            ShelfCategoryApplication(id: "a", categoryID: "category:Alpha", categoryName: "Alpha"),
            ShelfCategoryApplication(id: "b", categoryID: "category:Beta", categoryName: "Beta"),
        ]
        var custom = ShelfCategoryLayout.baseline(apps)
        XCTAssertTrue(try custom.apply(.reorderGroups(["category:Beta", "category:Alpha"]), installed: apps))
        XCTAssertEqual(custom.groups.map(\.id), ["category:Beta", "category:Alpha", ShelfCategoryLayout.otherID])
        XCTAssertThrowsError(try custom.apply(.reorderGroups(["category:Alpha"]), installed: apps))
        XCTAssertThrowsError(try custom.apply(.reorderGroups(["category:Alpha", "category:Alpha"]), installed: apps))

        let expanded = apps + [
            ShelfCategoryApplication(id: "c", categoryID: "category:Music", categoryName: "Music"),
            ShelfCategoryApplication(id: "d", categoryID: "category:Music", categoryName: "Music"),
        ]
        XCTAssertTrue(custom.reconcile(expanded, policy: .appleIntelligence))
        XCTAssertEqual(custom.assignments["c"], ShelfCategoryLayout.otherID)
        XCTAssertFalse(custom.groups.contains { $0.id == "category:Music" })
        XCTAssertTrue(try custom.apply(.create("Custom", id: "category:custom:one"), installed: expanded))
        XCTAssertTrue(try custom.apply(.moveApps(["d"], to: "category:custom:one"), installed: expanded))
        XCTAssertTrue(custom.assignNewApplicationsFromOther(["c": "category:Alpha", "d": "category:Alpha", "missing": "category:Alpha"], installed: expanded))
        XCTAssertEqual(custom.assignments["c"], "category:Alpha")
        XCTAssertEqual(custom.assignments["d"], "category:custom:one")
        XCTAssertFalse(custom.assignNewApplicationsFromOther(["c": "category:nonexistent"], installed: expanded))
        try custom.validate()
    }

    @MainActor func testDensityResolutionProjectedGridAndContentLayoutNeighbor() throws {
        XCTAssertEqual(ShelfConfiguration(density: .compact, width: 100, height: 100).width, 760)
        XCTAssertEqual(ShelfConfiguration(density: .spacious, width: 4000, height: 4000).height, 1000)
        let nonFinite = ShelfConfiguration(width: .nan, height: .infinity).defaultGridDimensions
        XCTAssertEqual(nonFinite.columns, 8); XCTAssertEqual(nonFinite.rows, 5)
        XCTAssertEqual(ShelfConfiguration(density: .compact).gridDimensions(for: CGSize(width: 1000, height: 372)).rows, 2)
        let maxCompact = ShelfConfiguration(density: .compact, width: 1440, height: 1000).defaultGridDimensions
        XCTAssertEqual(maxCompact.columns, 14); XCTAssertEqual(maxCompact.rows, 9)

        // Same-grid preserves sparse positions verbatim; denser grid merges natural overflow non-destructively.
        var sparse = ShelfArrangement(root: ["a", "b"], columns: 8, rows: 5)
        let saved: [String: ShelfGrid.Position] = ["a": .init(page: 0, column: 2, row: 1), "b": .init(page: 2, column: 3, row: 0)]
        sparse.recordPlacement(saved, columns: 8, rows: 5)
        XCTAssertEqual(sparse.projectedGrid(columns: 8, rows: 5).positions, saved)

        let full = ShelfArrangement(root: (0..<45).map { "app.\($0)" }, columns: 8, rows: 5).projectedGrid(columns: 8, rows: 5)
        XCTAssertEqual(Set(full.projectedGrid(columns: 10, rows: 6).positions?.values.map(\.page) ?? []), [0])
        XCTAssertEqual(full.projectedGrid(columns: 6, rows: 4).positions?["app.24"], ShelfGrid.Position(page: 1, column: 0, row: 0))

        // Intentional page breaks stay distinct on denser grids.
        let p0 = (0..<8).map { "p0.\($0)" }, p1 = (0..<12).map { "p1.\($0)" }
        var paged = ShelfArrangement(root: p0 + p1, columns: 8, rows: 5)
        var pagedPos: [String: ShelfGrid.Position] = [:]
        for (i, id) in p0.enumerated() { pagedPos[id] = .init(page: 0, column: i, row: 0) }
        for (i, id) in p1.enumerated() { pagedPos[id] = .init(page: 1, column: i % 8, row: i / 8) }
        paged.recordPlacement(pagedPos, columns: 8, rows: 5)
        let denserPaged = paged.projectedGrid(columns: 10, rows: 6)
        XCTAssertTrue(p0.allSatisfy { denserPaged.positions?[$0]?.page == 0 } && p1.allSatisfy { denserPaged.positions?[$0]?.page == 1 })

        // Large folders pack monotonically, survive narrow footprint guards, and resize reversibly.
        var resizable = ShelfArrangement(
            root: ["folder:grow"] + (1..<30).map { "item.\($0)" },
            folders: ["folder:grow": ShelfFolder(name: "Grow", apps: ["g0", "g1"], size: .small)],
            columns: 8, rows: 5
        ).projectedGrid(columns: 8, rows: 5)
        let baseline = resizable.projectedGrid(columns: 6, rows: 4).positions
        try resizable.apply(.resize("folder:grow", .nine))
        XCTAssertEqual(resizable.projectedGrid(columns: 6, rows: 4).positions?["item.24"]?.page, 2)
        XCTAssertEqual(resizable.projectedGrid(columns: 2, rows: 1).positions?.count, 30)
        try resizable.apply(.resize("folder:grow", .small))
        XCTAssertEqual(resizable.projectedGrid(columns: 6, rows: 4).positions, baseline)

        // ShelfContentLayout neighbor follows visual reading order and skips list section headers.
        let layout = ShelfContentLayout()
        layout.width = 900; layout.height = 600; layout.columns = 3; layout.rows = 2; layout.count = 8
        layout.anchors = [
            .init(page: 0, column: 2, row: 1), .init(page: 0, column: 0, row: 1), .init(page: 0, column: 1, row: 0), .init(page: 1, column: 1, row: 0),
            .init(page: 0, column: 1, row: 1), .init(page: 0, column: 0, row: 0), .init(page: 1, column: 0, row: 0), .init(page: 0, column: 2, row: 0),
        ]
        XCTAssertEqual(layout.neighbor(of: 7, key: 124), 1)
        XCTAssertEqual(layout.neighbor(of: 0, key: 124), 6)
        XCTAssertEqual(layout.neighbor(of: 6, key: 123), 0)
        XCTAssertEqual(layout.neighbor(of: 5, key: 125), 1)
        XCTAssertEqual(layout.neighbor(of: 2, key: 126), 2)

        let list = ShelfContentLayout()
        list.verticalList = true; list.width = 1000; list.height = 600; list.count = 7; list.listHeaders = [0, 4]
        XCTAssertEqual(list.neighbor(of: 3, key: 125), 5)
        XCTAssertEqual(list.neighbor(of: 5, key: 126), 3)
        XCTAssertEqual(list.neighbor(of: 1, key: 126), 1)
    }

    func testUsageDecaySeedingRankingAndPersistence() throws {
        let day: TimeInterval = 24 * 60 * 60, t0: TimeInterval = 1_700_000_000
        var history = ShelfUsageHistory()
        XCTAssertFalse(history.record(appID: "", at: t0) || history.record(appID: "a", at: .nan) || history.record(appID: "a", at: t0, weight: 0))

        XCTAssertTrue(history.record(appID: "a", at: t0))
        XCTAssertFalse(history.record(appID: "a", at: t0 + ShelfUsageHistory.debounceInterval - 0.01))
        let t1 = t0 + ShelfUsageHistory.debounceInterval
        XCTAssertTrue(history.record(appID: "a", at: t1))
        XCTAssertEqual(history.entries["a"]?.score ?? 0, ShelfUsageHistory.decayFactor(elapsed: ShelfUsageHistory.debounceInterval) + 1, accuracy: 1e-12)
        let beforeBack = try XCTUnwrap(history.entries["a"])
        XCTAssertTrue(history.record(appID: "a", at: t1 - 5, weight: 0.5))
        XCTAssertEqual(history.entries["a"]?.lastUsed, t1)
        XCTAssertEqual(history.entries["a"]?.score ?? 0, beforeBack.score + 0.5, accuracy: 1e-12)

        // 7-day half-life decay ordering and Spotlight seeding bounds.
        var seeded = ShelfUsageHistory()
        XCTAssertTrue(seeded.record(appID: "local", at: t0 - 60, weight: 1.5))
        XCTAssertFalse(seeded.seed(appID: "local", useCount: 5000, lastUsed: t0, at: t0))
        XCTAssertFalse(seeded.seed(appID: "ancient", useCount: 50, lastUsed: t0 - 200 * day, at: t0))
        XCTAssertTrue(seeded.seed(appID: "week-old", useCount: 2, lastUsed: t0 - 7 * day, at: t0))
        XCTAssertTrue(seeded.seed(appID: "old-giant", useCount: 5000, lastUsed: t0 - 30 * day, at: t0))
        XCTAssertTrue(seeded.record(appID: "fresh", at: t0, weight: 1))
        XCTAssertEqual(seeded.topAppIDs(among: ["week-old", "fresh", "old-giant"], at: t0), ["week-old", "fresh", "old-giant"])

        // Tie-breakers (score -> recency -> lexical) and prune.
        var tied = ShelfUsageHistory()
        let tieScore = ShelfUsageHistory.decayFactor(elapsed: day)
        tied.entries = ["aaa-older": .init(score: 1, lastUsed: t0 - day), "zzz-newer": .init(score: tieScore, lastUsed: t0), "mmm-newer": .init(score: tieScore, lastUsed: t0), "expired": .init(score: 0.0001, lastUsed: t0)]
        XCTAssertEqual(tied.topAppIDs(among: Set(tied.entries.keys), at: t0), ["mmm-newer", "zzz-newer", "aaa-older"])
        XCTAssertTrue(tied.prune(keeping: ["mmm-newer"]))
        XCTAssertEqual(Set(tied.entries.keys), ["mmm-newer"])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("nested/usage.json")
        XCTAssertNil(try ShelfUsageHistory.load(from: url))
        try seeded.save(to: url)
        XCTAssertEqual(try ShelfUsageHistory.load(from: url), seeded)
        for bad in ["{bad", "{}", #"{"entries":{"com.zero":{"score":0,"lastUsed":1}}}"#] {
            try Data(bad.utf8).write(to: url, options: .atomic)
            XCTAssertThrowsError(try ShelfUsageHistory.load(from: url))
        }
        XCTAssertThrowsError(try ShelfUsageHistory.load(from: root))
        XCTAssertThrowsError(try ShelfUsageHistory(entries: ["bad": .init(score: 0, lastUsed: t0)]).save(to: url))
    }

    func testAuthorizedTrashRollsBackUnexpectedDestinationAndReplacedPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let app = root.appendingPathComponent("Applications/Fixture.app"), trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data("user data".utf8).write(to: app.appendingPathComponent("data"))
        defer { try? FileManager.default.removeItem(at: root) }

        let request = AuthorizedTrashRequest(source: app, identity: try .read(app), userID: getuid())
        let outside = root.appendingPathComponent("Outside.app")
        XCTAssertThrowsError(try AuthorizedTrashOperation.perform(request, roots: [app.deletingLastPathComponent()], ownBundle: root.appendingPathComponent("Own.app"), trashDirectory: trash) {
            try FileManager.default.moveItem(at: $0, to: outside); return outside
        })
        XCTAssertEqual(try TrashFileIdentity.read(app), request.identity)

        let retained = root.appendingPathComponent("Retained.app"), destination = trash.appendingPathComponent("Changed.app")
        XCTAssertThrowsError(try AuthorizedTrashOperation.perform(request, roots: [app.deletingLastPathComponent()], ownBundle: root.appendingPathComponent("Own.app"), trashDirectory: trash) { source in
            try FileManager.default.moveItem(at: source, to: retained)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: destination); return destination
        })
        XCTAssertEqual(try TrashFileIdentity.read(retained), request.identity)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
