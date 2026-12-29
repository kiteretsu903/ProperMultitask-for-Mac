import AppKit
import TaskbarCore
import XCTest
@testable import ProperMultitask

@MainActor final class RunningAppsRuntimeTests: XCTestCase {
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

    private func entry(_ id: String, pid: Int32?, bundleID: String, name: String, section: RunningAppSectionKind,
                       windows: Int = 0, hidden: Bool = false, finder: Bool = false, skipped: Bool = false) -> RunningAppEntry {
        RunningAppEntry(id: id, pid: pid, processStartTime: pid == nil ? nil : 1000, bundleID: bundleID, name: name,
                        bundlePath: "/Applications/\(name).app", section: section, windowCount: windows, isHidden: hidden,
                        isMinimizedOnly: false, isFrontmost: false, isFinder: finder, canQuit: !finder,
                        isSkippedOnQuitAll: skipped, coalitionPIDs: pid == nil ? [5001] : [])
    }

    private func sampleSnapshot(skipped: Set<String> = []) -> RunningAppsSnapshot {
        RunningAppsSnapshot(
            noOpenWindows: [entry("pid:101", pid: 101, bundleID: "com.example.windowless", name: "Windowless",
                                  section: .noOpenWindows, skipped: skipped.contains("com.example.windowless"))],
            running: [
                entry("pid:102", pid: 102, bundleID: RunningAppsGrouping.finderBundleID, name: "Finder",
                      section: .running, windows: 1, finder: true),
                entry("pid:103", pid: 103, bundleID: "com.example.browser", name: "Browser",
                      section: .running, windows: 2, hidden: true),
            ],
            background: [entry("asn:9001", pid: nil, bundleID: "com.example.bg", name: "BackgroundTool", section: .background)],
            hasWindowAccess: true
        )
    }

