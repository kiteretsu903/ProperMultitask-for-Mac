import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowActionFeedbackTests: XCTestCase {
    @MainActor func testRestoreMovesDotImmediatelyWithoutMutatingInventory() throws {
        try withController { controller, old, target in
            var target = target; target.minimized = true; target.appHidden = true
            controller.windows = [old,target]
            controller.presentFocusFeedback(.focused(target.identity))
            XCTAssertFalse(controller.selectedForFeedback([old]))
            XCTAssertTrue(controller.selectedForFeedback([target]))
            XCTAssertFalse(controller.parkedForFeedback([target]))
            XCTAssertTrue(controller.windows[1].minimized,"Optimism must not overwrite system truth")
            XCTAssertTrue(controller.windows[0].focused)
        }
    }

    @MainActor func testMinimizeSurvivesOldStateUntilActualMinimizeIsObserved() throws {
        try withController { controller, old, target in
            var now: TimeInterval = 0
            controller.focusFeedbackClock = { now }
            let revision = controller.presentFocusFeedback(.minimized(old.identity))
            XCTAssertFalse(controller.selectedForFeedback([old]))
            XCTAssertTrue(controller.parkedForFeedback([old]))
            XCTAssertTrue(controller.acceptScan(scan([old,target]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertEqual(controller.focusFeedback,.minimized(old.identity))
            var unfocused = old; unfocused.focused = false
            XCTAssertTrue(controller.acceptScan(scan([unfocused,target]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertEqual(controller.focusFeedback,.minimized(old.identity),"Losing focus alone is not a minimize acknowledgement")
            unfocused.minimized = true
            XCTAssertTrue(controller.acceptScan(scan([unfocused,target]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertNotNil(controller.focusFeedback)
            now = 0.7
            XCTAssertTrue(controller.acceptScan(scan([unfocused,target]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertNil(controller.focusFeedback)
            XCTAssertTrue(controller.parkedForFeedback([unfocused]))
        }
    }

    @MainActor func testScanStartedBeforeClickCannotAcknowledgeNewRequest() throws {
        try withController { controller, old, target in
            var now: TimeInterval = 0
            controller.focusFeedbackClock = { now }
            let beforeClick = controller.focusFeedbackRevision
            controller.presentFocusFeedback(.focused(target.identity))
            var focused = target; focused.focused = true
            XCTAssertTrue(controller.acceptScan(scan([old,focused]),spaceRevision: controller.spaceRevision,feedbackRevision: beforeClick))
            XCTAssertEqual(controller.focusFeedback,.focused(target.identity))
            let revision = controller.focusFeedbackRevision
            XCTAssertTrue(controller.acceptScan(scan([old,focused]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertNotNil(controller.focusFeedback)
            now = 0.7
            XCTAssertTrue(controller.acceptScan(scan([old,focused]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertNil(controller.focusFeedback)
        }
    }

    @MainActor func testUnrelatedScopedScanCannotConfirmRetainedWindow() throws {
        try withController { controller, old, target in
            let revision = controller.presentFocusFeedback(.focused(old.identity))
            var result = scan([target]); result.runningPIDs = [old.identity.pid,target.identity.pid]
            result.scannedPIDs = [target.identity.pid]
            XCTAssertTrue(controller.acceptScan(result,spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertEqual(controller.focusFeedback,.focused(old.identity))
        }
    }

    @MainActor func testLatestClickWinsOverOlderFailureAndTimeout() throws {
        try withController { controller, old, target in
            let first = controller.presentFocusFeedback(.minimized(old.identity))
            let second = controller.presentFocusFeedback(.focused(target.identity))
            controller.completeFocusFeedback(revision: first,succeeded: false)
            controller.expireFocusFeedback(revision: first)
            XCTAssertEqual(controller.focusFeedback,.focused(target.identity))
            controller.completeFocusFeedback(revision: second,succeeded: true)
            XCTAssertEqual(controller.focusFeedback,.focused(target.identity),"AX acceptance still awaits observed system state")
            controller.completeFocusFeedback(revision: second,succeeded: false)
            XCTAssertEqual(controller.focusFeedback,.focused(target.identity),"A transient AX failure requires a state recheck")
            controller.expireFocusFeedback(revision: second)
            XCTAssertNil(controller.focusFeedback)
            XCTAssertTrue(controller.selectedForFeedback([old]))
            XCTAssertFalse(controller.selectedForFeedback([target]))
        }
    }

    @MainActor func testTimeoutReconcilesToLatestSystemResult() throws {
        try withController { controller, old, target in
            let revision = controller.presentFocusFeedback(.focused(target.identity))
            var observed = target; observed.minimized = true
            XCTAssertTrue(controller.acceptScan(scan([old,observed]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertFalse(controller.parkedForFeedback([observed]))
            controller.expireFocusFeedback(revision: revision)
            XCTAssertNil(controller.focusFeedback)
            XCTAssertTrue(controller.selectedForFeedback([old]))
            XCTAssertTrue(controller.parkedForFeedback([observed]))
        }
    }

    @MainActor func testRetiredWindowCancelsFeedback() throws {
        try withController { controller, old, _ in
            controller.presentFocusFeedback(.minimized(old.identity))
            controller.retireApplication(old.identity.pid)
            XCTAssertNil(controller.focusFeedback)
        }
    }

    @MainActor func testImmediateFeedbackDimsMinimizedAndRestoresFocusedCapsule() throws {
        try withController { controller, old, target in
            guard let display = DisplayState.read().first else { return XCTFail("Requires a display") }
            let panel = BarPanel(display: display,readPresentationSpace: { nil },attachFullscreenSpace: { _,_ in },
                                 attachDesktopSpace: { _,_ in },readDesktopMembership: { _ in [] },readOrdinaryDesktopSpaces: { [] })
            defer { panel.orderOut(nil) }
            controller.panels[display.geometry.id] = panel
            let button = TaskButton(); button.frame = NSRect(x: 0,y: 0,width: 200,height: 32)
            button.text = "Fixture"; button.reorderItem = LayoutItem(app: old.bundleID,windows: [old.token])
            button.selected = true; button.applyStyle(TaskbarStyle(layout: .floating))
            panel.buttons = [button]
            let surface = button.subviews.compactMap { $0 as? ControlSurface }.first!
            XCTAssertTrue(surface.focusDotVisible)
            XCTAssertEqual(surface.focusDotFrame.width,8)
            controller.presentFocusFeedback(.minimized(old.identity))
            XCTAssertFalse(surface.focusDotVisible)
            XCTAssertEqual(surface.label.textColor,.secondaryLabelColor)
            XCTAssertEqual(surface.iconView.alphaValue,0.6)
            controller.presentFocusFeedback(.focused(old.identity))
            XCTAssertTrue(surface.focusDotVisible)
            XCTAssertEqual(surface.label.textColor,.labelColor)
            XCTAssertEqual(surface.iconView.alphaValue,1)
            controller.presentFocusFeedback(.focused(target.identity))
            XCTAssertFalse(surface.focusDotVisible)
            XCTAssertEqual(surface.label.textColor,.labelColor)
            XCTAssertEqual(surface.iconView.alphaValue,1)
        }
    }

    @MainActor func testRecordedRestoreBounceKeepsDotUntilStable() throws {
        try withController { controller, old, target in
            var now: TimeInterval = 0
            controller.focusFeedbackClock = { now }
            var restored = target; restored.focused = true
            var minimized = target; minimized.minimized = true
            let revision = controller.presentFocusFeedback(.focused(target.identity))
            // Reproduce bug22: restored at first, then stale minimized around 0.4s.
            for (time,window) in [(0.05,restored),(0.25,restored),(0.40,minimized),(0.50,restored),(0.66,restored)] {
                now = time
                XCTAssertTrue(controller.acceptScan(scan([old,window]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
                XCTAssertEqual(controller.focusFeedback,.focused(target.identity))
                XCTAssertTrue(controller.selectedForFeedback([window]))
                XCTAssertFalse(controller.parkedForFeedback([window]))
            }
            now = 0.72
            XCTAssertTrue(controller.acceptScan(scan([old,restored]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertNil(controller.focusFeedback)
            XCTAssertTrue(controller.selectedForFeedback([restored]))
        }
    }

    @MainActor func testTransientRaiseFailureCanStillConfirmRestore() throws {
        try withController { controller, old, target in
            var now: TimeInterval = 0
            controller.focusFeedbackClock = { now }
            let revision = controller.presentFocusFeedback(.focused(target.identity))
            controller.completeFocusFeedback(revision: revision,succeeded: false)
            XCTAssertTrue(controller.selectedForFeedback([target]))
            var restored = target; restored.focused = true
            now = 0.5
            XCTAssertTrue(controller.acceptScan(scan([old,restored]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            now = 0.75
            XCTAssertTrue(controller.acceptScan(scan([old,restored]),spaceRevision: controller.spaceRevision,feedbackRevision: revision))
            XCTAssertNil(controller.focusFeedback)
            XCTAssertTrue(controller.selectedForFeedback([restored]))
        }
    }

    @MainActor func testContradictoryFrontAppCannotConfirmFocus() throws {
        try withController { controller, old, target in
            var now: TimeInterval = 0
            controller.focusFeedbackClock = { now }
            let revision = controller.presentFocusFeedback(.focused(target.identity))
            var restored = target; restored.focused = true
            var result = scan([old,restored]); result.frontPID = old.identity.pid
            for time in [0.1,0.8] {
                now = time
                XCTAssertTrue(controller.acceptScan(result,spaceRevision: controller.spaceRevision,feedbackRevision: revision))
                XCTAssertEqual(controller.focusFeedback,.focused(target.identity))
            }
        }
    }

    private func scan(_ windows: [TrackedWindow]) -> WindowScan {
        WindowScan(windows: windows,successfulPIDs: Set(windows.map { $0.identity.pid }),
                   runningPIDs: Set(windows.map { $0.identity.pid }),activeSpaces: [:],confirmedClosed: [],
                   serverWindowIDs: Set(windows.map { $0.identity.windowID }),fullscreenSurfaces: [],frontPID: nil,presentingPID: nil)
    }
    @MainActor private func withController(_ body: (TaskbarController,TrackedWindow,TrackedWindow) throws -> Void) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.action-feedback-test."+UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,readActiveSpaces: { [:] })
        let old = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),appName: "Old",bundleID: "proof.old",
                                title: "Old",frame: CGRect(x: 100,y: 100,width: 440,height: 260),spaces: [1],
                                minimized: false,fullScreen: false,appHidden: false,focused: true)
        var target = old; target.identity = .init(pid: 43,launched: 2,windowID: 2)
        target.appName = "Target"; target.bundleID = "proof.target"; target.focused = false
        controller.windows = [old,target]
        defer {
            controller.stopInventoryRefresh(); controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try body(controller,old,target)
    }
}
