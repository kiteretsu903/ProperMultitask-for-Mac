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

    func testCategoryReconciliationRespectsManualMoves() throws {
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
