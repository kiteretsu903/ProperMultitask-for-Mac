import XCTest
@testable import TaskbarCore

final class RunningAppsModelTests: XCTestCase {
    func testPopoverOpenTriggerTitlesAndCodable() throws {
        XCTAssertEqual(PopoverOpenTrigger.hover.title, L10n.tr("Hover"))
        XCTAssertEqual(PopoverOpenTrigger.click.title, L10n.tr("Click"))

        let encoded = try JSONEncoder().encode(PopoverOpenTrigger.click)
        let decoded = try JSONDecoder().decode(PopoverOpenTrigger.self, from: encoded)
        XCTAssertEqual(decoded, .click)
    }

    func testGroupingSplitsWindowlessRunningAndBackgroundAndExcludesFinderFromBadge() throws {
        let liveApps: [LiveRunningApp] = [
            LiveRunningApp(pid: 100, bundleID: "com.apple.finder", name: "Finder", bundlePath: "/System/Library/CoreServices/Finder.app"),
            LiveRunningApp(pid: 101, bundleID: "com.apple.campo", name: "Siri", bundlePath: "/System/Applications/Siri AI.app"),
            LiveRunningApp(pid: 102, bundleID: "com.apple.loginwindow", name: "loginwindow", bundlePath: "/System/Library/CoreServices/loginwindow.app"),
            LiveRunningApp(pid: 201, bundleID: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app", isFrontmost: true),
            LiveRunningApp(pid: 202, bundleID: "com.apple.Notes", name: "Notes", bundlePath: "/System/Applications/Notes.app"),
            LiveRunningApp(pid: 203, bundleID: "com.apple.Mail", name: "Mail", bundlePath: "/System/Applications/Mail.app", isHidden: true),
            LiveRunningApp(pid: 204, bundleID: "com.apple.TextEdit", name: "TextEdit", bundlePath: "/System/Applications/TextEdit.app"),
            LiveRunningApp(pid: 205, bundleID: "com.apple.Preview", name: "Preview", bundlePath: "/System/Applications/Preview.app"),
        ]

        let windowsByPID: [Int32: AppWindowSummary] = [
            201: AppWindowSummary(totalCount: 2, minimizedCount: 0), // Normal open windows
            202: AppWindowSummary(totalCount: 1, minimizedCount: 1), // Minimized-only window stays in running
            203: AppWindowSummary(totalCount: 1, minimizedCount: 0), // Hidden app with window stays in running
            // 100 (Finder), 204 (TextEdit), 205 (Preview) have 0 windows across all Spaces.
        ]

        let backgroundApps: [ExitedBackgroundApp] = [
            ExitedBackgroundApp(
                asn: 0x1001,
                exitedPID: 500,
                bundleID: "com.example.SyncHelper",
                name: "Sync Helper",
                bundlePath: "/Applications/SyncHelper.app",
                coalitionPIDs: [501, 502]
            ),
            // Duplicate of live Safari at the same bundle path should be skipped.
            ExitedBackgroundApp(
                asn: 0x1002,
                exitedPID: 600,
                bundleID: "com.apple.Safari",
                name: "Safari",
                bundlePath: "/Applications/Safari.app",
                coalitionPIDs: [601]
            ),
        ]

        let snapshot = RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: windowsByPID,
            verifiedWindowPIDs: [100, 201, 202, 203, 204, 205],
            backgroundApps: backgroundApps,
            hasWindowAccess: true,
            excludedQuitAllBundleIDs: ["com.apple.TextEdit"]
        )

        // Windowless section contains Preview and TextEdit (sorted), never Finder.
        XCTAssertEqual(snapshot.noOpenWindows.map(\.name), ["Preview", "TextEdit"])
        XCTAssertFalse(snapshot.noOpenWindows.contains(where: \.isFinder))
        XCTAssertEqual(snapshot.noOpenWindows.first(where: { $0.bundleID == "com.apple.TextEdit" })?.isSkippedOnQuitAll, true)
        XCTAssertEqual(snapshot.noOpenWindows.first(where: { $0.bundleID == "com.apple.Preview" })?.isSkippedOnQuitAll, false)

        // Quit All skips excludedQuitAllBundleIDs and never includes Finder.
        XCTAssertEqual(snapshot.quitAllTargets.map(\.bundleID), ["com.apple.Preview"])

        // Running section keeps Finder (canQuit=false), Mail (hidden), Notes (minimized-only), Safari (frontmost).
        XCTAssertEqual(snapshot.running.map(\.name), ["Finder", "Mail", "Notes", "Safari"])
        let finder = try XCTUnwrap(snapshot.running.first(where: \.isFinder))
        XCTAssertFalse(finder.canQuit)
        XCTAssertEqual(finder.windowCount, 0)

        let notes = try XCTUnwrap(snapshot.running.first(where: { $0.bundleID == "com.apple.Notes" }))
        XCTAssertTrue(notes.isMinimizedOnly)
        XCTAssertEqual(notes.windowCount, 1)

        let mail = try XCTUnwrap(snapshot.running.first(where: { $0.bundleID == "com.apple.Mail" }))
        XCTAssertTrue(mail.isHidden)
        XCTAssertFalse(mail.isMinimizedOnly)

        // Background section includes Sync Helper and drops duplicate live Safari.
        XCTAssertEqual(snapshot.background.map(\.name), ["Sync Helper"])
        XCTAssertEqual(snapshot.background.first?.id, "asn:4097")
        XCTAssertNil(snapshot.background.first?.pid)
        XCTAssertEqual(snapshot.background.first?.coalitionPIDs, [501, 502])

        // Badge count includes noOpenWindows (2) + running excl. Finder (3) + background (1) = 6.
        XCTAssertEqual(snapshot.badgeCount, 6)
    }

