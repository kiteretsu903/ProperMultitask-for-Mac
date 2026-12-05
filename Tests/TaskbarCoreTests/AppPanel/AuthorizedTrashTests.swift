import XCTest
import TaskbarCore
import Foundation
import Darwin

final class AuthorizedTrashTests: XCTestCase {
    private func fixture() throws -> (root:URL,app:URL,trash:URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let app = root.appendingPathComponent("Applications/Fixture.app"), trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at:app,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        try Data("retained user data".utf8).write(to:app.appendingPathComponent("data"))
        return (root,app,trash)
    }
    func testUnexpectedTrashIsRolledBackAndChangedCopyIsNeverClaimedAsSuccess() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at:f.root) }
        let request = AuthorizedTrashRequest(source:f.app,identity:try .read(f.app),userID:getuid())
        let outside = f.root.appendingPathComponent("Outside.app")
        XCTAssertThrowsError(try AuthorizedTrashOperation.perform(request,roots:[f.app.deletingLastPathComponent()],ownBundle:f.root.appendingPathComponent("Own.app"),trashDirectory:f.trash) {
            try FileManager.default.moveItem(at:$0,to:outside); return outside
        })
        XCTAssertEqual(try TrashFileIdentity.read(f.app),request.identity)
        let retained = f.root.appendingPathComponent("Retained.app"), destination = f.trash.appendingPathComponent("Changed.app")
        XCTAssertThrowsError(try AuthorizedTrashOperation.perform(request,roots:[f.app.deletingLastPathComponent()],ownBundle:f.root.appendingPathComponent("Own.app"),trashDirectory:f.trash) { source in
            // Emulate a path replacement between the last check and native move.
            try FileManager.default.moveItem(at:source,to:retained)
            try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
            try FileManager.default.moveItem(at:source,to:destination); return destination
        })
        XCTAssertTrue(FileManager.default.fileExists(atPath:f.app.path))
        XCTAssertEqual(try TrashFileIdentity.read(retained),request.identity)
        XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
    }
}
