import AppKit
import TaskbarCore
import XCTest
@testable import ProperMultitask

@MainActor final class RunningAppsRuntimeTests: XCTestCase {
    private let panelSettings = Settings(suite: "running-apps.panel.\(UUID())")

    private func makeController() -> (TaskbarController, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("running-apps-rt-\(UUID().uuidString)")
        let suite = "app.propermultitask.running-apps-rt.\(UUID().uuidString)"
        let c = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        return (c, {
            c.stopInventoryRefresh()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        })
    }

    private func entry(_ id: String, pid: Int32, bundleID: String, name: String, section: RunningAppSectionKind,
                       windows: Int = 0, skipped: Bool = false) -> RunningAppEntry {
        RunningAppEntry(id: id, pid: pid, processStartTime: 1000, bundleID: bundleID, name: name,
                        bundlePath: "/Applications/\(name).app", section: section, windowCount: windows, isHidden: false,
                        isMinimizedOnly: false, isFrontmost: false, isFinder: false, canQuit: true,
                        isSkippedOnQuitAll: skipped, coalitionPIDs: [])
    }

    private func sampleSnapshot(skipped: Bool = false) -> RunningAppsSnapshot {
        RunningAppsSnapshot(
            noOpenWindows: [entry("pid:101", pid: 101, bundleID: "com.example.windowless", name: "Windowless",
                                  section: .noOpenWindows, skipped: skipped)],
            running: [], background: [], hasWindowAccess: true
        )
    }

    func testVerifiedWindowLaunchesExpireOnPIDReuse() {
        let (c, cleanup) = makeController()
        defer { cleanup() }
        let scan = WindowScan(
            windows: [], successfulPIDs: [5001, 5002, 5003], runningPIDs: [5001, 5002, 5003],
            activeSpaces: [:], confirmedClosed: [], serverWindowIDs: nil, fullscreenSurfaces: nil, frontPID: nil, presentingPID: nil,
            processLaunches: [5001: 100.5, 5002: 101.5, 5003: 102.5], pendingAXPIDs: [5002], withheldWindowPIDs: [5003]
        )
        XCTAssertTrue(c.acceptScan(scan, spaceRevision: c.spaceRevision))
        XCTAssertEqual(c.verifiedWindowLaunches[5001], 100.5)
        XCTAssertNil(c.verifiedWindowLaunches[5002]); XCTAssertNil(c.verifiedWindowLaunches[5003])

        var lifecycle = WindowScan(windows: [], successfulPIDs: [], runningPIDs: [], activeSpaces: [:], confirmedClosed: [],
                                   serverWindowIDs: nil, fullscreenSurfaces: nil, frontPID: nil, presentingPID: nil)
        lifecycle.lifecycleOnly = true
        XCTAssertTrue(c.acceptScan(lifecycle, spaceRevision: c.spaceRevision))
        XCTAssertEqual(c.verifiedWindowLaunches[5001], 100.5)

        let reused = WindowScan(windows: [], successfulPIDs: [], runningPIDs: [5001], activeSpaces: [:], confirmedClosed: [],
                                serverWindowIDs: nil, fullscreenSurfaces: nil, frontPID: nil, presentingPID: nil,
                                processLaunches: [5001: 200.5], scannedPIDs: [5002])
        XCTAssertTrue(c.acceptScan(reused, spaceRevision: c.spaceRevision))
        XCTAssertNil(c.verifiedWindowLaunches[5001])
    }

