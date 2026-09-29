import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class PreviewHoverSuppressionTests: XCTestCase {
    @MainActor func testClickCancelsQueuedHoverAndStationaryReentryStaysSuppressed() throws {
        try withFixture { controller, display, panel, button, window in
            let point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button: button,display: display)
            let pending = try XCTUnwrap(controller.hover)
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            XCTAssertTrue(pending.isCancelled)
            XCTAssertNil(controller.hover)
            for _ in 0..<5 {
                // Inventory refreshes recreate tracking areas without physical movement.
                controller.updatePreviewHoverSuppression(at: point)
                controller.scheduleHoverPreview([window],button: button,display: display)
                XCTAssertNil(controller.hover)
                XCTAssertTrue(controller.isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: point))
            }
            XCTAssertNil(controller.preview.panel)
        }
    }

    @MainActor func testLeavingAndReturningSchedulesPreviewAgain() throws {
        try withFixture { controller, display, _, button, window in
            let point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            controller.updatePreviewHoverSuppression(at: NSPoint(x: point.x,y: point.y+100))
            XCTAssertFalse(controller.isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: point))
            controller.scheduleHoverPreview([window],button: button,display: display)
            XCTAssertNotNil(controller.hover)
        }
    }

    @MainActor func testPreviewActuallyAppearsAfterExitAndReentry() throws {
        try withFixture { controller, display, panel, button, window in
            panel.orderFrontRegardless()
            let point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button: button,display: display)
            let oldWork = try XCTUnwrap(controller.hover)
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            oldWork.perform()
            XCTAssertNil(controller.preview.panel)
            controller.updatePreviewHoverSuppression(at: NSPoint(x: point.x,y: point.y+100))
            controller.scheduleHoverPreview([window],button: button,display: display)
            try XCTUnwrap(controller.hover).perform()
            XCTAssertNotNil(controller.preview.panel)
            XCTAssertEqual(controller.preview.cards.count,1)
        }
    }

    @MainActor func testNeighborHoverIsNotBlocked() throws {
        try withFixture { controller, display, panel, button, window in
            let neighbor = TaskButton(); neighbor.frame = NSRect(x: 220,y: 0,width: 180,height: 32)
            neighbor.setAccessibilityIdentifier("window-neighbor")
            panel.background.controls.addSubview(neighbor); panel.buttons.append(neighbor)
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            let point = center(controller.screenRect(neighbor))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button: neighbor,display: display)
            XCTAssertNotNil(controller.hover)
            XCTAssertFalse(controller.isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: center(controller.screenRect(button))))
        }
    }

    @MainActor func testRebuiltButtonKeepsSuppressionByIdentity() throws {
        try withFixture { controller, display, panel, button, window in
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            let replacement = TaskButton(); replacement.frame = button.frame
            replacement.setAccessibilityIdentifier(button.accessibilityIdentifier())
            button.removeFromSuperview()
            panel.background.controls.addSubview(replacement); panel.buttons = [replacement]
            let point = center(controller.screenRect(replacement))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button: replacement,display: display)
            XCTAssertNil(controller.hover)
            XCTAssertTrue(controller.isPreviewHoverSuppressed(button: replacement,displayID: display.geometry.id,at: point))
        }
    }

    @MainActor func testRemovedCapsuleCannotLeavePermanentSuppression() throws {
        try withFixture { controller, display, panel, button, window in
            let point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            panel.buttons = []
            controller.updatePreviewHoverSuppression(at: point)
            panel.buttons = [button]
            controller.scheduleHoverPreview([window],button: button,display: display)
            XCTAssertNotNil(controller.hover)
        }
    }

    @MainActor func testExplicitGroupClickStillShowsPreview() throws {
        try withFixture { controller, display, panel, button, window in
            panel.orderFrontRegardless()
            controller.suppressPreviewUntilPointerLeaves(button: button,displayID: display.geometry.id)
            var second = window; second.identity = .init(pid: 42,launched: 1,windowID: 2)
            controller.windows.append(second)
            controller.showPreview([window,second],button: button,display: display)
            XCTAssertEqual(controller.preview.cards.count,2)
            XCTAssertNotNil(controller.preview.panel)
            XCTAssertFalse(controller.isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: center(controller.screenRect(button))))
        }
    }

    @MainActor func testDuplicateEnterAndStationaryExitKeepOriginalDwell() throws {
        try withFixture { controller, display, _, button, window in
            let point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button:button,display:display)
            let work = try XCTUnwrap(controller.hover)
            for _ in 0..<20 {
                controller.scheduleHoverPreview([window],button:button,display:display)
                controller.leaveHoverPreview(button:button)
                XCTAssertTrue(controller.hover === work)
                XCTAssertFalse(work.isCancelled)
            }
        }
    }

    @MainActor func testLateExitFromPreviousCapsuleCannotCancelNewTarget() throws {
        try withFixture { controller, display, panel, button, window in
            panel.orderFrontRegardless()
            let neighbor = TaskButton(); neighbor.frame = NSRect(x:220,y:0,width:180,height:32)
            neighbor.setAccessibilityIdentifier("window-2")
            panel.background.controls.addSubview(neighbor); panel.buttons.append(neighbor)
            var second = window; second.identity = .init(pid:42,launched:1,windowID:2)
            controller.windows.append(second)
            var point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button:button,display:display)
            let first = try XCTUnwrap(controller.hover)
            point = center(controller.screenRect(neighbor))
            controller.scheduleHoverPreview([second],button:neighbor,display:display)
            let next = try XCTUnwrap(controller.hover)
            controller.leaveHoverPreview(button:button)
            XCTAssertTrue(first.isCancelled)
            XCTAssertFalse(next.isCancelled)
            XCTAssertTrue(controller.hover === next)
            next.perform()
            XCTAssertEqual(controller.preview.cards.map(\.identity),[second.identity])
            point.y += 100
            controller.leaveHoverPreview(button:neighbor)
            XCTAssertNil(controller.hover)
        }
    }

    @MainActor func testPointerMonitorRecoversMissedEnterWithoutRestartingIt() throws {
        try withFixture { controller, display, panel, button, window in
            panel.orderFrontRegardless()
            var point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            var enters = 0
            button.enter = {
                enters += 1
                controller.scheduleHoverPreview([window],button:button,display:display)
            }
            defer { button.enter = nil }
            controller.trackingMenu = true
            controller.reconcilePreviewHover()
            XCTAssertNil(controller.hover,"Menu tracking must not open previews underneath it")
            controller.trackingMenu = false
            controller.reconcilePreviewHover()
            let work = try XCTUnwrap(controller.hover)
            for _ in 0..<20 { controller.reconcilePreviewHover() }
            XCTAssertEqual(enters,1); XCTAssertTrue(controller.hover === work)
            point.y += 100
            controller.reconcilePreviewHover()
            XCTAssertTrue(work.isCancelled); XCTAssertNil(controller.hover)
        }
    }

    @MainActor func testAppPanelHoverDismissesVisiblePreviewWithoutHideDelayAndAllowsReturn() throws {
        try withFixture { controller, display, panel, button, window in
            panel.shelfButton.frame = NSRect(x: 410,y: 0,width: 32,height: 32)
            panel.orderFrontRegardless()
            controller.settings.previewHideDelay = 5_000
            var point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button: button,display: display)
            try XCTUnwrap(controller.hover).perform()
            XCTAssertNotNil(controller.preview.panel)
            XCTAssertNotNil(controller.previewDismissTimer)
            point = center(controller.screenRect(panel.shelfButton))
            controller.reconcilePreviewHover()
            XCTAssertNil(controller.preview.panel,"Begin closing in the same pointer event, without the hide delay")
            XCTAssertNil(controller.previewDismissTimer)
            XCTAssertNil(controller.hover)
            point = center(controller.screenRect(button))
            controller.scheduleHoverPreview([window],button: button,display: display)
            try XCTUnwrap(controller.hover).perform()
            XCTAssertNotNil(controller.preview.panel,"Returning must not leave preview permanently suppressed")
        }
    }

    @MainActor func testAppPanelHoverCancelsQueuedPreviewEvenWhenOldExitArrivesLater() throws {
        try withFixture { controller, display, panel, button, window in
            panel.shelfButton.frame = NSRect(x: 410,y: 0,width: 32,height: 32)
            panel.orderFrontRegardless()
            var point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.scheduleHoverPreview([window],button: button,display: display)
            let oldWork = try XCTUnwrap(controller.hover)
            point = center(controller.screenRect(panel.shelfButton))
            controller.reconcilePreviewHover()
            controller.leaveHoverPreview(button: button)
            XCTAssertTrue(oldWork.isCancelled)
            oldWork.perform()
            XCTAssertNil(controller.preview.panel)
            XCTAssertNil(controller.hover)
            XCTAssertNil(controller.previewDismissTimer)
        }
    }

    @MainActor func testDismissTimerRecoversMissedAppPanelEnter() throws {
        try withFixture { controller, display, panel, button, window in
            panel.shelfButton.frame = NSRect(x: 410,y: 0,width: 32,height: 32)
            panel.orderFrontRegardless()
            var point = center(controller.screenRect(button))
            controller.previewPointerLocation = { point }
            controller.showPreview([window],button: button,display: display)
            let timer = try XCTUnwrap(controller.previewDismissTimer)
            point = center(controller.screenRect(panel.shelfButton))
            timer.fire()
            XCTAssertNil(controller.preview.panel)
            XCTAssertFalse(timer.isValid)
            XCTAssertNil(controller.previewDismissTimer)
        }
    }

    @MainActor func testPreviewAndTravelCorridorDoNotDismissOnPointerReconciliation() throws {
        try withFixture { controller, display, panel, button, window in
            panel.shelfButton.frame = NSRect(x: 410,y: 0,width: 32,height: 32)
            panel.orderFrontRegardless()
            controller.showPreview([window],button: button,display: display)
            let visible = try XCTUnwrap(controller.preview.panel)
            for point in [NSPoint(x: controller.screenRect(button).midX,y: panel.frame.maxY + 2),center(visible.frame)] {
                controller.previewPointerLocation = { point }
                controller.reconcilePreviewHover()
                XCTAssertTrue(controller.preview.panel === visible)
            }
            panel.orderOut(nil)
            let point = center(controller.screenRect(panel.shelfButton))
            XCTAssertFalse(controller.dismissPreviewOverAppPanel(at: point),"A hidden desktop's launcher must not dismiss the current preview")
        }
    }

    private func center(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX,y: rect.midY) }
    @MainActor private func withFixture(_ body: (TaskbarController,DisplayState,BarPanel,TaskButton,TrackedWindow) throws -> Void) throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires a display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.preview-hover-test."+UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,readActiveSpaces: { [:] },snapshotService:SnapshotService(permission:{ false }))
        controller.settings.previews = true
        let panel = BarPanel(display: display,readPresentationSpace: { nil },attachFullscreenSpace: { _,_ in },
                             attachDesktopSpace: { _,_ in },readDesktopMembership: { _ in [] },readOrdinaryDesktopSpaces: { [] })
        controller.panels[display.geometry.id] = panel
        let button = TaskButton(); button.frame = NSRect(x: 20,y: 0,width: 180,height: 32)
        button.setAccessibilityIdentifier("window-1")
        panel.background.controls.addSubview(button); panel.buttons = [button]
        let window = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),appName: "Fixture",bundleID: "test.fixture",
                                   title: "Fixture",frame: CGRect(x: 100,y: 100,width: 440,height: 260),spaces: [],
                                   minimized: false,fullScreen: false,appHidden: false,focused: true)
        controller.windows = [window]
        defer {
            controller.cancelPreviewHover(); controller.preview.hide(animated: false)
            controller.previewDismissTimer?.invalidate()
            controller.stopInventoryRefresh(); controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            panel.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try body(controller,display,panel,button,window)
    }
}
