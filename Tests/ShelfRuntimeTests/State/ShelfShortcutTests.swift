import XCTest
import AppKit
import Carbon
import TaskbarCore
@testable import MacTaskbar

final class SystemHotKeyFixture: ShelfSystemHotKeyControlling {
    var state = ShelfSystemHotKeyState(keyCode: 118, modifiers: 0, enabled: true)
    var writes: [Bool] = []
    var allowSetEnabled = true

    func read() -> ShelfSystemHotKeyState? { state }

    func setEnabled(_ value: Bool) -> Bool {
        writes.append(value)
        guard allowSetEnabled else { return false }
        state = .init(keyCode: state.keyCode, modifiers: state.modifiers, enabled: value)
        return true
    }
}

@MainActor final class ShelfShortcutTests: XCTestCase {
    func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("shortcut-" + UUID().uuidString)
    }

    func testTakeoverPersistsBeforeDisablingAndRestoresOnQuitOrRestart() throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        let lease = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        defer { try? FileManager.default.removeItem(at: dir) }

        try lease.acquire(.defaultAppPanelCustom, allowed: true)
        XCTAssertTrue(lease.pending)
        XCTAssertTrue(lease.owned(by: getpid()))
        XCTAssertFalse(fixture.state.enabled)

        let successor = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        XCTAssertTrue(successor.release(expectedOwner: getpid() + 1))
        XCTAssertTrue(successor.pending)
        XCTAssertTrue(successor.release())
        XCTAssertTrue(fixture.state.enabled)
        XCTAssertFalse(successor.pending)
        XCTAssertEqual(fixture.writes, [false, true])
    }

    func testDoubleTapRightCommandStateMachine() throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        var accessibilityGranted = false
        var registeredHotKeys: [(UInt32, KeyCombo)] = []
        var unregisteredHotKeys = 0
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { accessibilityGranted },
            registerHotKey: { id, combo, _ in
                registeredHotKeys.append((id, combo))
                return (noErr, { unregisteredHotKeys += 1 })
            }
        )
        defer { global.stop() }
        var triggers: [GlobalShortcutTrigger] = []
        global.onTrigger = { triggers.append($0) }

        // Double-tap Right Command stays unregistered and awaitingPermission until Accessibility permission is granted.
        global.configure(settings: .defaults, stickiesEnabled: true)
        XCTAssertFalse(global.appPanelRegistered)
        XCTAssertTrue(global.awaitingPermission)
        XCTAssertEqual(global.requestedSettings.appPanelMode, .doubleTapRightCommand)

        accessibilityGranted = true
        global.configure(settings: .defaults, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered)
        XCTAssertFalse(global.awaitingPermission)

        // Acquiring F4 lease then switching to double-tap Right Command unregisters the stub hotkey and releases the F4 lease.
        var customSettings = ShortcutSettings(appPanelMode: .custom)
        customSettings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        global.configure(settings: customSettings, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered)
        XCTAssertFalse(global.awaitingPermission)
        XCTAssertEqual(registeredHotKeys.map(\.1), [.defaultAppPanelCustom])
        XCTAssertEqual(unregisteredHotKeys, 0)
        XCTAssertFalse(fixture.state.enabled)
        XCTAssertTrue(ShelfSystemHotKeyLease(directory: dir, control: fixture).pending)

        global.configure(settings: .defaults, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered)
        XCTAssertFalse(global.awaitingPermission)
        XCTAssertEqual(unregisteredHotKeys, 1)
        XCTAssertFalse(ShelfSystemHotKeyLease(directory: dir, control: fixture).pending)
        XCTAssertTrue(fixture.state.enabled)

        func doubleTap(at start: TimeInterval) {
            global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: start)
            global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: start + 0.05)
            global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: start + 0.12)
            global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: start + 0.17)
        }

        doubleTap(at: 1.0)
        XCTAssertEqual(triggers, [.action(.toggleAppPanel)])
        // Re-configuring with the same settings is idempotent.
        var changeCallbacks = 0
        global.changed = { changeCallbacks += 1 }
        global.configure(settings: .defaults, stickiesEnabled: true)
        XCTAssertEqual(changeCallbacks, 0)
        XCTAssertTrue(global.appPanelRegistered)

        doubleTap(at: 2.0)
        XCTAssertEqual(triggers.count, 2)
        triggers.removeAll()

        // Reject Left Command (keyCode 55).
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 55, modifierFlags: .command, timestamp: 10.0)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 55, modifierFlags: [], timestamp: 10.05)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 55, modifierFlags: .command, timestamp: 10.12)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 55, modifierFlags: [], timestamp: 10.17)
        XCTAssertTrue(triggers.isEmpty)

        // Reject intervening keyDown (Right Cmd + C).
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 40.0)
        global.handleDoubleTapInput(type: .keyDown, keyCode: 8, modifierFlags: .command, timestamp: 40.03)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 40.06)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 40.12)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 40.17)
        XCTAssertTrue(triggers.isEmpty)

        // Reject expired inter-tap gap (> 0.40s).
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 70.0)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 70.05)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 70.55)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 70.60)
        XCTAssertTrue(triggers.isEmpty)
    }

    func testMultiActionRegistrationPartialSlotFailureAndStickiesGate() {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        var registeredIDs: [UInt32] = []
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { id, _, _ in
                if id == TaskbarSlotModifier.hotKeyID(forSlot: 3) {
                    return (OSStatus(eventHotKeyExistsErr), nil)
                }
                registeredIDs.append(id)
                return (noErr, {})
            }
        )
        defer { global.stop() }

        var fired: [GlobalShortcutTrigger] = []
        global.onTrigger = { fired.append($0) }

        var settings = ShortcutSettings(appPanelMode: .off)
        settings.assign(KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S"), to: .toggleStickies)
        settings.assign(KeyCombo(keyCode: 45, modifiers: KeyCombo.controlBit, keyName: "N"), to: .newSticky)
        settings.assign(KeyCombo(keyCode: 4, modifiers: KeyCombo.optionBit, keyName: "H"), to: .toggleAutoHideTaskbar)
        settings.setTaskbarSlotModifier(.optionShift)

        // Stickies disabled: Stickies actions stay unregistered and unavailable, while Taskbar actions + slots register.
        global.configure(settings: settings, stickiesEnabled: false)
        XCTAssertEqual(global.state(for: .toggleStickies), .unavailable(L10n.tr("Stickies is turned off.")))
        XCTAssertEqual(global.state(for: .newSticky), .unavailable(L10n.tr("Stickies is turned off.")))
        XCTAssertTrue(global.state(for: .toggleAutoHideTaskbar).isRegistered)
        XCTAssertFalse(registeredIDs.contains(ShortcutAction.toggleStickies.hotKeyID))
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleAutoHideTaskbar.hotKeyID))
        // Slot 3 failed while slots 1,2,4..9 registered.
        XCTAssertEqual(global.registeredSlotNumbers, Set([1, 2, 4, 5, 6, 7, 8, 9]))
        XCTAssertEqual(global.taskbarSlotsState, .failed(L10n.fmt("Slots %@ are already in use by macOS or another app.", "3")))
        XCTAssertTrue(global.hasRegistrationFailure)

        // Dispatching pressed + repeat + release fires once per press.
        XCTAssertTrue(global.receiveHotKey(id: ShortcutAction.toggleAutoHideTaskbar.hotKeyID, kind: UInt32(kEventHotKeyPressed)))
        XCTAssertFalse(global.receiveHotKey(id: ShortcutAction.toggleAutoHideTaskbar.hotKeyID, kind: UInt32(kEventHotKeyPressed)))
        XCTAssertTrue(global.receiveHotKey(id: ShortcutAction.toggleAutoHideTaskbar.hotKeyID, kind: UInt32(kEventHotKeyReleased)))
        XCTAssertTrue(global.receiveHotKey(id: TaskbarSlotModifier.hotKeyID(forSlot: 2), kind: UInt32(kEventHotKeyPressed)))
        XCTAssertEqual(fired, [.action(.toggleAutoHideTaskbar), .taskbarSlot(2)])

        // Enabling Stickies registers Stickies hotkeys.
        registeredIDs.removeAll()
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(global.state(for: .toggleStickies).isRegistered)
        XCTAssertTrue(global.state(for: .newSticky).isRegistered)
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleStickies.hotKeyID))
    }

    func testSlotOverlayHoldDwellAndFastPressSuppression() async throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        defer { global.stop() }

        var overlayEvents: [Bool] = []
        global.onSlotOverlayChanged = { overlayEvents.append($0) }

        var settings = ShortcutSettings(appPanelMode: .off)
        settings.setTaskbarSlotModifier(.option)
        global.configure(settings: settings, stickiesEnabled: true)

        // Fast blind press before 200ms dwell cancels overlay timer without flashing.
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        XCTAssertTrue(global.receiveHotKey(id: TaskbarSlotModifier.hotKeyID(forSlot: 1), kind: UInt32(kEventHotKeyPressed)))
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertFalse(global.slotOverlayVisible)
        XCTAssertTrue(overlayEvents.isEmpty)

        // Release resets cancellation, then holding for >200ms shows overlay.
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: [])
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(global.slotOverlayVisible)
        XCTAssertEqual(overlayEvents, [true])

        // Pressing a slot while overlay is visible keeps overlay open for consecutive switches.
        XCTAssertTrue(global.receiveHotKey(id: TaskbarSlotModifier.hotKeyID(forSlot: 2), kind: UInt32(kEventHotKeyPressed)))
        XCTAssertTrue(global.slotOverlayVisible)

        // Releasing modifier hides overlay immediately.
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: [])
        XCTAssertFalse(global.slotOverlayVisible)
        XCTAssertEqual(overlayEvents, [true, false])
    }

    func testPausePreservesOwnedLeaseAndStopsCleanly() {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        var unregistered = 0
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in (noErr, { unregistered += 1 }) }
        )

        var settings = ShortcutSettings(appPanelMode: .custom)
        settings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered)
        XCTAssertEqual(fixture.writes, [false])

        global.pause()
        XCTAssertFalse(global.appPanelRegistered)
        XCTAssertEqual(global.summaryStatus, L10n.tr("Paused"))
        XCTAssertFalse(global.restorationRequired)
        XCTAssertEqual(unregistered, 1)
        XCTAssertEqual(fixture.writes, [false])
        XCTAssertTrue(ShelfSystemHotKeyLease(directory: dir, control: fixture).pending)

        fixture.allowSetEnabled = false
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered)
        XCTAssertFalse(fixture.state.enabled)
        XCTAssertEqual(fixture.writes, [false])
        fixture.allowSetEnabled = true

        global.pause()
        global.stop()
        XCTAssertEqual(global.summaryStatus, L10n.tr("Off"))
        XCTAssertFalse(global.restorationRequired)
        XCTAssertTrue(fixture.state.enabled)
        XCTAssertFalse(ShelfSystemHotKeyLease(directory: dir, control: fixture).pending)
    }

    func testCorruptOrUnreadableLeaseRemainsPendingAndBlocksReuse() throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lease = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        try Data("not-json".utf8).write(to: lease.url, options: .atomic)

        XCTAssertTrue(lease.pending)
        XCTAssertFalse(lease.owned(by: getpid()))
        XCTAssertFalse(lease.reusable(for: .defaultAppPanelCustom, owner: getpid()))
        XCTAssertFalse(lease.release())
    }

    func testControllerRecoveryGuardsWakeRetryAndActionExecution() {
        _ = NSApplication.shared
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        let suite = "app.mactaskbar.shortcut-controller-test.\(UUID())"
        var registerShouldSucceed = false
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in
                guard registerShouldSucceed else { return (OSStatus(eventHotKeyExistsErr), nil) }
                return (noErr, {})
            }
        )
        let controller = TaskbarController(stateDirectory: dir, e2e: false, settingsSuite: suite, globalShortcutService: global)
        defer {
            controller.stopOpeningInputs()
            controller.stopInventoryRefresh()
            controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        controller.settings.shelfGestureEnabled = false
        var customSettings = ShortcutSettings(appPanelMode: .custom)
        customSettings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        controller.settings.shortcutSettings = customSettings

        controller.recordShortcut(true)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
        XCTAssertFalse(controller.canRetryShortcuts)

        controller.recordShortcut(false)
        XCTAssertFalse(global.appPanelRegistered)
        XCTAssertTrue(controller.shortcutNeedsRecovery)
        XCTAssertTrue(controller.canRetryShortcuts)

        controller.suspendOpeningInputs(NSWorkspace.screensDidSleepNotification)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
        XCTAssertFalse(controller.canRetryShortcuts)

        controller.resumeOpeningInputs(NSWorkspace.screensDidSleepNotification)
        XCTAssertFalse(global.appPanelRegistered)
        XCTAssertTrue(controller.shortcutNeedsRecovery)

        controller.retryWakeOpeningInputsIfNeeded()
        XCTAssertFalse(global.appPanelRegistered)

        registerShouldSucceed = true
        controller.retryWakeOpeningInputsIfNeeded()
        XCTAssertTrue(global.appPanelRegistered)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
        XCTAssertFalse(controller.canRetryShortcuts)

        // Triggering global actions toggles settings directly.
        XCTAssertFalse(controller.settings.autoHideTaskbar)
        controller.handleGlobalShortcut(.action(.toggleAutoHideTaskbar))
        XCTAssertTrue(controller.settings.autoHideTaskbar)

        XCTAssertFalse(controller.settings.allSpaces)
        controller.handleGlobalShortcut(.action(.toggleDesktopScope))
        XCTAssertTrue(controller.settings.allSpaces)

        fixture.allowSetEnabled = false
        controller.settings.shortcutSettings = .disabled
        controller.retryShortcuts()
        XCTAssertTrue(global.restorationRequired)
        XCTAssertTrue(controller.shortcutNeedsRecovery)
        XCTAssertTrue(controller.canRetryShortcuts)

        fixture.allowSetEnabled = true
        controller.retryShortcuts()
        XCTAssertFalse(global.restorationRequired)
        XCTAssertFalse(controller.shortcutNeedsRecovery)

        controller.settings.shortcutSettings = customSettings
        controller.retryShortcuts()
        XCTAssertTrue(global.appPanelRegistered)
        fixture.allowSetEnabled = false
        controller.settings.shortcutSettings = .disabled
        controller.stopOpeningInputs()
        XCTAssertTrue(global.restorationRequired)
        XCTAssertFalse(controller.shortcutNeedsRecovery)
    }

    func testLeaseRollbackOnCarbonFailureAndAccessibilityRetryForSlotMonitor() {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        var accessibilityGranted = false
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { accessibilityGranted },
            registerHotKey: { id, _, _ in
                if id == ShortcutAction.toggleStickies.hotKeyID {
                    return (OSStatus(eventHotKeyExistsErr), nil)
                }
                return (noErr, {})
            }
        )
        defer { global.stop() }

        // Lease acquired for F4 on toggleStickies must roll back immediately when Carbon registration fails.
        var settings = ShortcutSettings(appPanelMode: .off)
        settings.assign(.defaultAppPanelCustom, to: .toggleStickies)
        settings.assign(KeyCombo(keyCode: 4, modifiers: KeyCombo.optionBit, keyName: "H"), to: .toggleAutoHideTaskbar)
        settings.setTaskbarSlotModifier(.option)
        global.configure(settings: settings, stickiesEnabled: true)

        XCTAssertTrue(global.state(for: .toggleStickies).isFailure)
        XCTAssertTrue(global.state(for: .toggleAutoHideTaskbar).isRegistered)
        XCTAssertTrue(fixture.state.enabled, "System Launchpad hotkey must be restored when Carbon registration fails")
        XCTAssertFalse(ShelfSystemHotKeyLease(directory: dir, control: fixture).pending)
        XCTAssertFalse(global.restorationRequired)
        XCTAssertTrue(global.needsPermissionRetry, "1-9 hold monitor still needs Accessibility permission")

        // Granting Accessibility clears needsPermissionRetry and installs the modifier-hold monitor.
        accessibilityGranted = true
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertFalse(global.needsPermissionRetry)
    }

    func testExternalLaunchpadPreservationAndInputResetGuards() async throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        defer { global.stop() }

        var triggers: [GlobalShortcutTrigger] = []
        global.onTrigger = { triggers.append($0) }

        var settings = ShortcutSettings(appPanelMode: .custom)
        settings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertFalse(fixture.state.enabled)

        // Simulate user re-enabling Launchpad externally in System Settings; unrelated reconfiguration must preserve it.
        fixture.state = ShelfSystemHotKeyState(keyCode: 118, modifiers: 0, enabled: true)
        settings.assign(KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S"), to: .toggleStickies)
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(fixture.state.enabled, "Reconfiguring unrelated shortcuts must not overwrite external Launchpad edits")

        // Explicit retry re-acquires the Launchpad lease when requested.
        global.configure(settings: settings, stickiesEnabled: true, forceLaunchpadTakeover: true)
        XCTAssertFalse(fixture.state.enabled)

        // Carbon hotkey pressed while Right Command is down cancels double-tap state, and ordinary typing without Option does not cancel later hold preview.
        var comboSettings = ShortcutSettings(appPanelMode: .doubleTapRightCommand)
        comboSettings.assign(KeyCombo(keyCode: 40, modifiers: KeyCombo.commandBit, keyName: "K"), to: .openSettings)
        comboSettings.setTaskbarSlotModifier(.option)
        global.configure(settings: comboSettings, stickiesEnabled: true)

        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 1.0)
        XCTAssertTrue(global.receiveHotKey(id: ShortcutAction.openSettings.hotKeyID, kind: UInt32(kEventHotKeyPressed)))
        _ = global.receiveHotKey(id: ShortcutAction.openSettings.hotKeyID, kind: UInt32(kEventHotKeyReleased))
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 1.05)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 1.12)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 1.17)
        XCTAssertEqual(triggers, [.action(.openSettings)], "Accepted Carbon hotkey must reset double-tap state")

        // Typing without Option held must not latch slotHoldCancelled for a subsequent Option hold.
        global.handleSlotHoldInput(type: .keyDown, modifierFlags: [])
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(global.slotOverlayVisible)
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: [])
    }

    func testLeaseRecoveryStaysArmedBeforeDisableAndOnFailedRollback() {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        var armedBeforeDisable = false
        var settings = ShortcutSettings(appPanelMode: .custom)
        settings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)

        // Wrap registration via a failing Carbon registrar that breaks subsequent rollback.
        let failing = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in
                fixture.allowSetEnabled = false
                return (OSStatus(eventHotKeyExistsErr), nil)
            }
        )
        defer { failing.stop() }
        failing.onWillAcquireSystemHotKeyLease = {
            armedBeforeDisable = fixture.state.enabled
        }
        failing.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(armedBeforeDisable, "Watchdog hook must fire before disabling Launchpad")
        XCTAssertTrue(failing.restorationRequired)
        XCTAssertTrue(failing.ownsSystemHotKeyLease, "Failed rollback must still keep watchdog ownership active")
        fixture.allowSetEnabled = true
    }

    func testDoubleTapRightCommandCancellationAndExpiryResetState() async throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        defer { global.stop() }

        var triggers: [GlobalShortcutTrigger] = []
        global.onTrigger = { triggers.append($0) }
        global.configure(settings: ShortcutSettings(appPanelMode: .doubleTapRightCommand), stickiesEnabled: true)

        // Cancelling after the first tap via keyDown/scrollWheel prevents the next tap from triggering open.
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 1.0)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 1.05)
        global.handleDoubleTapInput(type: .scrollWheel, keyCode: 0, modifierFlags: [], timestamp: 1.10)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 1.15)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 1.20)
        XCTAssertTrue(triggers.isEmpty)

        // Waiting beyond the scheduled expiry resets state even when synthetic timestamps stay within the gap.
        try await Task.sleep(for: .milliseconds(600))
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 1.35)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 1.40)
        XCTAssertTrue(triggers.isEmpty)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 1.55)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 1.60)
        XCTAssertEqual(triggers, [.action(.toggleAppPanel)])
    }

    func testAppPanelOnlyModeFiltersShortcutsCancelsSlotOverlayAndRestoresOnDisable() async throws {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        var accessibilityGranted = true
        var registeredIDs: [UInt32] = []
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { accessibilityGranted },
            registerHotKey: { id, _, _ in
                if id == TaskbarSlotModifier.hotKeyID(forSlot: 3) || id == ShortcutAction.toggleStickies.hotKeyID {
                    return (OSStatus(eventHotKeyExistsErr), nil)
                }
                registeredIDs.append(id)
                return (noErr, {})
            }
        )
        defer { global.stop() }

        var overlayEvents: [Bool] = []
        global.onSlotOverlayChanged = { overlayEvents.append($0) }

        var settings = ShortcutSettings(appPanelMode: .custom)
        settings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        settings.assign(KeyCombo(keyCode: 40, modifiers: KeyCombo.commandBit, keyName: "K"), to: .openSettings)
        settings.assign(KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S"), to: .toggleStickies)
        settings.assign(KeyCombo(keyCode: 45, modifiers: KeyCombo.controlBit, keyName: "N"), to: .newSticky)
        settings.assign(KeyCombo(keyCode: 3, modifiers: KeyCombo.controlBit, keyName: "F"), to: .newFloatingSticky)
        settings.assign(KeyCombo(keyCode: 123, modifiers: KeyCombo.optionBit, keyName: "←"), to: .previousTaskbarWindow)
        settings.assign(KeyCombo(keyCode: 124, modifiers: KeyCombo.optionBit, keyName: "→"), to: .nextTaskbarWindow)
        settings.assign(KeyCombo(keyCode: 4, modifiers: KeyCombo.optionBit, keyName: "H"), to: .toggleAutoHideTaskbar)
        settings.assign(KeyCombo(keyCode: 2, modifiers: KeyCombo.optionBit, keyName: "D"), to: .toggleDesktopScope)
        settings.setTaskbarSlotModifier(.option)

        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertTrue(global.hasRegistrationFailure)
        let fullFingerprint = global.statusFingerprint

        // Show slot overlay before switching to App Panel Only Mode to verify it is cancelled cleanly.
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(global.slotOverlayVisible)
        XCTAssertEqual(overlayEvents, [true])

        // Enable App Panel Only Mode with Accessibility revoked and stickies disabled.
        accessibilityGranted = false
        registeredIDs.removeAll()
        global.configure(settings: settings, stickiesEnabled: false, appPanelOnly: true)
        XCTAssertTrue(global.requestedAppPanelOnly)
        XCTAssertFalse(global.slotOverlayVisible)
        XCTAssertEqual(overlayEvents, [true, false])
        XCTAssertEqual(
            Set(registeredIDs),
            Set([ShortcutAction.toggleAppPanel.hotKeyID, ShortcutAction.openSettings.hotKeyID])
        )
        XCTAssertTrue(global.state(for: .toggleAppPanel).isRegistered)
        XCTAssertTrue(global.state(for: .openSettings).isRegistered)
        for action in ShortcutAction.taskbarActions + ShortcutAction.stickiesActions {
            XCTAssertEqual(global.state(for: action), .off, "Expected \(action) to stay off in App Panel Only Mode")
        }
        XCTAssertEqual(global.taskbarSlotsState, .off)
        XCTAssertTrue(global.registeredSlotNumbers.isEmpty)
        XCTAssertFalse(global.hasRegistrationFailure)
        XCTAssertFalse(global.awaitingPermission)
        XCTAssertFalse(global.needsPermissionRetry)
        XCTAssertEqual(global.summaryStatus, L10n.fmt("%lld active", 2))
        XCTAssertNotEqual(global.statusFingerprint, fullFingerprint)
        XCTAssertFalse(global.receiveHotKey(id: ShortcutAction.toggleAutoHideTaskbar.hotKeyID, kind: UInt32(kEventHotKeyPressed)))
        XCTAssertFalse(global.receiveHotKey(id: TaskbarSlotModifier.hotKeyID(forSlot: 1), kind: UInt32(kEventHotKeyPressed)))
        XCTAssertTrue(global.receiveHotKey(id: ShortcutAction.openSettings.hotKeyID, kind: UInt32(kEventHotKeyPressed)))

        // Holding the taskbar slot modifier while App Panel Only Mode is active must not reopen the slot overlay.
        global.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertFalse(global.slotOverlayVisible)
        XCTAssertEqual(overlayEvents, [true, false])

        // Pause and recording transitions keep disabled taskbar/stickies shortcuts off.
        global.pause()
        XCTAssertEqual(global.state(for: .toggleAppPanel), .paused)
        XCTAssertEqual(global.state(for: .openSettings), .paused)
        XCTAssertEqual(global.state(for: .toggleAutoHideTaskbar), .off)
        XCTAssertEqual(global.state(for: .toggleStickies), .off)
        XCTAssertEqual(global.taskbarSlotsState, .off)

        global.pauseForRecording()
        XCTAssertEqual(global.state(for: .toggleAppPanel), .recording)
        XCTAssertEqual(global.state(for: .openSettings), .recording)
        XCTAssertEqual(global.state(for: .toggleAutoHideTaskbar), .off)
        XCTAssertEqual(global.state(for: .toggleStickies), .off)
        XCTAssertEqual(global.taskbarSlotsState, .off)

        // Switching back to full mode re-registers taskbar, stickies, and 1-9 slot shortcuts cleanly.
        accessibilityGranted = true
        registeredIDs.removeAll()
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertFalse(global.requestedAppPanelOnly)
        XCTAssertTrue(global.state(for: .toggleAutoHideTaskbar).isRegistered)
        XCTAssertTrue(global.state(for: .newSticky).isRegistered)
        XCTAssertEqual(global.registeredSlotNumbers, Set([1, 2, 4, 5, 6, 7, 8, 9]))
        XCTAssertTrue(global.hasRegistrationFailure)
    }

    func testAppPanelOnlyModeSettingPersistenceAndChangeDeduplication() {
        let suite = "app.mactaskbar.app-panel-only-setting.\(UUID())"
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }

        var changes = 0
        settings.changed = { changes += 1 }

        XCTAssertFalse(settings.appPanelOnlyMode)
        settings.appPanelOnlyMode = false
        XCTAssertEqual(changes, 0)

        settings.appPanelOnlyMode = true
        XCTAssertTrue(settings.appPanelOnlyMode)
        XCTAssertEqual(changes, 1)

        settings.appPanelOnlyMode = true
        XCTAssertEqual(changes, 1)

        let reloaded = Settings(suite: suite)
        XCTAssertTrue(reloaded.appPanelOnlyMode)

        settings.appPanelOnlyMode = false
        XCTAssertFalse(settings.appPanelOnlyMode)
        XCTAssertFalse(reloaded.appPanelOnlyMode)
        XCTAssertEqual(changes, 2)
    }

    func testAppPanelOnlyPreservesExternalLaunchpadSupersessionForPausedBindings() {
        let dir = directory()
        let fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: true,
            control: fixture,
            permission: { true },
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        defer { global.stop() }

        var settings = ShortcutSettings(appPanelMode: .off)
        settings.assign(.defaultAppPanelCustom, to: .toggleAutoHideTaskbar)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertFalse(fixture.state.enabled)

        // Without external edits, pausing in App Panel Only releases Launchpad and Full Mode re-acquires it.
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: true)
        XCTAssertTrue(fixture.state.enabled)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertFalse(fixture.state.enabled)

        // External re-enable detected before pausing stays preserved across App Panel Only round-trip.
        fixture.state = ShelfSystemHotKeyState(keyCode: 118, modifiers: 0, enabled: true)
        settings.assign(KeyCombo(keyCode: 40, modifiers: KeyCombo.commandBit, keyName: "K"), to: .openSettings)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertTrue(fixture.state.enabled)

        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: true)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertTrue(fixture.state.enabled, "Returning from App Panel Only must not overwrite an externally re-enabled Launchpad shortcut")

        // Explicit retry re-acquires the Launchpad lease, and an external edit followed immediately by App Panel Only is also preserved.
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false, forceLaunchpadTakeover: true)
        XCTAssertFalse(fixture.state.enabled)

        fixture.state = ShelfSystemHotKeyState(keyCode: 118, modifiers: 0, enabled: true)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: true)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertTrue(fixture.state.enabled, "External Launchpad edit before entering App Panel Only must stay intact on Full Mode return")

        // Removing the binding clears the superseded state so reassigning later takes over normally.
        settings.assign(nil, to: .toggleAutoHideTaskbar)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: true)
        settings.assign(.defaultAppPanelCustom, to: .toggleAutoHideTaskbar)
        global.configure(settings: settings, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertFalse(fixture.state.enabled)
    }
}
