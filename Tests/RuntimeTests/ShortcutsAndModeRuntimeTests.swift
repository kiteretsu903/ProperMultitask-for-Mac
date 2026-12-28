import AppKit
import Carbon
import Foundation
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor
final class ShortcutsAndModeRuntimeTests: XCTestCase {
    func testMissionControlRejectsAmbiguousMovedOrReplacedTiles() {
        let frame = CGRect(x: -480, y: 160, width: 380, height: 250)
        let tile = MissionControlTarget(identity: WindowIdentity(pid: 4, launched: 1, windowID: 21), frame: frame)
        let other = MissionControlTarget(identity: WindowIdentity(pid: 4, launched: 1, windowID: 22), frame: frame)
        let moved = MissionControlTarget(identity: tile.identity, frame: frame.offsetBy(dx: 10, dy: 0))
        XCTAssertEqual(MissionControlTarget.hovered(in: [tile], at: CGPoint(x: -300, y: 220)), tile)
        XCTAssertNil(MissionControlTarget.hovered(in: [tile], at: .zero))
        let release = CGPoint(x: tile.button.maxX - 2, y: tile.button.midY)
        let overlapping = MissionControlTarget(identity: other.identity,
            frame: frame.offsetBy(dx: release.x - frame.minX - 1, dy: 0))
        XCTAssertTrue(tile.stillMatches([tile], at: release, blockers: []))
        XCTAssertFalse(tile.stillMatches([tile, overlapping], at: release, blockers: []))
        XCTAssertFalse(tile.stillMatches([tile], at: release, blockers: [overlapping.frame]))
        XCTAssertTrue(tile.stillMatches([tile], at: release, blockers: [frame.offsetBy(dx: 800, dy: 0)]))
        XCTAssertFalse(tile.stillMatches([moved], at: release, blockers: []))
        XCTAssertFalse(tile.stillMatches([other], at: release, blockers: []))
        XCTAssertFalse(tile.stillMatches([], at: release, blockers: []))
    }

    func testMissionControlExitRequiresAConclusiveIdentifierRead() {
        for error: AXError in [.failure, .cannotComplete, .invalidUIElement, .apiDisabled, .notImplemented] {
            XCTAssertFalse(MissionControlLayout.excludesDisplay(nil, error: error))
        }
        XCTAssertFalse(MissionControlLayout.excludesDisplay(nil, error: .success))
        XCTAssertFalse(MissionControlLayout.excludesDisplay("mc.display" as CFString, error: .success))
        XCTAssertTrue(MissionControlLayout.excludesDisplay("other" as CFString, error: .success))
        XCTAssertTrue(MissionControlLayout.excludesDisplay(nil, error: .attributeUnsupported))
        XCTAssertTrue(MissionControlLayout.excludesDisplay(nil, error: .noValue))
    }

    func testMissionControlShowsIdentifiedIconBeforeEnablingClose() throws {
        let id = WindowIdentity(pid: 4, launched: 1, windowID: 21)
        let destination = CGRect(x: 17, y: 337, width: 288, height: 219)
        let moving = CGRect(x: 37, y: 286, width: 429, height: 327)
        var layout = MissionControlLayout(destinations: [21: destination, 22: moving])
        XCTAssertNil(layout.tile(for: id))
        layout.live[21] = (8, moving)
        XCTAssertNil(layout.tile(for: id))
        layout.live[21] = (4, moving)
        let tile = try XCTUnwrap(layout.tile(for: id))
        XCTAssertEqual(tile.frame, destination)
        XCTAssertFalse(layout.canClose(tile))
        layout.live[21] = (4, destination.offsetBy(dx: 1, dy: -1))
        XCTAssertEqual(layout.tile(for: id), tile)
        XCTAssertTrue(layout.canClose(tile))
        layout.destinations.removeValue(forKey: 21)
        layout.unidentified = [destination]
        XCTAssertEqual(layout.tile(for: id), tile)
        layout.live[21] = (4, moving)
        XCTAssertNil(layout.tile(for: id))
    }

    func testMissionControlControlsFitSmallThumbnails() {
        for size in [CGSize(width: 22, height: 95), CGSize(width: 60, height: 21), CGSize(width: 35, height: 35)] {
            let frame = CGRect(origin: CGPoint(x: -120, y: 340), size: size)
            let tile = MissionControlTarget(identity: WindowIdentity(pid: 4, launched: 1, windowID: 21), frame: frame)
            XCTAssertTrue(frame.contains(tile.icon) && frame.contains(tile.button))
            XCTAssertFalse(tile.icon.isEmpty || tile.button.isEmpty || tile.icon.intersects(tile.button))
        }
    }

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

