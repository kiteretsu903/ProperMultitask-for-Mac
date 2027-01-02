import AppKit
import TaskbarCore
import XCTest
@testable import ProperMultitask

final class WindowAndDesktopRuntimeTests: XCTestCase {
    @MainActor private final class FakeDesktopMonitor: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        func start() -> Bool { if mode == .unknown { mode = .normal }; changed?(); return true }
        func check() {}
        nonisolated func allowsInterception() -> Bool { true }
        func stop() { mode = .unknown; changed?() }
    }

    private final class FakeDeviceMonitor: ShelfGestureDeviceMonitor {
        private let onStart: () -> Bool
        init(onStart: @escaping () -> Bool) { self.onStart = onStart }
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

    private struct FallbackFixture {
        let display = DisplayGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        var state = WindowServerFallback()
        var scan = WindowScan(windows: [], successfulPIDs: [], runningPIDs: [42], activeSpaces: [:],
            confirmedClosed: [], serverWindowIDs: [7], fullscreenSurfaces: [], frontPID: 42, presentingPID: nil,
            processLaunches: [42: 1], failedWindowLists: [42])
        var active: [UInt32:UInt64] = [1: 10]

        init() { observe() }

        mutating func observe(_ id: UInt32 = 7, onScreen: Bool = true, spaces: [UInt64] = [10]) {
            let app = WindowServerApp(identity: .init(pid: 42, launched: 1, windowID: id),
                bundleID: "test.fixture", name: "Fixture", frame: display.frame, spaces: spaces,
                onScreen: onScreen, focused: scan.frontPID == 42)
            scan.serverWindowIDs?.insert(id)
            scan.fallbackSurfaces[42] = [app]
        }

        @discardableResult mutating func update(_ now: Double) -> UUID? {
            state.update(scan, windows: scan.windows, excluded: [], displays: [display], active: active, now: now)?.token
        }

        mutating func admit() throws {
            update(0)
            let token = try XCTUnwrap(update(1))
            XCTAssertTrue(state.complete(token: token, evidence: .visible))
            update(2)
            XCTAssertEqual(state.apps.count, 1)
        }
    }

    #if EXPERIMENTAL_DIAGNOSTICS
    @MainActor func testFallbackLogPersistsTransitionsAndRespectsLoggingSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "fallback-log-" + UUID().uuidString
        let settings = Settings(suite: suite)
        defer {
            settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        var f = FallbackFixture()
        try f.admit()
        let apps = f.state.apps
        let log = FallbackLog(directory: directory, settings: settings)
        log.recordChanges(from: [:], to: apps, scan: f.scan)
        f.scan.frontPID = 31
        f.observe()
        f.update(3)
        log.recordChanges(from: apps, to: f.state.apps, scan: f.scan)
        f.scan.failedWindowLists = []
        f.scan.successfulPIDs = [42]
        log.recordChanges(from: f.state.apps, to: [:], scan: f.scan)
        log.enabled = false
        await log.flush()
        XCTAssertNil(log.errorMessage)

        let reopened = FallbackLog(directory: directory, settings: Settings(suite: suite))
        XCTAssertFalse(reopened.enabled)
        reopened.load()
        reopened.recordChanges(from: [:], to: apps, scan: f.scan)
        reopened.end(apps, reason: .disabled)
        await reopened.flush()
        let history = try XCTUnwrap(reopened.history)
        XCTAssertEqual(history.events.map(\.kind), [.started, .recovered])
        XCTAssertNotNil(history.events.last?.duration)
        XCTAssertEqual(history.starts, 1)
        XCTAssertEqual(history.recoveries, 1)
        XCTAssertEqual(history.apps, ["test.fixture"])

        reopened.clear()
        await reopened.flush()
        let cleared = FallbackLog(directory: directory, settings: settings)
        cleared.load()
        await cleared.flush()
        XCTAssertEqual(cleared.history?.events.count, 0)
    }
    #endif

    func testFallbackWaitsForStableForegroundAndRejectsStaleCapture() throws {
        var f = FallbackFixture()
        XCTAssertNil(f.update(0))
        XCTAssertNil(f.update(0.1))
        f.observe(8)
        XCTAssertNil(f.update(1))
        let old = try XCTUnwrap(f.update(2))
        f.scan.frontPID = 83
        f.update(3)
        f.scan.frontPID = 42
        f.update(4)
        let new = try XCTUnwrap(f.update(5))
        XCTAssertFalse(f.state.complete(token: old, evidence: .visible))
        XCTAssertFalse(f.state.complete(token: new, evidence: .unavailable))
        XCTAssertTrue(f.state.apps.isEmpty)
    }

    func testFallbackRetriesUnavailableCaptureOnceAndResetsAfterFocusChange() throws {
        var f = FallbackFixture()
        f.update(0)
        let first = try XCTUnwrap(f.update(1))
        XCTAssertFalse(f.state.complete(token: first, evidence: .unavailable))
        let retry = try XCTUnwrap(f.update(2))
        XCTAssertFalse(f.state.complete(token: retry, evidence: .unavailable))
        XCTAssertNil(f.update(30))
        XCTAssertTrue(f.state.apps.isEmpty)

        f.scan.frontPID = 83
        f.update(31)
        f.scan.frontPID = 42
        f.update(32)
        let next = try XCTUnwrap(f.update(33))
        XCTAssertFalse(f.state.complete(token: next, evidence: .unavailable))
        let recovered = try XCTUnwrap(f.update(34))
        XCTAssertTrue(f.state.complete(token: recovered, evidence: .visible))
        f.update(35)
        XCTAssertEqual(f.state.apps.count, 1)
    }

    func testSmallSurfaceRequiresPriorAdmissionAndStillMustBeVisible() {
        let small = CGRect(x: 50, y: 40, width: 170, height: 100)
        let row: NSMutableDictionary = [kCGWindowLayer: 0, kCGWindowAlpha: 1, kCGWindowBounds: small.dictionaryRepresentation]
        XCTAssertNil(WindowServerApp.frame(from: row, retaining: false))
        XCTAssertEqual(WindowServerApp.frame(from: row, retaining: true), small)
        row[kCGWindowAlpha] = 0
        XCTAssertNil(WindowServerApp.frame(from: row, retaining: true))
    }

    @MainActor func testFallbackKeepsCompactBadgeLayoutThroughAXRecovery() throws {
        var f = FallbackFixture()
        try f.admit()
        try withController { c in
            let display = try XCTUnwrap(DisplayState.read().first { $0.geometry.id == CGMainDisplayID() })
            c.displays = [display]
            c.settings.mergeMode = .always
            c.settings.showMergedAppName = false
            c.settings.taskbarNotificationBadges = true
            c.badgeReader.badges = ["test.fixture": "23"]
            c.fallback = f.state
            let bar = c.makePanel(display: display)
            c.panels[display.geometry.id] = bar
            c.renderPanel(bar, on: display, space: 10, preparing: true)
            let fallback = try XCTUnwrap(bar.buttons.first)
            XCTAssertTrue(fallback.text.isEmpty)
            XCTAssertEqual(fallback.notificationBadge, "23")
            let size = fallback.frame.size

            c.fallback = WindowServerFallback()
            c.windows = [makeWindow(7, spaces: [10])]
            c.renderPanel(bar, on: display, space: 10, preparing: true)
            let restored = try XCTUnwrap(bar.buttons.first)
            XCTAssertEqual(restored.frame.size, size)
            XCTAssertEqual(restored.notificationBadge, "23")
        }
    }

    @MainActor func testBackgroundDesktopUpdatesUnpinnedFallbackBadge() throws {
        var f = FallbackFixture()
        try f.admit()
        try withController { c in
            let display = try XCTUnwrap(DisplayState.read().first { $0.geometry.id == CGMainDisplayID() })
            let key = DesktopPanelKey(display: display.geometry.id, space: 10)
            c.displays = [display]
            c.activeSpaces = [display.uuid: 11]
            c.desktopPanelCache.desktops[key.display] = [key.space]
            c.settings.autoHideTaskbar = true
            c.settings.allSpaces = false
            c.settings.taskbarNotificationBadges = true
            c.settings.taskbarAppDisplayOverrides = ["test.fixture": .iconOnly]
            c.fallback = f.state
            c.prepareNextDesktopPanel()
            let bar = try XCTUnwrap(c.desktopPanelCache.panels[key])
            let originalSize = try XCTUnwrap(bar.buttons.first).frame.size
            for badge in ["5", "123", nil] {
                c.badgeReader.badges["test.fixture"] = badge
                c.prepareNextDesktopPanel()
                let button = try XCTUnwrap(bar.buttons.first)
                XCTAssertEqual(button.notificationBadge, badge)
                XCTAssertEqual(button.frame.size == originalSize, badge == nil)
            }
        }
    }

    @MainActor func testFallbackPreservesPinBadgeAndUnpinCommand() throws {
        var f = FallbackFixture()
        try f.admit()
        try withController { c in
            let display = try XCTUnwrap(DisplayState.read().first { $0.geometry.id == CGMainDisplayID() })
            c.displays = [display]
            c.settings.pinnedTaskbarApps = ["test.fixture"]
            c.settings.taskbarNotificationBadges = true
            c.badgeReader.badges = ["test.fixture": "5"]
            c.fallback = f.state
            let bar = c.makePanel(display: display)
            c.panels[display.geometry.id] = bar
            c.renderPanel(bar, on: display, space: 10, preparing: true)
            XCTAssertEqual(bar.buttons.count, 1)
            let button = try XCTUnwrap(bar.buttons.first)
            XCTAssertEqual(button.notificationBadge, "5")
            let unpin = try XCTUnwrap(button.context?().items.first { $0.title == L10n.tr("Unpin from Taskbar") })
            unpin.perform()
            XCTAssertTrue(c.settings.pinnedTaskbarApps.isEmpty)
        }
    }

    @MainActor func testPinnedFallbackStaysSelectedAfterMinimizeFeedbackEnds() throws {
        var f = FallbackFixture()
        try f.admit()
        try withController { c in
            let display = try XCTUnwrap(DisplayState.read().first { $0.geometry.id == CGMainDisplayID() })
            c.displays = [display]
            c.settings.pinnedTaskbarApps = ["test.fixture"]
            c.presentFocusFeedback(.minimized(makeWindow(9, pid: 31).identity))
            c.fallback = f.state
            let bar = c.makePanel(display: display)
            c.panels[display.geometry.id] = bar
            c.renderPanel(bar, on: display, space: 10, preparing: true)
            let pin = try XCTUnwrap(bar.buttons.first { $0.pinnedBundleID == "test.fixture" })
            XCTAssertTrue(pin.selected)
            c.presentFocusFeedback(nil)
            XCTAssertTrue(pin.selected)
        }
    }

    @MainActor func testFocusRequestSelectsOnlyTargetUntilFallbackIsConfirmedAgain() throws {
        var f = FallbackFixture()
        try f.admit()
        try withController { c in
            let display = try XCTUnwrap(DisplayState.read().first { $0.geometry.id == CGMainDisplayID() })
            let target = TrackedWindow(identity: .init(pid: 31, launched: 1, windowID: 9),
                appName: "Target", bundleID: "test.target", title: "Document", frame: display.geometry.frame,
                spaces: [10], minimized: false, appHidden: false, focused: false)
            c.displays = [display]
            c.windows = [target]
            c.fallback = f.state
            let bar = c.makePanel(display: display)
            c.panels[display.geometry.id] = bar
            for pins in [[], ["test.fixture"]] {
                c.settings.pinnedTaskbarApps = pins
                c.renderPanel(bar, on: display, space: 10, preparing: true)
                let app = try XCTUnwrap(bar.buttons.first { $0.targetTokens.isEmpty })
                XCTAssertTrue(app.selected)
                let revision = c.presentFocusFeedback(.focused(target.identity))
                XCTAssertEqual(bar.buttons.filter(\.selected).map(\.targetTokens), [[target.token]])
                c.renderPanel(bar, on: display, space: 10, preparing: true)
                XCTAssertEqual(bar.buttons.filter(\.selected).map(\.targetTokens), [[target.token]])
                c.expireFocusFeedback(revision: revision)
                XCTAssertEqual(bar.buttons.filter(\.selected), [app])
            }
        }
    }

    func testTransparentOverlayDoesNotMaskDocumentOrBecomeAnApp() throws {
        var f = FallbackFixture()
        let document = f.scan.fallbackSurfaces[42]!
        f.observe(8)
        f.scan.fallbackSurfaces[42]! += document
        f.update(0)
        let capture = try XCTUnwrap(f.update(1))
        XCTAssertTrue(f.state.complete(token: capture, evidence: .clear))
        f.update(2)
        XCTAssertTrue(f.state.apps.isEmpty)
        let request = try XCTUnwrap(f.update(3))
        XCTAssertTrue(f.state.complete(token: request, evidence: .visible))
        f.update(4)
        XCTAssertEqual(f.state.apps.values.first?.identity.windowID, 7)
        f.scan.windows = [makeWindow(7)]
        f.update(5)
        XCTAssertTrue(f.state.apps.isEmpty)
    }

    func testFallbackDistinguishesUnscannedFromSuccessfulEmptyAXList() throws {
        var f = FallbackFixture()
        try f.admit()
        f.scan.frontPID = 31
        f.scan.failedWindowLists = []
        f.scan.processLaunches = [31: 1]
        f.scan.fallbackSurfaces = [:]
        f.scan.serverWindowIDs = nil
        f.update(3)
        XCTAssertEqual(f.state.apps.count, 1)
        f.scan.processLaunches = [42: 1]
        f.scan.successfulPIDs = [42]
        f.update(4)
        XCTAssertTrue(f.state.apps.isEmpty)
    }

    func testOffSpaceFallbackAndOrderedOutWindow() throws {
        var f = FallbackFixture()
        f.active = [:]
        f.update(-2)
        XCTAssertNil(f.update(-1))
        f.active = [1: 10]
        try f.admit()
        f.active = [1: 11]
        f.observe(onScreen: false)
        f.update(3)
        XCTAssertEqual(f.state.apps.count, 1)
        f.active = [1: 10]
        f.update(4)
        XCTAssertTrue(f.state.apps.isEmpty)
    }

    func testFallbackCannotSurviveProcessReuseOrWindowDisappearance() throws {
        var f = FallbackFixture()
        try f.admit()
        var relaunched = f
        relaunched.scan.processLaunches = [42: 2]
        relaunched.scan.fallbackSurfaces = [:]
        relaunched.update(3)
        XCTAssertTrue(relaunched.state.apps.isEmpty)
        f.scan.serverWindowIDs = []
        f.scan.fallbackSurfaces = [:]
        f.update(3)
        XCTAssertTrue(f.state.apps.isEmpty)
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
    }

    @MainActor func testShelfPinchSuppressesWindowSwipeUntilLift() {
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
    }

    @MainActor func testGestureCaptureRecoversOnReturnToDesktop() {
        let bus = TrackpadMultitouchBus(useHardware: false)
        let desktop = FakeDesktopMonitor()
        var config = WindowGestureSettings()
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
        failing.updateVisibleShelf(true)
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        failing.configure(settings: config, excludedApps: [], paused: true)
        XCTAssertTrue(failing.captureFailed); XCTAssertEqual(failing.status, failureStatus)
        failing.configure(settings: config, excludedApps: [], paused: false)
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        desktop.mode = .missionControl; failing.updateVisibleShelf(false)
        XCTAssertTrue(failing.captureFailed && failing.needsRecovery)
        XCTAssertEqual(failing.status, failureStatus); XCTAssertEqual(failing.settingsFeedback, .warning(failureStatus))
        // Returning to normal desktop retries once; successful capture clears the failure.
        allowMonitorStart = true; desktop.mode = .normal; desktop.changed?()
        XCTAssertEqual(starts, 2); XCTAssertTrue(failing.registered && !failing.captureFailed && !failing.needsRecovery)
        XCTAssertEqual(failing.settingsFeedback, .note(failing.status))
        failing.stop()
    }

    @MainActor func testDesktopTransitionsRejectStaleScansAndRestoreTaskbar() throws {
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
        }
    }
}
