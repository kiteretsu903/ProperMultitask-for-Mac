import AppKit
import Carbon
import Foundation
import SwiftUI
import TaskbarCore
import XCTest
@testable import ProperMultitask

@MainActor
final class ShortcutsAndModeRuntimeTests: XCTestCase {
    func testTrackpadSetupChoices() {
        XCTAssertNil(ShelfGestureSystemSettings().availableSwipeFingers)
        for (occupied, expected) in [([], 4), ([3], 4), ([4], 3), ([3,4], nil)] as [([Int], Int?)] {
            XCTAssertEqual(ShelfGestureSystemSettings(occupiedSwipeFingers: Set(occupied), hasTrackpad: true).availableSwipeFingers, expected)
        }
        for version in ["2.0.6", "2.0", "", "2.invalid"] {
            XCTAssertFalse(RectangleCompatibility.supportsLayoutHelper(version: version))
        }
        for version in ["2.0.7", "2.0.10", "2.1", "3.0"] {
            XCTAssertTrue(RectangleCompatibility.supportsLayoutHelper(version: version))
        }
    }

    func testLanguageOverrideAndReturnToSystem() {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = Settings(suite: suite)
        XCTAssertNil(settings.language)
        settings.language = "ja"
        XCTAssertEqual(Settings(suite: suite).language, "ja")
        settings.defaults.set(["zh-Hant-HK"], forKey: "AppleLanguages")
        XCTAssertEqual(settings.language?.lowercased(), "zh-hant")
        settings.language = nil
        XCTAssertNil(settings.defaults.persistentDomain(forName: suite)?["AppleLanguages"])
    }

    func testFirstRunPreferencesAndExplicitOverrides() {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = Settings(suite: suite)
        XCTAssertEqual(settings.theme, "black")
        XCTAssertEqual(settings.shelfAppearance, .dark)
        XCTAssertTrue(settings.taskbarEnabled)
        XCTAssertTrue(settings.appPanelEnabled)
        XCTAssertTrue(settings.windowSwitcherEnabled)
        XCTAssertTrue(settings.windowGesturesEnabled)
        XCTAssertTrue(settings.windowGestureSettings.enabled)
        XCTAssertFalse(settings.onboardingComplete)
        settings.theme = "system"
        settings.shelfAppearance = .system
        var customGestures = settings.windowGestureSettings
        customGestures.fingers = 3
        customGestures.up = .center
        settings.windowGestureSettings = customGestures
        settings.taskbarEnabled = false
        settings.appPanelEnabled = false
        settings.windowSwitcherEnabled = false
        settings.windowGesturesEnabled = false
        XCTAssertFalse(settings.windowGestureSettings.enabled)
        XCTAssertEqual(settings.windowGestureSettings.fingers, 3)
        XCTAssertEqual(settings.windowGestureSettings.up, .center)
        settings.resumePermissions = true
        settings.requestedPreviews = true
        let resumed = Settings(suite: suite)
        XCTAssertTrue(resumed.resumePermissions)
        XCTAssertTrue(resumed.requestedPreviews)
        XCTAssertFalse(resumed.onboardingComplete)
        resumed.resumePermissions = false
        resumed.onboardingComplete = true

        let reopened = Settings(suite: suite)
        XCTAssertEqual(reopened.theme, "system")
        XCTAssertEqual(reopened.shelfAppearance, .system)
        XCTAssertFalse(reopened.taskbarEnabled)
        XCTAssertFalse(reopened.appPanelEnabled)
        XCTAssertFalse(reopened.windowSwitcherEnabled)
        XCTAssertFalse(reopened.windowGesturesEnabled)
        XCTAssertFalse(reopened.windowGestureSettings.enabled)
        reopened.windowGesturesEnabled = true
        XCTAssertTrue(reopened.windowGestureSettings.enabled)
        XCTAssertEqual(reopened.windowGestureSettings.fingers, 3)
        XCTAssertEqual(reopened.windowGestureSettings.up, .center)
        XCTAssertTrue(reopened.onboardingComplete)
        XCTAssertFalse(reopened.resumePermissions)
        XCTAssertTrue(reopened.requestedPreviews)
    }

    private final class StubHotKeyControl: ShelfSystemHotKeyControlling {
        var state: ShelfSystemHotKeyState
        var writes: [Bool] = []
        var allowSetEnabled = true
        init(enabled: Bool = true) { state = ShelfSystemHotKeyState(keyCode: 118, modifiers: 0, enabled: enabled) }
        func read() -> ShelfSystemHotKeyState? { state }
        func setEnabled(_ value: Bool) -> Bool {
            writes.append(value)
            guard allowSetEnabled else { return false }
            state = .init(keyCode: state.keyCode, modifiers: state.modifiers, enabled: value)
            return true
        }
    }

