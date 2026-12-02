import XCTest
@testable import MacTaskbar

final class RuntimeProofArgumentsTests: XCTestCase {
    func testReliabilityBundleCannotStartOutsideItsIsolatedMode() {
        for arguments in [[],["--state-dir",isolated],["--e2e","--state-dir",isolated],["--shelf-proof"],["--shelf-proof","--state-dir",normal.path]] {
            XCTAssertThrowsError(try RuntimeProofArguments.validate(arguments,normalDirectory:normal,currentBundleIdentifier:"app.mactaskbar.reliability-proof",bundleIdentifier:{ _ in nil }))
        }
        XCTAssertNoThrow(try RuntimeProofArguments.validate(["--shelf-proof","--state-dir",isolated],normalDirectory:normal,currentBundleIdentifier:"app.mactaskbar.reliability-proof",bundleIdentifier:{ _ in nil }))
    }
    private let normal = URL(fileURLWithPath:"/private/tmp/proof-argument-tests/normal")
    private let isolated = "/private/tmp/proof-argument-tests/isolated"
    private func validate(_ arguments: [String]) throws -> Int32? {
        try RuntimeProofArguments.validate(arguments,normalDirectory:normal) {
            $0 == 42 ? "app.mactaskbar.work-area-proof" : "another.app"
        }
    }
    func testRetiredArgumentsCannotFallThroughToGUIStartup() {
        for retired in ["--recover","--verify-sdr","--verify-sdr-only"] {
            for mode in [[], ["--e2e"]] {
                XCTAssertThrowsError(try validate(mode+[retired,"--state-dir",isolated])) { error in
                    XCTAssertEqual(error.localizedDescription,"Unsupported argument: \(retired).")
                }
            }
        }
    }
    func testEachProofModeRequiresIsolatedStateBeforeStartup() {
        for mode in [["--shelf-proof"],["--e2e"],["--work-area-proof","42"]] {
            XCTAssertThrowsError(try validate(mode))
            XCTAssertThrowsError(try validate(mode+["--state-dir",""]))
            XCTAssertThrowsError(try validate(mode+["--state-dir","--another-flag"]))
            XCTAssertThrowsError(try validate(mode+["--state-dir",normal.path]))
            XCTAssertNoThrow(try validate(mode+["--state-dir",isolated]))
        }
    }
    func testNormalStateAliasesCannotBeUsedAsProofDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let normal = root.appendingPathComponent("normal"), alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at:normal.appendingPathComponent("child"),withIntermediateDirectories:true)
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:normal)
        let paths = [normal.path, normal.path+"/", normal.path+"/child/..", root.path+"/./normal",
                     alias.path, alias.path+"/", alias.path+"/child/.."]
        for isDirectory in [false,true] {
            let baseline = URL(fileURLWithPath:normal.path,isDirectory:isDirectory)
            for mode in [["--shelf-proof"],["--e2e"],["--work-area-proof","42"]] {
                for path in paths {
                    XCTAssertThrowsError(try RuntimeProofArguments.validate(mode+["--state-dir",path],normalDirectory:baseline,bundleIdentifier:{ _ in "app.mactaskbar.work-area-proof" }),"Must reject normal state alias: \(path)")
                }
            }
        }
    }
    func testWorkAreaProofNeverFallsBackToAnUnfilteredController() throws {
        for value in ["invalid","0","-1","2147483648","41"] {
            XCTAssertThrowsError(try validate(["--state-dir",isolated,"--work-area-proof",value]))
        }
        XCTAssertThrowsError(try validate(["--state-dir",isolated,"--work-area-proof"]))
        XCTAssertEqual(try validate(["--state-dir",isolated,"--work-area-proof","42"]),42)
    }
    func testProofModesCannotBeCombinedAndOrdinaryStartupIsUnchanged() throws {
        for pair in [["--shelf-proof","--e2e"],["--work-area-proof","42","--e2e"],["--shelf-proof","--work-area-proof","42"]] {
            XCTAssertThrowsError(try validate(pair+["--state-dir",isolated]))
        }
        XCTAssertNil(try validate([]))
        XCTAssertNil(try validate(["--state-dir",normal.path]))
    }
}
