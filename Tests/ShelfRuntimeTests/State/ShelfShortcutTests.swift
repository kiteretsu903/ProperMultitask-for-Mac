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

    func testShortcutModePersistenceAndDoubleTapRightCommandStateMachine() throws {
        let suite = "app.mactaskbar.shortcut-mode."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(settings.shelfShortcutMode,.custom)
        settings.shelfShortcutMode = .doubleTapRightCommand
        XCTAssertEqual(Settings(suite:suite).shelfShortcutMode,.doubleTapRightCommand)
        settings.defaults.set("unknown-mode",forKey:"shelfShortcutMode")
        XCTAssertEqual(Settings(suite:suite).shelfShortcutMode,.custom)

        let dir = directory(), fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at:dir) }
        var accessibilityGranted = false
        var registeredHotKeys: [ShelfShortcut] = []
        var unregisteredHotKeys = 0
        let global = ShelfGlobalShortcut(
            directory:dir,
            allowSystemOverride:true,
            control:fixture,
            permission:{ accessibilityGranted },
            registerHotKey:{ shortcut, _ in
                registeredHotKeys.append(shortcut)
                return (noErr, { unregisteredHotKeys += 1 })
            }
        )
        defer { global.stop() }
        var triggers = 0
        global.trigger = { triggers += 1 }

        // Double-tap Right Command stays unregistered and awaitingPermission until Accessibility permission is granted.
        global.configure(enabled:true,mode:.doubleTapRightCommand,shortcut:.defaultBinding)
        XCTAssertFalse(global.registered)
        XCTAssertTrue(global.awaitingPermission)
        XCTAssertEqual(global.activeMode,.doubleTapRightCommand)

        accessibilityGranted = true
        global.configure(enabled:true,mode:.doubleTapRightCommand,shortcut:.defaultBinding)
        XCTAssertTrue(global.registered)
        XCTAssertFalse(global.awaitingPermission)

        // Switching from active F4 lease to double-tap Right Command unregisters the stub hotkey and releases the F4 lease.
        global.configure(enabled:true,mode:.custom,shortcut:.defaultBinding)
        XCTAssertTrue(global.registered,"F4 custom hotkey should register with stubbed Carbon handler and fixture lease")
        XCTAssertFalse(global.awaitingPermission)
        XCTAssertEqual(registeredHotKeys,[.defaultBinding])
        XCTAssertEqual(unregisteredHotKeys,0)
        XCTAssertFalse(fixture.state.enabled)
        XCTAssertTrue(ShelfSystemHotKeyLease(directory:dir,control:fixture).pending)

        global.configure(enabled:true,mode:.doubleTapRightCommand,shortcut:.defaultBinding)
        XCTAssertTrue(global.registered)
        XCTAssertFalse(global.awaitingPermission)
        XCTAssertEqual(global.activeMode,.doubleTapRightCommand)
        XCTAssertEqual(unregisteredHotKeys,1)
        XCTAssertFalse(ShelfSystemHotKeyLease(directory:dir,control:fixture).pending)
        XCTAssertTrue(fixture.state.enabled)

        func doubleTap(at start: TimeInterval) {
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:start)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:start+0.05)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:start+0.12)
            XCTAssertEqual(triggers,0 + (start > 1 ? 1 : 0),"Must fire on second release, not press")
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:start+0.17)
        }

        // Open and close toggles on two clean double-taps.
        doubleTap(at:1.0)
        XCTAssertEqual(triggers,1)
        // Re-configuring with the same mode is idempotent and preserves registration/state.
        var changeCallbacks = 0
        global.changed = { changeCallbacks += 1 }
        global.configure(enabled:true,mode:.doubleTapRightCommand,shortcut:.defaultBinding)
        XCTAssertEqual(changeCallbacks,0)
        XCTAssertTrue(global.registered)

        doubleTap(at:2.0)
        XCTAssertEqual(triggers,2)
        triggers = 0

        // Reject Left Command (keyCode 55).
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:55,modifierFlags:.command,timestamp:10.0)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:55,modifierFlags:[],timestamp:10.05)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:55,modifierFlags:.command,timestamp:10.12)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:55,modifierFlags:[],timestamp:10.17)
        XCTAssertEqual(triggers,0)

        // Reject mixed Left+Right Command.
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:20.0)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:55,modifierFlags:.command,timestamp:20.05)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:20.10)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:20.15)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:20.20)
        XCTAssertEqual(triggers,0)

        // Reject other modifiers (shift, option, control, function).
        for extra: NSEvent.ModifierFlags in [.shift,.option,.control,.function] {
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[.command,extra],timestamp:30.0)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:30.05)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[.command,extra],timestamp:30.12)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:30.17)
        }
        XCTAssertEqual(triggers,0)

        // Reject intervening keyDown (Right Cmd + C).
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:40.0)
        global.handleDoubleTapInput(type:.keyDown,keyCode:8,modifierFlags:.command,timestamp:40.03)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:40.06)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:40.12)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:40.17)
        XCTAssertEqual(triggers,0)

        // Reject mouse clicks (Right Cmd + Click).
        for click: NSEvent.EventType in [.leftMouseDown,.rightMouseDown,.otherMouseDown] {
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:50.0)
            global.handleDoubleTapInput(type:click,keyCode:0,modifierFlags:.command,timestamp:50.03)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:50.06)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:50.12)
            global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:50.17)
        }
        XCTAssertEqual(triggers,0)

        // Reject long hold (> 0.35s).
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:60.0)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:60.50)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:60.55)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:60.60)
        XCTAssertEqual(triggers,0)

        // Reject expired inter-tap gap (> 0.40s).
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:70.0)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:70.05)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:70.55)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:70.60)
        XCTAssertEqual(triggers,0)
    }

}
