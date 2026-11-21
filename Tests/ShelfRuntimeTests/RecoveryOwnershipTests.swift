import XCTest
@testable import MacTaskbar

final class RecoveryOwnershipTests: XCTestCase {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    func testShortcutRecoveryDoesNotTouchStateOwnedByALiveApp() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = SystemHotKeyFixture()
        let lease = ShelfSystemHotKeyLease(directory:directory,control:control)
        try lease.acquire(.defaultBinding,allowed:true)
        let original = try Data(contentsOf:lease.url)

        let ownership = try TaskbarInstanceLock(directory:directory)
        try withExtendedLifetime(ownership) {
            XCTAssertThrowsError(try TaskbarInstanceLock(directory:directory))
            XCTAssertFalse(ShortcutRecovery.run(directory:directory,expectedOwner:getpid(),control:control))
            XCTAssertFalse(control.state.enabled)
            XCTAssertEqual(try Data(contentsOf:lease.url),original)
        }
    }

    func testOldWatchdogLeavesSuccessorsShortcutLeaseAndCurrentOwnerCanRestoreIt() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = SystemHotKeyFixture()
        let lease = ShelfSystemHotKeyLease(directory:directory,control:control)
        try lease.acquire(.defaultBinding,allowed:true)
        let original = try Data(contentsOf:lease.url)

        XCTAssertTrue(ShortcutRecovery.run(directory:directory,expectedOwner:-1,control:control))
        XCTAssertFalse(control.state.enabled)
        XCTAssertEqual(try Data(contentsOf:lease.url),original)

        XCTAssertTrue(ShortcutRecovery.run(directory:directory,expectedOwner:getpid(),control:control))
        XCTAssertEqual(control.writes,[false,true])
        XCTAssertFalse(lease.pending)
        XCTAssertNoThrow(try TaskbarInstanceLock(directory:directory))
    }
}
