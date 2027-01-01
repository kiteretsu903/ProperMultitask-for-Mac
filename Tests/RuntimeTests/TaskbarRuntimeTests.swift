import AppKit
import XCTest
@testable import ProperMultitask
@testable import TaskbarCore

@MainActor final class TaskbarRuntimeTests: XCTestCase {
    private func makeController() -> (TaskbarController, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("taskbar-rt-" + UUID().uuidString)
        let suite = "app.propermultitask.taskbar-rt." + UUID().uuidString
        let c = TaskbarController(stateDirectory: dir, settingsSuite: suite, readActiveSpaces: { [:] })
        return (c, {
            c.stopOpeningInputs(); c.stopInventoryRefresh()
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.admissionFollowup?.cancel()
            c.fullscreenPointerTimer?.invalidate(); c.desktopPanelCache.removeAll()
            c.panels.values.forEach { $0.stopPresentation() }; c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        })
    }

    private func mouseEvent(_ type: NSEvent.EventType, panel: NSPanel, x: CGFloat = 20, y: CGFloat = 20,
                            modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: modifiers, timestamp: 0,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                           pressure: type == .leftMouseUp ? 0 : 1)!
    }

    private func press(_ button: TaskButton, panel: NSPanel) {
        NSApp.postEvent(mouseEvent(.leftMouseUp, panel: panel), atStart: true)
        button.mouseDown(with: mouseEvent(.leftMouseDown, panel: panel))
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .eventTracking, dequeue: true)
    }

    private func makeWindow(id: UInt32, pid: Int32, app: String, bundleID: String, title: String,
                            frame: NSRect) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: pid, launched: 1, windowID: id), appName: app, bundleID: bundleID,
                      title: title, frame: frame, spaces: [1], minimized: false, appHidden: false, focused: false)
    }

    func testSingleWindowCapsuleClickDismissesHoverPanelsWithoutAnotherPointerEvent() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let (c, cleanup) = makeController()
        defer { cleanup() }
        await c.stickies.loadNow()
        let anchor = NSRect(x: display.screen.frame.midX, y: display.screen.frame.minY + 10, width: 32, height: 26)
        c.displays = [display]
        c.windows = [makeWindow(id: 1, pid: .max, app: "Fixture", bundleID: "test.fixture", title: "Window",
                                frame: display.geometry.frame.insetBy(dx: 100, dy: 100))]
        let bar = c.makePanel(display: display)
        c.panels[display.geometry.id] = bar
        c.renderPanel(bar, on: display, space: 1, preparing: true)
        let click = try XCTUnwrap(bar.buttons.first?.clicked)

        c.runningApps.open(at: anchor, on: display.screen, style: c.settings.style, mode: .hover)
        XCTAssertTrue(c.runningApps.isVisible)
        click()
        XCTAssertFalse(c.runningApps.isVisible)

        c.stickies.open(at: anchor, on: display.screen, style: c.settings.style,
                        cardSize: .standard, customCardHeight: nil, mode: .hover)
        XCTAssertTrue(c.stickies.isVisible)
        click()
        XCTAssertFalse(c.stickies.isVisible)
    }

    func testFivePointDragConsumesClickAndTargetChangeCancelsPress() {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 40, y: 40, width: 160, height: 80),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let button = TaskButton()
        button.frame = NSRect(x: 0, y: 0, width: 100, height: 40)
        let item = LayoutItem(app: "test.fixture", windows: ["1"])
        button.reorderItem = item
        panel.contentView?.addSubview(button)
        defer { button.clicked = nil; button.reorderStarted = nil; button.reorderEnded = nil; panel.orderOut(nil) }

        var activations = 0, starts = 0, ends = 0
        button.clicked = { activations += 1 }
        button.reorderStarted = { starts += 1; XCTAssertEqual(button.draggedItem, item); button.removeFromSuperview() }
        button.reorderEnded = { ends += 1 }

        press(button, panel: panel)
        button.mouseDragged(with: mouseEvent(.leftMouseDragged, panel: panel, x: 22, y: 22))
        XCTAssertEqual(starts, 0)
        button.mouseDragged(with: mouseEvent(.leftMouseDragged, panel: panel, x: 23, y: 24, modifiers: .option))
        XCTAssertEqual(starts, 1); XCTAssertEqual(ends, 1)
        XCTAssertNil(button.draggedItem); XCTAssertFalse(button.isHighlighted)
        panel.contentView?.addSubview(button)
        button.mouseUp(with: mouseEvent(.leftMouseUp, panel: panel))
        button.mouseDragged(with: mouseEvent(.leftMouseDragged, panel: panel, x: 30))
        XCTAssertEqual(activations, 0); XCTAssertEqual(starts, 1); XCTAssertEqual(ends, 1)

        button.targetTokens = ["1:1:10", "1:1:11"]
        press(button, panel: panel)
        XCTAssertTrue(button.isHighlighted)
        button.targetTokens = ["1:1:10"]
        XCTAssertFalse(button.isHighlighted)
        button.mouseUp(with: mouseEvent(.leftMouseUp, panel: panel))
        XCTAssertEqual(activations, 0)
    }

    func testStaleWindowAndFinderCannotBeForceQuit() throws {
        _ = NSApplication.shared
        let (controller, cleanup) = makeController()
        defer { cleanup() }
        let presenter = AppContextMenuPresenter()
        let frame = NSRect(x: 100, y: 100, width: 480, height: 320)
        let finderID = "com.apple.finder"
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first else {
            throw XCTSkip("Requires a running Finder")
        }
        let finderName = finder.localizedName ?? finderID
        let pinnedMenu = controller.pinnedContextMenu(finderID)
        XCTAssertFalse(pinnedMenu.items.contains { $0.title == L10n.fmt("Quit %@", finderName) || $0.title == L10n.tr("Close All") })

        // Stale launch time is ignored; matching Finder identity reaches RunningAppsMonitor guard.
        controller.notice = ""
        controller.forceQuitWindowApp(makeWindow(id: 99, pid: finder.processIdentifier, app: finderName, bundleID: finderID, title: "Stale", frame: frame))
        XCTAssertEqual(controller.notice, "")

        let launched = try XCTUnwrap(ProcessLaunch.kernelTime(finder.processIdentifier))
        let liveFinder = TrackedWindow(identity: .init(pid: finder.processIdentifier, launched: launched, windowID: 100),
                                       appName: finderName, bundleID: finderID, title: "Live", frame: frame,
                                       spaces: [2], minimized: false, appHidden: false, focused: false)
        controller.forceQuitWindowApp(liveFinder)
        XCTAssertEqual(controller.notice, L10n.tr("The app could not quit."))
        let second = makeWindow(id: 101, pid: finder.processIdentifier, app: finderName, bundleID: finderID, title: "Other", frame: frame)
        for menu in [controller.contextMenu(liveFinder), controller.mergedContextMenu([liveFinder, second])] {
            let titles = presenter.makeMenu(menu).items.map(\.title)
            XCTAssertEqual(titles.filter { $0 == L10n.tr("Close All") }.count, 1)
            XCTAssertFalse(titles.contains(L10n.fmt("Quit %@", finderName)))
            XCTAssertFalse(titles.contains(L10n.fmt("Force Quit %@", finderName)))
        }
    }

    func testReorderPreviewCutoutFollowsMovingCapsuleContoursAndPreservesGroupGaps() throws {
        _ = NSApplication.shared
        let style = TaskbarStyle(layout: .continuous, dark: false, size: .m, renderingMode: .liquidGlass)
        let background = TaskbarBackground(frame: NSRect(x: 0, y: 0, width: 420, height: style.metrics.barHeight))
        background.configure(style)

        let h = style.metrics.controlHeight
        let gap = style.metrics.spacing
        let y = (style.metrics.barHeight - h) / 2
        func makeButton(_ id: String, app: String, x: CGFloat, width: CGFloat) -> TaskButton {
            let b = TaskButton()
            b.wantsLayer = true
            b.frame = NSRect(x: x, y: y, width: width, height: h)
            b.reorderItem = LayoutItem(app: app, windows: [id])
            b.text = app
            b.setAccessibilityIdentifier(id)
            b.applyStyle(style)
            background.controls.addSubview(b)
            return b
        }

        let first = makeButton("a1", app: "AppA", x: 10, width: 100)
        let second = makeButton("a2", app: "AppA", x: 110 + gap, width: 80)
        let neighbor = makeButton("b1", app: "AppB", x: 190 + 2 * gap, width: 120)
        let buttons = [first, second, neighbor]

        background.previewReorder(source: first, buttons: buttons, x: first.frame.minX + 40, boundary: 0, group: false)
        let singleMask = try XCTUnwrap(neighbor.layer?.mask as? CAShapeLayer)
        let singlePath = try XCTUnwrap(singleMask.path)
        XCTAssertTrue(singlePath.contains(CGPoint(x: 2, y: 2), using: .evenOdd))
        XCTAssertTrue(singlePath.contains(CGPoint(x: first.bounds.width - 2, y: 2), using: .evenOdd))
        XCTAssertFalse(singlePath.contains(CGPoint(x: first.bounds.midX, y: 2), using: .evenOdd))
        XCTAssertFalse(singlePath.contains(CGPoint(x: first.bounds.midX, y: first.bounds.midY), using: .evenOdd))

        background.previewReorder(source: first, buttons: buttons, x: first.frame.minX + 30, boundary: 0, group: true)
        let groupMask = try XCTUnwrap(neighbor.layer?.mask as? CAShapeLayer)
        let groupPath = try XCTUnwrap(groupMask.path)
        XCTAssertFalse(groupPath.contains(CGPoint(x: first.bounds.midX, y: first.bounds.midY), using: .evenOdd))
        XCTAssertFalse(groupPath.contains(CGPoint(x: first.bounds.width + gap + second.bounds.midX, y: second.bounds.midY), using: .evenOdd))
        XCTAssertTrue(groupPath.contains(CGPoint(x: first.bounds.width + gap / 2, y: first.bounds.midY), using: .evenOdd))

        _ = background.endReorderPreview()
        XCTAssertNil(neighbor.layer?.mask)
    }
}
