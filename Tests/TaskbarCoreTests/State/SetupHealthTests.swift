import XCTest
@testable import TaskbarCore

final class SetupHealthTests: XCTestCase {
    func testMissingAccessibilitySuppressesInputRecoveryWhilePreservingOtherRootCauses() {
        let summary = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false,
            previewsEnabled: true,
            screenRecordingGranted: false,
            gestureEnabled: true,
            gestureConflict: true,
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
            gestureEnabled: false,
            gestureConflict: false,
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
            gestureEnabled: true,
            gestureConflict: false,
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
            gestureEnabled: false,
            gestureConflict: false,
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
            gestureEnabled: false,
            gestureConflict: false,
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
            gestureEnabled: false,
            gestureConflict: false,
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
}
