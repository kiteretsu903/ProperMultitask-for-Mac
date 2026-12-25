import AppKit
import ObjectiveC.runtime
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class TaskbarGlassAppearanceTests: XCTestCase {
    func testGlassInheritsAppearanceUntilEachSurfaceHasAnExplicitChoice() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Native glass requires macOS 26") }
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertNil(settings.barStyle.appearance)
        XCTAssertEqual(settings.shelfAppearance,.system)
        settings.liquidGlassEnabled = false
        XCTAssertTrue(settings.barStyle.dark)
        XCTAssertEqual(settings.shelfAppearance,.dark)
        settings.theme = "black"
        settings.shelfAppearance = .light
        settings.liquidGlassEnabled = true
        let restored = Settings(suite:suite)
        XCTAssertEqual(restored.barStyle.appearance?.name,.darkAqua)
        XCTAssertEqual(restored.shelfAppearance,.light)
    }

    func testShelfKeepsActiveGlassAcrossTheGenieWrapper() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass requires macOS 26") }
        _ = NSApplication.shared
        let selector = NSSelectorFromString("_hasActiveAppearance")
        XCTAssertTrue(TaskbarGlassAppearance.isShelfInstalled)
        let panel = ShelfPanel(contentRect:CGRect(x:0,y:0,width:1000,height:800),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        panel.contentView = host
        typealias Appearance = @convention(c) (AnyObject,Selector) -> ObjCBool
        let original = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(NSPanel.self,selector)),to:Appearance.self)
        let actual = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(ShelfPanel.self,selector)),to:Appearance.self)
        XCTAssertEqual(actual(panel,selector).boolValue,original(panel,selector).boolValue)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        XCTAssertTrue(actual(panel,selector).boolValue)
        let surface = ShelfGenieSurface(frame:panel.contentLayoutRect)
        panel.contentView = surface
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        XCTAssertTrue(actual(panel,selector).boolValue)
        XCTAssertFalse(panel.isKeyWindow)
        surface.restoreForMaterialChange()
        canvas.style(.init(),appearance:.light)
        XCTAssertEqual(actual(panel,selector).boolValue,original(panel,selector).boolValue)
        surface.detach()
    }

    func testStickiesAndPreviewPanelsKeepActiveGlassWhenInactive() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass requires macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 80, y: screen.frame.minY + 40, width: 32, height: 32)
        let selector = NSSelectorFromString("_hasActiveAppearance")
        typealias Appearance = @convention(c) (AnyObject,Selector) -> ObjCBool
        let original = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(NSPanel.self,selector)),to:Appearance.self)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stickies-glass-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stickies = StickiesController(url: dir.appendingPathComponent("stickies.json"))
        await stickies.loadNow()
        defer { stickies.hide(animated: false) }

        stickies.toggle(at: anchor, on: screen, style: TaskbarStyle(renderingMode: .liquidGlass), cardSize: .standard)
        let stickiesPanel = try XCTUnwrap(stickies.panel)
        stickiesPanel.resignKey()
        let stickiesActual = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(StickiesPanel.self,selector)),to:Appearance.self)
        XCTAssertTrue(TaskbarGlassAppearance.isStickiesInstalled)
        XCTAssertFalse(stickiesPanel.isKeyWindow)
        XCTAssertTrue(stickiesActual(stickiesPanel,selector).boolValue)

        stickies.applyStyle(TaskbarStyle(renderingMode: .normal), cardSize: .standard)
        XCTAssertEqual(stickiesActual(stickiesPanel,selector).boolValue,original(stickiesPanel,selector).boolValue)
        stickies.applyStyle(TaskbarStyle(renderingMode: .liquidGlass), cardSize: .standard)
        XCTAssertTrue(stickiesActual(stickiesPanel,selector).boolValue)

        let item = TrackedWindow(identity: .init(pid: 42, launched: 1, windowID: 1),
                                 appName: "Fixture", bundleID: "test.glass-appearance",
                                 title: "Window 1", frame: NSRect(x: 100, y: 100, width: 480, height: 320),
                                 spaces: [], minimized: false, appHidden: false, focused: false)
        let image = NSImage(size: item.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        _ = await snapshots.capture(item.identity)
        let preview = PreviewController()
        defer { preview.hide(animated: false) }

        preview.show(windows: [item], anchor: anchor, screen: screen, snapshots: snapshots,
                     style: TaskbarStyle(renderingMode: .liquidGlass), previewHeight: 180,
                     isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        let previewPanel = try XCTUnwrap(preview.panel)
        let previewActual = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(PreviewPanel.self,selector)),to:Appearance.self)
        XCTAssertTrue(TaskbarGlassAppearance.isPreviewInstalled)
        XCTAssertFalse(previewPanel.isKeyWindow)
        XCTAssertTrue(previewActual(previewPanel,selector).boolValue)

        preview.applyStyle(TaskbarStyle(renderingMode: .normal))
        XCTAssertEqual(previewActual(previewPanel,selector).boolValue,original(previewPanel,selector).boolValue)
        preview.applyStyle(TaskbarStyle(renderingMode: .liquidGlass))
        XCTAssertTrue(previewActual(previewPanel,selector).boolValue)
    }

    func testActionCenterPopoverRedesignAndCoreAnimation() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let parent = NSPanel(
            contentRect: NSRect(x: screen.visibleFrame.minX + 100, y: screen.visibleFrame.minY + 120, width: 640, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        parent.orderFrontRegardless()
        defer { parent.orderOut(nil) }

        let popover = ShelfAlertPopover()
        let anchor = NSRect(x: parent.frame.minX + 140, y: parent.frame.maxY - 64, width: 36, height: 36)
        let oneAlert = SetupAlertItem.build(from: [.trackpadGestureConflict])
        popover.show(anchoredTo: anchor, in: parent, alerts: oneAlert, usesLiquidGlass: true, appearance: NSAppearance(named: .aqua))

        let popPanel = try XCTUnwrap(popover.window as? ShelfAlertPopoverPanel)
        XCTAssertTrue(popover.isShown)
        XCTAssertTrue(popPanel.isVisible)
        XCTAssertFalse(popPanel.hasShadow)

        if #available(macOS 26.0, *) {
            let selector = NSSelectorFromString("_hasActiveAppearance")
            typealias Appearance = @convention(c) (AnyObject, Selector) -> ObjCBool
            let actual = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(ShelfAlertPopoverPanel.self, selector)), to: Appearance.self)
            XCTAssertTrue(TaskbarGlassAppearance.isAlertPopoverInstalled)
            XCTAssertTrue(actual(popPanel, selector).boolValue)
        }

        let motionLayer = try XCTUnwrap(popPanel.contentView?.subviews.first?.layer)
        XCTAssertNotNil(motionLayer.animation(forKey: "action-center-opacity"))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertNotNil(motionLayer.animation(forKey: "action-center-transform"))
        }

        XCTAssertTrue(popover.containsScreenPoint(NSPoint(x: popPanel.frame.midX, y: popPanel.frame.midY)))
        XCTAssertFalse(popover.containsScreenPoint(NSPoint(x: popPanel.frame.minX + 4, y: popPanel.frame.maxY - 4)))

        let singleHeight = popPanel.frame.height
        let twoAlerts = SetupAlertItem.build(from: [.accessibility, .trackpadGestureConflict])
        popover.update(alerts: twoAlerts, usesLiquidGlass: false, appearance: NSAppearance(named: .darkAqua))
        XCTAssertGreaterThan(popPanel.frame.height, singleHeight)
        XCTAssertEqual(popPanel.frame.width, ShelfAlertPopover.cardWidth + ShelfAlertPopover.shadowInset * 2, accuracy: 0.5)

        XCTAssertNotEqual(NotificationBadgeStyle.actionFill(dark: false), NotificationBadgeStyle.fill(dark: false))
        XCTAssertNotEqual(NotificationBadgeStyle.actionFill(dark: true), NotificationBadgeStyle.fill(dark: true))

        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        canvas.setSetupAlertCount(0)
        XCTAssertEqual(canvas.alertCount, 0)
        XCTAssertTrue(canvas.actionCenterButton.isHidden)
        canvas.setSetupAlertCount(2)
        XCTAssertEqual(canvas.alertCount, 2)
        XCTAssertFalse(canvas.actionCenterButton.isHidden)

        popover.dismiss(animated: true)
        popover.dismiss(animated: true)
        XCTAssertFalse(popover.isShown)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertNotNil(motionLayer.animation(forKey: "action-center-opacity"))
            XCTAssertNotNil(motionLayer.animation(forKey: "action-center-transform"))
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertFalse(popPanel.isVisible)

        // Reopening mid-close cancels pending dismiss order-out cleanly.
        popover.show(anchoredTo: anchor, in: parent, alerts: oneAlert, usesLiquidGlass: false, appearance: nil)
        XCTAssertTrue(popover.isShown)
        popover.dismiss(animated: true)
        popover.show(anchoredTo: anchor, in: parent, alerts: oneAlert, usesLiquidGlass: false, appearance: nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertTrue(popover.isShown)
        XCTAssertTrue(popPanel.isVisible)

        popover.dismiss(animated: false)
        XCTAssertFalse(popover.isShown)
        XCTAssertFalse(popPanel.isVisible)
    }
}
