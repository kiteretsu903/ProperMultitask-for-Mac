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
        var invalid = [Data("{broken".utf8),Data("{\"version\":99,\"grouping\":\"automatic\",\"newApplications\":\"metadata\",\"hiddenApplications\":[]}".utf8)]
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
}
