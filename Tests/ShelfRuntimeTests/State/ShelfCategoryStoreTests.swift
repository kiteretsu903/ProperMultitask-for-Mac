import Foundation
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class ShelfCategoryStoreTests: XCTestCase {
    private func app(_ id: String, _ category: String = "Music") -> ShelfCategoryApplication {
        .init(id:id,categoryID:"category:"+category,categoryName:category)
    }
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    func testCorruptAndUnsupportedFilesArePreservedAndBlockEditing() async throws {
        var invalid = [Data("{broken".utf8)]
        for positions in [
            ["category:Music":ShelfGrid.Position(page:0,column:Int.max,row:0)],
            ["category:Music":ShelfGrid.Position(page:Int.max,column:0,row:0)],
            ["category:Music":ShelfGrid.Position(page:0,column:0,row:0),"category:Utilities":ShelfGrid.Position(page:0,column:0,row:0)]
        ] {
            var state = ShelfCategoryState(); state.grouping = .custom
            state.custom = .baseline([app("a"),app("b","Utilities")])
            state.custom?.placement = .init(columns:10,rows:6,size:.nine,positions:positions)
            invalid.append(try JSONEncoder().encode(state))
        }
        for bytes in invalid {
            let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url = dir.appendingPathComponent("category-groups.json")
            try bytes.write(to:url)
            let store = ShelfCategoryStore(url:url), loaded = await store.load()
            XCTAssertNotNil(loaded.loadError)
            do { _ = try await store.update(.grouping(.custom),apps:[app("a")]); XCTFail("Expected a preserved-file error") }
            catch {}
            XCTAssertEqual(try Data(contentsOf:url),bytes)
        }
    }

    func testApplyLayoutAndAppleIntelligenceNewApplicationFlow() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("category-groups.json")
        let store = ShelfCategoryStore(url: url)
        let initialApps = [app("a"), app("b", "Utilities")]
        let beforeApply = try await store.update(.visibility(["b"], hidden: true), apps: initialApps)

        let fresh = try ShelfAIProposalBuilder.buildFreshLayout(
            apps: initialApps,
            assignedCategories: ["a": .media, "b": .media]
        )
        let applied = try await store.update(
            .applyLayout(fresh, expectedRevision: beforeApply.revision, newApplications: .appleIntelligence),
            apps: initialApps + [app("c", "Productivity")]
        )
        XCTAssertEqual(applied.state.grouping, .custom)
        XCTAssertEqual(applied.state.newApplications, .appleIntelligence)
        XCTAssertEqual(applied.state.hiddenApplications, ["b"])
        XCTAssertEqual(applied.state.custom?.assignments["a"], ShelfModernCategory.media.groupID)
        // App arriving concurrently before apply is reconciled into Other instead of failing validation.
        XCTAssertEqual(applied.state.custom?.assignments["c"], ShelfCategoryLayout.otherID)

        // Stale preview revision must be rejected without overwriting newer edits.
        do {
            _ = try await store.update(
                .applyLayout(fresh, expectedRevision: beforeApply.revision, newApplications: nil),
                apps: initialApps + [app("c", "Productivity")]
            )
            XCTFail("Expected stale revision error")
        } catch {}

        // Newly installed app triggers newlyReconciledOtherIDs and can be moved atomically out of Other.
        let withNewApp = initialApps + [app("c", "Productivity"), app("d", "Productivity"), app("e", "Productivity")]
        let reconciled = try await store.update(.reconcile, apps: withNewApp)
        XCTAssertEqual(Set(reconciled.newlyReconciledOtherIDs), ["d", "e"])

        // User manually moves "e" before background AI returns.
        _ = try await store.update(.edit(.create("Work", id: "category:custom:work")), apps: withNewApp)
        _ = try await store.update(.edit(.moveApps(["e"], to: "category:custom:work")), apps: withNewApp)

        let assigned = try await store.update(
            .assignNewApplications(["d": ShelfModernCategory.media.groupID, "e": ShelfModernCategory.media.groupID]),
            apps: withNewApp
        )
        XCTAssertEqual(assigned.state.custom?.assignments["d"], ShelfModernCategory.media.groupID)
        XCTAssertEqual(assigned.state.custom?.assignments["e"], "category:custom:work")

        // Persisted state reloads cleanly.
        let reloaded = await ShelfCategoryStore(url: url).load()
        XCTAssertNil(reloaded.loadError)
        XCTAssertEqual(reloaded.state, assigned.state)
    }

    func testAIProposalBuilderFastPathFreshFoldingAndPreviewEdits() throws {
        let safariCtx = ShelfAppClassificationContext(
            id: "com.apple.Safari", name: "Safari", englishName: nil,
            appleCategory: "productivity", isWebBrowser: true, hints: "web-browser", path: "/Applications/Safari.app"
        )
        let activityCtx = ShelfAppClassificationContext(
            id: "com.apple.ActivityMonitor", name: "Activity Monitor", englishName: nil,
            appleCategory: "utilities", isWebBrowser: false, hints: "", path: "/System/Applications/Utilities/Activity Monitor.app"
        )
        let passwordsCtx = ShelfAppClassificationContext(
            id: "com.apple.Passwords", name: "Passwords", englishName: nil,
            appleCategory: "utilities", isWebBrowser: false, hints: "", path: "/System/Applications/Passwords.app"
        )
        let braveCtx = ShelfAppClassificationContext(
            id: "com.brave.Browser", name: "Brave Browser", englishName: nil,
            appleCategory: nil, isWebBrowser: true, hints: "web-browser", path: "/Applications/Brave Browser.app"
        )
        let vlcCtx = ShelfAppClassificationContext(
            id: "org.videolan.vlc", name: "VLC", englishName: nil,
            appleCategory: "video", isWebBrowser: false, hints: "url:http,https", path: "/Applications/VLC.app"
        )
        XCTAssertEqual(ShelfAIProposalBuilder.fastPathCategory(for: safariCtx), .browsers)
        XCTAssertEqual(ShelfAIProposalBuilder.fastPathCategory(for: activityCtx), .system)
        XCTAssertEqual(ShelfAIProposalBuilder.fastPathCategory(for: passwordsCtx), .securityNetwork)
        XCTAssertEqual(ShelfAIProposalBuilder.fastPathCategory(for: braveCtx), .browsers)
        XCTAssertNil(ShelfAIProposalBuilder.fastPathCategory(for: vlcCtx))

        let records = [
            app("s1", "Utilities"), app("s2", "Utilities"),
            app("u1", "Utilities"), app("u2", "Utilities"),
            app("sec1", "Utilities"), app("sec2", "Utilities"),
            app("fin1", "Finance")
        ]
        let fresh = try ShelfAIProposalBuilder.buildFreshLayout(
            apps: records,
            assignedCategories: [
                "s1": .system, "s2": .system,
                "u1": .utilities, "u2": .utilities,
                "sec1": .securityNetwork, "sec2": .securityNetwork,
                "fin1": .finance
            ]
        )
        // Single-app Finance category is folded into Other; >= 2-app System/Utilities/Security & Network stay split.
        XCTAssertTrue(fresh.groups.contains { $0.id == ShelfModernCategory.system.groupID })
        XCTAssertTrue(fresh.groups.contains { $0.id == ShelfModernCategory.utilities.groupID })
        XCTAssertTrue(fresh.groups.contains { $0.id == ShelfModernCategory.securityNetwork.groupID })
        XCTAssertFalse(fresh.groups.contains { $0.id == ShelfModernCategory.finance.groupID })
        XCTAssertEqual(fresh.assignments["fin1"], ShelfCategoryLayout.otherID)

        // Existing-layout preservation & preview editing.
        var base = fresh
        base.placement = .init(
            columns: 8, rows: 6, size: .nine,
            positions: Dictionary(uniqueKeysWithValues: base.groups.enumerated().map { idx, g in
                (g.id, ShelfGrid.Position(page: 0, column: (idx * 2) % 8, row: (idx * 2) / 8 * 2))
            })
        )
        let updated = try ShelfAIProposalBuilder.buildExistingLayout(
            base: base,
            installed: records,
            updatedAssignments: ["fin1": ShelfModernCategory.utilities.groupID]
        )
        XCTAssertEqual(updated.placement, base.placement)
        XCTAssertEqual(updated.assignments["fin1"], ShelfModernCategory.utilities.groupID)

        var proposal = ShelfAIOrganizeProposal(
            mode: .existingCategories(.onlyOther),
            layout: updated,
            previousAssignments: base.assignments,
            previousGroupNames: Dictionary(uniqueKeysWithValues: records.map { ($0.id, "Other") }),
            fallbackCount: 0
        )
        XCTAssertTrue(proposal.didChange("fin1"))
        XCTAssertFalse(proposal.didChange("s1"))
        try proposal.moveApp("fin1", to: ShelfModernCategory.securityNetwork.groupID, installed: records)
        XCTAssertEqual(proposal.layout.assignments["fin1"], ShelfModernCategory.securityNetwork.groupID)
        try proposal.renameGroup(ShelfModernCategory.securityNetwork.groupID, to: "Network & Security", installed: records)
        XCTAssertEqual(proposal.groupName(for: ShelfModernCategory.securityNetwork.groupID), "Network & Security")
        XCTAssertThrowsError(try proposal.renameGroup(ShelfCategoryLayout.otherID, to: "Misc", installed: records))
    }
}
