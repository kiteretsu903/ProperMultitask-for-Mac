import AppKit
import ApplicationServices
import TaskbarCore
import XCTest
@testable import ProperMultitask

final class WindowAndDesktopRuntimeTests: XCTestCase {
    @MainActor private final class FakeDesktopMonitor: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        var stopCalls = 0
        func start() -> Bool { if mode == .unknown { mode = .normal }; changed?(); return true }
        func check() {}
        nonisolated func allowsInterception() -> Bool { true }
        func stop() { stopCalls += 1; mode = .unknown; changed?() }
    }

    private final class FakeDeviceMonitor: ShelfGestureDeviceMonitor {
        private let onStart: () -> Bool
        init(onStart: @escaping () -> Bool = { true }) { self.onStart = onStart }
        func start() -> Bool { onStart() }
        func stop() {}
    }

    private final class SpaceBox {
        var states: [String: ActiveSpace]
        init(_ states: [String: ActiveSpace]) { self.states = states }
    }

    @MainActor private func cancelWork(_ c: TaskbarController) {
        c.debounce?.cancel(); c.fullscreenFollowup?.cancel()
        c.fullscreenPointerTimer?.invalidate(); c.fullscreenPointerTimer = nil
        c.desktopPanelCache.cancelPreparation()
    }

    @MainActor private func withController(readActiveSpaces: (() -> [String: ActiveSpace])? = nil,
                                           _ body: (TaskbarController) throws -> Void) throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("win-desk-rt-" + UUID().uuidString)
        let suite = "app.propermultitask.win-desk-rt." + UUID().uuidString
        let c = TaskbarController(stateDirectory: dir, settingsSuite: suite, readActiveSpaces: readActiveSpaces)
        defer {
            c.stopInventoryRefresh(); cancelWork(c); c.desktopPanelCache.removeAll()
            c.panels.values.forEach { $0.stopPresentation() }; c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        try body(c)
    }

    private func makeWindow(_ id: UInt32, pid: Int32 = 42, frame: CGRect = CGRect(x: 100, y: 100, width: 440, height: 260),
                            spaces: [UInt64] = [1], custom: Bool = false) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: pid, launched: 1, windowID: id), appName: "Fixture", bundleID: "test.fixture",
                      title: "Window \(id)", frame: frame, spaces: spaces, minimized: false, appHidden: false,
                      focused: false, nativeFullscreen: false, customFullscreenStructure: custom)
    }

    @MainActor func testWindowEligibilityAndContentAdmission() throws {
        let id = WindowIdentity(pid: 42, launched: 1, windowID: 7)
        var history = WindowEligibilityHistory()
        XCTAssertFalse(history.includes(history.resolve(.unresolved, identity: id), identity: id, now: 0))
        XCTAssertFalse(history.includes(history.resolve(.auxiliary, identity: id), identity: id, now: 0.1))
        XCTAssertTrue(history.isExcluded(id))
        XCTAssertTrue(history.includes(history.resolve(.independent, identity: id), identity: id, now: 2))
        XCTAssertFalse(history.isExcluded(id))
        history.retain([])
        XCTAssertFalse(history.includes(history.resolve(.unresolved, identity: id), identity: id, now: 3))

        XCTAssertFalse(WindowEligibility.hasMinimumSize(CGSize(width: 79, height: 50)))
        XCTAssertTrue(WindowEligibility.hasMinimumSize(CGSize(width: 80, height: 50)))
        XCTAssertTrue(WindowEligibility.admitsSubrole(nil, bundleID: "com.example.app"))
        XCTAssertTrue(WindowEligibility.admitsSubrole(kAXStandardWindowSubrole, bundleID: "com.example.app"))
        XCTAssertFalse(WindowEligibility.admitsSubrole("AXUnknown", bundleID: "com.example.app"))
        XCTAssertFalse(WindowEligibility.admitsSubrole("AXFloatingWindow", bundleID: "com.example.app"))
        XCTAssertTrue(WindowEligibility.admitsSubrole("AXUnknown", bundleID: "org.videolan.vlc"))

        var queriedChildren = 0
        XCTAssertFalse(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole, facts: WindowEligibilityFacts(),
            buttonAbsent: { $0 == kAXMinimizeButtonAttribute ? nil : true },
            hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertEqual(queriedChildren, 0)
        var undecorated = WindowEligibilityFacts()
        undecorated.closeAbsent = true; undecorated.minimizeAbsent = true; undecorated.zoomAbsent = true
        XCTAssertTrue(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole, facts: undecorated,
            buttonAbsent: { _ in true }, hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertEqual(queriedChildren, 1)

        var admission = ContentWindowAdmission()
        for round in 0..<6 {
            let decision = admission.includes(id, suspect: true, onScreen: true, hidden: false, minimized: false, now: Double(round) * 2)
            XCTAssertFalse(decision.include)
            XCTAssertTrue(admission.complete(id, token: try XCTUnwrap(decision.request), evidence: .clear, now: Double(round) * 2))
        }
        XCTAssertEqual(admission.inspection(for: id), .confirmedClear)
        admission.allow(id); XCTAssertEqual(admission.inspection(for: id), .confirmedClear)
        XCTAssertTrue(admission.reconsiderConfirmedClear(id, positiveStructure: true))
        XCTAssertEqual(admission.inspection(for: id), .include)

        let rows: [[String: Any]] = [[
            "Display Identifier": "Main",
            "Current Space": ["id64": NSNumber(value: 11 as UInt64), "type": NSNumber(value: 0)],
            "Spaces": [["id64": NSNumber(value: 11 as UInt64), "type": NSNumber(value: 0)],
                       ["id64": NSNumber(value: 12 as UInt64), "type": NSNumber(value: 4)]],
        ]]
        XCTAssertEqual(PrivateWindowAPI.decodeActiveSpaces(rows)["Main"], ActiveSpace(id: 11, kind: .desktop))
        XCTAssertEqual(PrivateWindowAPI.decodeDesktopSpaces(rows)["Main"], [11])
    }

    @MainActor func testWindowInventoryAndServiceLifecycle() throws {
        let current = NSRunningApplication.current
        let started = try XCTUnwrap(ProcessLaunch.kernelTime(current.processIdentifier))
        XCTAssertTrue(ProcessLaunch.matches(.init(pid: current.processIdentifier, launched: started, windowID: 1), app: current))
        XCTAssertFalse(ProcessLaunch.matches(.init(pid: current.processIdentifier, launched: started + 10, windowID: 1), app: current))

        try withController { c in
            let w1 = makeWindow(1, pid: 42), w2 = makeWindow(2, pid: 43)
            let icon42 = NSImage(size: NSSize(width: 16, height: 16)), icon43 = NSImage(size: NSSize(width: 16, height: 16))
            let initial = WindowScan(
                windows: [w1, w1, w2], successfulPIDs: [42, 43], runningPIDs: [42, 43], activeSpaces: [:],
                confirmedClosed: [], serverWindowIDs: [1, 2], fullscreenSurfaces: [], frontPID: nil, presentingPID: nil,
                appIcons: [.init(pid: 42, launched: 1): icon42, .init(pid: 43, launched: 1): icon43], processLaunches: [42: 1, 43: 1],
                pendingAXPIDs: [42]
            )
            XCTAssertTrue(c.acceptScan(initial, spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows.map(\.identity.windowID), [1, 2])
            XCTAssertEqual(c.pendingAXRetries[42]?.attempts, 1)

            let scoped = WindowScan(
                windows: [], successfulPIDs: [42], runningPIDs: [42, 43], activeSpaces: [:], confirmedClosed: [],
                serverWindowIDs: [], fullscreenSurfaces: [], frontPID: nil, presentingPID: nil,
                processLaunches: [42: 1, 43: 1], scannedPIDs: [42]
            )
            for _ in 0..<3 { XCTAssertTrue(c.acceptScan(scoped, spaceRevision: c.spaceRevision)) }
            XCTAssertEqual(c.windows, [w2]); XCTAssertTrue(c.appIcons[.init(pid: 43, launched: 1)] === icon43)
            XCTAssertTrue(c.retireApplication(43)); XCTAssertTrue(c.windows.isEmpty)

            let selfWin = TrackedWindow(identity: .init(pid: current.processIdentifier, launched: started, windowID: 77),
                                        appName: "Self", bundleID: current.bundleIdentifier ?? "test.self", title: "Main",
                                        frame: CGRect(x: 100, y: 100, width: 440, height: 260), spaces: [1],
                                        minimized: false, appHidden: !current.isHidden, focused: true)
            c.windows = [selfWin]
            let revBefore = c.inventoryRevision
            let note = current.isHidden ? NSWorkspace.didHideApplicationNotification : NSWorkspace.didUnhideApplicationNotification
            c.workspaceInventoryEvent(Notification(name: note, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: current]))
            XCTAssertEqual(c.windows.first?.appHidden, current.isHidden)
            let stale = WindowScan(windows: [selfWin], successfulPIDs: [current.processIdentifier], runningPIDs: [current.processIdentifier],
                                   activeSpaces: [:], confirmedClosed: [], serverWindowIDs: [77], fullscreenSurfaces: [], frontPID: nil, presentingPID: nil)
            XCTAssertFalse(c.acceptScan(stale, spaceRevision: c.spaceRevision, inventoryRevision: revBefore))
        }

        let large = CGRect(x: 0, y: 0, width: 640, height: 480)
        let filteredID = WindowIdentity(pid: 42, launched: 100, windowID: 10)
        let retained = WindowService.retainAXFiltered([], scanned: [filteredID], runningPIDs: [42, 43], successfulPIDs: [42],
                                                      tracked: [], closed: [], launches: [42: 100, 43: 200], serverWindowIDs: [10])
        XCTAssertEqual(retained, [filteredID])
        let surfaces = [FullscreenSurface(id: 10, pid: 42, frame: large, ordinary: true),
                        FullscreenSurface(id: 11, pid: 43, frame: large, ordinary: true),
                        FullscreenSurface(id: 12, pid: 44, frame: large, ordinary: false)]
        XCTAssertEqual(WindowService.pendingAXPIDs(surfaces: surfaces, runningPIDs: [42, 43, 44], knownWindows: Set(retained.map(NativeWindowKey.init))), [43])

        let service = WindowService(); let cancelled = WindowService.ActionPermit(); cancelled.cancel()
        let done = expectation(description: "cancelled"); var outcome: WindowService.CapsuleMinimizeOutcome?
        service.minimizeIfFocused(WindowIdentity(pid: -1, launched: 1, windowID: 1), permit: cancelled) { outcome = $0; done.fulfill() }
        wait(for: [done], timeout: 2); XCTAssertEqual(outcome, .cancelled)
    }

    @MainActor func testWindowGlobalGestureBusAndEngineRouting() throws {
        let bus = TrackpadMultitouchBus(useHardware: false)
        let shelfSource = ShelfTrackpadSource(bus: bus), windowSource = WindowTrackpadSource(bus: bus)
        XCTAssertTrue(shelfSource.start()); XCTAssertTrue(windowSource.start())

        var frames: [WindowTouchFrame] = [], contaminated = 0
        windowSource.onContactFrame = { frames.append($0) }; windowSource.onContaminate = { contaminated += 1 }
        let contacts = (0..<4).map { WindowTouchContact(identifier: $0 + 1, position: WindowTouchPoint(x: 0.2 + Double($0) * 0.1, y: 0.5), velocity: .zero) }
        bus.deliver(device: 1, contacts: contacts, time: 1.0)
        bus.claimShelfPinch(); XCTAssertEqual(contaminated, 1)
        bus.deliver(device: 1, contacts: contacts, time: 1.05); XCTAssertEqual(frames.count, 1)
        bus.deliver(device: 1, contacts: [], time: 1.10); XCTAssertEqual(frames.last?.touches.isEmpty, true)
        shelfSource.stop(); windowSource.stop()

        let desktop = FakeDesktopMonitor()
        var system = ShelfGestureSystemSettings(occupiedSwipeFingers: []), rectRunning = false, trusted = true
        let withoutTiling = WindowGlobalGesture(
            bus: bus, desktop: desktop, systemSettings: { system }, permission: { true },
            makeMonitor: { _ in FakeDeviceMonitor() }, rectangleInstalled: { true },
            rectangleRunning: { rectRunning }, supportsMacOSTiling: false
        )
        var config = WindowGestureSettings()
        withoutTiling.configure(settings: config, excludedApps: [])
        XCTAssertTrue(withoutTiling.needsRectangleLaunch)
        var empty = config
        for direction in WindowGestureDirection.allCases { empty[direction] = .none }
        withoutTiling.configure(settings: empty, excludedApps: [])
        XCTAssertFalse(withoutTiling.needsRectangleLaunch)
        XCTAssertFalse(withoutTiling.needsEngineAlert)
        XCTAssertEqual(withoutTiling.settingsFeedback, .note(withoutTiling.status))
        config.enabled = false
        withoutTiling.configure(settings: config, excludedApps: [])
        XCTAssertFalse(withoutTiling.needsRectangleLaunch)
        withoutTiling.stop()

        let gesture = WindowGlobalGesture(
            bus: bus, desktop: desktop, systemSettings: { system }, permission: { trusted },
            makeMonitor: { _ in FakeDeviceMonitor() }, rectangleInstalled: { true },
            rectangleRunning: { rectRunning }, supportsMacOSTiling: true
        )
        config.enabled = true
        gesture.configure(settings: config, excludedApps: [])
        XCTAssertFalse(gesture.needsRectangleLaunch)
        config.left = .firstThird
        gesture.configure(settings: config, excludedApps: [])
        XCTAssertTrue(gesture.registered); XCTAssertEqual(gesture.resolvedEngine, .macOS); XCTAssertTrue(gesture.needsEngineAlert)
        let engineFeedback = gesture.settingsFeedback
        XCTAssertTrue(engineFeedback.isWarning)
        gesture.updateVisibleShelf(true); XCTAssertEqual(gesture.settingsFeedback, engineFeedback)
        gesture.updateVisibleShelf(false)
        desktop.mode = .missionControl; desktop.changed?()
        XCTAssertEqual(gesture.settingsFeedback, engineFeedback)
        desktop.mode = .normal; desktop.changed?()

        rectRunning = true; gesture.refreshEngineState()
        XCTAssertEqual(gesture.resolvedEngine, .rectangle); XCTAssertFalse(gesture.needsEngineAlert)
        XCTAssertEqual(gesture.settingsFeedback, .note(gesture.status))
        gesture.updateVisibleShelf(true); XCTAssertFalse(gesture.registered); XCTAssertEqual(gesture.settingsFeedback, .none)
        gesture.updateVisibleShelf(false); XCTAssertTrue(gesture.registered)
        for mode in [ShelfDesktopMode.missionControl, .showDesktop, .unknown] {
            desktop.mode = mode; desktop.changed?(); XCTAssertEqual(gesture.settingsFeedback, .none)
        }
        desktop.mode = .normal; desktop.changed?()
        gesture.configure(settings: config, excludedApps: [], paused: true); XCTAssertEqual(gesture.settingsFeedback, .none)
        gesture.configure(settings: config, excludedApps: [], paused: false)

        system = ShelfGestureSystemSettings(occupiedSwipeFingers: [4]); gesture.refreshSystemSettings()
        XCTAssertTrue(gesture.systemConflict); XCTAssertFalse(gesture.registered)
        let conflictStatus = gesture.status
        XCTAssertEqual(gesture.settingsFeedback, .warning(conflictStatus))
        gesture.updateVisibleShelf(true)
        XCTAssertTrue(gesture.systemConflict); XCTAssertEqual(gesture.status, conflictStatus)
        XCTAssertEqual(gesture.settingsFeedback, .warning(conflictStatus))
        trusted = false; gesture.configure(settings: config, excludedApps: [])
        XCTAssertTrue(gesture.awaitingPermission); XCTAssertEqual(gesture.settingsFeedback, .warning(gesture.status))
        gesture.stop()

        var starts = 0, allowMonitorStart = false
        let failing = WindowGlobalGesture(
            bus: bus, desktop: desktop, systemSettings: { ShelfGestureSystemSettings(occupiedSwipeFingers: []) },
            permission: { true }, makeMonitor: { _ in FakeDeviceMonitor { starts += 1; return allowMonitorStart } },
            rectangleInstalled: { false }, rectangleRunning: { false }, supportsMacOSTiling: true
        )
        config.snapMode = .macOS; config.left = .leftHalf; failing.configure(settings: config, excludedApps: [])
        let failureStatus = failing.status
        XCTAssertEqual(starts, 1); XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        // Monitor/capture failure survives App Panel open, repeated reconfigure, and intentional pauses.
        failing.updateVisibleShelf(true)
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        XCTAssertEqual(failing.status, failureStatus); XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        failing.configure(settings: config, excludedApps: [])
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        failing.configure(settings: config, excludedApps: [], paused: true)
        XCTAssertTrue(failing.captureFailed); XCTAssertEqual(failing.status, failureStatus)
        XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        failing.configure(settings: config, excludedApps: [], paused: false)
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        desktop.mode = .missionControl; failing.updateVisibleShelf(false)
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        XCTAssertEqual(failing.status, failureStatus); XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        // Returning to normal desktop retries once; successful capture clears the failure.
        allowMonitorStart = true; desktop.mode = .normal; desktop.changed?()
        XCTAssertEqual(starts, 2); XCTAssertTrue(failing.registered && !failing.captureFailed && !failing.needsRecovery)
        XCTAssertEqual(failing.settingsFeedback, .note(failing.status))
        failing.stop()

        try withController { c in
            let model = SettingsPanelModel(settings: c.settings, controller: c)
            c.settings.shelfGestureEnabled = true; c.settings.windowGestureSettings = config
            c.recordShortcut(true)
            XCTAssertFalse(model.sidebarWarning(for: .gestures) || c.gestureNeedsRecovery || c.windowGestureNeedsRecovery)
            c.recordShortcut(false)
            c.suspendOpeningInputs(NSWorkspace.willSleepNotification)
            XCTAssertFalse(model.sidebarWarning(for: .gestures) || c.gestureNeedsRecovery || c.windowGestureNeedsRecovery)
            c.stopOpeningInputs()
        }
    }

    @MainActor func testDesktopTransitionsSpaceRefreshAndRectangleGuard() throws {
        _ = NSApplication.shared
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let currentSpace = states[display.uuid] else { throw XCTSkip("Requires an ordinary native desktop") }
        let spaces = SpaceBox(states)

        try withController(readActiveSpaces: { spaces.states }) { c in
            let original = currentSpace.id, other = original + 100_000
            c.displays = [display]; c.activeSpaces = [display.uuid: original, "peer": 99]
            c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false; c.settings.allSpaces = false
            c.desktopPanelCache.desktops[display.geometry.id] = [original]
            let panel = c.makePanel(display: display); c.panels[display.geometry.id] = panel

            // Confirm custom fullscreen on original space, switch away, verify stale scan rejected, then return.
            let custom = makeWindow(1, frame: display.geometry.frame, spaces: [original], custom: true)
            let otherWin = makeWindow(2, frame: display.geometry.frame.insetBy(dx: 100, dy: 100), spaces: [other])
            c.windows = [custom, otherWin]; c.render(); cancelWork(c)
            let surface = FullscreenSurface(id: 1, pid: 42, frame: custom.frame, ordinary: true)
            let fw = FullscreenWindow(identity: custom.identity, frame: custom.frame, native: false, customStructure: true, eligible: true)
            let now = ProcessInfo.processInfo.systemUptime
            for t in [now - 0.4, now] {
                c.fullscreenDetector.observe(windows: [fw], surfaces: [surface], displays: [display.geometry], runningPIDs: [42], successfulPIDs: [42], presentingPID: 42, frontPID: 42, now: t)
            }
            panel.setPresented(false, animated: false); panel.fullscreenActive = true

            let staleRev = c.spaceRevision
            spaces.states[display.uuid] = ActiveSpace(id: other, kind: .desktop)
            c.activeSpaceDidChange(); cancelWork(c)
            let staleScan = WindowScan(windows: [], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [display.uuid: original],
                                       confirmedClosed: [otherWin.identity], serverWindowIDs: [], fullscreenSurfaces: [], frontPID: nil, presentingPID: nil)
            XCTAssertFalse(c.acceptScan(staleScan, spaceRevision: staleRev))
            XCTAssertEqual(c.activeSpace(for: display), other); XCTAssertEqual(c.activeSpaces["peer"], 99)

            let otherScan = WindowScan(windows: [custom, otherWin], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [display.uuid: other],
                                       confirmedClosed: [], serverWindowIDs: [1, 2], fullscreenSurfaces: [], frontPID: 42, presentingPID: 42, spaceStates: spaces.states)
            XCTAssertTrue(c.acceptScan(otherScan, spaceRevision: c.spaceRevision)); cancelWork(c)

            spaces.states[display.uuid] = ActiveSpace(id: original, kind: .desktop)
            c.activeSpaceDidChange(); cancelWork(c)
            XCTAssertTrue(c.panels[display.geometry.id] === panel); XCTAssertFalse(panel.targetPresented)
            let missingSurfaces = WindowScan(windows: [custom], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [display.uuid: original],
                                             confirmedClosed: [], serverWindowIDs: [1], fullscreenSurfaces: nil, frontPID: 42, presentingPID: 42, spaceStates: spaces.states)
            XCTAssertTrue(c.acceptScan(missingSurfaces, spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id], .desktop); XCTAssertFalse(panel.targetPresented)

            let ordinary = makeWindow(1, frame: display.geometry.frame.insetBy(dx: 100, dy: 100), spaces: [original])
            let ordinaryScan = WindowScan(windows: [ordinary], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [display.uuid: original],
                                          confirmedClosed: [], serverWindowIDs: [1], fullscreenSurfaces: [FullscreenSurface(id: 1, pid: 42, frame: ordinary.frame, ordinary: true)],
                                          frontPID: 42, presentingPID: 42, spaceStates: spaces.states)
            XCTAssertTrue(c.acceptScan(ordinaryScan, spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(panel.targetPresented)

            panel.orderOut(nil); XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(c.acceptScan(ordinaryScan, spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(panel.isVisible, "Unchanged scan must recover an ordered-out active desktop bar")

            // Prepared inactive desktop panels must redraw launcher visibility and geometry
            // when App Panel is toggled.
            let preparedSpace = original + 200_000
            let preparedWin = makeWindow(3, frame: display.geometry.frame.insetBy(dx: 100, dy: 100), spaces: [preparedSpace])
            c.desktopPanelCache.desktops[display.geometry.id] = [original, preparedSpace]
            c.settings.autoHideTaskbar = true
            c.settings.alignment = .left
            c.settings.appPanelEnabled = true
            c.windows = [ordinary, preparedWin]
            while c.prepareNextDesktopPanel() {}
            let prepared = try XCTUnwrap(c.desktopPanelCache.panels[.init(display: display.geometry.id, space: preparedSpace)])
            XCTAssertFalse(prepared.shelfButton.isHidden)
            let buttonXWithAppPanel = try XCTUnwrap(prepared.buttons.first).frame.minX
            XCTAssertFalse(c.prepareNextDesktopPanel())

            c.settings.appPanelEnabled = false
            XCTAssertTrue(c.prepareNextDesktopPanel())
            XCTAssertTrue(prepared.shelfButton.isHidden)
            XCTAssertLessThan(try XCTUnwrap(prepared.buttons.first).frame.minX, buttonXWithAppPanel)
            XCTAssertFalse(c.prepareNextDesktopPanel())

            c.settings.appPanelEnabled = true
            XCTAssertTrue(c.prepareNextDesktopPanel())
            XCTAssertFalse(prepared.shelfButton.isHidden)
            XCTAssertEqual(try XCTUnwrap(prepared.buttons.first).frame.minX, buttonXWithAppPanel, accuracy: 0.5)
            XCTAssertFalse(c.prepareNextDesktopPanel())

            XCTAssertFalse(c.screenParametersDidChange([display])); XCTAssertTrue(c.panels[display.geometry.id] === panel)
            XCTAssertTrue(c.screenParametersDidChange([])); XCTAssertTrue(c.panels.isEmpty)
        }

        // Rectangle compatibility restart dialog & SettingsNSWindow Cmd+W recorder guard.
        let dialog = RectangleCompatibility.restartDialog()
        XCTAssertEqual(dialog.actions.count, 3)
        XCTAssertEqual(RectangleCompatibility.choice(for: .action(RectangleRestartChoice.alwaysRestart.rawValue)), .alwaysRestart)
        XCTAssertEqual(RectangleCompatibility.choice(for: .cancel), .later)

        final class Delegate: NSObject, NSWindowDelegate {
            var closeCalls = 0
            func windowShouldClose(_ sender: NSWindow) -> Bool { closeCalls += 1; return false }
        }
        let delegate = Delegate()
        let win = SettingsNSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.delegate = delegate
        let recorder = ShortcutRecordingControl(frame: NSRect(x: 10, y: 10, width: 180, height: 32))
        var recorded: KeyCombo?; recorder.onChange = { recorded = $0 }
        win.contentView?.addSubview(recorder); win.makeKeyAndOrderFront(nil); defer { win.orderOut(nil) }

        let cmdW = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        let optCmdK = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command], timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        XCTAssertTrue(win.performKeyEquivalent(with: cmdW)); XCTAssertEqual(delegate.closeCalls, 1)
        recorder.beginRecording()
        XCTAssertTrue(win.performKeyEquivalent(with: cmdW)); XCTAssertEqual(delegate.closeCalls, 1); XCTAssertNil(recorded)
        XCTAssertTrue(win.performKeyEquivalent(with: optCmdK)); XCTAssertEqual(recorded?.keyCode, 40); XCTAssertFalse(recorder.recording)
    }
}
