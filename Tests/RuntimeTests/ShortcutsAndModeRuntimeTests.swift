import AppKit
import Carbon
import Foundation
import TaskbarCore
import XCTest
@testable import ProperMultitask

@MainActor
final class ShortcutsAndModeRuntimeTests: XCTestCase {
    func testUnreadNotesFollowTheInstalledReleaseUntilAcknowledged() {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!
        func install(_ version: String) -> ReleaseUpdates {
            ReleaseUpdates(version: version, defaults: defaults)
        }
        XCTAssertFalse(install("1.2.0").hasUnreadNotes)
        XCTAssertTrue(install("1.10.0").hasUnreadNotes)
        let reopened = install("1.10.0")
        XCTAssertTrue(reopened.hasUnreadNotes)
        reopened.markNotesRead()
        XCTAssertFalse(reopened.hasUnreadNotes)
        let downgraded = install("1.2.0")
        XCTAssertFalse(downgraded.hasUnreadNotes)
        downgraded.markNotesRead()
        XCTAssertFalse(install("1.10.0").hasUnreadNotes)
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

    private final class StubHotKeyControl: ShelfSystemHotKeyControlling {
        var state: ShelfSystemHotKeyState
        var writes: [Bool] = []
        init(enabled: Bool = true) { state = ShelfSystemHotKeyState(keyCode: 118, modifiers: 0, enabled: enabled) }
        func read() -> ShelfSystemHotKeyState? { state }
        func setEnabled(_ value: Bool) -> Bool {
            writes.append(value)
            state = .init(keyCode: state.keyCode, modifiers: state.modifiers, enabled: value)
            return true
        }
    }

    private func tempDir(_ prefix: String = "shortcut-rt-") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
    }

