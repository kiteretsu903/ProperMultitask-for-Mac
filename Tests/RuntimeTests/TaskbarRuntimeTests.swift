import AppKit
import XCTest
@testable import ProperMultitask
@testable import TaskbarCore

@MainActor final class TaskbarRuntimeTests: XCTestCase {
    private func makeController(readActiveSpaces: (() -> [String: ActiveSpace])? = nil) -> (TaskbarController, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("taskbar-rt-" + UUID().uuidString)
        let suite = "app.propermultitask.taskbar-rt." + UUID().uuidString
        let c = TaskbarController(stateDirectory: dir, settingsSuite: suite, readActiveSpaces: readActiveSpaces ?? { [:] })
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
                            frame: NSRect, spaces: [UInt64] = [1], focused: Bool = false) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: pid, launched: 1, windowID: id), appName: app, bundleID: bundleID,
                      title: title, frame: frame, spaces: spaces, minimized: false, appHidden: false, focused: focused)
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

    func testLiveButtonReorderPreviewMovesNeighborsAndRestoresSlots() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        let bar = panel.background
        bar.configure(TaskbarStyle())

        let buttons = ["A", "B", "B", "C"].enumerated().map { index, app in
            let b = TaskButton()
            b.frame = NSRect(x: index * 90, y: 2, width: index == 2 ? 60 : 80, height: 32)
            b.setAccessibilityIdentifier("item-\(index)")
            b.reorderItem = LayoutItem(app: app, windows: ["\(index)"])
            bar.controls.addSubview(b)
            b.applyStyle(TaskbarStyle())
            return b
        }
        panel.contentView?.layoutSubtreeIfNeeded(); CATransaction.flush()
        let frames = buttons.map(\.frame)
        panel.buttons = buttons
        let source = buttons[1]

        source.previewReorder(at: 0, boundary: 0, group: true)
        XCTAssertGreaterThan(try XCTUnwrap(buttons[0].layer).transform.m41, 0)
        XCTAssertEqual(source.layer?.transform.m41, -90)
        XCTAssertEqual(buttons[2].layer?.transform.m41, -90)

        source.previewReorder(at: 160, boundary: 240, group: false)
        XCTAssertEqual(buttons[0].layer?.transform.m41, 0)
        XCTAssertLessThan(try XCTUnwrap(buttons[2].layer).transform.m41, 0)
        XCTAssertEqual(buttons.map(\.frame), frames)

        let origins = bar.endReorderPreview()
        XCTAssertEqual(origins["item-1"]?.origin, NSPoint(x: 160, y: 2))
        XCTAssertTrue(buttons.allSatisfy { $0.layer?.zPosition == 0 && $0.layer?.transform.m41 == 0 })
    }

    func testNativeAppMenuOptionForceQuitAndPinnedStates() throws {
        _ = NSApplication.shared
        let (controller, cleanup) = makeController()
        defer { cleanup() }
        let presenter = AppContextMenuPresenter()

        var events: [String] = []
        var sub = AppMenu(); sub.command("Checked", checked: true) { events.append("checked") }
        var custom = AppMenu()
        custom.command("Disabled", enabled: false) { events.append("disabled") }
        custom.divider()
        custom.submenu("Sub", symbol: "folder", sub)
        custom.command("Quit Fixture", alternate: .init(title: "Force Quit Fixture", symbol: "exclamationmark.octagon") {
            events.append("force-quit")
        }) { events.append("quit") }

        let native = presenter.makeMenu(custom)
        XCTAssertFalse(native.autoenablesItems)
        XCTAssertFalse(native.items[0].isEnabled); XCTAssertTrue(native.items[1].isSeparatorItem)
        XCTAssertEqual(native.items[2].submenu?.items.first?.state, .on)
        XCTAssertFalse(native.items[3].isAlternate)
        XCTAssertTrue(native.items[4].isAlternate)
        XCTAssertEqual(native.items[4].keyEquivalentModifierMask, [.option])
        native.performActionForItem(at: 0); native.performActionForItem(at: 3); native.performActionForItem(at: 4)
        native.items[2].submenu?.performActionForItem(at: 0)
        XCTAssertEqual(events, ["quit", "force-quit", "checked"])

        func assertForceQuitPair(in menu: AppMenu, appName: String) throws {
            let built = presenter.makeMenu(menu)
            let idx = try XCTUnwrap(built.items.firstIndex { $0.title == L10n.fmt("Quit %@", appName) })
            XCTAssertLessThan(idx + 1, built.items.count)
            XCTAssertFalse(built.items[idx].isAlternate)
            XCTAssertEqual(built.items[idx + 1].title, L10n.fmt("Force Quit %@", appName))
            XCTAssertTrue(built.items[idx + 1].isAlternate)
            XCTAssertEqual(built.items[idx + 1].keyEquivalentModifierMask, [.option])
        }

        let frame = NSRect(x: 100, y: 100, width: 480, height: 320)
        let w1 = makeWindow(id: 1, pid: 42, app: "Fixture", bundleID: "test.menu", title: "W1", frame: frame, focused: true)
        let w2 = makeWindow(id: 2, pid: 42, app: "Fixture", bundleID: "test.menu", title: "W2", frame: frame)
        try assertForceQuitPair(in: controller.contextMenu(w1, pinned: false), appName: "Fixture")
        try assertForceQuitPair(in: controller.mergedContextMenu([w1, w2], pinned: true), appName: "Fixture")
        XCTAssertFalse(try XCTUnwrap(controller.pinnedContextMenu("test.closed.\(UUID())").items.first { $0.title == L10n.tr("Open") }).enabled)

        let finderID = "com.apple.finder"
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first else {
            throw XCTSkip("Requires a running Finder")
        }
        let finderName = finder.localizedName ?? finderID
        let pinnedMenu = controller.pinnedContextMenu(finderID)
        XCTAssertFalse(pinnedMenu.items.contains { $0.title == L10n.fmt("Quit %@", finderName) || $0.title == L10n.tr("Close All") })
        XCTAssertTrue(pinnedMenu.items.contains { $0.title == L10n.tr("Open") && $0.enabled })
        XCTAssertFalse(pinnedMenu.items.contains { $0.title == L10n.tr("Close Window") && $0.enabled })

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
        let card = PreviewCard(window: liveFinder, status: "", style: TaskbarStyle(), size: frame.size,
                               imageHeight: 180, list: nil, icon: nil)
        XCTAssertEqual(card.quitTitle, L10n.tr("Close All"))
        XCTAssertEqual(card.actionLabel(.quitApp), L10n.tr("Close All Finder Windows"))
        let second = makeWindow(id: 101, pid: finder.processIdentifier, app: finderName, bundleID: finderID, title: "Other", frame: frame)
        for menu in [controller.contextMenu(liveFinder), controller.mergedContextMenu([liveFinder, second])] {
            let titles = presenter.makeMenu(menu).items.map(\.title)
            XCTAssertEqual(titles.filter { $0 == L10n.tr("Close All") }.count, 1)
            XCTAssertFalse(titles.contains(L10n.fmt("Quit %@", finderName)))
            XCTAssertFalse(titles.contains(L10n.fmt("Force Quit %@", finderName)))
        }
        controller.windows = [liveFinder]
        XCTAssertTrue(controller.pinnedContextMenu(finderID).items.contains { $0.title == L10n.tr("Close Window") && $0.enabled })
    }

    func testCompactCountAndNotificationBadgesAlignAcrossSizes() {
        var style = TaskbarStyle()
        for size in TaskbarSize.allCases {
            style.size = size
            for count in [7, 11, 118] {
                let text = String(count)
                let width = TaskButton.compactCapsuleWidth(count:count, notificationBadge:text, style:style) * size.scale
                let layout = TaskbarControlGeometry(size:CGSize(width:width, height:style.metrics.controlHeight),
                    style:style, text:"", count:count, notificationBadge:text, compact:true,
                    launcher:false, appIcon:true, displayScale:2)
                XCTAssertFalse(layout.badge.isEmpty)
                let notificationOnly = TaskbarControlGeometry(size:layout.size, style:style, text:"", count:1,
                    notificationBadge:text, compact:true, launcher:false, appIcon:true, displayScale:2)
                XCTAssertEqual(layout.notificationBadge, notificationOnly.notificationBadge)
                XCTAssertLessThan(layout.badge.width, layout.notificationBadge.width)
                XCTAssertEqual(layout.badge.midY, layout.notificationBadge.midY)
                XCTAssertLessThan(layout.badge.maxX, layout.notificationBadge.minX)
                let utilityWidth = TaskButton.utilityCapsuleWidth(count:count, showsCount:true, style:style)
                let utility = TaskbarControlGeometry(size:CGSize(width:utilityWidth, height:style.metrics.controlHeight),
                    style:style, text:"", count:count, compact:true, launcher:true, appIcon:false, displayScale:2)
                XCTAssertEqual(utility.badge.width, layout.badge.width)
                XCTAssertLessThan(utility.icon.maxX, utility.badge.minX)
            }
        }
    }

    func testNotificationBadgeLeftmostPlacementAndPinnedRunningMark() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let (c, cleanup) = makeController(readActiveSpaces: { [display.uuid: ActiveSpace(id: 1, kind: .desktop)] })
        defer { cleanup() }
        c.displays = [display]; c.activeSpaces = [display.uuid: 1]
        c.settings.allSpaces = false; c.settings.autoHideTaskbar = false
        c.settings.groupItemsByApp = true; c.settings.mergeMode = .never
        c.settings.taskbarNotificationBadges = true
        c.badgeReader.badges = ["test.mail": "6841"]
        let inset = display.geometry.frame.insetBy(dx: 100, dy: 100)
        c.windows = [
            makeWindow(id: 1, pid: 201, app: "Mail", bundleID: "test.mail", title: "Inbox 1", frame: inset, focused: true),
            makeWindow(id: 2, pid: 201, app: "Mail", bundleID: "test.mail", title: "Inbox 2", frame: inset),
            makeWindow(id: 3, pid: 201, app: "Mail", bundleID: "test.mail", title: "Inbox 3", frame: inset),
        ]

        let panel = c.makePanel(display: display)
        c.panels[display.geometry.id] = panel
        c.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.map(\.notificationBadge), ["6841", nil, nil])

        c.windows.removeFirst()
        c.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.map(\.notificationBadge), ["6841", nil])

        c.settings.mergeMode = .always
        c.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.count, 1)
        XCTAssertEqual(panel.buttons[0].notificationBadge, "6841")

        c.settings.mergeMode = .never
        c.settings.pinnedTaskbarApps = ["test.pinned.remote", "test.pinned.closed"]
        c.windows = [
            makeWindow(id: 10, pid: 301, app: "Remote", bundleID: "test.pinned.remote", title: "Other", frame: inset, spaces: [2]),
            makeWindow(id: 11, pid: 302, app: "Unpinned", bundleID: "test.unpinned", title: "Local", frame: inset, spaces: [1]),
        ]
        c.renderPanel(panel, on: display, space: 1, preparing: true)
        let remoteStub = try XCTUnwrap(panel.buttons.first { $0.pinnedBundleID == "test.pinned.remote" })
        let closedStub = try XCTUnwrap(panel.buttons.first { $0.pinnedBundleID == "test.pinned.closed" })
        XCTAssertTrue(try XCTUnwrap(remoteStub.controlPresentation).showsRunningIndicator)
        XCTAssertFalse(try XCTUnwrap(closedStub.controlPresentation).showsRunningIndicator)
        XCTAssertFalse(panel.pinnedDivider.isHidden)

        c.windows = [makeWindow(id: 12, pid: 301, app: "Remote", bundleID: "test.pinned.remote", title: "Local", frame: inset, spaces: [1], focused: true)]
        c.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertTrue(panel.buttons.first { $0.accessibilityIdentifier() == "window-12" } === remoteStub)
        XCTAssertTrue(panel.pinnedDivider.isHidden)
    }

    func testTahoeButtonGlassFollowsAppearanceAndClearsSelectionTint() throws {
        guard #available(macOS 26, *), TaskbarGlassAppearance.makeTahoeButtonGlass != nil else {
            throw XCTSkip("Requires Tahoe button glass")
        }
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 44),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let button = TaskButton()
        button.frame = NSRect(x: 0, y: 0, width: 140, height: 32); button.text = "Window"
        panel.contentView?.addSubview(button)
        defer { panel.orderOut(nil) }

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func glass() throws -> NSGlassEffectView {
            panel.layoutIfNeeded()
            return try XCTUnwrap(descendants(button).compactMap { $0 as? NSGlassEffectView }.first)
        }

        var style = TaskbarStyle(layout: .floating, renderingMode: .liquidGlass, followsSystemAppearance: false)
        panel.appearance = NSAppearance(named: .aqua)
        button.applyStyle(style)
        XCTAssertEqual(try glass().effectiveAppearance.name, .darkAqua)
        XCTAssertNil(try glass().tintColor)
        button.setWindowStateFeedback(selected: true)
        XCTAssertNotNil(try glass().tintColor)
        button.setWindowStateFeedback(selected: false)
        XCTAssertNil(try glass().tintColor)
        style.followsSystemAppearance = true
        button.applyStyle(style)
        XCTAssertEqual(try glass().effectiveAppearance.name, .aqua)
        panel.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(try glass().effectiveAppearance.name, .darkAqua)
    }

    func testContinuousAndConcentricCapsuleGeometry() {
        func collectPoints(_ path: CGPath) -> (points: [CGPoint], cubics: [(CGPoint, CGPoint, CGPoint, CGPoint)]) {
            var points: [CGPoint] = []
            var cubics: [(CGPoint, CGPoint, CGPoint, CGPoint)] = []
            var current = CGPoint.zero
            path.applyWithBlock { ptr in
                let el = ptr.pointee
                switch el.type {
                case .moveToPoint, .addLineToPoint:
                    current = el.points[0]
                    points.append(current)
                case .addCurveToPoint:
                    let p1 = el.points[0], p2 = el.points[1], p3 = el.points[2]
                    points.append(contentsOf: [p1, p2, p3])
                    cubics.append((current, p1, p2, p3))
                    current = p3
                default: break
                }
            }
            return (points, cubics)
        }
        func assertRect(_ actual: CGRect, _ expected: CGRect) {
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 1e-4)
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 1e-4)
            XCTAssertEqual(actual.maxX, expected.maxX, accuracy: 1e-4)
            XCTAssertEqual(actual.maxY, expected.maxY, accuracy: 1e-4)
        }

        let square = CGRect(x: 10, y: 20, width: 100, height: 100)
        let wide = CGRect(x: 10, y: 20, width: 220, height: 80)
        for rect in [square, wide] {
            let continuous = ContinuousCapsule.path(in: rect)
            let data = collectPoints(continuous)
            XCTAssertEqual(data.cubics.count, 12)
            XCTAssertTrue(data.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            assertRect(continuous.boundingBoxOfPath, rect)
        }

        let unitSquare = CGRect(x: 0, y: 0, width: 100, height: 100)
        let cubics = collectPoints(ContinuousCapsule.path(in: unitSquare)).cubics
        guard cubics.count == 12 else {
            XCTFail("Expected 12 cubic segments, got \(cubics.count)")
            return
        }
        let blArc = cubics[7]
        let mid = CGPoint(x: (blArc.0.x + 3 * blArc.1.x + 3 * blArc.2.x + blArc.3.x) / 8,
                          y: (blArc.0.y + 3 * blArc.1.y + 3 * blArc.2.y + blArc.3.y) / 8)
        let expectedDepth = 100 * ContinuousCapsule.cornerDiagonalDepth
        XCTAssertEqual(mid.x, expectedDepth, accuracy: 1e-6)
        XCTAssertEqual(mid.y, expectedDepth, accuracy: 1e-6)

        let contour = ConcentricCapsule(iconSide: 60, padding: 10)
        let paddedSquare = CGRect(x: 10, y: 20, width: 80, height: 80)
        let paddedWide = CGRect(x: 10, y: 20, width: 180, height: 80)
        let innerBox = ContinuousCapsule.path(in: paddedSquare.insetBy(dx: 10, dy: 10)).boundingBoxOfPath
        for rect in [paddedSquare, paddedWide] {
            let outer = contour.path(in: rect)
            let outerPoints = collectPoints(outer).points
            XCTAssertTrue(outerPoints.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            assertRect(outer.boundingBoxOfPath, rect)
            XCTAssertGreaterThan(outer.boundingBoxOfPath.width, innerBox.width)
            XCTAssertGreaterThan(outer.boundingBoxOfPath.height, innerBox.height)
        }
    }
}
