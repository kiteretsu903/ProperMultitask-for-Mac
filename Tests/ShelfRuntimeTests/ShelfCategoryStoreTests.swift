import Foundation
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class ShelfCategoryStoreTests: XCTestCase {
    func testHiddenAppsPersistAcrossGroupingResetAbsenceAndReinstall() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("category-groups.json"), store = ShelfCategoryStore(url:url)
        let apps = [app("a"),app("b","Utilities")]
        let hidden = try await store.update(.visibility(["a"],hidden:true),apps:apps)
        XCTAssertEqual(hidden.state.grouping,.automatic)
        XCTAssertEqual(hidden.state.hiddenApplications,["a"])
        _ = try await store.update(.reconcile,apps:[apps[1]])
        _ = try await store.update(.grouping(.custom),apps:apps)
        let reset = try await store.update(.reset,apps:apps)
        XCTAssertEqual(reset.state.hiddenApplications,["a"])
        let restored = await ShelfCategoryStore(url:url).load()
        XCTAssertEqual(restored.state.hiddenApplications,["a"])
        let shown = try await store.update(.visibility(["a"],hidden:false),apps:apps)
        XCTAssertTrue(shown.state.hiddenApplications.isEmpty)
    }
    func testExtremeAndOverlappingDiskCoordinatesArePreservedWithAnError() async throws {
        for positions in [
            ["category:Music":ShelfGrid.Position(page:0,column:Int.max,row:0)],
            ["category:Music":ShelfGrid.Position(page:Int.max,column:0,row:0)],
            ["category:Music":ShelfGrid.Position(page:0,column:0,row:0),"category:Utilities":ShelfGrid.Position(page:0,column:0,row:0)]
        ] {
            let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            var state = ShelfCategoryState(); state.grouping = .custom
            state.custom = .baseline([app("a"),app("b","Utilities")])
            state.custom?.placement = .init(columns:10,rows:6,positions:positions)
            let bytes = try JSONEncoder().encode(state), url = dir.appendingPathComponent("category-groups.json")
            try bytes.write(to:url)
            let loaded = await ShelfCategoryStore(url:url).load()
            XCTAssertNotNil(loaded.loadError)
            XCTAssertEqual(try Data(contentsOf:url),bytes)
        }
    }
    private func app(_ id: String, _ category: String = "Music") -> ShelfCategoryApplication {
        .init(id:id,categoryID:"category:"+category,categoryName:category)
    }
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    func testModeSwitchPolicyChangesResetAndRelaunchAreDurable() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("category-groups.json"), store = ShelfCategoryStore(url:url)
        let initial = await store.load()
        XCTAssertEqual(initial.state.grouping,.automatic); XCTAssertNil(initial.loadError)
        XCTAssertFalse(FileManager.default.fileExists(atPath:url.path),"Default mode needs no migration write")
        let apps = [app("a"),app("b","Utilities")]
        _ = try await store.update(.grouping(.custom),apps:apps,order:["category:Utilities","category:Music"])
        _ = try await store.update(.edit(.rename("category:Music","Leisure")),apps:apps)
        _ = try await store.update(.edit(.moveApps(["a"],to:"category:Utilities")),apps:apps)
        _ = try await store.update(.newApplications(.other),apps:apps)
        _ = try await store.update(.grouping(.automatic),apps:apps)
        let updated = apps+[app("new","Business")]
        _ = try await store.update(.reconcile,apps:updated)
        let resumed = try await store.update(.grouping(.custom),apps:updated)
        XCTAssertEqual(resumed.state.custom?.assignments["a"],"category:Utilities")
        XCTAssertEqual(resumed.state.custom?.assignments["new"],ShelfCategoryLayout.otherID)
        XCTAssertEqual(resumed.state.custom?.groups.first { $0.id == "category:Music" }?.name,"Leisure")
        let reload = await ShelfCategoryStore(url:url).load()
        XCTAssertEqual(reload.state,resumed.state)
        let reset = try await store.update(.reset,apps:updated)
        XCTAssertEqual(reset.state.grouping,.custom); XCTAssertEqual(reset.state.newApplications,.other)
        XCTAssertEqual(reset.state.custom?.assignments["a"],"category:Music")
        XCTAssertEqual(reset.state.custom?.assignments["new"],"category:Business")
        XCTAssertFalse(reset.state.custom?.groups.contains { $0.name == "Leisure" } ?? true)
    }
    func testWriteFailurePreservesFileAndAcceptedState() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("category-groups.json")
        let good = ShelfCategoryStore(url:url)
        let baseline = try await good.update(.grouping(.custom),apps:[app("a")])
        let bytes = try Data(contentsOf:url)
        let failing = ShelfCategoryStore(url:url,write:{ _,_ in throw CocoaError(.fileWriteNoPermission) })
        do {
            _ = try await failing.update(.edit(.rename("category:Music","Lost")),apps:[app("a")])
            XCTFail("Expected an injected save failure")
        } catch {}
        let current = await failing.load()
        XCTAssertEqual(current.state,baseline.state)
        XCTAssertEqual(try Data(contentsOf:url),bytes)
    }
    func testCorruptAndUnsupportedFilesArePreservedAndBlockEditing() async throws {
        for bytes in [Data("{broken".utf8),Data("{\"version\":99,\"grouping\":\"automatic\",\"newApplications\":\"metadata\"}".utf8)] {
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
    func testPolicyChangeDoesNotRetroactivelyApplyToAppsAlreadyPresent() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
        let store = ShelfCategoryStore(url:dir.appendingPathComponent("category-groups.json"))
        _ = try await store.update(.grouping(.custom),apps:[app("a")])
        _ = try await store.update(.newApplications(.other),apps:[app("a"),app("already","Business")])
        let result = try await store.update(.reconcile,apps:[app("a"),app("already","Business"),app("future","Business")])
        XCTAssertEqual(result.state.custom?.assignments["already"],"category:Business")
        XCTAssertEqual(result.state.custom?.assignments["future"],ShelfCategoryLayout.otherID)
    }
    func testAutomaticModeRejectsMembershipEditsWithoutChangingTheScheme() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at:dir) }
        let store = ShelfCategoryStore(url:dir.appendingPathComponent("category-groups.json"))
        let initial = await store.load()
        do { _ = try await store.update(.edit(.create("Work",id:"category:custom:work")),apps:[app("a")]); XCTFail("Automatic must be immutable") }
        catch {}
        let current = await store.load()
        XCTAssertEqual(current.state,initial.state)
    }
}