    func testLeaseOwnershipAndCorruptFileProtection() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }

        let fixture = StubHotKeyControl(enabled: true), lease = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        try lease.acquire(.defaultAppPanelCustom, allowed: true)
        XCTAssertTrue(lease.pending && lease.owned(by: getpid()) && !fixture.state.enabled)
        let successor = ShelfSystemHotKeyLease(directory: dir, control: fixture)
        XCTAssertTrue(successor.release(expectedOwner: getpid() + 1) && successor.pending)
        XCTAssertTrue(successor.release() && !successor.pending && fixture.state.enabled)
        XCTAssertEqual(fixture.writes, [false, true])

        let corruptDir = tempDir("corrupt-lease-"); defer { try? FileManager.default.removeItem(at: corruptDir) }
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        let corruptLease = ShelfSystemHotKeyLease(directory: corruptDir, control: fixture)
        try Data("not-json".utf8).write(to: corruptLease.url, options: .atomic)
        XCTAssertTrue(corruptLease.pending && !corruptLease.owned(by: getpid()))
        XCTAssertFalse(corruptLease.reusable(for: .defaultAppPanelCustom, owner: getpid()) || corruptLease.release())
    }

    func testRegistrationFailureRollsBackSystemHotKeyLease() {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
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
        let global = GlobalShortcutManager(
            directory: dir, allowSystemOverride: true, control: fixture, permission: { true },
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        defer { global.stop() }
        var triggers: [GlobalShortcutTrigger] = []
        global.onTrigger = { triggers.append($0) }

        global.configure(settings: .defaults, stickiesEnabled: true)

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

    func testLayoutConflictReleasesOnlyReservedBinding() throws {
        _ = NSApplication.shared
        let dir = tempDir("modules-rt-")
        defer { try? FileManager.default.removeItem(at: dir) }
        let us = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.US"))
        let german = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.German"))
        var registeredIDs = Set<UInt32>()
        let layoutManager = GlobalShortcutManager(
            directory: dir, allowSystemOverride: false, control: StubHotKeyControl(enabled: false), permission: { true },
            registerHotKey: { id, _, _ in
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
        layoutManager.updateKeyboardLayout(us)
        layoutManager.configure(settings: layoutSettings, taskbarEnabled: true, appPanelEnabled: true, stickiesEnabled: true)
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleAppPanel.hotKeyID))
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.openSettings.hotKeyID))

        let settingsID = ShortcutAction.openSettings.hotKeyID
        XCTAssertTrue(layoutManager.receiveHotKey(id: settingsID, kind: UInt32(kEventHotKeyPressed)))
        layoutManager.updateKeyboardLayout(german)
        XCTAssertFalse(registeredIDs.contains(ShortcutAction.toggleAppPanel.hotKeyID))
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.openSettings.hotKeyID))
        XCTAssertTrue(layoutManager.state(for: .toggleAppPanel).isLayoutConflict)
        XCTAssertFalse(layoutManager.hasRegistrationFailure)
        XCTAssertEqual(layoutManager.requestedSettings.bindings[.toggleAppPanel], cmdY)

        XCTAssertFalse(layoutManager.receiveHotKey(id: settingsID, kind: UInt32(kEventHotKeyPressed)))
        XCTAssertTrue(layoutManager.receiveHotKey(id: settingsID, kind: UInt32(kEventHotKeyReleased)))
        layoutManager.updateKeyboardLayout(us)
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleAppPanel.hotKeyID))
    }

    func testSwitcherKeepsInventoryUntilLastConsumerStops() async throws {
        _ = NSApplication.shared
        let suite = "app.propermultitask.test.modules.\(UUID().uuidString)"
        let ctrlDir = tempDir("ctrl-rt-")
        let ctrlShortcut = GlobalShortcutManager(directory: ctrlDir, allowSystemOverride: false,
                                                 control: StubHotKeyControl(enabled: false), permission: { true },
                                                 registerHotKey: { _, _, _ in (noErr, {}) })
        let spaceID: UInt64 = 101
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
        controller.settings.shelfNotificationBadges = false
        controller.settings.appPanelEnabled = false
        controller.settings.windowGesturesEnabled = false
        controller.settings.windowSwitcherEnabled = true
        controller.start(launchedAtLogin: true)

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

        controller.settings.taskbarEnabled = false
        XCTAssertTrue(controller.screenRecordingRequired)
        XCTAssertTrue(controller.acceptScan(sampleScan, spaceRevision: controller.spaceRevision))
        XCTAssertEqual(controller.windows.map(\.identity), [sampleWin.identity])

        controller.settings.windowSwitcherEnabled = false
        XCTAssertTrue(controller.panels.isEmpty && controller.timer == nil && controller.windows.isEmpty)
        XCTAssertNil(controller.globalMouseMonitor)
        XCTAssertNil(controller.localMouseMonitor)
        XCTAssertFalse(controller.accessibilityRequired || controller.screenRecordingRequired)
        controller.settings.taskbarEnabled = true
        XCTAssertTrue(controller.sharedWindowInventoryActive)
        try await controller.shelf.stop()
    }

    func testStateWriterRetriesIdenticalPayloadAfterFailure() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("order")
        let writer = StateFileWriter<Data>(label: "test.order") { try $0.write(to: file, options: .atomic) }
        var failures = 0
        writer.onFailure = { _ in failures += 1 }
        let payload = Data("saved order".utf8)
        writer.submit(payload)
        await writer.flush()
        XCTAssertEqual(failures, 1)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        writer.submit(payload)
        await writer.flush()
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }

    private func installerBundle(in directory: URL, release: String, build: String) throws -> URL {
        let bundle = directory.appendingPathComponent("\(release)-\(build).app")
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "test.installer", "CFBundleShortVersionString": release, "CFBundleVersion": build]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        return bundle
    }

    func testInstallerRecognizesNewerReleaseAndSameReleaseNewerBuild() throws {
        let folder = tempDir(); defer { try? FileManager.default.removeItem(at: folder) }
        func version(_ release: String, _ build: String) throws -> ApplicationInstaller.Version {
            try .init(at: installerBundle(in: folder, release: release, build: build), identifier: "test.installer")
        }
        let installed = try version("1.10.0", "10")
        XCTAssertGreaterThan(installed, try version("1.9.0", "12"))
        XCTAssertGreaterThan(installed, try version("1.10.0", "9"))
    }

    func testInstallerRejectsUnrelatedDestination() throws {
        let folder = tempDir(); defer { try? FileManager.default.removeItem(at: folder) }
        let unrelated = try installerBundle(in: folder, release: "1.0.0", build: "1")
        XCTAssertThrowsError(try ApplicationInstaller.Version(at: unrelated, identifier: "test.other"))
    }

    func testLaunchArgumentValidation() throws {
        let fallback = URL(fileURLWithPath: "/tmp/default-state")
        XCTAssertEqual(
            try LaunchArguments.parse(["-psn_0_12345", "--state-dir", "/tmp/custom", "--status-file", "--refresh-trace", "/tmp/trace.jsonl", "--watchdog", "42"], defaultStateDirectory: fallback),
            .init(showHelp: false, stateDirectory: URL(fileURLWithPath: "/tmp/custom"), watchdogParentPID: 42, writeStatusFile: true, refreshTraceURL: URL(fileURLWithPath: "/tmp/trace.jsonl"))
        )
        let relaunch = try LaunchArguments.parse(["--relaunch-advanced", "--state-dir", "/tmp/custom"], defaultStateDirectory: fallback)
        XCTAssertTrue(relaunch.relaunchToAdvanced)
        XCTAssertEqual(relaunch.stateDirectory.path, "/tmp/custom")
        for invalid in [["--state-dir"], ["--state-dir", "--status-file"], ["--watchdog", "0"], ["--watchdog", "abc"], ["--refresh-trace"], ["--shelf-proof"], ["--unknown-flag"]] {
            XCTAssertThrowsError(try LaunchArguments.parse(invalid, defaultStateDirectory: fallback))
        }
    }
}
