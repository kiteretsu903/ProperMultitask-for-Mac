import XCTest
import AppKit
import Carbon
import TaskbarCore
@testable import MacTaskbar

final class SystemHotKeyFixture: ShelfSystemHotKeyControlling {
    var state = ShelfSystemHotKeyState(keyCode:118,modifiers:0,enabled:true)
    var writes: [Bool] = []
    var allowSetEnabled = true
    func read() -> ShelfSystemHotKeyState? { state }
    func setEnabled(_ value: Bool) -> Bool {
        writes.append(value)
        guard allowSetEnabled else { return false }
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

    func testDoubleTapRightCommandStateMachine() throws {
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

        // Acquiring F4 lease then switching to double-tap Right Command unregisters the stub hotkey and releases the F4 lease.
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

        // Reject intervening keyDown (Right Cmd + C).
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:40.0)
        global.handleDoubleTapInput(type:.keyDown,keyCode:8,modifierFlags:.command,timestamp:40.03)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:40.06)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:40.12)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:40.17)
        XCTAssertEqual(triggers,0)

        // Reject expired inter-tap gap (> 0.40s).
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:70.0)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:70.05)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:.command,timestamp:70.55)
        global.handleDoubleTapInput(type:.flagsChanged,keyCode:54,modifierFlags:[],timestamp:70.60)
        XCTAssertEqual(triggers,0)
    }

    func testPausePreservesOwnedLeaseAndStopsCleanly() {
        let dir = directory(), fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at:dir) }
        var unregistered = 0
        let global = ShelfGlobalShortcut(
            directory:dir,
            allowSystemOverride:true,
            control:fixture,
            permission:{ true },
            registerHotKey:{ _, _ in (noErr, { unregistered += 1 }) }
        )
        global.configure(enabled:true,mode:.custom,shortcut:.defaultBinding)
        XCTAssertTrue(global.registered)
        XCTAssertEqual(fixture.writes,[false])

        global.pause()
        XCTAssertFalse(global.registered)
        XCTAssertEqual(global.status,"Paused")
        XCTAssertFalse(global.restorationRequired)
        XCTAssertEqual(unregistered,1)
        XCTAssertEqual(fixture.writes,[false])
        XCTAssertTrue(ShelfSystemHotKeyLease(directory:dir,control:fixture).pending)

        fixture.allowSetEnabled = false
        global.configure(enabled:true,mode:.custom,shortcut:.defaultBinding)
        XCTAssertTrue(global.registered)
        XCTAssertFalse(fixture.state.enabled)
        XCTAssertEqual(fixture.writes,[false])
        fixture.allowSetEnabled = true

        global.pause()
        global.stop()
        XCTAssertEqual(global.status,"Off")
        XCTAssertFalse(global.restorationRequired)
        XCTAssertTrue(fixture.state.enabled)
        XCTAssertFalse(ShelfSystemHotKeyLease(directory:dir,control:fixture).pending)
    }

    func testCorruptOrUnreadableLeaseRemainsPendingAndBlocksReuse() throws {
        let dir = directory(), fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at:dir) }
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let lease = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        try Data("not-json".utf8).write(to:lease.url,options:.atomic)

        XCTAssertTrue(lease.pending)
        XCTAssertFalse(lease.owned(by:getpid()))
        XCTAssertFalse(lease.reusable(for:.defaultBinding,owner:getpid()))
        XCTAssertFalse(lease.release())
    }

    func testControllerRecoveryGuardsAndWakeRetryOnUnlock() {
        _ = NSApplication.shared
        let dir = directory(), fixture = SystemHotKeyFixture()
        let suite = "app.mactaskbar.shortcut-controller-test.\(UUID())"
        var registerShouldSucceed = false
        let global = ShelfGlobalShortcut(
            directory:dir,
            allowSystemOverride:true,
            control:fixture,
            permission:{ true },
            registerHotKey:{ _, _ in
                guard registerShouldSucceed else { return (OSStatus(eventHotKeyExistsErr), nil) }
                return (noErr, {})
            }
        )
        let controller = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,globalShortcutService:global)
        defer {
            controller.stopOpeningInputs()
            controller.stopInventoryRefresh()
            controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        controller.settings.shelfGestureEnabled = false
        controller.settings.shelfShortcutEnabled = true
        controller.settings.shelfShortcutMode = .custom
        controller.settings.shelfShortcut = .defaultBinding

        controller.recordOpeningShortcut(true)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
        XCTAssertFalse(controller.canRetryOpeningShortcut)

        controller.recordOpeningShortcut(false)
        XCTAssertFalse(global.registered)
        XCTAssertTrue(controller.shortcutNeedsRecovery)
        XCTAssertTrue(controller.canRetryOpeningShortcut)

        controller.suspendOpeningInputs(NSWorkspace.screensDidSleepNotification)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
        XCTAssertFalse(controller.canRetryOpeningShortcut)

        controller.resumeOpeningInputs(NSWorkspace.screensDidSleepNotification)
        XCTAssertFalse(global.registered)
        XCTAssertTrue(controller.shortcutNeedsRecovery)

        controller.retryWakeOpeningInputsIfNeeded()
        XCTAssertFalse(global.registered)

        registerShouldSucceed = true
        controller.retryWakeOpeningInputsIfNeeded()
        XCTAssertTrue(global.registered)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
        XCTAssertFalse(controller.canRetryOpeningShortcut)

        fixture.allowSetEnabled = false
        controller.settings.shelfShortcutEnabled = false
        controller.retryOpeningShortcut()
        XCTAssertTrue(global.restorationRequired)
        XCTAssertTrue(controller.shortcutNeedsRecovery)
        XCTAssertTrue(controller.canRetryOpeningShortcut)

        fixture.allowSetEnabled = true
        controller.retryOpeningShortcut()
        XCTAssertFalse(global.restorationRequired)
        XCTAssertFalse(controller.shortcutNeedsRecovery)

        controller.settings.shelfShortcutEnabled = true
        controller.retryOpeningShortcut()
        XCTAssertTrue(global.registered)
        fixture.allowSetEnabled = false
        controller.settings.shelfShortcutEnabled = false
        controller.stopOpeningInputs()
        XCTAssertTrue(global.restorationRequired)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
    }

}
