import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfRemovalTests: XCTestCase {
    private func fixture(_ root: URL, name: String = "Fixture") throws -> URL {
        let app = root.appendingPathComponent(name + ".app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"),withIntermediateDirectories: true)
        let info: [String:Any] = ["CFBundleIdentifier":"test.removal.fixture","CFBundleName":name,"CFBundleExecutable":"fixture","CFBundlePackageType":"APPL"]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
        let executable = contents.appendingPathComponent("MacOS/fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        return app.resolvingSymlinksInPath().standardizedFileURL
    }
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }
    func testReplacementAndSymlinkCannotRedirectConfirmedDeletion() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let app = try fixture(root), target = try ShelfRemovalTarget(url:app)
        try target.validate()
        try FileManager.default.moveItem(at:app,to:root.appendingPathComponent("Original.app"))
        _ = try fixture(root)
        XCTAssertThrowsError(try target.validate())
        let alias = root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:app)
        XCTAssertThrowsError(try ShelfRemovalTarget(url:alias))
    }
}