    private func tempDir(_ prefix: String = "shortcut-rt-") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
    }

    func testLeaseTakeoverRestoreCorruptProtectionPauseAndCarbonRollback() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Acquire persists before disabling; wrong owner does not release; owner release restores.
        let fixture = StubHotKeyControl(enabled: true), lease = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        try lease.acquire(.defaultAppPanelCustom, allowed: true)
        XCTAssertTrue(lease.pending && lease.owned(by: getpid()) && !fixture.state.enabled)
        let successor = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        XCTAssertTrue(successor.release(expectedOwner: getpid() + 1) && successor.pending)
        XCTAssertTrue(successor.release() && !successor.pending && fixture.state.enabled)
        XCTAssertEqual(fixture.writes, [false, true])

        // 2. Corrupt lease file remains pending and blocks ownership, reuse, and release.
        let corruptDir = tempDir("corrupt-lease-"); defer { try? FileManager.default.removeItem(at: corruptDir) }
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        let corruptLease = ShelfSystemHotKeyLease(directory: corruptDir, control: fixture)
        try Data("not-json".utf8).write(to: corruptLease.url, options: .atomic)
        XCTAssertTrue(corruptLease.pending && !corruptLease.owned(by: getpid()))
        XCTAssertFalse(corruptLease.reusable(for: .defaultAppPanelCustom, owner: getpid()) || corruptLease.release())

        // 3. Pause preserves owned lease; resume reuses without re-disabling; stop restores.
        let pauseFixture = StubHotKeyControl(enabled: true); var unregistered = 0
        let global = GlobalShortcutManager(directory: dir, allowSystemOverride: true, control: pauseFixture, permission: { true },
                                           registerHotKey: { _, _, _ in (noErr, { unregistered += 1 }) })
        var settings = ShortcutSettings(appPanelMode: .custom); settings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered && !pauseFixture.state.enabled)
        global.pause()
        XCTAssertTrue(!global.appPanelRegistered && global.summaryStatus == L10n.tr("Paused") && unregistered == 1)
        XCTAssertTrue(ShelfSystemHotKeyLease(directory: dir, control: pauseFixture).pending)
        pauseFixture.allowSetEnabled = false; global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered)
        pauseFixture.allowSetEnabled = true; global.stop()
        XCTAssertTrue(pauseFixture.state.enabled && !ShelfSystemHotKeyLease(directory: dir, control: pauseFixture).pending)

        // 4. Failed Carbon registration rolls back F4 lease immediately.
        let rollbackFixture = StubHotKeyControl(enabled: true); var axGranted = false
        let failing = GlobalShortcutManager(directory: dir, allowSystemOverride: true, control: rollbackFixture, permission: { axGranted },
                                            registerHotKey: { id, _, _ in id == ShortcutAction.toggleStickies.hotKeyID ? (OSStatus(eventHotKeyExistsErr), nil) : (noErr, {}) })
        defer { failing.stop() }
        var failSettings = ShortcutSettings(appPanelMode: .off)
        failSettings.assign(.defaultAppPanelCustom, to: .toggleStickies); failSettings.setTaskbarSlotModifier(.option)
        failing.configure(settings: failSettings, stickiesEnabled: true)
        XCTAssertTrue(failing.state(for: .toggleStickies).isFailure && rollbackFixture.state.enabled && failing.needsPermissionRetry)
        XCTAssertFalse(ShelfSystemHotKeyLease(directory: dir, control: rollbackFixture).pending)
        axGranted = true; failing.configure(settings: failSettings, stickiesEnabled: true)
        XCTAssertFalse(failing.needsPermissionRetry)
    }

    func testLayoutChangeAfterLaunchpadReassignment() throws {
        let us = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.US"))
        let german = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.German"))
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let system = StubHotKeyControl()
        let manager = GlobalShortcutManager(
            directory: dir, allowSystemOverride: true, control: system, permission: { true },
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        defer { manager.stop() }
        let germanY = KeyCombo(keyCode: 6, modifiers: KeyCombo.commandBit, keyName: "Y")
        // The old Launchpad key either becomes reserved (US Y → German Z) or stays usable (F4).
        for old in [KeyCombo(keyCode: 16, modifiers: KeyCombo.commandBit, keyName: "Y"), .defaultAppPanelCustom] {
            system.state = .init(keyCode: old.keyCode, modifiers: old.modifiers, enabled: true)
            var settings = ShortcutSettings(appPanelMode: .custom)
            settings.assign(germanY, to: .toggleAppPanel)
            settings.assign(old, to: .openSettings)
            manager.updateKeyboardLayout(us)
            manager.configure(settings: settings, stickiesEnabled: true)
            XCTAssertTrue(manager.appPanelState.isLayoutConflict)
            XCTAssertTrue(manager.ownsSystemHotKeyLease && !system.state.enabled)

            let reassigned = ShelfSystemHotKeyState(keyCode: germanY.keyCode, modifiers: germanY.modifiers, enabled: false)
            system.state = reassigned
            manager.updateKeyboardLayout(german)
            XCTAssertTrue(manager.appPanelRegistered, manager.appPanelState.message)
            XCTAssertEqual(manager.state(for: .openSettings).isRegistered, old == .defaultAppPanelCustom)
            XCTAssertFalse(manager.ownsSystemHotKeyLease || manager.restorationRequired)
            manager.stop()
            XCTAssertEqual(system.state, reassigned)
        }
    }

    func testDoubleTapRightCommandStateMachine() throws {
        let dir = tempDir("dtap-rt-")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = StubHotKeyControl(enabled: true)
        var axGranted = false, unregistered = 0
        let global = GlobalShortcutManager(
            directory: dir, allowSystemOverride: true, control: fixture, permission: { axGranted },
            registerHotKey: { _, _, _ in (noErr, { unregistered += 1 }) }
        )
        defer { global.stop() }
        var triggers: [GlobalShortcutTrigger] = []
        global.onTrigger = { triggers.append($0) }

        global.configure(settings: .defaults, stickiesEnabled: true)
        XCTAssertFalse(global.appPanelRegistered); XCTAssertTrue(global.awaitingPermission)

        axGranted = true
        var custom = ShortcutSettings(appPanelMode: .custom)
        custom.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        global.configure(settings: custom, stickiesEnabled: true)
        XCTAssertFalse(fixture.state.enabled)

        // Switching back to double-tap Right Command unregisters F4 and restores Launchpad.
        global.configure(settings: .defaults, stickiesEnabled: true)
        XCTAssertTrue(global.appPanelRegistered && !global.awaitingPermission && fixture.state.enabled)
        XCTAssertEqual(unregistered, 1)

        func tap(_ code: UInt16, at t: TimeInterval) {
            global.handleDoubleTapInput(type: .flagsChanged, keyCode: code, modifierFlags: .command, timestamp: t)
            global.handleDoubleTapInput(type: .flagsChanged, keyCode: code, modifierFlags: [], timestamp: t + 0.05)
        }
        tap(54, at: 1.0); tap(54, at: 1.12)
        XCTAssertEqual(triggers, [.action(.toggleAppPanel)])
        triggers.removeAll()

        // Reject Left Command (55), intervening keyDown, scrollWheel, and expired gap (>0.40s).
        tap(55, at: 5.0); tap(55, at: 5.12)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: .command, timestamp: 10.0)
        global.handleDoubleTapInput(type: .keyDown, keyCode: 8, modifierFlags: .command, timestamp: 10.03)
        global.handleDoubleTapInput(type: .flagsChanged, keyCode: 54, modifierFlags: [], timestamp: 10.06)
        tap(54, at: 10.12)
        tap(54, at: 20.0)
        global.handleDoubleTapInput(type: .scrollWheel, keyCode: 0, modifierFlags: [], timestamp: 20.08)
        tap(54, at: 20.14)
        tap(54, at: 30.0); tap(54, at: 30.55)
        XCTAssertTrue(triggers.isEmpty)

        let us = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.US"))
        let german = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.German"))
        var settings = ShortcutSettings.defaults
        let cmdY = KeyCombo(keyCode: 16, modifiers: KeyCombo.commandBit, keyName: "Y")
        settings.assign(cmdY, to: .openSettings)
        fixture.state = .init(keyCode: cmdY.keyCode, modifiers: cmdY.modifiers, enabled: true)
        global.updateKeyboardLayout(us)
        global.configure(settings: settings, stickiesEnabled: true)
        XCTAssertFalse(fixture.state.enabled)
        tap(54, at: 40)
        global.updateKeyboardLayout(german)
        tap(54, at: 40.12)
        XCTAssertEqual(triggers, [.action(.toggleAppPanel)])
        XCTAssertTrue(fixture.state.enabled)
        global.updateKeyboardLayout(us)
        XCTAssertFalse(fixture.state.enabled)
    }

    func testIndependentModuleShortcutFilteringCombinationsAndReconciliation() async throws {
        _ = NSApplication.shared
        let dir = tempDir("modules-rt-")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. GlobalShortcutManager filters Taskbar and App Panel independently, releases F4 lease, and keeps Open Settings.
        let fixture = StubHotKeyControl(enabled: true)
        var axGranted = true
        let manager = GlobalShortcutManager(
            directory: dir, allowSystemOverride: true, control: fixture, permission: { axGranted },
            registerHotKey: { id, _, _ in
                id == TaskbarSlotModifier.hotKeyID(forSlot: 3) ? (OSStatus(eventHotKeyExistsErr), nil) : (noErr, {})
            }
        )
        defer { manager.stop() }
        var overlayEvents: [Bool] = []
        manager.onSlotOverlayChanged = { overlayEvents.append($0) }

        var sc = ShortcutSettings(appPanelMode: .custom)
        sc.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        sc.assign(KeyCombo(keyCode: 40, modifiers: KeyCombo.commandBit, keyName: "K"), to: .openSettings)
        sc.assign(KeyCombo(keyCode: 4, modifiers: KeyCombo.optionBit, keyName: "H"), to: .toggleAutoHideTaskbar)
        sc.assign(KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S"), to: .toggleStickies)
        sc.setTaskbarSlotModifier(.option)

        manager.configure(settings: sc, taskbarEnabled: true, appPanelEnabled: true, stickiesEnabled: true)
        XCTAssertTrue(manager.hasRegistrationFailure && !fixture.state.enabled)
        manager.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertTrue(manager.slotOverlayVisible)

        // Taskbar OFF, App Panel ON: cancels slot overlay, unregisters taskbar/stickies, keeps App Panel + Open Settings.
        axGranted = false
        manager.configure(settings: sc, taskbarEnabled: false, appPanelEnabled: true, stickiesEnabled: false)
        XCTAssertTrue(!manager.requestedTaskbarEnabled && manager.requestedAppPanelEnabled)
        XCTAssertFalse(manager.slotOverlayVisible || manager.hasRegistrationFailure)
        XCTAssertEqual(overlayEvents, [true, false])
        XCTAssertTrue(manager.state(for: .toggleAppPanel).isRegistered && manager.state(for: .openSettings).isRegistered)
        XCTAssertEqual(manager.state(for: .toggleAutoHideTaskbar), .off)
        XCTAssertEqual(manager.state(for: .toggleStickies), .off)
        XCTAssertEqual(manager.taskbarSlotsState, .off)
        XCTAssertTrue(manager.registeredSlotNumbers.isEmpty)

        // Taskbar OFF, App Panel OFF: unregisters App Panel, restores F4 Launchpad hotkey, keeps Open Settings.
        manager.configure(settings: sc, taskbarEnabled: false, appPanelEnabled: false, stickiesEnabled: false)
        XCTAssertTrue(fixture.state.enabled)
        XCTAssertEqual(manager.state(for: .toggleAppPanel), .off)
        XCTAssertTrue(manager.state(for: .openSettings).isRegistered)
        XCTAssertFalse(manager.awaitingPermission)

        // Double-tap Right Command stays off and does not await permission when App Panel is disabled.
        var doubleTap = sc
        doubleTap.appPanelMode = .doubleTapRightCommand
        manager.configure(settings: doubleTap, taskbarEnabled: false, appPanelEnabled: false, stickiesEnabled: false)
        XCTAssertEqual(manager.state(for: .toggleAppPanel), .off)
        XCTAssertFalse(manager.awaitingPermission)

        // Re-enabling Taskbar + App Panel restores preserved bindings.
        axGranted = true
        manager.configure(settings: sc, taskbarEnabled: true, appPanelEnabled: true, stickiesEnabled: true)
        XCTAssertTrue(manager.state(for: .toggleAppPanel).isRegistered && !fixture.state.enabled)
        XCTAssertTrue(manager.state(for: .toggleAutoHideTaskbar).isRegistered && manager.state(for: .toggleStickies).isRegistered)
        XCTAssertEqual(manager.registeredSlotNumbers, Set([1, 2, 4, 5, 6, 7, 8, 9]))

        // 1b. Layout changes block protected system Command shortcuts without hijacking or mutating user settings,
        // refresh visible labels dynamically, respect disabled modules, and recover automatically when switching back.
        let us = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.US"))
        let french = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.French"))
        let german = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.German"))
        var registeredIDs = Set<UInt32>()
        var registrationCount = 0
        let layoutManager = GlobalShortcutManager(
            directory: dir, allowSystemOverride: false, control: StubHotKeyControl(enabled: false), permission: { true },
            registerHotKey: { id, _, _ in
                registrationCount += 1
                registeredIDs.insert(id)
                return (noErr, { registeredIDs.remove(id) })
            }
        )
        defer { layoutManager.stop() }
        var layoutSettings = ShortcutSettings(appPanelMode: .custom)
        let cmdY = KeyCombo(keyCode: 16, modifiers: KeyCombo.commandBit, keyName: "Y")
        let optA = KeyCombo(keyCode: 0, modifiers: KeyCombo.optionBit, keyName: "A")
        layoutSettings.assign(cmdY, to: .toggleAppPanel)
        layoutSettings.assign(optA, to: .openSettings)
        layoutSettings.setTaskbarSlotModifier(.option)
        layoutManager.updateKeyboardLayout(us)
        layoutManager.configure(settings: layoutSettings, taskbarEnabled: true, appPanelEnabled: true, stickiesEnabled: true)
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleAppPanel.hotKeyID))
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.openSettings.hotKeyID))
        XCTAssertEqual(layoutManager.state(for: .toggleAppPanel), .ready(L10n.fmt("Ready (%@)", "⌘Y")))
        XCTAssertEqual(layoutManager.state(for: .openSettings), .ready(L10n.fmt("Ready (%@)", "⌥A")))
        XCTAssertEqual(layoutManager.registeredSlotNumbers.count, 9)

        let initialRegistrations = registrationCount
        layoutManager.updateKeyboardLayout(french)
        XCTAssertEqual(registrationCount, initialRegistrations)
        XCTAssertEqual(layoutManager.state(for: .openSettings), .ready(L10n.fmt("Ready (%@)", "⌥Q")))

        let settingsID = ShortcutAction.openSettings.hotKeyID
        XCTAssertTrue(layoutManager.receiveHotKey(id: settingsID, kind: UInt32(kEventHotKeyPressed)))
        layoutManager.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertTrue(layoutManager.slotOverlayVisible)

        // Switching to German QWERTZ makes keyCode 16 + Cmd = Cmd+Z (reserved): must NOT register/hijack,
        // must report layoutConflict (not registration failure), and must keep settings intact.
        layoutManager.updateKeyboardLayout(german)
        XCTAssertFalse(registeredIDs.contains(ShortcutAction.toggleAppPanel.hotKeyID))
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.openSettings.hotKeyID))
        XCTAssertTrue(layoutManager.state(for: .toggleAppPanel).isLayoutConflict)
        XCTAssertFalse(layoutManager.hasRegistrationFailure)
        XCTAssertEqual(layoutManager.requestedSettings.bindings[.toggleAppPanel], cmdY)

        XCTAssertEqual(registrationCount, initialRegistrations)
        XCTAssertFalse(layoutManager.receiveHotKey(id: settingsID, kind: UInt32(kEventHotKeyPressed)))
        XCTAssertTrue(layoutManager.receiveHotKey(id: settingsID, kind: UInt32(kEventHotKeyReleased)))
        XCTAssertTrue(layoutManager.slotOverlayVisible)
        layoutManager.updateKeyboardLayout(us)
        XCTAssertEqual(registrationCount, initialRegistrations + 1)
        XCTAssertTrue(layoutManager.slotOverlayVisible)
        layoutManager.updateKeyboardLayout(german)

        // Disabling App Panel while on German suppresses the layoutConflict for that disabled module.
        layoutManager.configure(settings: layoutSettings, taskbarEnabled: true, appPanelEnabled: false, stickiesEnabled: true)
        XCTAssertEqual(layoutManager.state(for: .toggleAppPanel), .off)
        XCTAssertFalse(layoutManager.hasLayoutConflict)

        // Re-enabling App Panel and switching to French AZERTY re-registers Cmd+Y and displays keyCode 0 + Option as ⌥Q.
        layoutManager.configure(settings: layoutSettings, taskbarEnabled: true, appPanelEnabled: true, stickiesEnabled: true)
        layoutManager.updateKeyboardLayout(french)
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleAppPanel.hotKeyID))
        XCTAssertEqual(layoutManager.state(for: .toggleAppPanel), .ready(L10n.fmt("Ready (%@)", "⌘Y")))
        XCTAssertEqual(layoutManager.state(for: .openSettings), .ready(L10n.fmt("Ready (%@)", "⌥Q")))
        XCTAssertEqual(layoutManager.requestedSettings.bindings[.openSettings]?.keyName, "A")
        XCTAssertEqual(layoutManager.registeredSlotNumbers.count, 9)

        // 2. TaskbarController across all 16 module combinations, live toggling, shared inventory/snapshots, and UI release.
        let suite = "app.propermultitask.test.modules.\(UUID().uuidString)"
        let ctrlDir = tempDir("ctrl-rt-")
        let ctrlShortcut = GlobalShortcutManager(directory: ctrlDir, allowSystemOverride: false,
                                                 control: StubHotKeyControl(enabled: false), permission: { true },
                                                 registerHotKey: { _, _, _ in (noErr, {}) })
        var spaceID: UInt64 = 101
        let controller = TaskbarController(
            stateDirectory: ctrlDir, settingsSuite: suite,
            readActiveSpaces: { Dictionary(uniqueKeysWithValues: DisplayState.read().map { ($0.uuid, ActiveSpace(id: spaceID, kind: .desktop)) }) },
            snapshotService: SnapshotService(permission: { false }),
            globalShortcutService: ctrlShortcut
        )
        defer {
            controller.shelf.dismiss(.hostShutdown)
            controller.stopOpeningInputs(); controller.stopInventoryRefresh(); controller.workArea.stop()
            controller.panels.values.forEach { $0.stopPresentation() }; controller.panels.removeAll()
            controller.desktopPanelCache.removeAll()
            controller.settingsWindow?.window.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: ctrlDir)
        }
        controller.service.onlyPID = -1
        controller.settings.shelfGestureEnabled = false
        var wg = controller.settings.windowGestureSettings
        wg.fingers = 3
        wg.up = .center
        controller.settings.windowGestureSettings = wg
        controller.settings.shelfNotificationBadges = false
        controller.settings.shortcutSettings = sc
        controller.settings.unifyExclusions = true
        controller.settings.pinnedTaskbarApps = ["com.example.kept", "com.example.hidden"]
        controller.start(launchedAtLogin: true)

        let model = SettingsPanelModel(settings: controller.settings, controller: controller)
        XCTAssertEqual(SettingsSidebarSection.allCases.map(\.pages), [
            [.general],
            [.taskbar, .launchpad, .switcher, .gestures],
            [.windows, .previews, .runningApps, .stickies, .clipboard],
            [.shortcuts, .exclusions, .advanced, .about],
        ])
        XCTAssertNil(SettingsSidebarSection.general.title)
        XCTAssertTrue(controller.accessibilityRequired && controller.timer != nil)

        let sampleWin = TrackedWindow(
            identity: .init(pid: 42, launched: 1, windowID: 501),
            appName: "Fixture", bundleID: "com.example.fixture", title: "Doc",
            frame: CGRect(x: 80, y: 80, width: 500, height: 320), spaces: [spaceID],
            minimized: false, appHidden: false, focused: true
        )
        let sampleScan = WindowScan(
            windows: [sampleWin], successfulPIDs: [42], runningPIDs: [42],
            activeSpaces: [:], confirmedClosed: [], serverWindowIDs: [501],
            fullscreenSurfaces: [], frontPID: 42, presentingPID: 42
        )

        // Verify all 16 combinations of (taskbar, appPanel, windowSwitcher, windowGestures).
        for mask in 0..<16 {
            let t = (mask & 1) != 0
            let a = (mask & 2) != 0
            let s = (mask & 4) != 0
            let g = (mask & 8) != 0
            controller.settings.taskbarEnabled = t
            controller.settings.appPanelEnabled = a
            controller.settings.windowSwitcherEnabled = s
            controller.settings.windowGesturesEnabled = g
            model.refresh()

            let sharedInventory = t || s
            XCTAssertEqual(controller.sharedWindowInventoryActive, sharedInventory, "mask=\(mask)")
            XCTAssertEqual(controller.panels.isEmpty, !t, "mask=\(mask)")
            XCTAssertEqual(controller.timer != nil, sharedInventory, "mask=\(mask)")
            XCTAssertEqual(controller.shelf.centeredPresentation, !t, "mask=\(mask)")
            XCTAssertEqual(controller.shelf.allowTaskbarPinning, t, "mask=\(mask)")
            if !a {
                XCTAssertNil(controller.shelf.panel, "App Panel UI must be released when disabled (mask=\(mask))")
                XCTAssertNotEqual(controller.shelf.intent.lifecycle, .running, "mask=\(mask)")
            }
            if t {
                for bar in controller.panels.values {
                    XCTAssertEqual(bar.shelfButton.isHidden, !a, "mask=\(mask)")
                }
            }
            XCTAssertEqual(controller.settings.windowGestureSettings.enabled, g, "mask=\(mask)")
            XCTAssertEqual(controller.settings.windowGestureSettings.fingers, 3, "mask=\(mask)")
            XCTAssertEqual(controller.settings.windowGestureSettings.up, .center, "mask=\(mask)")
            if !g {
                XCTAssertFalse(controller.windowGesture.registered, "mask=\(mask)")
                XCTAssertEqual(controller.windowGesture.status, L10n.tr("Off"), "mask=\(mask)")
                XCTAssertEqual(model.windowGestureFeedback, .none, "mask=\(mask)")
                XCTAssertFalse(model.sidebarWarning(for: .gestures), "mask=\(mask)")
            }
            XCTAssertEqual(controller.accessibilityRequired, t || s || g, "mask=\(mask)")
            XCTAssertEqual(controller.screenRecordingRequired, sharedInventory, "mask=\(mask)")
            XCTAssertEqual(controller.snapshots.maximumCacheBytes > 0, sharedInventory, "mask=\(mask)")
            XCTAssertEqual(controller.snapshots.stageManagerProtection, sharedInventory && controller.settings.previewStageManagerProtection, "mask=\(mask)")
            XCTAssertEqual(controller.setupHealthSummary.active.contains(.screenRecording), sharedInventory, "mask=\(mask)")
            XCTAssertEqual(controller.acceptScan(sampleScan, spaceRevision: controller.spaceRevision), sharedInventory, "mask=\(mask)")
            if sharedInventory {
                XCTAssertEqual(controller.windows.map(\.identity), [sampleWin.identity], "mask=\(mask)")
            } else {
                XCTAssertTrue(controller.windows.isEmpty, "mask=\(mask)")
            }

            let menuTitles = controller.statusMenu().items.map(\.title)
            XCTAssertTrue(menuTitles.contains(L10n.tr("Settings…")), "mask=\(mask)")
            XCTAssertTrue(menuTitles.contains(L10n.tr("Quit ProperMultitask")), "mask=\(mask)")
            XCTAssertEqual(menuTitles.contains(L10n.tr("Taskbar Style")), t, "mask=\(mask)")
            XCTAssertEqual(menuTitles.contains(L10n.tr("Open App Panel")), !t && a, "mask=\(mask)")

            XCTAssertEqual(model.sidebarShowsOffBadge(for: .taskbar), !t, "mask=\(mask)")
            XCTAssertEqual(model.sidebarShowsOffBadge(for: .launchpad), !a, "mask=\(mask)")
            XCTAssertEqual(model.sidebarShowsOffBadge(for: .switcher), !s, "mask=\(mask)")
            XCTAssertEqual(model.sidebarShowsOffBadge(for: .gestures), !g, "mask=\(mask)")
            for child in [SettingsPage.windows, .previews, .runningApps, .stickies, .clipboard] {
                XCTAssertEqual(model.sidebarDimmed(for: child), !t, "mask=\(mask)")
                XCTAssertFalse(model.sidebarShowsOffBadge(for: child), "mask=\(mask)")
            }
        }

        // Hover previews OFF + Window Switcher OFF with Taskbar ON still keeps snapshot
        // caching, Stage Manager protection, and Screen Recording permission active for
        // explicit grouped/overflow click previews.
        controller.settings.taskbarEnabled = true
        controller.settings.windowSwitcherEnabled = false
        controller.settings.previews = false
        controller.settings.previewImageCaching = true
        controller.settings.previewStageManagerProtection = true
        model.refresh()
        XCTAssertTrue(controller.screenRecordingRequired)
        XCTAssertTrue(model.screenRecordingRequired)
        XCTAssertEqual(controller.snapshots.maximumCacheBytes, SnapshotService.defaultMaximumCacheBytes)
        XCTAssertTrue(controller.snapshots.stageManagerProtection)
        XCTAssertTrue(controller.setupHealthSummary.active.contains(.screenRecording))
        XCTAssertTrue(model.sidebarWarning(for: .general))
        controller.settings.previews = true

        // All 4 OFF: listeners stopped, subordinate settings preserved, reopen opens Settings.
        controller.settings.shelfGestureEnabled = true
        controller.settings.taskbarEnabled = false
        controller.settings.appPanelEnabled = false
        controller.settings.windowSwitcherEnabled = false
        controller.settings.windowGesturesEnabled = false
        model.refresh()
        XCTAssertTrue(controller.panels.isEmpty && controller.timer == nil && controller.windows.isEmpty)
        XCTAssertNil(controller.globalMouseMonitor)
        XCTAssertNil(controller.localMouseMonitor)
        XCTAssertFalse(controller.accessibilityRequired || controller.screenRecordingRequired)
        XCTAssertFalse(model.sidebarWarning(for: .general) || model.sidebarWarning(for: .launchpad) || model.sidebarWarning(for: .switcher) || model.sidebarWarning(for: .gestures))
        // Subordinate settings and gesture configuration are preserved while module switches are off.
        XCTAssertTrue(controller.settings.runningAppsEnabled && controller.settings.stickiesEnabled && controller.settings.previews)
        XCTAssertTrue(controller.settings.shelfGestureEnabled)
        XCTAssertFalse(controller.settings.windowGestureSettings.enabled)
        XCTAssertEqual(controller.settings.windowGestureSettings.fingers, 3)
        XCTAssertEqual(controller.settings.windowGestureSettings.up, .center)
        controller.handleAppIconReopen()
        let settingsWindow = try XCTUnwrap(controller.settingsWindow?.window)
        let about = try XCTUnwrap(controller.statusMenu().items.first { $0.title == L10n.tr("About ProperMultitask") })
        about.perform()
        XCTAssertEqual(settingsWindow.title, L10n.tr("About"))
        XCTAssertTrue(settingsWindow.isVisible)
        settingsWindow.orderOut(nil)

        // Window Gestures off does not affect App Panel pinch independence.
        controller.settings.appPanelEnabled = true
        XCTAssertTrue(controller.appPanelPinchActive)
        XCTAssertFalse(controller.settings.windowGesturesEnabled)
        XCTAssertTrue(controller.accessibilityRequired)
        controller.syncUnifiedExclusionsFromShelf(["com.example.hidden"], hidden: true)
        XCTAssertEqual(controller.settings.pinnedTaskbarApps, ["com.example.kept", "com.example.hidden"])

        // Rapid App Panel disable -> re-enable does not strand ShelfPortal in stopping state.
        controller.settings.appPanelEnabled = false
        controller.settings.appPanelEnabled = true
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.shelf.intent.lifecycle, .running)

        // All Settings pages remain navigable and mount cleanly when modules are disabled.
        let nav = SettingsNavigation()
        let host = NSHostingView(rootView: SettingsRootView(model: model, navigation: nav))
        host.frame = NSRect(x: 0, y: 0, width: 820, height: 640)
        for page in SettingsPage.allCases {
            nav.select(page)
            host.layoutSubtreeIfNeeded()
        }

        // Turning Taskbar back on restores panels, updates Space, and reconciles unified exclusions.
        spaceID = 202; controller.activeSpaceDidChange()
        controller.settings.taskbarEnabled = true
        XCTAssertTrue(controller.accessibilityRequired && controller.timer != nil && !controller.shelf.centeredPresentation)
        XCTAssertEqual(controller.settings.pinnedTaskbarApps, ["com.example.kept"])
        XCTAssertTrue(controller.statusMenu().items.map(\.title).contains(L10n.tr("Taskbar Style")))
        try? await controller.shelf.stop()
    }

    func testAtomicStateFileWriterRetryAndLaunchArgumentsValidation() async throws {
        // StateFileWriter reports failure and retries identical payload on next submit.
        enum DiskError: Error { case full }
        final class Box: @unchecked Sendable {
            private let lock = NSLock(); private var items: [Int] = []
            func append(_ v: Int) -> Int { lock.withLock { items.append(v); return items.count } }
            var values: [Int] { lock.withLock { items } }
        }
        let box = Box()
        let writer = StateFileWriter<Int>(label: "test.state-writer.retry") { v in
            if box.append(v) == 1 { throw DiskError.full }
        }
        var failures = 0
        writer.onFailure = { err in XCTAssertTrue(err is DiskError); failures += 1 }
        writer.submit(7); await writer.flush()
        XCTAssertEqual(failures, 1)
        writer.submit(7); await writer.flush()
        XCTAssertEqual(box.values, [7, 7])

        // LaunchArguments validates flags and rejects missing or invalid values.
        let fallback = URL(fileURLWithPath: "/tmp/default-state")
        XCTAssertEqual(try LaunchArguments.parse(["--help"], defaultStateDirectory: fallback), .init(showHelp: true, stateDirectory: fallback))
        XCTAssertTrue(try LaunchArguments.parse(["-h"], defaultStateDirectory: fallback).showHelp)
        XCTAssertEqual(
            try LaunchArguments.parse(["-psn_0_12345", "--state-dir", "/tmp/custom", "--status-file", "--refresh-trace", "/tmp/trace.jsonl", "--watchdog", "42"], defaultStateDirectory: fallback),
            .init(showHelp: false, stateDirectory: URL(fileURLWithPath: "/tmp/custom"), watchdogParentPID: 42, writeStatusFile: true, refreshTraceURL: URL(fileURLWithPath: "/tmp/trace.jsonl"))
        )
        for invalid in [["--state-dir"], ["--state-dir", "--status-file"], ["--watchdog", "0"], ["--watchdog", "abc"], ["--refresh-trace"], ["--shelf-proof"], ["--unknown-flag"]] {
            XCTAssertThrowsError(try LaunchArguments.parse(invalid, defaultStateDirectory: fallback))
        }
    }
}
