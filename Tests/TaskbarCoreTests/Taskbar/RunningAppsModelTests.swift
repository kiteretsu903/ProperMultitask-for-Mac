import XCTest
@testable import TaskbarCore

final class RunningAppsModelTests: XCTestCase {
    func testPopoverOpenTriggerTitlesAndCodable() throws {
        XCTAssertEqual(PopoverOpenTrigger.hover.title, "Hover")
        XCTAssertEqual(PopoverOpenTrigger.click.title, "Click")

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
        XCTAssertEqual(ShortcutAction.toggleRunningApps.title, "Toggle Running Apps")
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
}
