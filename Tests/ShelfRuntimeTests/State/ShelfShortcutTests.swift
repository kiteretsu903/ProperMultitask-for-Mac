import XCTest
import AppKit
import Carbon
import TaskbarCore
@testable import MacTaskbar

final class SystemHotKeyFixture: ShelfSystemHotKeyControlling {
    var state = ShelfSystemHotKeyState(keyCode:118,modifiers:0,enabled:true)
    var acceptsWrites = true
    var writes: [Bool] = []
    func read() -> ShelfSystemHotKeyState? { state }
    func setEnabled(_ value: Bool) -> Bool {
        writes.append(value)
        guard acceptsWrites else { return false }
        state = .init(keyCode:state.keyCode,modifiers:state.modifiers,enabled:value); return true
    }
}
@MainActor final class ShelfShortcutTests: XCTestCase {
    func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("shortcut-"+UUID().uuidString) }
    func testTakeoverPersistsBeforeDisablingAndRestoresOnQuitOrRestart() throws {
        let dir = directory(), fixture = SystemHotKeyFixture(), lease = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        defer { try? FileManager.default.removeItem(at:dir) }
        try lease.acquire(.init(keyCode:118,modifiers:0,keyName:"F4"),allowed:true)
        XCTAssertTrue(lease.pending); XCTAssertTrue(lease.owned(by:getpid())); XCTAssertFalse(fixture.state.enabled)
        let successor = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        XCTAssertTrue(successor.release(expectedOwner:getpid()+1)); XCTAssertTrue(successor.pending)
        XCTAssertTrue(successor.release()); XCTAssertTrue(fixture.state.enabled); XCTAssertFalse(successor.pending)
        XCTAssertEqual(fixture.writes,[false,true])
    }

}
