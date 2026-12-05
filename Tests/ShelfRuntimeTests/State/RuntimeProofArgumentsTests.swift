import XCTest
@testable import MacTaskbar

final class RuntimeProofArgumentsTests: XCTestCase {
    private let normal = URL(fileURLWithPath:"/private/tmp/proof-argument-tests/normal")
    private let isolated = "/private/tmp/proof-argument-tests/isolated"
    private func validate(_ arguments: [String]) throws -> Int32? {
        try RuntimeProofArguments.validate(arguments,normalDirectory:normal) {
            $0 == 42 ? "app.mactaskbar.work-area-proof" : "another.app"
        }
    }
    func testProofModesRequireIsolatedStateDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let realNormal = root.appendingPathComponent("normal"), alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at:realNormal,withIntermediateDirectories:true)
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:realNormal)
        for mode in [["--shelf-proof"],["--e2e"],["--work-area-proof","42"]] {
            XCTAssertThrowsError(try validate(mode))
            XCTAssertThrowsError(try validate(mode+["--state-dir",normal.path]))
            XCTAssertThrowsError(try RuntimeProofArguments.validate(mode+["--state-dir",alias.path],normalDirectory:realNormal,bundleIdentifier:{ _ in "app.mactaskbar.work-area-proof" }))
            XCTAssertNoThrow(try validate(mode+["--state-dir",isolated]))
        }
    }
}