    func testPendingExitHidingAndVerifiedWindowLaunches() {
        let live = [
            LiveRunningApp(pid: 101, processStartTime: 100, bundleID: "com.example.quitting", name: "Quitting", bundlePath: "/Applications/Quitting.app"),
            LiveRunningApp(pid: 102, processStartTime: 200, bundleID: "com.example.reused", name: "Reused", bundlePath: "/Applications/Reused.app"),
        ]
        let bg = [
            ExitedBackgroundApp(asn: 9001, exitedPID: 201, bundleID: "com.example.stopping", name: "Stopping", bundlePath: "/Applications/Stopping.app", coalitionPIDs: [6001]),
            ExitedBackgroundApp(asn: 9002, exitedPID: 202, bundleID: "com.example.postexit", name: "PostExit", bundlePath: "/Applications/PostExit.app", coalitionPIDs: [6002]),
            ExitedBackgroundApp(asn: 9003, exitedPID: 203, bundleID: "com.example.alivebg", name: "AliveBG", bundlePath: "/Applications/AliveBG.app", coalitionPIDs: [6003]),
        ]
        let postExit = PendingBackgroundStop(pid: 202, processStartTime: 500, bundleID: "com.example.postexit",
                                             bundlePath: "/Applications/PostExit.app", force: false, expiresAt: 9999)
        let built = RunningAppsGrouping.build(
            liveApps: live, windowsByPID: [:], verifiedWindowPIDs: [101, 102], backgroundApps: bg,
            hasWindowAccess: true, excludedQuitAllBundleIDs: [],
            quittingProcesses: [101: 100, 102: 199], stoppingBackgroundIDs: ["asn:9001"], postExitStops: [202: postExit]
        )
        XCTAssertEqual(built.noOpenWindows.map(\.pid), [102])
        XCTAssertEqual(built.background.map(\.id), ["asn:9003"])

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

    func testBackgroundStopFailureFeedbackAndQuitAllExclusions() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let mouse = NSEvent.mouseLocation
        let anchor = NSRect(x: mouse.x < screen.frame.midX ? screen.frame.maxX - 180 : screen.frame.minX + 120,
                            y: screen.frame.minY + 40, width: 48, height: 32)
        let style = TaskbarStyle(renderingMode: .liquidGlass)

        var snapshot = sampleSnapshot()
        let bgEntry = snapshot.background[0]
        var quitAllDispatches: [[RunningAppEntry]] = []
        var stopCalls: [(String, Bool)] = []
        var openedSettings = 0

        let popover = RunningAppsController()
        defer { popover.hide(animated: false) }
        popover.snapshotProvider = { snapshot }
        popover.onQuitAllWindowless = { quitAllDispatches.append($0) }
        popover.onStopBackgroundApp = { stopCalls.append(($0.id, $1)) }
        popover.onOpenBackgroundActivitySettings = { openedSettings += 1 }

        popover.open(at: anchor, on: screen, style: style, mode: .hover)
        let panel = try XCTUnwrap(popover.panel)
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
        snapshot = sampleSnapshot(skipped: ["com.example.windowless"])
        popover.updateSnapshot(snapshot)
        XCTAssertFalse(model.confirmingQuitAll)

        // Background stop failure shows notice, expands panel, clears on entry removal, and settings link hides panel.
        let heightBefore = panel.frame.height
        popover.handleBackgroundStopFailure(bgEntry)
        XCTAssertEqual(model.backgroundStopNotice, BackgroundStopNotice(entryID: bgEntry.id, appName: bgEntry.name))
        XCTAssertGreaterThan(panel.frame.height, heightBefore)
        popover.updateSnapshot(RunningAppsSnapshot(noOpenWindows: [], running: [], background: [], hasWindowAccess: true))
        XCTAssertNil(model.backgroundStopNotice)

        popover.updateSnapshot(snapshot)
        popover.handleBackgroundStopFailure(bgEntry)
        model.onStopBackgroundApp?(bgEntry, true)
        XCTAssertEqual(stopCalls.count, 1); XCTAssertEqual(stopCalls[0].0, bgEntry.id); XCTAssertTrue(stopCalls[0].1)
        model.onOpenBackgroundActivitySettings?()
        XCTAssertEqual(openedSettings, 1); XCTAssertEqual(popover.mode, .hidden)

        // Quit All exclusions in SettingsPanelModel + TaskbarController + Finder quit guard.
        let (c, cleanup) = makeController()
        defer { cleanup() }
        let settingsModel = SettingsPanelModel(settings: c.settings, controller: c)
        settingsModel.addKeptOnQuitWindowlessApps([RunningAppsGrouping.finderBundleID])
        XCTAssertEqual(c.settings.excludedQuitAllApps, [])
        XCTAssertFalse(settingsModel.exclusionError(for: .quitWindowless).isEmpty)
        settingsModel.addKeptOnQuitWindowlessApps(["com.example.kept", "COM.EXAMPLE.KEPT", RunningAppsGrouping.finderBundleID])
        XCTAssertEqual(c.settings.excludedQuitAllApps, ["com.example.kept"])
        settingsModel.removeKeptOnQuitWindowlessApp("com.example.kept")
        XCTAssertEqual(c.settings.excludedQuitAllApps, [])

        c.toggleSkipQuitAll("com.example.windowless")
        XCTAssertEqual(c.settings.excludedQuitAllApps, ["com.example.windowless"])
        c.toggleSkipQuitAll("com.example.windowless")
        XCTAssertEqual(c.settings.excludedQuitAllApps, [])

        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: RunningAppsGrouping.finderBundleID).first {
            let monitor = RunningAppsMonitor(); defer { monitor.stop() }
            XCTAssertFalse(monitor.quitRunningApplication(finder, force: false, stopBackgroundAfterExit: true))
        }
    }

    func testHoverClickTriggerWarmPanelLifecycleAndContextMenus() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let mouse = NSEvent.mouseLocation
        let anchor = NSRect(x: mouse.x < screen.frame.midX ? screen.frame.maxX - 180 : screen.frame.minX + 120,
                            y: screen.frame.minY + 40, width: 48, height: 32)
        let style = TaskbarStyle(layout: .floating)
        let snapshot = sampleSnapshot()

        let popover = RunningAppsController()
        defer { popover.hide(animated: false) }
        var quitEvents: [(String, Bool)] = []
        popover.snapshotProvider = { snapshot }
        popover.onQuitApp = { quitEvents.append(($0.id, $1)) }

        popover.open(at: anchor, on: screen, style: style, mode: .hover)
        XCTAssertEqual(popover.mode, .hover)
        let firstPanel = try XCTUnwrap(popover.panel)
        XCTAssertFalse(firstPanel.canBecomeKey)

        // Hover bridge keeps hover alive; locked click in bridge dismisses; toggle reuses warm panel.
        let bridgePoint = NSPoint(x: anchor.midX, y: anchor.maxY + HoverPopoverMotion.anchorGap / 2)
        XCTAssertFalse(popover.containsPoint(bridgePoint))
        XCTAssertTrue(popover.containsHoverPoint(bridgePoint))
        popover.pointerEvent(.mouseMoved, at: bridgePoint, overButton: false, trackingMenu: false, hideDelay: 0.03)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(popover.mode, .hover)

        popover.promoteToLockedOpen()
        XCTAssertEqual(popover.mode, .locked); XCTAssertTrue(firstPanel.canBecomeKey)
        popover.pointerEvent(.leftMouseDown, at: bridgePoint, overButton: false, trackingMenu: false, hideDelay: 0.03)
        XCTAssertEqual(popover.mode, .hidden)

        popover.toggle(at: anchor, on: screen, style: style)
        XCTAssertEqual(popover.mode, .locked); XCTAssertTrue(popover.panel === firstPanel)
        firstPanel.cancelOperation(nil)
        XCTAssertEqual(popover.mode, .hidden)

        // Post-action grace keeps hover open briefly after Quit before dismissing.
        popover.open(at: anchor, on: screen, style: style, mode: .hover)
        popover.sceneModel?.onQuitApp?(snapshot.noOpenWindows[0], true)
        XCTAssertEqual(quitEvents.count, 1)
        let outside = NSPoint(x: mouse.x < screen.frame.midX ? screen.frame.minX + 4 : screen.frame.maxX - 4, y: screen.frame.maxY - 4)
        popover.pointerEvent(nil, at: outside, overButton: false, trackingMenu: false, hideDelay: 0.04)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(popover.isVisible)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(popover.mode, .hidden)

        popover.setEnabled(false, style: style)
        XCTAssertNil(popover.panel)

        let (c, cleanup) = makeController(); defer { cleanup() }
        XCTAssertTrue(c.runningAppsEntryContextMenu(snapshot.noOpenWindows[0]).items.map(\.title).contains(L10n.tr("Keep on Quit Windowless")))
        XCTAssertTrue(c.runningAppsEntryContextMenu(snapshot.running[1]).items.map(\.title).contains(L10n.tr("Show")))
        let finderTitles = c.runningAppsEntryContextMenu(snapshot.running[0]).items.map(\.title)
        XCTAssertFalse(finderTitles.contains(L10n.tr("Quit")))
        XCTAssertTrue(finderTitles.contains(L10n.tr("Show in Finder")))
        XCTAssertTrue(c.runningAppsEntryContextMenu(snapshot.background[0]).items.map(\.title).contains(L10n.tr("Stop Running in Background")))
    }
}