    func testFirstRunPreferencesAndExplicitOverrides() {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = Settings(suite: suite)
        XCTAssertEqual(settings.theme, "black")
        XCTAssertEqual(settings.shelfAppearance, .dark)
        XCTAssertTrue(settings.shortcutSettings.replaceCommandTab)
        XCTAssertFalse(settings.onboardingComplete)
        XCTAssertFalse(settings.missionControlOverlays)
        settings.missionControlOverlays = true
        settings.theme = "system"
        settings.shelfAppearance = .system
        settings.shortcutSettings.replaceCommandTab = false
        settings.resumePermissions = true
        settings.requestedPreviews = true
        let resumed = Settings(suite: suite)
        XCTAssertTrue(resumed.missionControlOverlays)
        XCTAssertTrue(resumed.resumePermissions)
        XCTAssertTrue(resumed.requestedPreviews)
        XCTAssertFalse(resumed.onboardingComplete)
        resumed.resumePermissions = false
        resumed.onboardingComplete = true

        let reopened = Settings(suite: suite)
        XCTAssertEqual(reopened.theme, "system")
        XCTAssertEqual(reopened.shelfAppearance, .system)
        XCTAssertFalse(reopened.shortcutSettings.replaceCommandTab)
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

    func testDoubleTapRightCommandStateMachine() {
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
    }

    func testAppPanelOnlyShortcutFilteringRestorationAndControllerReconciliation() async throws {
        _ = NSApplication.shared
        let dir = tempDir("aponly-rt-")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. GlobalShortcutManager filters taskbar/stickies/slots, cancels overlay, and restores on disable.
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

        manager.configure(settings: sc, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertTrue(manager.hasRegistrationFailure)
        manager.handleSlotHoldInput(type: .flagsChanged, modifierFlags: .option)
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertTrue(manager.slotOverlayVisible)

        axGranted = false
        manager.configure(settings: sc, stickiesEnabled: false, appPanelOnly: true)
        XCTAssertTrue(manager.requestedAppPanelOnly && !manager.slotOverlayVisible && !manager.hasRegistrationFailure)
        XCTAssertEqual(overlayEvents, [true, false])
        XCTAssertTrue(manager.state(for: .toggleAppPanel).isRegistered && manager.state(for: .openSettings).isRegistered)
        XCTAssertEqual(manager.state(for: .toggleAutoHideTaskbar), .off)
        XCTAssertEqual(manager.state(for: .toggleStickies), .off)
        XCTAssertEqual(manager.taskbarSlotsState, .off)
        XCTAssertTrue(manager.registeredSlotNumbers.isEmpty)

        axGranted = true
        manager.configure(settings: sc, stickiesEnabled: true, appPanelOnly: false)
        XCTAssertTrue(manager.state(for: .toggleAutoHideTaskbar).isRegistered && manager.state(for: .toggleStickies).isRegistered)
        XCTAssertEqual(manager.registeredSlotNumbers, Set([1, 2, 4, 5, 6, 7, 8, 9]))

        // 2. TaskbarController hot-toggle off -> on -> off reconciles panels, timers, menu, exclusions, and AX requirement.
        let suite = "app.mactaskbar.test.aponly.\(UUID().uuidString)"
        let ctrlDir = tempDir("ctrl-rt-")
        let ctrlShortcut = GlobalShortcutManager(directory: ctrlDir, allowSystemOverride: false,
                                                 control: StubHotKeyControl(enabled: false), permission: { true },
                                                 registerHotKey: { _, _, _ in (noErr, {}) })
        var spaceID: UInt64 = 101
        let controller = TaskbarController(
            stateDirectory: ctrlDir, settingsSuite: suite,
            readActiveSpaces: { Dictionary(uniqueKeysWithValues: DisplayState.read().map { ($0.uuid, ActiveSpace(id: spaceID, kind: .desktop)) }) },
            globalShortcutService: ctrlShortcut
        )
        defer {
            controller.shelf.dismiss(.hostShutdown)
            controller.stopOpeningInputs(); controller.stopInventoryRefresh(); controller.workArea.stop()
            controller.panels.values.forEach { $0.stopPresentation() }; controller.panels.removeAll()
            controller.desktopPanelCache.removeAll()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: ctrlDir)
        }
        controller.service.onlyPID = -1
        controller.settings.shelfGestureEnabled = false
        var wg = controller.settings.windowGestureSettings; wg.enabled = false; controller.settings.windowGestureSettings = wg
        controller.settings.shelfNotificationBadges = false
        controller.settings.shortcutSettings = sc
        controller.settings.unifyExclusions = true
        controller.settings.pinnedTaskbarApps = ["com.example.kept", "com.example.hidden"]
        controller.start(launchedAtLogin: true)
        XCTAssertTrue(controller.accessibilityRequired && controller.timer != nil)

        controller.settings.appPanelOnlyMode = true
        XCTAssertTrue(controller.panels.isEmpty && controller.timer == nil && controller.shelf.centeredPresentation)
        XCTAssertFalse(controller.shelf.allowTaskbarPinning || controller.accessibilityRequired)
        XCTAssertEqual(controller.statusMenu().items.first?.title, L10n.tr("Open App Panel"))
        XCTAssertFalse(controller.statusMenu().items.map(\.title).contains(L10n.tr("Taskbar Style")))
        controller.syncUnifiedExclusionsFromShelf(["com.example.hidden"], hidden: true)
        XCTAssertEqual(controller.settings.pinnedTaskbarApps, ["com.example.kept", "com.example.hidden"])

        spaceID = 202; controller.activeSpaceDidChange()
        controller.settings.appPanelOnlyMode = false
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
