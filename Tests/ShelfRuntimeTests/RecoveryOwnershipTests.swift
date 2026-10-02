import XCTest
@testable import MacTaskbar

final class RecoveryOwnershipTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true)
        return url
    }
    @MainActor func testStandaloneRecoveryDoesNotTouchAStateDirectoryOwnedByALiveApp() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("recovery.json")
        let original = Data("{ \"version\":1, \"ownerPID\":123, \"windows\":[] }".utf8)
        try original.write(to: journal)
        var ownership: TaskbarInstanceLock? = try TaskbarInstanceLock(directory: directory)
        try withExtendedLifetime(ownership) {
            XCTAssertThrowsError(try TaskbarInstanceLock(directory: directory))
            XCTAssertFalse(Recovery.run(journalURL: journal))
            XCTAssertEqual(try Data(contentsOf: journal),original)
        }
        ownership = nil
        XCTAssertTrue(Recovery.run(journalURL: journal,expectedOwner: 123))
        XCTAssertNoThrow(try TaskbarInstanceLock(directory: directory),"Recovery must release its lock")
    }
    @MainActor func testOldWatchdogDoesNotRewriteASuccessorsJournal() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("recovery.json")
        let original = Data("{ \"version\":1, \"ownerPID\":456, \"windows\":[] }".utf8)
        try original.write(to: journal)
        XCTAssertTrue(Recovery.run(journalURL: journal,expectedOwner: 123))
        XCTAssertEqual(try Data(contentsOf: journal),original)
    }
}