    func testUnverifiedWindowEnumerationKeepsAppsOutOfNoOpenWindowsAndQuitAll() {
        let liveApps: [LiveRunningApp] = [
            LiveRunningApp(pid: 201, bundleID: "com.apple.Preview", name: "Preview", bundlePath: "/System/Applications/Preview.app"),
            LiveRunningApp(pid: 202, bundleID: "com.apple.TextEdit", name: "TextEdit", bundlePath: "/System/Applications/TextEdit.app"),
        ]

        // Only PID 201 completed AX enumeration with 0 windows; PID 202 has not been verified yet.
        let snapshot = RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: [:],
            verifiedWindowPIDs: [201],
            backgroundApps: [],
            hasWindowAccess: true,
            excludedQuitAllBundleIDs: []
        )

        XCTAssertEqual(snapshot.noOpenWindows.map(\.bundleID), ["com.apple.Preview"])
        XCTAssertEqual(snapshot.quitAllTargets.map(\.bundleID), ["com.apple.Preview"])
        XCTAssertEqual(snapshot.running.map(\.bundleID), ["com.apple.TextEdit"])
        XCTAssertEqual(snapshot.badgeCount, 2)
    }

    func testWithoutWindowAccessDisablesNoOpenWindowsAndQuitAll() {
        let liveApps: [LiveRunningApp] = [
            LiveRunningApp(pid: 100, bundleID: "com.apple.finder", name: "Finder", bundlePath: "/System/Library/CoreServices/Finder.app"),
            LiveRunningApp(pid: 201, bundleID: "com.apple.Preview", name: "Preview", bundlePath: "/System/Applications/Preview.app"),
            LiveRunningApp(pid: 202, bundleID: "com.apple.TextEdit", name: "TextEdit", bundlePath: "/System/Applications/TextEdit.app"),
        ]

        let snapshot = RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: [:],
            verifiedWindowPIDs: [100, 201, 202],
            backgroundApps: [],
            hasWindowAccess: false,
            excludedQuitAllBundleIDs: []
        )

        XCTAssertFalse(snapshot.hasWindowAccess)
        XCTAssertTrue(snapshot.noOpenWindows.isEmpty)
        XCTAssertTrue(snapshot.quitAllTargets.isEmpty)
        XCTAssertEqual(snapshot.running.map(\.name), ["Finder", "Preview", "TextEdit"])
        XCTAssertEqual(snapshot.badgeCount, 2)
    }

    func testMultiInstanceAppsKeepDistinctPIDIdentitiesAndSortDeterministically() {
        let liveApps: [LiveRunningApp] = [
            LiveRunningApp(pid: 24591, bundleID: "com.openai.codex", name: "ChatGPT", bundlePath: "/Applications/ChatGPT.app"),
            LiveRunningApp(pid: 4929, bundleID: "com.openai.codex", name: "ChatGPT", bundlePath: "/Applications/ChatGPT.app"),
            LiveRunningApp(pid: 300, bundleID: "com.example.alpha", name: "alpha", bundlePath: "/Applications/alpha.app"),
            LiveRunningApp(pid: 301, bundleID: "com.example.beta", name: "Beta 10", bundlePath: "/Applications/Beta 10.app"),
            LiveRunningApp(pid: 302, bundleID: "com.example.beta2", name: "Beta 2", bundlePath: "/Applications/Beta 2.app"),
        ]

        let windowsByPID: [Int32: AppWindowSummary] = [
            24591: AppWindowSummary(totalCount: 1),
            4929: AppWindowSummary(totalCount: 2),
            300: AppWindowSummary(totalCount: 1),
            301: AppWindowSummary(totalCount: 1),
            302: AppWindowSummary(totalCount: 1),
        ]

        let snapshot = RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: windowsByPID,
            verifiedWindowPIDs: [4929, 24591, 300, 301, 302],
            backgroundApps: [],
            hasWindowAccess: true,
            excludedQuitAllBundleIDs: []
        )

        XCTAssertEqual(snapshot.running.map(\.name), ["alpha", "Beta 2", "Beta 10", "ChatGPT", "ChatGPT"])
        let chatGPTEntries = snapshot.running.filter { $0.bundleID == "com.openai.codex" }
        XCTAssertEqual(chatGPTEntries.map(\.id), ["pid:24591", "pid:4929"])
        XCTAssertEqual(Set(chatGPTEntries.compactMap(\.pid)), [4929, 24591])
        XCTAssertEqual(snapshot.badgeCount, 5)
    }

    func testSeparateInstallBackgroundAppIsRetainedWhileOverlappingCoalitionIsSkipped() {
        let liveApps: [LiveRunningApp] = [
            LiveRunningApp(pid: 700, bundleID: "com.example.Tool", name: "Tool", bundlePath: "/Applications/Tool.app"),
        ]
        let backgroundApps: [ExitedBackgroundApp] = [
            // Separate install path with disjoint coalition PIDs stays visible.
            ExitedBackgroundApp(
                asn: 0x2001,
                exitedPID: 800,
                bundleID: "com.example.Tool",
                name: "Tool Beta",
                bundlePath: "/Users/test/Applications/Tool.app",
                coalitionPIDs: [801]
            ),
            // Different bundle ID but overlapping live PID in coalition is skipped.
            ExitedBackgroundApp(
                asn: 0x2002,
                exitedPID: 850,
                bundleID: "com.example.Launcher",
                name: "Launcher",
                bundlePath: "/Applications/Launcher.app",
                coalitionPIDs: [700]
            ),
        ]

        let snapshot = RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: [700: AppWindowSummary(totalCount: 1)],
            verifiedWindowPIDs: [700],
            backgroundApps: backgroundApps,
            hasWindowAccess: true,
            excludedQuitAllBundleIDs: []
        )

        XCTAssertEqual(snapshot.background.map(\.name), ["Tool Beta"])
        XCTAssertEqual(snapshot.badgeCount, 2)
    }

    func testToggleRunningAppsShortcutActionGating() throws {
        XCTAssertEqual(ShortcutAction.toggleRunningApps.title, L10n.tr("Toggle Running Apps"))
        XCTAssertTrue(ShortcutAction.toggleRunningApps.requiresRunningAppsEnabled)
        XCTAssertFalse(ShortcutAction.toggleRunningApps.requiresStickiesEnabled)
        XCTAssertEqual(ShortcutAction.toggleRunningApps.hotKeyID, 10)

        let optR = KeyCombo(keyCode: 15, modifiers: KeyCombo.optionBit, keyName: "R")
        var settings = ShortcutSettings.defaults
        settings.assign(optR, to: .toggleRunningApps)

        XCTAssertEqual(settings.activeBinding(for: .toggleRunningApps, runningAppsEnabled: true), optR)
        XCTAssertNil(settings.activeBinding(for: .toggleRunningApps, runningAppsEnabled: false))

        let enabledBindings = settings.activeSingleBindings(stickiesEnabled: false, runningAppsEnabled: true)
        XCTAssertEqual(enabledBindings.map(\.0), [.toggleRunningApps])

        let disabledBindings = settings.activeSingleBindings(stickiesEnabled: true, runningAppsEnabled: false)
        XCTAssertTrue(disabledBindings.isEmpty)

        // Codable round-trip preserves toggleRunningApps.
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ShortcutSettings.self, from: encoded)
        XCTAssertEqual(decoded.bindings[.toggleRunningApps], optR)
    }

    func testOptimisticRemovalKeepsNewInstancesAndRestoresUnfinishedTargets() {
        let app = LiveRunningApp(pid: 21, processStartTime: 10, bundleID: "example.app", name: "App", bundlePath: nil)
        let other = LiveRunningApp(pid: 22, processStartTime: 11, bundleID: "example.other", name: "Other", bundlePath: nil)
        let helper = ExitedBackgroundApp(asn: 1, exitedPID: 21, bundleID: app.bundleID, name: "Helper", bundlePath: nil, coalitionPIDs: [31])
        let manual = ExitedBackgroundApp(asn: 2, exitedPID: 24, bundleID: "example.sync", name: "Sync", bundlePath: nil, coalitionPIDs: [32])
        let stop = PendingBackgroundStop(pid: 21, processStartTime: 10, bundleID: app.bundleID, bundlePath: nil, force: false, expiresAt: 25)

        func snapshot(_ live: [LiveRunningApp], removing: Bool) -> RunningAppsSnapshot {
            RunningAppsGrouping.build(
                liveApps: live, windowsByPID: [:], verifiedWindowPIDs: [22],
                backgroundApps: [helper, manual], hasWindowAccess: true, excludedQuitAllBundleIDs: [],
                quittingProcesses: removing ? [21: 10, 22: 11] : [:],
                stoppingBackgroundIDs: removing ? ["asn:2"] : [],
                postExitStops: removing && live.isEmpty ? [21: stop] : [:]
            )
        }

        let quitting = snapshot([app, other], removing: true)
        XCTAssertEqual(quitting.badgeCount, 0)
        XCTAssertTrue(quitting.quitAllTargets.isEmpty)
        XCTAssertTrue(snapshot([], removing: true).background.isEmpty)
        XCTAssertEqual(snapshot([], removing: false).background.map(\.name), ["Helper", "Sync"])
        XCTAssertEqual(snapshot([app, other], removing: false).quitAllTargets.map(\.pid), [22])
        let relaunched = LiveRunningApp(pid: 21, processStartTime: 12, bundleID: app.bundleID, name: "App", bundlePath: nil)
        XCTAssertEqual(snapshot([relaunched], removing: true).running.map(\.pid), [21])
    }

    func testPendingBackgroundStopQueueExpiryFinderGuardAndExactPIDMatching() {
        var queue = PendingBackgroundStopQueue()
        let baseNow: TimeInterval = 1000

        // Finder and non-positive PIDs are rejected.
        let finderStop = PendingBackgroundStop(
            pid: 50,
            processStartTime: 900,
            bundleID: RunningAppsGrouping.finderBundleID,
            bundlePath: "/System/Library/CoreServices/Finder.app",
            force: false,
            expiresAt: baseNow + PendingBackgroundStopQueue.expiryWindow
        )
        XCTAssertFalse(queue.register(finderStop, now: baseNow))
        let invalidPIDStop = PendingBackgroundStop(
            pid: 0,
            processStartTime: 900,
            bundleID: "com.example.app",
            bundlePath: "/Applications/Example.app",
            force: false,
            expiresAt: baseNow + PendingBackgroundStopQueue.expiryWindow
        )
        XCTAssertFalse(queue.register(invalidPIDStop, now: baseNow))
        XCTAssertTrue(queue.isEmpty)

        // Register a valid pending stop and verify force escalation merges only when start times match.
        let appStop = PendingBackgroundStop(
            pid: 4200,
            processStartTime: 950.25,
            bundleID: "com.example.HelperHost",
            bundlePath: "/Applications/HelperHost.app",
            force: false,
            expiresAt: baseNow + PendingBackgroundStopQueue.expiryWindow
        )
        XCTAssertTrue(queue.register(appStop, now: baseNow))
        XCTAssertEqual(queue.earliestExpiry, baseNow + 15)

        let escalated = PendingBackgroundStop(
            pid: 4200,
            processStartTime: 950.25,
            bundleID: "com.example.HelperHost",
            bundlePath: "/Applications/HelperHost.app",
            force: true,
            expiresAt: baseNow + 18
        )
        XCTAssertTrue(queue.register(escalated, now: baseNow + 3))
        XCTAssertEqual(queue.entriesByPID[4200]?.force, true)

        // A recycled PID with a different start time replaces the prior record instead of inheriting force=true.
        let reusedPIDStop = PendingBackgroundStop(
            pid: 4200,
            processStartTime: 1004.0,
            bundleID: "com.example.Reused",
            bundlePath: "/Applications/Reused.app",
            force: false,
            expiresAt: baseNow + 20
        )
        XCTAssertTrue(queue.register(reusedPIDStop, now: baseNow + 4))
        XCTAssertEqual(queue.entriesByPID[4200]?.force, false)
        XCTAssertEqual(queue.entriesByPID[4200]?.bundleID, "com.example.Reused")
        queue.remove(pid: 4200)
        XCTAssertTrue(queue.isEmpty)

        // Restore escalated stop for termination consumption checks.
        XCTAssertTrue(queue.register(escalated, now: baseNow + 4))

        // Mismatched bundle ID or path must not consume the pending entry.
        XCTAssertNil(queue.consumeTermination(
            pid: 4200,
            bundleID: "com.example.Other",
            bundlePath: "/Applications/Other.app",
            at: baseNow + 4
        ))
        XCTAssertFalse(queue.isEmpty)

        // Exact PID + bundle identity consumes the entry cleanly.
        let consumed = queue.consumeTermination(
            pid: 4200,
            bundleID: "com.example.helperhost",
            bundlePath: "/Applications/HelperHost.app",
            at: baseNow + 5
        )
        XCTAssertEqual(consumed?.pid, 4200)
        XCTAssertEqual(consumed?.force, true)
        XCTAssertTrue(queue.isEmpty)

        // Expiry prunes entries once the 15s window elapses.
        XCTAssertTrue(queue.register(appStop, now: baseNow))
        queue.pruneExpired(at: baseNow + 14.9)
        XCTAssertFalse(queue.isEmpty)
        queue.pruneExpired(at: baseNow + 15.0)
        XCTAssertTrue(queue.isEmpty)

        // Exact-PID and identity matching against LaunchServices exited records.
        let matchingCandidate = ExitedBackgroundApp(
            asn: 0x9001,
            exitedPID: 4200,
            bundleID: "com.example.HelperHost",
            name: "HelperHost",
            bundlePath: "/Applications/HelperHost.app",
            coalitionPIDs: [4201, 4202]
        )
        XCTAssertTrue(appStop.matchesExitedBackgroundApp(matchingCandidate, liveRegularApps: []))

        // Wrong exitedPID must not match even with identical bundle ID.
        let wrongPIDCandidate = ExitedBackgroundApp(
            asn: 0x9002,
            exitedPID: 4299,
            bundleID: "com.example.HelperHost",
            name: "HelperHost",
            bundlePath: "/Applications/HelperHost.app",
            coalitionPIDs: [4300]
        )
        XCTAssertFalse(appStop.matchesExitedBackgroundApp(wrongPIDCandidate, liveRegularApps: []))

        // Wrong bundle ID on same PID must not match.
        let wrongBundleCandidate = ExitedBackgroundApp(
            asn: 0x9003,
            exitedPID: 4200,
            bundleID: "com.example.Recycled",
            name: "Recycled",
            bundlePath: "/Applications/Recycled.app",
            coalitionPIDs: [4201]
        )
        XCTAssertFalse(appStop.matchesExitedBackgroundApp(wrongBundleCandidate, liveRegularApps: []))

        // Live foreground app sharing the exited PID, relaunched app, or coalition PID blocks matching.
        let reusedForeground = LiveRunningApp(
            pid: 4200,
            bundleID: "com.example.NewProcess",
            name: "NewProcess",
            bundlePath: "/Applications/NewProcess.app"
        )
        XCTAssertFalse(appStop.matchesExitedBackgroundApp(matchingCandidate, liveRegularApps: [reusedForeground]))

        let relaunchedApp = LiveRunningApp(
            pid: 5100,
            bundleID: "com.example.HelperHost",
            name: "HelperHost",
            bundlePath: "/Applications/HelperHost.app"
        )
        XCTAssertFalse(appStop.matchesExitedBackgroundApp(matchingCandidate, liveRegularApps: [relaunchedApp]))

        let liveCoalitionForeground = LiveRunningApp(
            pid: 4201,
            bundleID: "com.example.ChildApp",
            name: "ChildApp",
            bundlePath: "/Applications/ChildApp.app"
        )
        XCTAssertFalse(appStop.matchesExitedBackgroundApp(matchingCandidate, liveRegularApps: [liveCoalitionForeground]))
    }

    func testBackgroundLaunchdJobParsingAndSafetyGuards() {
        let listOutput = """
        PID\tStatus\tLabel
        -\t0\tcom.apple.SafariHistoryServiceAgent
        -\t0\tcom.anthropic.claudefordesktop.ShipIt
        -\t0\tcom.tinyspeck.slackmacgap.ShipIt
        27727\t0\tapplication.eu.exelban.Stats.439742370.439742550
        -\t0\tapp.mactaskbar.local.helper
        -\t0\tcom.anthropic.claudefordesktop.ShipIt
        """
        let parsedLabels = BackgroundLaunchdJobs.parseListLabels(listOutput)
        XCTAssertEqual(parsedLabels, [
            "com.apple.SafariHistoryServiceAgent",
            "com.anthropic.claudefordesktop.ShipIt",
            "com.tinyspeck.slackmacgap.ShipIt",
            "application.eu.exelban.Stats.439742370.439742550",
            "app.mactaskbar.local.helper",
        ])

        // Protected label checks reject Apple, application.*, own bundle, whitespace, slash, and empty labels.
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("", ownBundleID: "app.mactaskbar.local"))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("com.apple.Dock.agent", ownBundleID: "app.mactaskbar.local"))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("application.com.example.App.123", ownBundleID: "app.mactaskbar.local"))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("app.mactaskbar.local.helper", ownBundleID: "app.mactaskbar.local"))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("gui/501/com.example.foo", ownBundleID: nil))
        XCTAssertFalse(BackgroundLaunchdJobs.isProtectedLabel("com.anthropic.claudefordesktop.ShipIt", ownBundleID: "app.mactaskbar.local"))

        // Related coalition candidate discovery matches bundleID prefix and skips explicit jobs and protected labels.
        let claudeCandidates = BackgroundLaunchdJobs.relatedCoalitionCandidateLabels(
            from: parsedLabels,
            bundleID: "com.anthropic.claudefordesktop",
            explicitLoadedJobs: [],
            ownBundleID: "app.mactaskbar.local"
        )
        XCTAssertEqual(claudeCandidates, ["com.anthropic.claudefordesktop.ShipIt"])

        let slackDeduped = BackgroundLaunchdJobs.relatedCoalitionCandidateLabels(
            from: parsedLabels,
            bundleID: "com.tinyspeck.slackmacgap",
            explicitLoadedJobs: ["com.tinyspeck.slackmacgap.ShipIt"],
            ownBundleID: "app.mactaskbar.local"
        )
        XCTAssertTrue(slackDeduped.isEmpty)

        // Submitted Squirrel ShipIt print output parses cleanly and passes all safety gates.
        let shipItPrint = """
        gui/501/com.anthropic.claudefordesktop.ShipIt = {
        \tactive count = 0
        \tpath = (submitted by Claude[37152])
        \ttype = Submitted
        \tstate = not running

        \tprogram = /Applications/Claude.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt
        \targuments = {
        \t\t/Applications/Claude.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt
        \t\tcom.anthropic.claudefordesktop.ShipIt
        \t}
        \tdomain = gui/501 [100025]
        \tresource coalition = {
        \t\tID = 55713
        \t\ttype = resource
        \t}
        }
        """
        let shipItDetails = BackgroundLaunchdJobs.parsePrintOutput(
            shipItPrint,
            label: "com.anthropic.claudefordesktop.ShipIt"
        )
        XCTAssertEqual(shipItDetails.domain, "gui/501 [100025]")
        XCTAssertEqual(shipItDetails.type, "Submitted")
        XCTAssertEqual(shipItDetails.program, "/Applications/Claude.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt")
        XCTAssertNil(shipItDetails.pid)
        XCTAssertEqual(shipItDetails.submitterPID, 37152)
        XCTAssertTrue(shipItDetails.isSubmitted)
        XCTAssertTrue(shipItDetails.matchesGUIDomain(uid: 501))
        XCTAssertFalse(shipItDetails.matchesGUIDomain(uid: 50))

        XCTAssertTrue(BackgroundLaunchdJobs.isSafeToBootout(
            details: shipItDetails,
            uid: 501,
            appBundlePath: "/Applications/Claude.app",
            requireProgramInsideBundle: true,
            ownBundleID: "app.mactaskbar.local",
            liveForegroundPIDs: [900],
            ownPID: 100,
            isSubmitterAlive: false
        ))

        // If the submitting process is still alive (e.g. relaunched app), refuse bootout.
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(
            details: shipItDetails,
            uid: 501,
            appBundlePath: "/Applications/Claude.app",
            requireProgramInsideBundle: true,
            ownBundleID: "app.mactaskbar.local",
            liveForegroundPIDs: [900],
            ownPID: 100,
            isSubmitterAlive: true
        ))

        // Competing exited instance of the same bundle blocks inferred related-coalition bootout.
        let claudeA = ExitedBackgroundApp(
            asn: 0x1001,
            exitedPID: 5043,
            bundleID: "com.anthropic.claudefordesktop",
            name: "Claude",
            bundlePath: "/Applications/Claude.app",
            coalitionPIDs: [],
            loadedJobs: [],
            relatedCoalitionIDs: [9674]
        )
        let claudeB = ExitedBackgroundApp(
            asn: 0x1002,
            exitedPID: 6000,
            bundleID: "com.anthropic.claudefordesktop",
            name: "Claude",
            bundlePath: "/Applications/Claude.app",
            coalitionPIDs: [],
            loadedJobs: [],
            relatedCoalitionIDs: [9999]
        )
        XCTAssertFalse(BackgroundLaunchdJobs.hasCompetingExitedInstance(
            for: claudeA,
            candidateLabel: "com.anthropic.claudefordesktop.ShipIt",
            in: [claudeA]
        ))
        XCTAssertTrue(BackgroundLaunchdJobs.hasCompetingExitedInstance(
            for: claudeA,
            candidateLabel: "com.anthropic.claudefordesktop.ShipIt",
            in: [claudeA, claudeB]
        ))

        // Bundle-path prefix collision (/Applications/Claude.app vs /Applications/Claude.app-other) is rejected.
        let evilProgramDetails = LaunchdJobDetails(
            label: "com.anthropic.claudefordesktop.ShipIt",
            domain: "gui/501 [100025]",
            type: "Submitted",
            program: "/Applications/Claude.app-other/ShipIt",
            pid: nil
        )
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(
            details: evilProgramDetails,
            uid: 501,
            appBundlePath: "/Applications/Claude.app",
            requireProgramInsideBundle: true,
            ownBundleID: "app.mactaskbar.local",
            liveForegroundPIDs: [],
            ownPID: 100,
            isSubmitterAlive: false
        ))

        // Persistent LaunchAgents / Login Items and live foreground PIDs are never booted out.
        let launchAgentPrint = """
        gui/501/com.example.Agent = {
        \tpath = /Users/test/Library/LaunchAgents/com.example.Agent.plist
        \ttype = LaunchAgent
        \tstate = running
        \tprogram = /Applications/Example.app/Contents/MacOS/Agent
        \tdomain = gui/501 [100025]
        \tpid = 915
        }
        """
        let agentDetails = BackgroundLaunchdJobs.parsePrintOutput(launchAgentPrint, label: "com.example.Agent")
        XCTAssertFalse(agentDetails.isSubmitted)
        XCTAssertEqual(agentDetails.pid, 915)
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(
            details: agentDetails,
            uid: 501,
            appBundlePath: "/Applications/Example.app",
            requireProgramInsideBundle: false,
            ownBundleID: nil,
            liveForegroundPIDs: [],
            ownPID: 100,
            isSubmitterAlive: false
        ))

        let runningForegroundSubmitted = LaunchdJobDetails(
            label: "com.example.Helper",
            domain: "gui/501 [100025]",
            type: "Submitted",
            program: "/Applications/Example.app/Contents/MacOS/Helper",
            pid: 915
        )
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(
            details: runningForegroundSubmitted,
            uid: 501,
            appBundlePath: "/Applications/Example.app",
            requireProgramInsideBundle: true,
            ownBundleID: nil,
            liveForegroundPIDs: [915],
            ownPID: 100,
            isSubmitterAlive: false
        ))
    }
}
