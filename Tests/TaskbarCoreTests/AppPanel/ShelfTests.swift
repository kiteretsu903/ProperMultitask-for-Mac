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

}

final class ShelfSnapshotTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-writer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true); return url
    }
    func testCorruptOrFutureFileNeverOverwritten() async throws {
        for raw in ["not JSON", #"{"version":9,"root":[],"folders":{}}"#] {
            let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("launcher-layout.json"), bytes = Data(raw.utf8)
            try bytes.write(to: url)
            let writer = ShelfSnapshotWriter(url: url); let loaded = await writer.load(); XCTAssertNotNil(loaded.error)
            do { _ = try await writer.save(.init(root: ["new"]),sequence: 1); XCTFail("Must preserve original") } catch {}
            XCTAssertEqual(try Data(contentsOf: url),bytes)
        }
    }
}
