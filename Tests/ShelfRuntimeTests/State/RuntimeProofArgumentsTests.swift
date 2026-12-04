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
    func testReliabilityBundleAndModeCombinationChecks() throws {
        for arguments in [[],["--state-dir",isolated],["--e2e","--state-dir",isolated],["--shelf-proof"]] {
            XCTAssertThrowsError(try RuntimeProofArguments.validate(arguments,normalDirectory:normal,currentBundleIdentifier:"app.mactaskbar.reliability-proof",bundleIdentifier:{ _ in nil }))
        }
        XCTAssertNoThrow(try RuntimeProofArguments.validate(["--shelf-proof","--state-dir",isolated],normalDirectory:normal,currentBundleIdentifier:"app.mactaskbar.reliability-proof",bundleIdentifier:{ _ in nil }))
        XCTAssertThrowsError(try validate(["--shelf-proof","--e2e","--state-dir",isolated]))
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
    func testWorkAreaProofValidatesFixturePIDAndNormalStartupPasses() throws {
        for value in ["invalid","0","-1","41"] {
            XCTAssertThrowsError(try validate(["--state-dir",isolated,"--work-area-proof",value]))
        }
        XCTAssertEqual(try validate(["--state-dir",isolated,"--work-area-proof","42"]),42)
        XCTAssertNil(try validate([]))
        XCTAssertNil(try validate(["--state-dir",normal.path]))
    }
}
