import XCTest
@testable import TaskbarCore

final class SetupHealthTests: XCTestCase {
    func testMissingAccessibilitySuppressesInputRecoveryWhilePreservingOtherRootCauses() {
        let summary = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false,
            previewsEnabled: true,
            screenRecordingGranted: false,
            windowGestureEnabled: true,
            windowGestureConflict: true,
            loginAtLoginEnabled: true,
            loginNeedsApproval: true,
            shortcutNeedsRecovery: true,
            gestureNeedsRecovery: true
        ))

        XCTAssertEqual(summary.active, [
            .accessibility,
            .screenRecording,
            .trackpadGestureConflict,
            .loginItemsApproval,
        ])
        XCTAssertEqual(summary.visible, summary.active)
        XCTAssertFalse(summary.hasIgnored)
    }

    func testGrantedAccessibilitySurfacesInputRecoveryWhenShortcutOrGestureNeedsRetry() {
        let shortcutIssue = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: true,
            previewsEnabled: false,
            screenRecordingGranted: false,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: true,
            gestureNeedsRecovery: false
        ))
        XCTAssertEqual(shortcutIssue.active, [.inputRecovery])

        let gestureIssue = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: true,
            previewsEnabled: true,
            screenRecordingGranted: true,
            loginAtLoginEnabled: true,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: false,
            gestureNeedsRecovery: true
        ))
        XCTAssertEqual(gestureIssue.active, [.inputRecovery])
    }

    func testDismissedAlertsHideVisibleItemsWithoutDroppingActiveOrIgnoredFlag() {
        let summary = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false,
            previewsEnabled: true,
            screenRecordingGranted: false,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: false,
            gestureNeedsRecovery: false,
            dismissed: [SetupAlertID.screenRecording.rawValue]
        ))

        XCTAssertEqual(summary.active, [.accessibility, .screenRecording])
        XCTAssertEqual(summary.visible, [.accessibility])
        XCTAssertTrue(summary.hasIgnored)
    }

    func testWindowGestureEngineAndConflictAlerts() {
        let missingEngine = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: true,
            previewsEnabled: false,
            screenRecordingGranted: false,
            windowGestureEnabled: true,
            windowGestureConflict: true,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: false,
            gestureNeedsRecovery: false,
            windowGestureNeedsRecovery: true,
            windowGestureNeedsEngine: true
        ))
        XCTAssertEqual(missingEngine.active, [.trackpadGestureConflict, .windowGestureEngine, .inputRecovery])

        let automaticMacOSUniversalOnly = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: true,
            previewsEnabled: false,
            screenRecordingGranted: false,
            windowGestureEnabled: true,
            windowGestureConflict: false,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: false,
            gestureNeedsRecovery: false,
            windowGestureNeedsRecovery: false,
            windowGestureNeedsEngine: false
        ))
        XCTAssertTrue(automaticMacOSUniversalOnly.active.isEmpty)
    }

    func testAppPanelOnlySuppressesScreenRecordingAndGatesAccessibility() {
        let noPermissionNeeded = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false,
            previewsEnabled: true,
            screenRecordingGranted: false,
            windowGestureEnabled: false,
            windowGestureConflict: false,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: false,
            gestureNeedsRecovery: false,
            appPanelOnly: true,
            accessibilityRequired: false
        ))
        XCTAssertTrue(noPermissionNeeded.active.isEmpty)

        let carbonShortcutRecoveryWithoutAX = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false,
            previewsEnabled: true,
            screenRecordingGranted: false,
            windowGestureEnabled: false,
            windowGestureConflict: false,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: true,
            gestureNeedsRecovery: false,
            appPanelOnly: true,
            accessibilityRequired: false
        ))
        XCTAssertEqual(carbonShortcutRecoveryWithoutAX.active, [.inputRecovery])

        let requiresAccessibilityAndWindowGestures = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false,
            previewsEnabled: true,
            screenRecordingGranted: false,
            windowGestureEnabled: true,
            windowGestureConflict: true,
            loginAtLoginEnabled: true,
            loginNeedsApproval: true,
            shortcutNeedsRecovery: true,
            gestureNeedsRecovery: false,
            windowGestureNeedsRecovery: true,
            windowGestureNeedsEngine: true,
            appPanelOnly: true,
            accessibilityRequired: true
        ))
        XCTAssertEqual(requiresAccessibilityAndWindowGestures.active, [
            .accessibility,
            .trackpadGestureConflict,
            .windowGestureEngine,
            .loginItemsApproval,
        ])

        let grantedWithWindowGestureRecovery = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: true,
            previewsEnabled: true,
            screenRecordingGranted: false,
            windowGestureEnabled: true,
            windowGestureConflict: false,
            loginAtLoginEnabled: false,
            loginNeedsApproval: false,
            shortcutNeedsRecovery: false,
            gestureNeedsRecovery: false,
            windowGestureNeedsRecovery: true,
            windowGestureNeedsEngine: false,
            appPanelOnly: true,
            accessibilityRequired: true
        ))
        XCTAssertEqual(grantedWithWindowGestureRecovery.active, [.inputRecovery])
    }
}
