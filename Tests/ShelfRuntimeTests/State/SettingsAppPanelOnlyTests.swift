import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class SettingsAppPanelOnlyTests: XCTestCase {
    @MainActor func testAccessibilityRequiredAndSidebarWarningInAppPanelOnlyMode() {
        let suite = "app.mactaskbar.test.app-panel-only-ui." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite)
        let settings = controller.settings
        defer {
            settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = SettingsPanelModel(settings: settings, controller: controller)

        settings.shortcutSettings = ShortcutSettings(appPanelMode: .off)
        settings.shelfGestureEnabled = false
        var gestures = settings.windowGestureSettings
        gestures.enabled = false
        settings.windowGestureSettings = gestures
        settings.shelfNotificationBadges = false
        settings.previews = true

        XCTAssertFalse(settings.appPanelOnlyMode)
        XCTAssertTrue(model.accessibilityRequired)
        XCTAssertEqual(
            model.sidebarWarning(for: .general),
            !model.accessibilityGranted || !model.screenRecordingGranted
        )

        model.refresh()
        let beforeModeRevision = model.revision
        settings.appPanelOnlyMode = true
        model.refresh()
        XCTAssertNotEqual(model.revision, beforeModeRevision)

        XCTAssertFalse(model.accessibilityRequired)
        XCTAssertFalse(model.sidebarWarning(for: .general))

        settings.shortcutSettings = ShortcutSettings(appPanelMode: .custom)
        XCTAssertFalse(model.accessibilityRequired)

        settings.shortcutSettings = ShortcutSettings(appPanelMode: .doubleTapRightCommand)
        XCTAssertTrue(model.accessibilityRequired)
        XCTAssertEqual(model.sidebarWarning(for: .general), !model.accessibilityGranted)
        settings.shortcutSettings = ShortcutSettings(appPanelMode: .off)

        settings.shelfGestureEnabled = true
        XCTAssertTrue(model.accessibilityRequired)
        settings.shelfGestureEnabled = false

        gestures.enabled = true
        settings.windowGestureSettings = gestures
        XCTAssertTrue(model.accessibilityRequired)
        gestures.enabled = false
        settings.windowGestureSettings = gestures

        settings.shelfNotificationBadges = true
        XCTAssertTrue(model.accessibilityRequired)
        settings.shelfNotificationBadges = false

        XCTAssertFalse(model.accessibilityRequired)
        XCTAssertFalse(model.sidebarWarning(for: .general))
    }

    @MainActor func testAppPanelOnlyModeConfirmationPromptAndImmediateTurnOff() {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.test.app-panel-only-prompt." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite)
        let settings = controller.settings
        defer {
            settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let settingsWindow = SettingsWindow(controller: controller)
        defer { settingsWindow.window.orderOut(nil) }
        let model = settingsWindow.model

        XCTAssertFalse(settings.appPanelOnlyMode)
        XCTAssertNil(settingsWindow.navigation.prompt)

        model.appPanelOnlyMode.wrappedValue = true
        XCTAssertFalse(settings.appPanelOnlyMode)
        XCTAssertEqual(settingsWindow.navigation.prompt, .enableAppPanelOnly)

        settingsWindow.navigation.answer?(.enableAppPanelOnly, false)
        XCTAssertNil(settingsWindow.navigation.prompt)
        XCTAssertFalse(settings.appPanelOnlyMode)

        let beforeAcceptRevision = model.revision
        model.appPanelOnlyMode.wrappedValue = true
        XCTAssertEqual(settingsWindow.navigation.prompt, .enableAppPanelOnly)
        settingsWindow.navigation.answer?(.enableAppPanelOnly, true)
        XCTAssertNil(settingsWindow.navigation.prompt)
        XCTAssertTrue(settings.appPanelOnlyMode)
        XCTAssertTrue(model.appPanelOnlyMode.wrappedValue)
        XCTAssertNotEqual(model.revision, beforeAcceptRevision)

        settingsWindow.confirmEnableAppPanelOnly()
        XCTAssertNil(settingsWindow.navigation.prompt)

        let beforeTurnOffRevision = model.revision
        model.appPanelOnlyMode.wrappedValue = false
        XCTAssertNil(settingsWindow.navigation.prompt)
        XCTAssertFalse(settings.appPanelOnlyMode)
        XCTAssertNotEqual(model.revision, beforeTurnOffRevision)

        let standalone = SettingsPanelModel(settings: settings, controller: controller)
        standalone.refresh()
        let beforeStandaloneRevision = standalone.revision
        standalone.appPanelOnlyMode.wrappedValue = true
        XCTAssertTrue(settings.appPanelOnlyMode)
        XCTAssertNotEqual(standalone.revision, beforeStandaloneRevision)
        standalone.appPanelOnlyMode.wrappedValue = false
        XCTAssertFalse(settings.appPanelOnlyMode)
    }
}
