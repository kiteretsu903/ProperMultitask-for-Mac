import AppKit
import Carbon
import ObjectiveC.runtime
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor final class RunningAppsRuntimeTests: XCTestCase {
    private func displayID(for screen: NSScreen) throws -> UInt32 {
        let number = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
        return number.uint32Value
    }

    private func tempDir(_ prefix: String = "running-apps-test") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    }

    private func sampleSnapshot(skippedBundleIDs: Set<String> = []) -> RunningAppsSnapshot {
        RunningAppsSnapshot(
            noOpenWindows: [
                RunningAppEntry(
                    id: "pid:101",
                    pid: 101,
                    processStartTime: 1000,
                    bundleID: "com.example.windowless",
                    name: "Windowless",
                    bundlePath: "/Applications/Windowless.app",
                    section: .noOpenWindows,
                    windowCount: 0,
                    isHidden: false,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: skippedBundleIDs.contains("com.example.windowless"),
                    coalitionPIDs: []
                ),
            ],
            running: [
                RunningAppEntry(
                    id: "pid:102",
                    pid: 102,
                    processStartTime: 1001,
                    bundleID: RunningAppsGrouping.finderBundleID,
                    name: "Finder",
                    bundlePath: "/System/Library/CoreServices/Finder.app",
                    section: .running,
                    windowCount: 1,
                    isHidden: false,
                    isMinimizedOnly: false,
                    isFrontmost: true,
                    isFinder: true,
                    canQuit: false,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: []
                ),
                RunningAppEntry(
                    id: "pid:103",
                    pid: 103,
                    processStartTime: 1002,
                    bundleID: "com.example.browser",
                    name: "Browser",
                    bundlePath: "/Applications/Browser.app",
                    section: .running,
                    windowCount: 2,
                    isHidden: true,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: []
                ),
            ],
            background: [
                RunningAppEntry(
                    id: "asn:9001",
                    pid: nil,
                    processStartTime: nil,
                    bundleID: "com.example.bg",
                    name: "BackgroundTool",
                    bundlePath: "/Applications/BackgroundTool.app",
                    section: .background,
                    windowCount: 0,
                    isHidden: false,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: [5001]
                ),
            ],
            hasWindowAccess: true
        )
    }

    func testSettingsDefaultsPersistenceAndNormalization() {
        let suite = "app.mactaskbar.running-apps-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = Settings(suite: suite)
        XCTAssertTrue(settings.runningAppsEnabled)
        XCTAssertEqual(settings.runningAppsOpenTrigger, .hover)
        XCTAssertTrue(settings.runningAppsShowCountBadge)
        XCTAssertFalse(settings.stopBackgroundOnQuit)
        XCTAssertEqual(settings.excludedQuitAllApps, [])
        XCTAssertEqual(settings.stickiesOpenTrigger, .hover)

        settings.runningAppsEnabled = false
        settings.runningAppsOpenTrigger = .click
        settings.runningAppsShowCountBadge = false
        settings.stopBackgroundOnQuit = true
        settings.excludedQuitAllApps = [" com.b.app ", "", "com.a.app", "com.b.app"]
        settings.stickiesOpenTrigger = .click

        let reloaded = Settings(suite: suite)
        XCTAssertFalse(reloaded.runningAppsEnabled)
        XCTAssertEqual(reloaded.runningAppsOpenTrigger, .click)
        XCTAssertFalse(reloaded.runningAppsShowCountBadge)
        XCTAssertTrue(reloaded.stopBackgroundOnQuit)
        XCTAssertEqual(reloaded.excludedQuitAllApps, ["com.a.app", "com.b.app"])
        XCTAssertEqual(reloaded.stickiesOpenTrigger, .click)
    }

    func testControllerPresentationQuitAllConfirmGlassAndPostActionGrace() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let screenID = try displayID(for: screen)
        // Place anchor away from the live pointer so hover dismissal checks never collide with the cursor.
        let liveMouse = NSEvent.mouseLocation
        let anchorX = liveMouse.x < screen.frame.midX ? (screen.frame.maxX - 180) : (screen.frame.minX + 120)
        let anchor = NSRect(x: anchorX, y: screen.frame.minY + 40, width: 48, height: 32)
        let style = TaskbarStyle(renderingMode: .liquidGlass)

        let controller = RunningAppsController()
        defer { controller.hide(animated: false) }

        var snapshot = sampleSnapshot()
        var refreshCalls = 0
        var quitAllDispatches: [[RunningAppEntry]] = []
        var quitEvents: [(String, Bool)] = []
        controller.snapshotProvider = { snapshot }
        controller.onRefreshBackgroundApps = { refreshCalls += 1 }
        controller.onQuitAllWindowless = { targets in quitAllDispatches.append(targets) }
        controller.onQuitApp = { entry, force in quitEvents.append((entry.id, force)) }

        controller.toggle(at: anchor, on: screen, style: style)
        XCTAssertEqual(controller.mode, .locked)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.isLockedOpen)
        XCTAssertEqual(refreshCalls, 1)

        let panel = try XCTUnwrap(controller.panel)
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.ignoresCycle))

        if #available(macOS 26.0, *) {
            let selector = NSSelectorFromString("_hasActiveAppearance")
            typealias Appearance = @convention(c) (AnyObject, Selector) -> ObjCBool
            let actual = unsafeBitCast(
                try XCTUnwrap(class_getMethodImplementation(RunningAppsPanel.self, selector)),
                to: Appearance.self
            )
            XCTAssertTrue(TaskbarGlassAppearance.isRunningAppsInstalled)
            panel.resignKey()
            XCTAssertTrue(actual(panel, selector).boolValue)
            controller.applyStyle(TaskbarStyle(renderingMode: .normal))
            XCTAssertFalse(panel.prefersActiveGlass)
            controller.applyStyle(style)
            XCTAssertTrue(panel.prefersActiveGlass)
        }

        let pose = try XCTUnwrap(controller.visiblePlatePose(on: screenID))
        XCTAssertEqual(pose.plateFrame.width, RunningAppsLayout.singleColumnPlateWidth, accuracy: 0.5)
        XCTAssertEqual(pose.plateFrame.minY, anchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)

        // Two-step in-place Quit Windowless confirmation and single-total badgeCount header (no middot).
        let model = try XCTUnwrap(controller.sceneModel)
        XCTAssertEqual(model.columns, 1)
        XCTAssertEqual(model.countSummary, "\(snapshot.badgeCount)")
        XCTAssertEqual(model.countSummary, "3")
        XCTAssertFalse(model.countSummary.contains("·"))
        XCTAssertFalse(model.confirmingQuitAll)
        model.handleQuitAllTap()
        XCTAssertTrue(model.confirmingQuitAll)
        XCTAssertEqual(model.armedQuitAllTargets.map(\.id), ["pid:101"])
        XCTAssertTrue(quitAllDispatches.isEmpty)

        // A newly windowless app arriving while confirming must NOT be added to armed targets.
        let extraWindowless = RunningAppEntry(
            id: "pid:199",
            pid: 199,
            processStartTime: 1999,
            bundleID: "com.example.latecomer",
            name: "Latecomer",
            bundlePath: "/Applications/Latecomer.app",
            section: .noOpenWindows,
            windowCount: 0,
            isHidden: false,
            isMinimizedOnly: false,
            isFrontmost: false,
            isFinder: false,
            canQuit: true,
            isSkippedOnQuitAll: false,
            coalitionPIDs: []
        )
        let expandedSnapshot = RunningAppsSnapshot(
            noOpenWindows: snapshot.noOpenWindows + [extraWindowless],
            running: snapshot.running,
            background: snapshot.background,
            hasWindowAccess: true
        )
        controller.updateSnapshot(expandedSnapshot)
        XCTAssertTrue(model.confirmingQuitAll)
        XCTAssertEqual(model.armedQuitAllTargets.map(\.id), ["pid:101"])

        // If armed targets become empty while confirming, confirmation resets automatically.
        snapshot = sampleSnapshot(skippedBundleIDs: ["com.example.windowless"])
        controller.updateSnapshot(snapshot)
        XCTAssertFalse(model.confirmingQuitAll)
        XCTAssertTrue(model.armedQuitAllTargets.isEmpty)

        // Restore target, arm on original target, inject latecomer, and verify step 2 dispatches ONLY armed targets.
        snapshot = sampleSnapshot()
        controller.updateSnapshot(snapshot)
        model.handleQuitAllTap()
        XCTAssertTrue(model.confirmingQuitAll)
        controller.updateSnapshot(expandedSnapshot)
        model.handleQuitAllTap()
        XCTAssertFalse(model.confirmingQuitAll)
        XCTAssertEqual(quitAllDispatches.count, 1)
        XCTAssertEqual(quitAllDispatches[0].map(\.id), ["pid:101"])

        // Escape dismisses locked panel.
        panel.cancelOperation(nil)
        XCTAssertEqual(controller.mode, .hidden)

        // Hover mode with post-action grace keeps panel open after Quit click even when pointer moves outside.
        controller.open(at: anchor, on: screen, style: style, mode: .hover)
        XCTAssertEqual(controller.mode, .hover)
        model.onQuitApp?(snapshot.noOpenWindows[0], true)
        XCTAssertEqual(quitEvents.count, 1)
        XCTAssertEqual(quitEvents[0].0, "pid:101")
        XCTAssertEqual(quitEvents[0].1, true)
        XCTAssertTrue(controller.isVisible)

        let outside = NSPoint(
            x: liveMouse.x < screen.frame.midX ? screen.frame.minX + 4 : screen.frame.maxX - 4,
            y: screen.frame.maxY - 4
        )
        controller.pointerEvent(nil, at: outside, overButton: false, trackingMenu: false, hideDelay: 0.04)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(controller.isVisible, "Post-action grace window must prevent immediate hover dismissal")

        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(controller.mode, .hidden, "Hover panel should dismiss once post-action grace expires")
    }

    func testAdaptiveColumnLayoutHeightCapAndHoverBridgeBehavior() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let screenID = try displayID(for: screen)

        func makeEntries(prefix: String, count: Int, section: RunningAppSectionKind) -> [RunningAppEntry] {
            (0..<count).map { index in
                let pid = Int32(2000 + index + (section == .running ? 100 : 0))
                return RunningAppEntry(
                    id: "\(prefix):\(index)",
                    pid: section == .background ? nil : pid,
                    processStartTime: section == .background ? nil : TimeInterval(1000 + index),
                    bundleID: "com.example.\(prefix).\(index)",
                    name: "\(prefix.capitalized) \(index)",
                    bundlePath: "/Applications/\(prefix.capitalized)\(index).app",
                    section: section,
                    windowCount: section == .running ? 1 : 0,
                    isHidden: false,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: section == .background ? [Int32(9000 + index)] : []
                )
            }
        }

        // 6 visible entries stays in 1-column layout.
        let sixEntrySnapshot = RunningAppsSnapshot(
            noOpenWindows: makeEntries(prefix: "winless", count: 2, section: .noOpenWindows),
            running: makeEntries(prefix: "run", count: 3, section: .running),
            background: makeEntries(prefix: "bg", count: 1, section: .background),
            hasWindowAccess: true
        )
        let layout6 = RunningAppsLayout.compute(snapshot: sixEntrySnapshot, availableHeight: RunningAppsLayout.maxPlateHeightCap)
        XCTAssertEqual(layout6.columns, 1)
        XCTAssertEqual(layout6.plateWidth, RunningAppsLayout.singleColumnPlateWidth)
        XCTAssertEqual(
            layout6.plateHeight,
            ceil(RunningAppsLayout.topChromeInset + RunningAppsLayout.headerHeight + layout6.contentHeight)
        )
        XCTAssertFalse(layout6.needsVerticalScroll)

        // 7 visible entries switches to 2-column layout.
        let sevenEntrySnapshot = RunningAppsSnapshot(
            noOpenWindows: makeEntries(prefix: "winless", count: 3, section: .noOpenWindows),
            running: makeEntries(prefix: "run", count: 3, section: .running),
            background: makeEntries(prefix: "bg", count: 1, section: .background),
            hasWindowAccess: true
        )
        let layout7 = RunningAppsLayout.compute(snapshot: sevenEntrySnapshot, availableHeight: RunningAppsLayout.maxPlateHeightCap)
        XCTAssertEqual(layout7.columns, 2)
        XCTAssertEqual(layout7.plateWidth, RunningAppsLayout.twoColumnPlateWidth)
        XCTAssertFalse(layout7.needsVerticalScroll)

        // Height cap formula allows ~23 apps across 3 cards without clipping or scrolling on standard displays.
        XCTAssertEqual(RunningAppsLayout.maxPlateHeightCap, 660)
        XCTAssertEqual(RunningAppsLayout.availableHeightCap(forVisibleHeight: 1000), 660)
        XCTAssertEqual(RunningAppsLayout.availableHeightCap(forVisibleHeight: 800), 576, accuracy: 0.01)
        XCTAssertEqual(RunningAppsLayout.availableHeightCap(forVisibleHeight: 240), 160, accuracy: 0.01)
        XCTAssertEqual(RunningAppsLayout.availableHeightCap(forVisibleHeight: 120), RunningAppsLayout.minPlateHeight)

        let twentyThreeSnapshot = RunningAppsSnapshot(
            noOpenWindows: makeEntries(prefix: "winless", count: 6, section: .noOpenWindows),
            running: makeEntries(prefix: "run", count: 14, section: .running),
            background: makeEntries(prefix: "bg", count: 3, section: .background),
            hasWindowAccess: true
        )
        let layout23 = RunningAppsLayout.compute(
            snapshot: twentyThreeSnapshot,
            availableHeight: RunningAppsLayout.availableHeightCap(forVisibleHeight: 1000)
        )
        XCTAssertEqual(layout23.columns, 2)
        XCTAssertLessThanOrEqual(layout23.plateHeight, RunningAppsLayout.maxPlateHeightCap)
        XCTAssertFalse(layout23.needsVerticalScroll)

        // Many entries clamps height to cap and enables vertical scrolling.
        let largeSnapshot = RunningAppsSnapshot(
            noOpenWindows: makeEntries(prefix: "winless", count: 16, section: .noOpenWindows),
            running: makeEntries(prefix: "run", count: 14, section: .running),
            background: makeEntries(prefix: "bg", count: 4, section: .background),
            hasWindowAccess: true
        )
        let largeLayout = RunningAppsLayout.compute(snapshot: largeSnapshot, availableHeight: RunningAppsLayout.maxPlateHeightCap)
        XCTAssertEqual(largeLayout.columns, 2)
        XCTAssertEqual(largeLayout.plateWidth, RunningAppsLayout.twoColumnPlateWidth)
        XCTAssertEqual(largeLayout.plateHeight, RunningAppsLayout.maxPlateHeightCap)
        XCTAssertTrue(largeLayout.needsVerticalScroll)

        // Controller presents 2-column plate and keeps hover mode alive in the 8pt bridge while locked outside click dismisses.
        let liveMouse = NSEvent.mouseLocation
        let anchorX = liveMouse.x < screen.frame.midX ? (screen.frame.maxX - 280) : (screen.frame.minX + 200)
        let anchor = NSRect(x: anchorX, y: screen.frame.minY + 40, width: 48, height: 32)
        let style = TaskbarStyle(layout: .floating)

        let controller = RunningAppsController()
        defer { controller.hide(animated: false) }
        controller.snapshotProvider = { largeSnapshot }
        controller.open(at: anchor, on: screen, style: style, mode: .hover)
        try await Task.sleep(for: .milliseconds(240))

        let pose = try XCTUnwrap(controller.visiblePlatePose(on: screenID))
        XCTAssertEqual(pose.plateFrame.width, RunningAppsLayout.twoColumnPlateWidth, accuracy: 0.5)
        XCTAssertLessThanOrEqual(pose.plateFrame.height, RunningAppsLayout.maxPlateHeightCap + 0.5)
        XCTAssertEqual(controller.sceneModel?.columns, 2)
        XCTAssertEqual(controller.sceneModel?.countSummary, "\(largeSnapshot.badgeCount)")
        XCTAssertFalse(controller.sceneModel?.countSummary.contains("·") ?? true)

        let gapPoint = NSPoint(x: anchor.midX, y: anchor.maxY + HoverPopoverMotion.anchorGap / 2)
        XCTAssertFalse(controller.containsPoint(gapPoint))
        XCTAssertTrue(controller.containsHoverPoint(gapPoint))

        // Hover pointer event in the 8pt gap must not schedule dismissal.
        controller.pointerEvent(.mouseMoved, at: gapPoint, overButton: false, trackingMenu: false, hideDelay: 0.03)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.mode, .hover)

        // Locked mode click in the 8pt gap still dismisses (uses containsPoint, not bridge).
        controller.promoteToLockedOpen()
        XCTAssertEqual(controller.mode, .locked)
        controller.pointerEvent(.leftMouseDown, at: gapPoint, overButton: false, trackingMenu: false, hideDelay: 0.03)
        XCTAssertEqual(controller.mode, .hidden)
    }

    func testThreeWayHoverHandoffAcrossRunningAppsStickiesAndPreview() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let screenID = try displayID(for: screen)
        let runningAnchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY + 40, width: 48, height: 32)
        let stickiesAnchor = NSRect(x: screen.frame.minX + 114, y: screen.frame.minY + 40, width: 32, height: 32)
        let previewAnchor = NSRect(x: screen.frame.minX + 160, y: screen.frame.minY + 40, width: 64, height: 32)
        let style = TaskbarStyle(layout: .floating)

        let dir = tempDir("three-way-handoff")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runningApps = RunningAppsController()
        let stickies = StickiesController(url: dir.appendingPathComponent("stickies.json"))
        let preview = PreviewController()
        defer {
            runningApps.hide(animated: false)
            stickies.hide(animated: false)
            preview.hide(animated: false)
        }

        let snapshot = sampleSnapshot()
        runningApps.snapshotProvider = { snapshot }
        await stickies.loadNow()

        let item = TrackedWindow(
            identity: .init(pid: 88, launched: 1, windowID: 8),
            appName: "Fixture",
            bundleID: "test.three-way",
            title: "Main",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )
        let image = NSImage(size: item.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        _ = await snapshots.capture(item.identity)

        // 1. Open Running Apps in hover mode -> capture pose -> hand off to Stickies.
        runningApps.open(at: runningAnchor, on: screen, style: style, mode: .hover)
        try await Task.sleep(for: .milliseconds(240))
        let runningPose = try XCTUnwrap(runningApps.visiblePlatePose(on: screenID))
        XCTAssertEqual(runningPose.plateFrame.minY, runningAnchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)

        runningApps.dismissForHandoff()
        XCTAssertEqual(runningApps.mode, .hidden)
        XCTAssertNil(runningApps.visiblePlatePose(on: screenID))

        stickies.scheduleHover(
            anchor: stickiesAnchor,
            screen: screen,
            style: style,
            cardSize: .standard,
            showDelay: 0.5,
            handoffFrom: runningPose
        )
        XCTAssertEqual(stickies.mode, .hover)
        _ = try XCTUnwrap(stickies.visiblePlatePose(on: screenID))

        // 2. Hand off Stickies -> Preview, verifying consumeHandoff is deferred until present() runs.
        var releaseCapture: CheckedContinuation<NSImage?, Never>?
        let deferredItem = TrackedWindow(
            identity: .init(pid: 89, launched: 1, windowID: 9),
            appName: "DeferredFixture",
            bundleID: "test.three-way.deferred",
            title: "Async",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )
        let deferredSnapshots = SnapshotService(
            captureImage: { _, _ in
                await withCheckedContinuation { continuation in
                    releaseCapture = continuation
                }
            },
            permission: { true },
            stageManagerEnabled: { false }
        )
        var handoffConsumedCount = 0
        preview.show(
            windows: [deferredItem],
            anchor: previewAnchor,
            screen: screen,
            snapshots: deferredSnapshots,
            style: style,
            previewHeight: 180,
            consumeHandoff: {
                handoffConsumedCount += 1
                let pose = stickies.visiblePlatePose(on: screenID)
                stickies.dismissForHandoff()
                return pose
            },
            isStillValid: { true },
            canCreateWindow: { _ in false },
            choose: { _ in },
            perform: { _, _ in }
        )
        for _ in 0..<20 where releaseCapture == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(preview.isPreparing)
        XCTAssertEqual(handoffConsumedCount, 0, "Outgoing hover popover must stay open while preview capture is pending")
        XCTAssertEqual(stickies.mode, .hover)
        XCTAssertNotNil(stickies.visiblePlatePose(on: screenID))

        // Cancelling before capture finishes must never consume/dismiss the outgoing popover.
        preview.cancelPreparation()
        releaseCapture?.resume(returning: image)
        releaseCapture = nil
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(handoffConsumedCount, 0)
        XCTAssertEqual(stickies.mode, .hover)
        XCTAssertNotNil(stickies.visiblePlatePose(on: screenID))

        // Cached preview presents immediately and consumes the live handoff on presentation.
        preview.show(
            windows: [item],
            anchor: previewAnchor,
            screen: screen,
            snapshots: snapshots,
            style: style,
            previewHeight: 180,
            consumeHandoff: {
                handoffConsumedCount += 1
                let pose = stickies.visiblePlatePose(on: screenID)
                stickies.dismissForHandoff()
                return pose
            },
            isStillValid: { true },
            canCreateWindow: { _ in false },
            choose: { _ in },
            perform: { _, _ in }
        )
        XCTAssertEqual(handoffConsumedCount, 1)
        XCTAssertNil(stickies.visiblePlatePose(on: screenID))
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        let previewPose = try XCTUnwrap(preview.visiblePlatePose(on: screenID))

        // 3. Hand off Preview -> Running Apps.
        preview.dismissForHandoff()
        XCTAssertNil(preview.visiblePlatePose(on: screenID))

        runningApps.scheduleHover(
            anchor: runningAnchor,
            screen: screen,
            style: style,
            showDelay: 0.5,
            handoffFrom: previewPose
        )
        XCTAssertEqual(runningApps.mode, .hover)
        let runningPanel = try XCTUnwrap(runningApps.panel)
        runningApps.updateAnchor(runningAnchor, on: screenID)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertFalse(runningPanel.contentView is RunningAppsChrome,
                           "Unchanged anchor update must keep active PanelMotion running")
        }

        // Mid-handoff hide restores RunningAppsChrome cleanly and restores resting frame (not giant envelope).
        let restingPlateSize = RunningAppsLayout.compute(
            snapshot: snapshot,
            availableHeight: RunningAppsLayout.availableHeightCap(forVisibleHeight: screen.visibleFrame.height)
        )
        let expectedRestingWidth = restingPlateSize.plateWidth + PreviewChrome.shadowInset * 2
        runningApps.hide(animated: true)
        XCTAssertEqual(runningApps.mode, .hidden)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await Task.sleep(for: .milliseconds(220))
        }
        XCTAssertFalse(runningPanel.isVisible)
        XCTAssertTrue(runningPanel.contentView is RunningAppsChrome)
        XCTAssertEqual(runningPanel.frame.width, expectedRestingWidth, accuracy: 1)

        // Same interrupted-handoff hide protection on StickiesController: capture baseline resting frame first.
        stickies.toggle(at: stickiesAnchor, on: screen, style: style, cardSize: .standard)
        let stickiesPanel = try XCTUnwrap(stickies.panel)
        let expectedStickiesRestingFrame = stickiesPanel.frame
        stickies.hide(animated: false)

        let widePose = HoverPopoverPose(
            plateFrame: NSRect(x: runningAnchor.minX, y: runningAnchor.maxY + HoverPopoverMotion.anchorGap, width: 468, height: 220),
            alpha: 1
        )
        stickies.scheduleHover(
            anchor: stickiesAnchor,
            screen: screen,
            style: style,
            cardSize: .standard,
            showDelay: 0.5,
            handoffFrom: widePose
        )
        let stickiesEnvelopeWidth = stickiesPanel.frame.width
        stickies.hide(animated: true)
        XCTAssertEqual(stickies.mode, .hidden)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await Task.sleep(for: .milliseconds(220))
            XCTAssertGreaterThan(stickiesEnvelopeWidth, expectedStickiesRestingFrame.width + 1)
        }
        XCTAssertFalse(stickiesPanel.isVisible)
        XCTAssertTrue(stickiesPanel.contentView is StickiesChrome)
        XCTAssertEqual(stickiesPanel.frame.width, expectedStickiesRestingFrame.width, accuracy: 1)
    }

    func testShortcutGatingContextMenusAndControllerIntegration() {
        let dir = tempDir("running-apps-shortcut")
        let suite = "app.mactaskbar.running-apps-ctrl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        var registeredIDs: [UInt32] = []
        let global = GlobalShortcutManager(
            directory: dir,
            allowSystemOverride: false,
            control: SystemHotKeyFixture(),
            permission: { true },
            registerHotKey: { id, _, _ in
                registeredIDs.append(id)
                return (noErr, {})
            }
        )
        defer { global.stop() }

        var fired: [GlobalShortcutTrigger] = []
        global.onTrigger = { fired.append($0) }

        var shortcutSettings = ShortcutSettings(appPanelMode: .off)
        shortcutSettings.assign(KeyCombo(keyCode: 15, modifiers: KeyCombo.optionBit, keyName: "R"), to: .toggleRunningApps)

        global.configure(settings: shortcutSettings, stickiesEnabled: true, runningAppsEnabled: false)
        XCTAssertEqual(global.state(for: .toggleRunningApps), .unavailable(L10n.tr("Running Apps is turned off.")))
        XCTAssertEqual(global.runningAppsSummaryStatus, "⌥R")
        XCTAssertFalse(registeredIDs.contains(ShortcutAction.toggleRunningApps.hotKeyID))

        global.configure(settings: shortcutSettings, stickiesEnabled: true, runningAppsEnabled: true)
        XCTAssertTrue(global.state(for: .toggleRunningApps).isRegistered)
        XCTAssertTrue(registeredIDs.contains(ShortcutAction.toggleRunningApps.hotKeyID))
        XCTAssertTrue(global.receiveHotKey(id: ShortcutAction.toggleRunningApps.hotKeyID, kind: UInt32(kEventHotKeyPressed)))
        XCTAssertEqual(fired, [.action(.toggleRunningApps)])

        let clearedShortcuts = ShortcutSettings(appPanelMode: .off)
        global.configure(settings: clearedShortcuts, stickiesEnabled: true, runningAppsEnabled: true)
        XCTAssertEqual(global.runningAppsSummaryStatus, L10n.tr("Not set"))

        let controller = TaskbarController(stateDirectory: dir, e2e: false, settingsSuite: suite)
        defer { controller.stopInventoryRefresh() }

        let snapshot = sampleSnapshot()
        let windowless = snapshot.noOpenWindows[0]
        let finder = snapshot.running[0]
        let hiddenBrowser = snapshot.running[1]
        let background = snapshot.background[0]

        let liveMenu = controller.runningAppsEntryContextMenu(windowless)
        let liveTitles = liveMenu.items.map(\.title)
        XCTAssertTrue(liveTitles.contains(L10n.tr("Hide")))
        XCTAssertTrue(liveTitles.contains(L10n.tr("Quit")))
        XCTAssertTrue(liveTitles.contains(L10n.tr("Force Quit")))
        XCTAssertTrue(liveTitles.contains(L10n.tr("Keep on Quit Windowless")))
        XCTAssertTrue(liveTitles.contains(L10n.tr("Pin to Taskbar")))
        XCTAssertTrue(liveTitles.contains(L10n.tr("Show in Finder")))

        let hiddenMenu = controller.runningAppsEntryContextMenu(hiddenBrowser)
        XCTAssertTrue(hiddenMenu.items.map(\.title).contains(L10n.tr("Show")))

        let finderMenu = controller.runningAppsEntryContextMenu(finder)
        let finderTitles = finderMenu.items.map(\.title)
        XCTAssertFalse(finderTitles.contains(L10n.tr("Hide")))
        XCTAssertFalse(finderTitles.contains(L10n.tr("Quit")))
        XCTAssertFalse(finderTitles.contains(L10n.tr("Force Quit")))
        XCTAssertFalse(finderTitles.contains(L10n.tr("Keep on Quit Windowless")))
        XCTAssertTrue(finderTitles.contains(L10n.tr("Show in Finder")))

        let bgMenu = controller.runningAppsEntryContextMenu(background)
        let bgTitles = bgMenu.items.map(\.title)
        XCTAssertTrue(bgTitles.contains(L10n.tr("Open")))
        XCTAssertTrue(bgTitles.contains(L10n.tr("Stop Running in Background")))
        XCTAssertTrue(bgTitles.contains(L10n.tr("Force Stop")))
        XCTAssertTrue(bgTitles.contains(L10n.tr("Background Activity Settings…")))
        XCTAssertTrue(bgTitles.contains(L10n.tr("Pin to Taskbar")))
        XCTAssertTrue(bgTitles.contains(L10n.tr("Show in Finder")))

        // Toggling Keep on Quit Windowless persists to settings.
        controller.toggleSkipQuitAll(windowless.bundleID)
        XCTAssertEqual(controller.settings.excludedQuitAllApps, [windowless.bundleID])
        controller.toggleSkipQuitAll(windowless.bundleID)
        XCTAssertEqual(controller.settings.excludedQuitAllApps, [])

        // DesktopPanelContent detects runningAppsEnabled and runningAppsShowCountBadge changes.
        let baseContent = DesktopPanelContent(
            windows: [],
            icons: [],
            style: TaskbarStyle(),
            alignment: .center,
            buttonWidth: 188,
            showAppsLabel: true,
            runningAppsEnabled: true,
            runningAppsShowCountBadge: true,
            runningAppsBadgeCount: 3,
            stickiesEnabled: true,
            groupByApp: true,
            mergeMode: .whenFull,
            showAppNames: true,
            notificationBadgesEnabled: true,
            badges: [:],
            pinnedApps: [],
            displayOverrides: [:],
            autoHide: false,
            contrast: false,
            accent: NSColor.controlAccentColor.cgColor
        )
        let toggledBadge = DesktopPanelContent(
            windows: [],
            icons: [],
            style: TaskbarStyle(),
            alignment: .center,
            buttonWidth: 188,
            showAppsLabel: true,
            runningAppsEnabled: true,
            runningAppsShowCountBadge: false,
            runningAppsBadgeCount: 0,
            stickiesEnabled: true,
            groupByApp: true,
            mergeMode: .whenFull,
            showAppNames: true,
            notificationBadgesEnabled: true,
            badges: [:],
            pinnedApps: [],
            displayOverrides: [:],
            autoHide: false,
            contrast: false,
            accent: NSColor.controlAccentColor.cgColor
        )
        XCTAssertNotEqual(baseContent, toggledBadge)
    }

    func testVerifiedWindowLaunchesExcludesPendingWithheldAndPreservesAcrossLifecycleRetire() {
        let dir = tempDir("verified-window-launches")
        let suite = "app.mactaskbar.verified-launches.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let controller = TaskbarController(stateDirectory: dir, e2e: false, settingsSuite: suite)
        defer { controller.stopInventoryRefresh() }

        let verifiedPID: Int32 = 5001
        let pendingPID: Int32 = 5002
        let withheldPID: Int32 = 5003
        let retiringPID: Int32 = 5004

        let initialScan = WindowScan(
            windows: [],
            successfulPIDs: [verifiedPID, pendingPID, withheldPID, retiringPID],
            runningPIDs: [verifiedPID, pendingPID, withheldPID, retiringPID],
            activeSpaces: [:],
            confirmedClosed: [],
            serverWindowIDs: nil,
            fullscreenSurfaces: nil,
            frontPID: nil,
            presentingPID: nil,
            processLaunches: [
                verifiedPID: 100.5,
                pendingPID: 101.5,
                withheldPID: 102.5,
                retiringPID: 103.5,
            ],
            pendingAXPIDs: [pendingPID],
            withheldWindowPIDs: [withheldPID]
        )
        XCTAssertTrue(controller.acceptScan(initialScan, spaceRevision: controller.spaceRevision))
        XCTAssertEqual(controller.verifiedWindowLaunches[verifiedPID], 100.5)
        XCTAssertEqual(controller.verifiedWindowLaunches[retiringPID], 103.5)
        XCTAssertNil(controller.verifiedWindowLaunches[pendingPID], "pendingAXPIDs must not be marked verified windowless")
        XCTAssertNil(controller.verifiedWindowLaunches[withheldPID], "withheldWindowPIDs must not be marked verified windowless")

        // A lifecycle-only retirement of an unrelated windowed PID must not wipe verifiedPID.
        var lifecycleScan = WindowScan(
            windows: [],
            successfulPIDs: [],
            runningPIDs: [],
            activeSpaces: [:],
            confirmedClosed: [],
            serverWindowIDs: nil,
            fullscreenSurfaces: nil,
            frontPID: nil,
            presentingPID: nil
        )
        lifecycleScan.lifecycleOnly = true
        XCTAssertTrue(controller.acceptScan(lifecycleScan, spaceRevision: controller.spaceRevision))
        XCTAssertEqual(controller.verifiedWindowLaunches[verifiedPID], 100.5)

        // PID reuse (different launch timestamp) invalidates the old verified entry.
        let reusedScan = WindowScan(
            windows: [],
            successfulPIDs: [],
            runningPIDs: [verifiedPID],
            activeSpaces: [:],
            confirmedClosed: [],
            serverWindowIDs: nil,
            fullscreenSurfaces: nil,
            frontPID: nil,
            presentingPID: nil,
            processLaunches: [verifiedPID: 200.5],
            scannedPIDs: [retiringPID]
        )
        XCTAssertTrue(controller.acceptScan(reusedScan, spaceRevision: controller.spaceRevision))
        XCTAssertNil(controller.verifiedWindowLaunches[verifiedPID], "Reused PID with different launch time must be invalidated")

        // Drive production renderPanel with a nonzero running-app count and runningAppsShowCountBadge = false.
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { return }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: 1]
        controller.settings.runningAppsEnabled = true
        let liveSnapshot = controller.currentRunningAppsSnapshot()
        XCTAssertGreaterThan(liveSnapshot.badgeCount, 0)

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel
        defer {
            controller.desktopPanelCache.removeAll()
            panel.stopPresentation()
        }

        controller.settings.runningAppsShowCountBadge = true
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.runningAppsButton.count, liveSnapshot.badgeCount)
        XCTAssertEqual(panel.runningAppsButton.controlPresentation?.showsCountBadge, true)
        XCTAssertFalse(panel.runningAppsButton.roundedSquare)

        controller.settings.runningAppsShowCountBadge = false
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.runningAppsButton.count, 0)
        XCTAssertEqual(panel.runningAppsButton.controlPresentation?.showsCountBadge, false)
        XCTAssertTrue(panel.runningAppsButton.roundedSquare)
        XCTAssertEqual(panel.runningAppsButton.toolTip, L10n.fmt("Running Apps (%lld)", liveSnapshot.badgeCount))
    }

    func testRunningAppsSettingsPageKeptManagerRowHintsAndFinderQuitGuard() async throws {
        _ = NSApplication.shared
        let dir = tempDir("running-apps-settings")
        let suite = "app.mactaskbar.running-apps-settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        // Dedicated Running Apps settings page sits under Features between App Panel and Stickies.
        XCTAssertEqual(SettingsSidebarSection.features.pages, [.launchpad, .runningApps, .stickies])
        XCTAssertEqual(SettingsPage.runningApps.title, L10n.tr("Running Apps"))

        let controller = TaskbarController(stateDirectory: dir, e2e: false, settingsSuite: suite)
        defer { controller.stopInventoryRefresh() }

        let model = SettingsPanelModel(settings: controller.settings, controller: controller)
        model.refresh()
        let revBeforeStopBg = model.revision
        controller.settings.stopBackgroundOnQuit = true
        model.refresh()
        XCTAssertNotEqual(model.revision, revBeforeStopBg)

        // Kept on Quit Windowless manager adds/removes bundle IDs and refuses Finder.
        model.addKeptOnQuitWindowlessApps([RunningAppsGrouping.finderBundleID])
        XCTAssertEqual(controller.settings.excludedQuitAllApps, [])
        XCTAssertFalse(model.exclusionError(for: .quitWindowless).isEmpty)

        model.addKeptOnQuitWindowlessApps(["com.example.kept", "COM.EXAMPLE.KEPT", RunningAppsGrouping.finderBundleID])
        XCTAssertEqual(controller.settings.excludedQuitAllApps, ["com.example.kept"])
        XCTAssertEqual(model.keptOnQuitWindowlessApps.map(\.id), ["com.example.kept"])
        XCTAssertTrue(model.exclusionError(for: .quitWindowless).isEmpty)

        model.removeKeptOnQuitWindowlessApp("com.example.kept")
        XCTAssertEqual(controller.settings.excludedQuitAllApps, [])

        // Finder guard in RunningAppsMonitor.quitRunningApplication refuses to quit Finder.
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: RunningAppsGrouping.finderBundleID).first {
            let monitor = RunningAppsMonitor()
            defer { monitor.stop() }
            XCTAssertFalse(monitor.quitRunningApplication(finder, force: false, stopBackgroundAfterExit: true))
        }

        // Rendered RunningAppsPopoverView omits Minimized/Hidden hints and keeps accessible Kept label.
        let snapshot = RunningAppsSnapshot(
            noOpenWindows: [
                RunningAppEntry(
                    id: "pid:301",
                    pid: 301,
                    processStartTime: 1000,
                    bundleID: "com.example.kept",
                    name: "KeptApp",
                    bundlePath: "/Applications/KeptApp.app",
                    section: .noOpenWindows,
                    windowCount: 0,
                    isHidden: false,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: true,
                    coalitionPIDs: []
                ),
            ],
            running: [
                RunningAppEntry(
                    id: "pid:302",
                    pid: 302,
                    processStartTime: 1001,
                    bundleID: "com.example.hidden",
                    name: "Notes",
                    bundlePath: "/Applications/Notes.app",
                    section: .running,
                    windowCount: 1,
                    isHidden: true,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: []
                ),
                RunningAppEntry(
                    id: "pid:303",
                    pid: 303,
                    processStartTime: 1002,
                    bundleID: "com.example.minimized",
                    name: "Safari",
                    bundlePath: "/Applications/Safari.app",
                    section: .running,
                    windowCount: 1,
                    isHidden: false,
                    isMinimizedOnly: true,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: []
                ),
            ],
            background: [],
            hasWindowAccess: true
        )

        // Row accessibility labels omit Minimized/Hidden hints and keep "kept on quit windowless" for Kept entries.
        let keptLabel = RunningAppRowView.accessibilityLabel(for: snapshot.noOpenWindows[0])
        XCTAssertEqual(keptLabel, "KeptApp, \(L10n.tr("kept on quit windowless"))")

        let hiddenLabel = RunningAppRowView.accessibilityLabel(for: snapshot.running[0])
        XCTAssertEqual(hiddenLabel, "Notes")
        XCTAssertFalse(hiddenLabel.localizedCaseInsensitiveContains("hidden"))

        let minimizedLabel = RunningAppRowView.accessibilityLabel(for: snapshot.running[1])
        XCTAssertEqual(minimizedLabel, "Safari")
        XCTAssertFalse(minimizedLabel.localizedCaseInsensitiveContains("minimized"))

        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 80, y: screen.frame.minY + 40, width: 48, height: 32)
        let popover = RunningAppsController()
        defer { popover.hide(animated: false) }
        popover.snapshotProvider = { snapshot }
        popover.open(at: anchor, on: screen, style: TaskbarStyle(renderingMode: .liquidGlass), mode: .locked)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(popover.isVisible)
        let contentView = try XCTUnwrap(popover.panel?.contentView)
        contentView.layoutSubtreeIfNeeded()
    }

    func testBackgroundStopNoticeLayoutStateTransitionsAndHoverStopClickDelivery() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let liveMouse = NSEvent.mouseLocation
        let anchorX = liveMouse.x < screen.frame.midX ? (screen.frame.maxX - 180) : (screen.frame.minX + 120)
        let anchor = NSRect(x: anchorX, y: screen.frame.minY + 40, width: 48, height: 32)
        let style = TaskbarStyle(renderingMode: .liquidGlass)

        let bgEntry = RunningAppEntry(
            id: "asn:9001",
            pid: nil,
            processStartTime: nil,
            bundleID: "com.tinyspeck.slackmacgap",
            name: "Slack",
            bundlePath: "/Applications/Slack.app",
            section: .background,
            windowCount: 0,
            isHidden: false,
            isMinimizedOnly: false,
            isFrontmost: false,
            isFinder: false,
            canQuit: true,
            isSkippedOnQuitAll: false,
            coalitionPIDs: []
        )
        let snapshotWithBG = RunningAppsSnapshot(
            noOpenWindows: [],
            running: [],
            background: [bgEntry],
            hasWindowAccess: true
        )

        // Layout accounts for the failure notice height cleanly.
        let availableHeight = RunningAppsLayout.availableHeightCap(forVisibleHeight: screen.visibleFrame.height)
        let layoutWithoutNotice = RunningAppsLayout.compute(snapshot: snapshotWithBG, availableHeight: availableHeight, hasNotice: false)
        let layoutWithNotice = RunningAppsLayout.compute(snapshot: snapshotWithBG, availableHeight: availableHeight, hasNotice: true)
        XCTAssertEqual(
            layoutWithNotice.plateHeight - layoutWithoutNotice.plateHeight,
            RunningAppsLayout.noticeTopSpacing + RunningAppsLayout.noticeHeight,
            accuracy: 0.5
        )

        let controller = RunningAppsController()
        defer { controller.hide(animated: false) }
        var stoppedCalls: [(String, Bool)] = []
        var openedSettingsCount = 0
        controller.snapshotProvider = { snapshotWithBG }
        controller.onStopBackgroundApp = { entry, force in stoppedCalls.append((entry.id, force)) }
        controller.onOpenBackgroundActivitySettings = { openedSettingsCount += 1 }

        // Open in hover mode (nonactivatingPanel, canBecomeKey == false).
        controller.open(at: anchor, on: screen, style: style, mode: .hover)
        try await Task.sleep(for: .milliseconds(80))
        let panel = try XCTUnwrap(controller.panel)
        let model = try XCTUnwrap(controller.sceneModel)
        XCTAssertEqual(controller.mode, .hover)
        XCTAssertFalse(panel.canBecomeKey)

        // Stopping -> Failed shows notice and grows panel frame; Settings action opens settings & hides panel.
        let initialPanelHeight = panel.frame.height
        controller.handleBackgroundStopStateChanged(bgEntry, state: .stopping)
        XCTAssertTrue(model.stoppingEntryIDs.contains(bgEntry.id))
        XCTAssertNil(model.backgroundStopNotice)

        controller.handleBackgroundStopStateChanged(bgEntry, state: .failed)
        XCTAssertFalse(model.stoppingEntryIDs.contains(bgEntry.id))
        XCTAssertEqual(model.backgroundStopNotice, BackgroundStopNotice(entryID: bgEntry.id, appName: "Slack"))
        XCTAssertEqual(
            panel.frame.height - initialPanelHeight,
            RunningAppsLayout.noticeTopSpacing + RunningAppsLayout.noticeHeight,
            accuracy: 1.0
        )

        // Removing the stopped app from the snapshot automatically dismisses its failure notice and restores panel height.
        let clearedSnapshot = RunningAppsSnapshot(noOpenWindows: [], running: [], background: [], hasWindowAccess: true)
        controller.updateSnapshot(clearedSnapshot)
        XCTAssertNil(model.backgroundStopNotice)

        // Restore background entry, show notice again, and verify notice settings button invokes callback & hides panel.
        controller.updateSnapshot(snapshotWithBG)
        controller.handleBackgroundStopStateChanged(bgEntry, state: .failed)
        XCTAssertNotNil(model.backgroundStopNotice)
        model.onOpenBackgroundActivitySettings?()
        XCTAssertEqual(openedSettingsCount, 1)
        XCTAssertEqual(controller.mode, .hidden)

        // Verify direct Stop action invocation in hover mode keeps panel visible and forwards force flag.
        controller.open(at: anchor, on: screen, style: style, mode: .hover)
        model.onStopBackgroundApp?(bgEntry, false)
        XCTAssertEqual(stoppedCalls.count, 1)
        XCTAssertEqual(stoppedCalls[0].0, bgEntry.id)
        XCTAssertEqual(stoppedCalls[0].1, false)
        XCTAssertTrue(controller.isVisible)
    }
}