    func testRapidReopenStartsTabNavigationOnFirstApp() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 48, height: 32)
        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        let snapshot = sampleSnapshot()
        popover.snapshotProvider = { snapshot }
        var opened: String?
        popover.onOpenApp = { opened = $0.id }
        popover.toggle(at: anchor, on: screen, style: .init())
        let panel = try XCTUnwrap(popover.panel)
        func send(_ key: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: key)))
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        try send(48, "\u{19}", flags: .shift)
        await Task.yield()
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.firstResponder === panel)
        popover.hide(animated: true)
        popover.toggle(at: anchor, on: screen, style: .init())
        XCTAssertTrue(panel.firstResponder === panel)
        try send(48, "\t")
        await Task.yield()
        panel.contentView?.layoutSubtreeIfNeeded()
        try send(49, " ")
        let deadline = CACurrentMediaTime() + 1
        while opened == nil && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(opened, snapshot.noOpenWindows.first?.id)
    }

    func testQuitAllExcludesLatecomersAndSkippedApps() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let mouse = NSEvent.mouseLocation
        let anchor = NSRect(x: mouse.x < screen.frame.midX ? screen.frame.maxX - 180 : screen.frame.minX + 120,
                            y: screen.frame.minY + 40, width: 48, height: 32)
        let style = TaskbarStyle(renderingMode: .liquidGlass)

        var snapshot = sampleSnapshot()
        var quitAllDispatches: [[RunningAppEntry]] = []

        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        popover.snapshotProvider = { snapshot }
        popover.onQuitAllWindowless = { quitAllDispatches.append($0) }

        popover.open(at: anchor, on: screen, style: style, mode: .hover)
        let model = try XCTUnwrap(popover.sceneModel)

        // Two-step Quit Windowless locks armed targets against latecomers and clears when targets empty.
        model.handleQuitAllTap()
        XCTAssertTrue(model.confirmingQuitAll)
        let latecomer = entry("pid:199", pid: 199, bundleID: "com.example.late", name: "Late", section: .noOpenWindows)
        let expanded = RunningAppsSnapshot(noOpenWindows: snapshot.noOpenWindows + [latecomer], running: snapshot.running, background: snapshot.background, hasWindowAccess: true)
        popover.updateSnapshot(expanded)
        XCTAssertEqual(model.armedQuitAllTargets.map(\.id), ["pid:101"])
        model.handleQuitAllTap()
        XCTAssertFalse(model.confirmingQuitAll)
        XCTAssertEqual(quitAllDispatches.map { $0.map(\.id) }, [["pid:101"]])

        model.handleQuitAllTap()
        snapshot = sampleSnapshot(skipped: true)
        popover.updateSnapshot(snapshot)
        XCTAssertFalse(model.confirmingQuitAll)
    }

    func testRepeatedQuitKeepsGridInPlaceUntilPointerLeaves() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 48, height: 32)
        var rows = (0..<8).map { entry("app-\($0)", pid: Int32(5000 + $0), bundleID: "test.app\($0)",
                                      name: "App \($0)", section: .running, windows: 1) }
        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        func snapshot() -> RunningAppsSnapshot {
            RunningAppsSnapshot(noOpenWindows: [], running: rows, background: [], hasWindowAccess: true)
        }
        popover.snapshotProvider = snapshot
        popover.open(at: anchor, on: screen, style: TaskbarStyle(), mode: .hover)
        let panel = try XCTUnwrap(popover.panel)
        let model = try XCTUnwrap(popover.sceneModel)
        let initial = panel.frame
        let shiftedAnchor = anchor.offsetBy(dx: 60, dy: 0)
        let display = try XCTUnwrap(popover.displayID)
        model.onQuitApp?(rows.removeFirst(), false)
        popover.updateSnapshot(snapshot())
        popover.updateAnchor(shiftedAnchor, on: display)
        XCTAssertEqual(panel.frame, initial)

        for _ in 0..<2 {
            model.onQuitApp?(rows.removeFirst(), false)
            popover.updateSnapshot(snapshot())
            XCTAssertEqual(panel.frame, initial)
            XCTAssertEqual(model.snapshot.running, rows)
        }
        popover.pointerEvent(.mouseMoved, at: shiftedAnchor.origin, overButton: true, trackingMenu: false, hideDelay: 0.1)
        XCTAssertLessThan(panel.frame.width, initial.width)
        XCTAssertEqual(panel.frame.midX, shiftedAnchor.midX, accuracy: 1)
    }

    func testResizeAfterQuitUsesTheVisiblePanelUntilPointerLeaves() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 48, height: 32)
        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        let snapshot = sampleSnapshot()
        popover.snapshotProvider = { snapshot }
        popover.open(at: anchor, on: screen, style: TaskbarStyle(), mode: .hover)
        let panel = try XCTUnwrap(popover.panel)
        let model = try XCTUnwrap(popover.sceneModel)
        let initial = panel.frame
        model.onQuitApp?(snapshot.noOpenWindows[0], false)
        let shifted = anchor.offsetBy(dx: 60, dy: 0)
        popover.updateAnchor(shifted, on: try XCTUnwrap(popover.displayID))
        model.onResize?(.minX, -2, false)
        XCTAssertEqual(panel.frame.minX, initial.minX - 2, accuracy: 1)
        model.onResize?(.minX, -2, true)
        XCTAssertEqual(panel.frame.maxX, initial.maxX + 2, accuracy: 1)
        popover.pointerEvent(.mouseMoved, at: shifted.origin, overButton: true, trackingMenu: false, hideDelay: 0.1)
        XCTAssertEqual(panel.frame.midX, shifted.midX, accuracy: 1)
        XCTAssertEqual(panel.frame.width, initial.width + 4, accuracy: 1)
    }

    func testResizeRemembersWidthAndHeightLimitUntilReset() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.maxX - 90, y: screen.frame.minY + 40, width: 48, height: 32)
        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        popover.snapshotProvider = { self.sampleSnapshot() }
        popover.open(at: anchor, on: screen, style: TaskbarStyle(), mode: .hover)
        let panel = try XCTUnwrap(popover.panel)
        let model = try XCTUnwrap(popover.sceneModel)
        let initial = panel.frame
        model.onResize?(.minX, -420, true)
        XCTAssertEqual(panel.frame.minX, initial.minX - 420, accuracy: 1)
        XCTAssertEqual(model.columns, 3)
        model.onResize?(.maxY, 140, false)
        let expanded = panel.frame
        XCTAssertEqual(expanded.height, initial.height + 140, accuracy: 1)
        model.onResize?(.maxY, 140, true)
        XCTAssertEqual(panel.frame.height, initial.height)
        popover.hide(animated: false)
        let rows = (0..<48).map { entry("a\($0)", pid: Int32(3000 + $0), bundleID: "app.\($0)",
                                       name: "App \($0)", section: .running) }
        popover.snapshotProvider = { RunningAppsSnapshot(noOpenWindows: [], running: rows, background: [], hasWindowAccess: true) }
        popover.open(at: anchor, on: screen, style: TaskbarStyle(), mode: .locked)
        XCTAssertEqual(panel.frame, expanded)
        XCTAssertTrue(model.needsVerticalScroll)
        model.onResetSize?()
        popover.updateSnapshot(sampleSnapshot())
        XCTAssertEqual(panel.frame, initial)
    }

    func testDraggingScrollThumbScrollsWithoutResizing() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 48, height: 32)
        let rows = (0..<48).map { entry("app-\($0)", pid: Int32(5000 + $0), bundleID: "test.app\($0)",
                                       name: "App \($0)", section: .running, windows: 1) }
        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        popover.snapshotProvider = { RunningAppsSnapshot(noOpenWindows: [], running: rows, background: [], hasWindowAccess: true) }
        popover.open(at: anchor, on: screen, style: TaskbarStyle(), mode: .hover)
        let panel = try XCTUnwrap(popover.panel)
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        func findScrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(findScrollView).first
        }
        let scroll = try XCTUnwrap(findScrollView(root))
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        scroll.flashScrollers()
        panel.displayIfNeeded()
        let knob = scroller.convert(scroller.rect(for: .knob), to: nil)
        let start = NSPoint(x: knob.midX, y: knob.midY)
        let end = NSPoint(x: start.x + 3, y: start.y - 40)
        let width = panel.frame.width
        // NSScroller consumes drag and release synchronously while handling mouse-down.
        for type in [NSEvent.EventType.leftMouseUp, .leftMouseDragged, .leftMouseDown] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: type == .leftMouseDown ? start : end,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: true)
        }
        for _ in 0..<3 {
            guard let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                              until: .distantPast, inMode: .default, dequeue: true) else { break }
            NSApp.sendEvent(event)
        }
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        XCTAssertEqual(panel.frame.width, width)
    }

    func testContextMenuResolvesTheCurrentRowAfterScrolling() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 48, height: 32)
        let rows = (0..<48).map { entry("app-\($0)", pid: Int32(5000 + $0), bundleID: "test.app\($0)",
                                       name: "App \($0)", section: .running, windows: 1) }
        let popover = RunningAppsController(settings: panelSettings)
        defer { popover.hide(animated: false) }
        popover.snapshotProvider = { RunningAppsSnapshot(noOpenWindows: [], running: rows, background: [], hasWindowAccess: true) }
        var requests = [String]()
        popover.contextMenuProvider = { requests.append($0.id); return AppMenu() }
        popover.open(at: anchor, on: screen, style: TaskbarStyle(), mode: .hover)
        let panel = try XCTUnwrap(popover.panel)
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        func findScrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(findScrollView).first
        }
        let scroll = try XCTUnwrap(findScrollView(root))
        let doc = try XCTUnwrap(scroll.documentView)
        let point = doc.convert(NSPoint(x: 80, y: 60), to: nil)
        for offset in [CGFloat.zero, RunningAppsLayout.rowHeight + RunningAppsLayout.rowVerticalSpacing] {
            doc.scroll(NSPoint(x: 0, y: offset))
            root.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: true)
            NSApp.sendEvent(try XCTUnwrap(NSApp.nextEvent(matching: .rightMouseDown, until: .distantPast, inMode: .default, dequeue: true)))
        }
        XCTAssertEqual(requests, [rows[0].id, rows[2].id])
    }
}
