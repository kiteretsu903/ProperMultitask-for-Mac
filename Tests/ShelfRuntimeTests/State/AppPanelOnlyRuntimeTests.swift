import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor
final class AppPanelOnlyRuntimeTests: XCTestCase {
    private final class StubHotKeyControl: ShelfSystemHotKeyControlling {
        var state = ShelfSystemHotKeyState(keyCode: 0, modifiers: 0, enabled: false)
        func read() -> ShelfSystemHotKeyState? { state }
        func setEnabled(_ value: Bool) -> Bool {
            state = ShelfSystemHotKeyState(keyCode: state.keyCode, modifiers: state.modifiers, enabled: value)
            return true
        }
    }

    private func makeController(
        appPanelOnly: Bool = false,
        permission: @escaping () -> Bool = { true },
        readActiveSpaces: (() -> [String: ActiveSpace])? = nil
    ) throws -> (controller: TaskbarController, suite: String, dir: URL) {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.test.app-panel-only-runtime.\(UUID().uuidString)"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let appsDir = dir.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: false,
            control: StubHotKeyControl(),
            permission: permission,
            registerHotKey: { _, _, _ in (noErr, {}) }
        )
        let controller = TaskbarController(
            stateDirectory: dir,
            e2e: false,
            settingsSuite: suite,
            shelfProof: true,
            readActiveSpaces: readActiveSpaces,
            shelfProofAppRoot: appsDir,
            globalShortcutService: global
        )
        controller.service.onlyPID = -1
        controller.settings.shelfGestureEnabled = false
        var windowGestures = controller.settings.windowGestureSettings
        windowGestures.enabled = false
        controller.settings.windowGestureSettings = windowGestures
        controller.settings.appPanelOnlyMode = appPanelOnly
        return (controller, suite, dir)
    }

    private func tearDownController(_ controller: TaskbarController, suite: String, dir: URL) {
        controller.settingsWindow?.window.orderOut(nil)
        controller.shelf.dismiss(.hostShutdown)
        controller.stopOpeningInputs()
        controller.stopInventoryRefresh()
        controller.workArea.stop()
        controller.panels.values.forEach { $0.stopPresentation() }
        controller.panels.removeAll()
        controller.desktopPanelCache.removeAll()
        controller.settings.defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    func testHotToggleOffOnOffReconcilesSubsystemsAndStatusMenu() throws {
        var currentSpaceID: UInt64 = 101
        let (controller, suite, dir) = try makeController(
            appPanelOnly: false,
            readActiveSpaces: {
                Dictionary(uniqueKeysWithValues: DisplayState.read().map { ($0.uuid, ActiveSpace(id: currentSpaceID, kind: .desktop)) })
            }
        )
        defer { tearDownController(controller, suite: suite, dir: dir) }

        var shortcuts = ShortcutSettings(appPanelMode: .custom)
        shortcuts.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        shortcuts.assign(KeyCombo(keyCode: 40, modifiers: KeyCombo.commandBit, keyName: "K"), to: .openSettings)
        shortcuts.assign(KeyCombo(keyCode: 4, modifiers: KeyCombo.optionBit, keyName: "H"), to: .toggleAutoHideTaskbar)
        shortcuts.assign(KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S"), to: .toggleStickies)
        shortcuts.taskbarSlotModifier = .option
        controller.settings.shortcutSettings = shortcuts
        controller.settings.keepTaskbarSpaceClear = true
        controller.settings.autoHideTaskbar = false
        controller.settings.stickiesEnabled = true
        controller.settings.unifyExclusions = true
        controller.settings.pinnedTaskbarApps = ["com.example.kept", "com.example.hidden"]

        var menuChanges = 0
        controller.onStatusMenuChange = { menuChanges += 1 }
        controller.start(launchedAtLogin: true)

        let hasDisplays = !controller.displays.isEmpty
        if hasDisplays {
            XCTAssertFalse(controller.panels.isEmpty)
        }
        XCTAssertNotNil(controller.globalMouseMonitor)
        XCTAssertNotNil(controller.localMouseMonitor)
        XCTAssertNotNil(controller.timer)
        XCTAssertFalse(controller.shelf.centeredPresentation)
        XCTAssertTrue(controller.shelf.allowTaskbarPinning)
        XCTAssertFalse(controller.globalShortcut.requestedAppPanelOnly)
        XCTAssertTrue(controller.globalShortcut.state(for: .toggleAutoHideTaskbar).isRegistered)
        XCTAssertTrue(controller.globalShortcut.state(for: .toggleStickies).isRegistered)

        let fullMenuTitles = controller.statusMenu().items.map(\.title)
        XCTAssertTrue(fullMenuTitles.contains(L10n.tr("Taskbar Style")))
        XCTAssertTrue(fullMenuTitles.contains(L10n.tr("Auto-hide Taskbar")))
        XCTAssertFalse(fullMenuTitles.contains(L10n.tr("Open App Panel")))

        if let display = controller.displays.first, let bar = controller.panels[display.geometry.id] {
            controller.shelf.toggle(at: controller.screenRect(bar.shelfButton), on: display.screen, style: controller.settings.style)
            XCTAssertTrue(controller.shelf.occupied)
        }

        let menuChangesBeforeOn = menuChanges
        controller.settings.appPanelOnlyMode = true

        XCTAssertGreaterThan(menuChanges, menuChangesBeforeOn)
        XCTAssertTrue(controller.panels.isEmpty)
        XCTAssertTrue(controller.desktopPanelCache.panels.isEmpty)
        XCTAssertTrue(controller.desktopPanelCache.fullscreen.isEmpty)
        XCTAssertTrue(controller.desktopPanelCache.retiring.isEmpty)
        XCTAssertTrue(controller.fullscreenReveal.isEmpty)
        XCTAssertNil(controller.fullscreenPointerTimer)
        XCTAssertNil(controller.timer)
        XCTAssertTrue(controller.windows.isEmpty)
        XCTAssertTrue(controller.missing.isEmpty)
        XCTAssertNil(controller.focusFeedback)
        XCTAssertNil(controller.globalMouseMonitor)
        XCTAssertNil(controller.localMouseMonitor)
        XCTAssertTrue(controller.shelf.centeredPresentation)
        XCTAssertFalse(controller.shelf.allowTaskbarPinning)
        XCTAssertFalse(controller.shelf.occupied)
        XCTAssertTrue(controller.globalShortcut.requestedAppPanelOnly)
        XCTAssertFalse(controller.snapshots.stageManagerProtection)
        XCTAssertEqual(controller.snapshots.maximumCacheBytes, 0)
        XCTAssertTrue(controller.globalShortcut.state(for: .toggleAppPanel).isRegistered)
        XCTAssertTrue(controller.globalShortcut.state(for: .openSettings).isRegistered)
        XCTAssertEqual(controller.globalShortcut.state(for: .toggleAutoHideTaskbar), .off)
        XCTAssertEqual(controller.globalShortcut.state(for: .toggleStickies), .off)
        XCTAssertEqual(controller.globalShortcut.taskbarSlotsState, .off)
        XCTAssertFalse(controller.stickies.isVisible)

        // Taskbar-only shortcuts and rebuild/render stay inert in App Panel Only mode.
        controller.handleGlobalShortcut(.action(.toggleAutoHideTaskbar))
        XCTAssertFalse(controller.settings.autoHideTaskbar)
        controller.handleGlobalShortcut(.action(.toggleDesktopScope))
        XCTAssertFalse(controller.settings.allSpaces)
        controller.handleGlobalShortcut(.action(.toggleStickies))
        XCTAssertFalse(controller.stickies.isVisible)
        controller.rebuildPanels()
        controller.render()
        XCTAssertTrue(controller.panels.isEmpty)

        // Unified exclusions keep taskbar pins intact during App Panel Only mode
        // while syncing excluded apps, then drop any still-excluded pins on Full Mode return.
        controller.syncUnifiedExclusionsFromShelf(["com.example.kept"], hidden: true)
        XCTAssertEqual(controller.settings.excludedTaskbarApps, ["com.example.kept"])
        XCTAssertEqual(controller.settings.pinnedTaskbarApps, ["com.example.kept", "com.example.hidden"])
        controller.syncUnifiedExclusionsFromShelf(["com.example.kept"], hidden: false)
        XCTAssertTrue(controller.settings.excludedTaskbarApps.isEmpty)

        controller.syncUnifiedExclusionsFromShelf(["com.example.hidden"], hidden: true)
        XCTAssertEqual(controller.settings.excludedTaskbarApps, ["com.example.hidden"])
        XCTAssertEqual(controller.settings.pinnedTaskbarApps, ["com.example.kept", "com.example.hidden"])

        let onlyMenuTitles = controller.statusMenu().items.map(\.title)
        XCTAssertEqual(onlyMenuTitles.first, L10n.tr("Open App Panel"))
        XCTAssertTrue(onlyMenuTitles.contains(L10n.tr("Manage Apps & Categories…")))
        XCTAssertTrue(onlyMenuTitles.contains(L10n.tr("Settings…")))
        XCTAssertTrue(onlyMenuTitles.contains(L10n.tr("Quit ProperTaskbar")))
        XCTAssertFalse(onlyMenuTitles.contains(L10n.tr("Taskbar Style")))
        XCTAssertFalse(onlyMenuTitles.contains(L10n.tr("Auto-hide Taskbar")))

        // Space switch while in App Panel Only mode stays lightweight, and
        // hot-toggling back to Full Mode restores space classifications, content
        // checks, snapshot protection, panels, monitors, timers, shortcuts, and menu.
        currentSpaceID = 202
        controller.activeSpaceDidChange()
        XCTAssertTrue(controller.panels.isEmpty)
        XCTAssertTrue(controller.desktopPanelCache.desktops.isEmpty)

        let menuChangesBeforeOff = menuChanges
        controller.settings.appPanelOnlyMode = false

        XCTAssertGreaterThan(menuChanges, menuChangesBeforeOff)
        XCTAssertEqual(controller.settings.pinnedTaskbarApps, ["com.example.kept"])
        XCTAssertEqual(controller.snapshots.stageManagerProtection, controller.settings.previewStageManagerProtection)
        XCTAssertEqual(
            controller.snapshots.maximumCacheBytes,
            controller.settings.previewImageCaching ? SnapshotService.defaultMaximumCacheBytes : 0
        )
        if let display = controller.displays.first {
            XCTAssertFalse(controller.panels.isEmpty)
            XCTAssertEqual(controller.desktopPanelCache.desktops[display.geometry.id], [202])
            XCTAssertEqual(controller.panels[display.geometry.id]?.targetPresented, true)
        }
        XCTAssertNotNil(controller.globalMouseMonitor)
        XCTAssertNotNil(controller.localMouseMonitor)
        XCTAssertNotNil(controller.timer)
        XCTAssertFalse(controller.shelf.centeredPresentation)
        XCTAssertTrue(controller.shelf.allowTaskbarPinning)
        XCTAssertFalse(controller.globalShortcut.requestedAppPanelOnly)
        XCTAssertTrue(controller.globalShortcut.state(for: .toggleAutoHideTaskbar).isRegistered)
        XCTAssertTrue(controller.globalShortcut.state(for: .toggleStickies).isRegistered)
        XCTAssertTrue(controller.statusMenu().items.map(\.title).contains(L10n.tr("Taskbar Style")))
    }

    func testAppIconReopenAndOutsideDismissDebounce() async throws {
        let (controller, suite, dir) = try makeController(appPanelOnly: false)
        defer { tearDownController(controller, suite: suite, dir: dir) }

        controller.start(launchedAtLogin: true)
        try XCTSkipIf(controller.displays.isEmpty, "No active display available")

        // Full Mode reopen shows Settings.
        controller.handleAppIconReopen()
        XCTAssertTrue(controller.settingsWindow?.window.isVisible == true)

        // Switch to App Panel Only mode while Settings stays open behind it.
        controller.settings.appPanelOnlyMode = true
        XCTAssertTrue(controller.panels.isEmpty)
        XCTAssertFalse(controller.shelf.intent.wantsVisible)

        // Cold manual launch opens centered App Panel without any BarPanel and
        // scopes pointer-light monitors to the visible App Panel only.
        controller.openShelfForManualLaunch()
        XCTAssertTrue(controller.shelf.intent.wantsVisible)
        XCTAssertTrue(controller.panels.isEmpty)
        XCTAssertNotNil(controller.localMouseMonitor)
        XCTAssertNotNil(controller.globalMouseMonitor)

        // Reopen while open toggles App Panel closed and tears down pointer monitors.
        controller.handleAppIconReopen()
        XCTAssertFalse(controller.shelf.intent.wantsVisible)
        XCTAssertNil(controller.localMouseMonitor)
        XCTAssertNil(controller.globalMouseMonitor)

        // Reopen while closed opens App Panel even with Settings visible.
        controller.handleAppIconReopen()
        XCTAssertTrue(controller.shelf.intent.wantsVisible)

        // Outside click dismiss debounces immediate Dock-click reopen for 250ms.
        controller.shelf.dismiss(.outsideInteraction)
        XCTAssertFalse(controller.shelf.intent.wantsVisible)
        XCTAssertNotNil(controller.shelf.lastOutsideDismissUptime)

        controller.handleAppIconReopen()
        XCTAssertFalse(controller.shelf.intent.wantsVisible)

        try await Task.sleep(nanoseconds: 300_000_000)
        controller.handleAppIconReopen()
        XCTAssertTrue(controller.shelf.intent.wantsVisible)
    }

    func testConditionalSetupHealthAndAlertItemsInAppPanelOnlyMode() throws {
        let (controller, suite, dir) = try makeController(appPanelOnly: true)
        defer { tearDownController(controller, suite: suite, dir: dir) }

        controller.settings.previews = true
        controller.settings.shortcutSettings = ShortcutSettings(appPanelMode: .custom)
        controller.settings.shelfGestureEnabled = false
        var gestures = controller.settings.windowGestureSettings
        gestures.enabled = false
        controller.settings.windowGestureSettings = gestures
        controller.settings.shelfNotificationBadges = false

        XCTAssertFalse(controller.accessibilityRequired)
        XCTAssertFalse(controller.setupHealthSummary.visible.contains(.accessibility))
        XCTAssertFalse(controller.setupHealthSummary.visible.contains(.screenRecording))
        XCTAssertTrue(controller.setupAlertItems().allSatisfy { $0.id != .accessibility && $0.id != .screenRecording })

        controller.settings.shelfNotificationBadges = true
        XCTAssertTrue(controller.accessibilityRequired)
        XCTAssertFalse(controller.setupHealthSummary.visible.contains(.screenRecording))
        if !AXIsProcessTrusted() {
            XCTAssertTrue(controller.setupHealthSummary.visible.contains(.accessibility))
            let axAlert = controller.setupAlertItems().first { $0.id == .accessibility }
            XCTAssertEqual(axAlert?.summary, L10n.tr("Required for shortcuts, gestures, and badges."))
        }

        controller.settings.shelfNotificationBadges = false
        controller.settings.shortcutSettings = ShortcutSettings(appPanelMode: .doubleTapRightCommand)
        XCTAssertTrue(controller.accessibilityRequired)

        controller.settings.shortcutSettings = ShortcutSettings(appPanelMode: .off)
        XCTAssertFalse(controller.accessibilityRequired)

        controller.settings.appPanelOnlyMode = false
        XCTAssertTrue(controller.accessibilityRequired)
    }

    func testAppPanelOnlyBadgeRetentionAcrossCloseReversalAndReopen() throws {
        let (controller, suite, dir) = try makeController(appPanelOnly: true)
        defer { tearDownController(controller, suite: suite, dir: dir) }

        controller.settings.shelfNotificationBadges = true
        controller.start(launchedAtLogin: true)
        try XCTSkipIf(controller.displays.isEmpty, "No active display available")

        controller.openShelfForManualLaunch()
        XCTAssertTrue(controller.shelf.intent.wantsVisible)
        XCTAssertTrue(controller.shelf.occupied)

        controller.badgeReader.badges = ["com.example.mail": "3"]
        controller.badgeReader.changed?()

        // Starting an animated close keeps badges intact while the shelf is still occupied.
        controller.shelf.dismiss(.escape)
        XCTAssertFalse(controller.shelf.intent.wantsVisible)
        XCTAssertTrue(controller.shelf.occupied)
        XCTAssertEqual(controller.badgeReader.badges, ["com.example.mail": "3"])

        // Rapid close/reopen reversal retains badges without dropping them.
        controller.openShelfForManualLaunch()
        XCTAssertTrue(controller.shelf.intent.wantsVisible)
        XCTAssertEqual(controller.badgeReader.badges, ["com.example.mail": "3"])

        // Keep the next opening ready without polling while hidden.
        controller.shelf.dismiss(.taskbarRebuild)
        XCTAssertFalse(controller.shelf.occupied)
        XCTAssertEqual(controller.badgeReader.badges, ["com.example.mail": "3"])
        XCTAssertNil(controller.badgeTimer)

        // Disabling shelf badges clears immediately even while occupied.
        controller.openShelfForManualLaunch()
        XCTAssertTrue(controller.shelf.occupied)
        XCTAssertEqual(controller.shelf.notificationBadges, ["com.example.mail": "3"])
        controller.settings.shelfNotificationBadges = false
        XCTAssertTrue(controller.shelf.occupied)
        XCTAssertTrue(controller.badgeReader.badges.isEmpty)
    }
}
