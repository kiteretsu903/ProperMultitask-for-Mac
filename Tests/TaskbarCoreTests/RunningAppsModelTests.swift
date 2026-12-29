import XCTest
@testable import TaskbarCore

final class RunningAppsModelTests: XCTestCase {
    private func live(_ pid: Int32, _ id: String, _ name: String, path: String? = nil, start: TimeInterval? = nil, hidden: Bool = false, front: Bool = false) -> LiveRunningApp {
        LiveRunningApp(pid: pid, processStartTime: start, bundleID: id, name: name, bundlePath: path, isHidden: hidden, isFrontmost: front)
    }

    private func bg(_ asn: UInt64, _ pid: Int32?, _ id: String, _ name: String, path: String? = nil, coalition: [Int32] = []) -> ExitedBackgroundApp {
        ExitedBackgroundApp(asn: asn, exitedPID: pid, bundleID: id, name: name, bundlePath: path, coalitionPIDs: coalition)
    }

    func testGroupingFinderRulesQuitAllNormalizationAndMultiInstanceOrdering() throws {
        let liveApps = [
            live(100, "com.apple.finder", "Finder", path: "/System/Library/CoreServices/Finder.app"),
            live(101, "com.apple.campo", "Siri"),
            live(102, "com.apple.loginwindow", "loginwindow"),
            live(201, "com.apple.Safari", "Safari", path: "/Applications/Safari.app", front: true),
            live(202, "com.apple.Notes", "Notes"),
            live(203, "com.apple.Mail", "Mail", hidden: true),
            live(204, "com.apple.TextEdit", "TextEdit"),
            live(205, "com.apple.Preview", "Preview"),
            live(206, "com.example.Unverified", "Unverified"),
        ]
        let backgroundApps = [
            bg(0x1001, 500, "com.example.Sync", "Sync Helper", path: "/Applications/Sync.app", coalition: [501, 502]),
            bg(0x1002, 600, "com.apple.Safari", "Safari", path: "/Applications/Safari.app", coalition: [601]),
            bg(0x1003, 610, "com.apple.Safari", "Safari Beta", path: "/Users/test/Applications/Safari.app", coalition: [611]),
            bg(0x1004, 620, "com.example.Launcher", "Launcher", path: "/Applications/Launcher.app", coalition: [201]),
        ]
        let snapshot = RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: [201: .init(totalCount: 2), 202: .init(totalCount: 1, minimizedCount: 1), 203: .init(totalCount: 1)],
            verifiedWindowPIDs: [100, 201, 202, 203, 204, 205],
            backgroundApps: backgroundApps,
            hasWindowAccess: true,
            excludedQuitAllBundleIDs: ["  COM.APPLE.TEXTEDIT  "]
        )

        XCTAssertEqual(snapshot.noOpenWindows.map(\.name), ["Preview", "TextEdit"])
        XCTAssertEqual(snapshot.noOpenWindows.first(where: { $0.bundleID == "com.apple.TextEdit" })?.isSkippedOnQuitAll, true)
        XCTAssertEqual(snapshot.quitAllTargets.map(\.bundleID), ["com.apple.Preview"])
        XCTAssertEqual(snapshot.running.map(\.name), ["Finder", "Mail", "Notes", "Safari", "Unverified"])
        XCTAssertFalse(try XCTUnwrap(snapshot.running.first(where: \.isFinder)).canQuit)
        XCTAssertTrue(try XCTUnwrap(snapshot.running.first(where: { $0.bundleID == "com.apple.Notes" })).isMinimizedOnly)
        XCTAssertTrue(try XCTUnwrap(snapshot.running.first(where: { $0.bundleID == "com.apple.Mail" })).isHidden)
        XCTAssertEqual(snapshot.background.map(\.name), ["Safari Beta", "Sync Helper"])
        XCTAssertEqual(snapshot.background.last?.id, "asn:4097")
        XCTAssertEqual(snapshot.badgeCount, 8)

        // Without window access, noOpenWindows and quitAllTargets are disabled.
        let noAccess = RunningAppsGrouping.build(
            liveApps: [liveApps[0], liveApps[6], liveApps[7]], windowsByPID: [:], verifiedWindowPIDs: [100, 204, 205],
            backgroundApps: [], hasWindowAccess: false, excludedQuitAllBundleIDs: []
        )
        XCTAssertTrue(noAccess.noOpenWindows.isEmpty && noAccess.quitAllTargets.isEmpty)
        XCTAssertEqual(noAccess.badgeCount, 2)

        // Multi-instance apps keep distinct PID identities and natural-sort deterministically.
        let multi = RunningAppsGrouping.build(
            liveApps: [live(24591, "com.openai.codex", "ChatGPT"), live(4929, "com.openai.codex", "ChatGPT"), live(301, "b10", "Beta 10"), live(302, "b2", "Beta 2")],
            windowsByPID: [24591: .init(totalCount: 1), 4929: .init(totalCount: 2), 301: .init(totalCount: 1), 302: .init(totalCount: 1)],
            verifiedWindowPIDs: [4929, 24591, 301, 302], backgroundApps: [], hasWindowAccess: true, excludedQuitAllBundleIDs: []
        )
        XCTAssertEqual(multi.running.map(\.name), ["Beta 2", "Beta 10", "ChatGPT", "ChatGPT"])
        XCTAssertEqual(multi.running.filter { $0.bundleID == "com.openai.codex" }.map(\.id), ["pid:24591", "pid:4929"])
    }

    func testOptimisticRemovalAndPendingBackgroundStopQueue() {
        let app = live(21, "example.app", "App", path: "/Applications/App.app", start: 10)
        let other = live(22, "example.other", "Other", start: 11)
        let helper = bg(1, 21, app.bundleID, "Helper", path: app.bundlePath, coalition: [31])
        let manual = bg(2, 24, "example.sync", "Sync", coalition: [32])
        let stop = PendingBackgroundStop(pid: 21, processStartTime: 10, bundleID: app.bundleID, bundlePath: app.bundlePath, force: false, expiresAt: 25)

        func snapshot(_ apps: [LiveRunningApp], removing: Bool, cleanup: Bool = false) -> RunningAppsSnapshot {
            RunningAppsGrouping.build(
                liveApps: apps, windowsByPID: [:], verifiedWindowPIDs: [22],
                backgroundApps: [helper, manual], hasWindowAccess: true, excludedQuitAllBundleIDs: [],
                quittingProcesses: removing ? [21: 10, 22: 11] : [:],
                stoppingBackgroundIDs: removing ? ["asn:2"] : [],
                postExitStops: cleanup ? [21: stop] : [:]
            )
        }
        XCTAssertEqual(snapshot([app, other], removing: true).badgeCount, 0)
        XCTAssertEqual(snapshot([live(21, app.bundleID, "App", path: app.bundlePath)], removing: true).badgeCount, 0)
        XCTAssertEqual(snapshot([app, other], removing: false).quitAllTargets.map(\.pid), [22])
        XCTAssertEqual(snapshot([], removing: true).background.map(\.name), ["Helper"])
        XCTAssertTrue(snapshot([], removing: true, cleanup: true).background.isEmpty)
        XCTAssertEqual(snapshot([], removing: false).background.map(\.name), ["Helper", "Sync"])
        XCTAssertEqual(snapshot([live(21, app.bundleID, "App", path: app.bundlePath, start: 12)], removing: true).running.map(\.pid), [21])

        // Queue rejects Finder/invalid PID, escalates force only on matching start time, expires, and matches exact PID/identity.
        var queue = PendingBackgroundStopQueue()
        let now: TimeInterval = 1000
        XCTAssertFalse(queue.register(.init(pid: 50, processStartTime: 900, bundleID: RunningAppsGrouping.finderBundleID, bundlePath: nil, force: false, expiresAt: now + 15), now: now))
        XCTAssertFalse(queue.register(.init(pid: 0, processStartTime: 900, bundleID: "com.example.a", bundlePath: nil, force: false, expiresAt: now + 15), now: now))

        let base = PendingBackgroundStop(pid: 4200, processStartTime: 950, bundleID: "com.example.Host", bundlePath: "/Applications/Host.app", force: false, expiresAt: now + 15)
        let escalated = PendingBackgroundStop(pid: 4200, processStartTime: 950, bundleID: "com.example.Host", bundlePath: "/Applications/Host.app", force: true, expiresAt: now + 18)
        XCTAssertTrue(queue.register(base, now: now))
        XCTAssertTrue(queue.register(escalated, now: now + 3))
        XCTAssertEqual(queue.entriesByPID[4200]?.force, true)
        // Recycled PID with new start time replaces instead of inheriting force=true.
        XCTAssertTrue(queue.register(.init(pid: 4200, processStartTime: 1004, bundleID: "com.example.New", bundlePath: "/Applications/New.app", force: false, expiresAt: now + 20), now: now + 4))
        XCTAssertEqual(queue.entriesByPID[4200]?.force, false)

        XCTAssertTrue(queue.register(escalated, now: now + 4))
        XCTAssertNil(queue.consumeTermination(pid: 4200, bundleID: "com.example.Other", bundlePath: "/Applications/Other.app", at: now + 4))
        XCTAssertEqual(queue.consumeTermination(pid: 4200, bundleID: "com.example.host", bundlePath: "/Applications/Host.app", at: now + 5)?.force, true)
        XCTAssertTrue(queue.isEmpty)

        XCTAssertTrue(queue.register(base, now: now))
        queue.pruneExpired(at: now + PendingBackgroundStopQueue.expiryWindow)
        XCTAssertTrue(queue.isEmpty)

        let candidate = bg(0x9001, 4200, "com.example.Host", "Host", path: "/Applications/Host.app", coalition: [4201])
        XCTAssertTrue(base.matchesExitedBackgroundApp(candidate, liveRegularApps: []))
        XCTAssertFalse(base.matchesExitedBackgroundApp(bg(0x9002, 4299, "com.example.Host", "Host", path: "/Applications/Host.app"), liveRegularApps: []))
        XCTAssertFalse(base.matchesExitedBackgroundApp(candidate, liveRegularApps: [live(4201, "com.example.Child", "Child")]))
        XCTAssertFalse(base.matchesExitedBackgroundApp(candidate, liveRegularApps: [live(5100, "com.example.Host", "Host", path: "/Applications/Host.app")]))
    }

    func testBackgroundLaunchdJobParsingAndBootoutSafetyGuards() {
        let labels = BackgroundLaunchdJobs.parseListLabels("PID\tStatus\tLabel\n-\t0\tcom.apple.Safari\n-\t0\tcom.anthropic.claude.ShipIt\n-\t0\tcom.slack.ShipIt\n1\t0\tapplication.eu.Stats.1\n-\t0\tapp.propermultitask.mac.helper\n-\t0\tcom.anthropic.claude.ShipIt")
        XCTAssertEqual(labels.count, 5)
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("com.apple.Dock.agent", ownBundleID: "app.propermultitask.mac"))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("application.com.example.App.1", ownBundleID: nil))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("app.propermultitask.mac.helper", ownBundleID: "app.propermultitask.mac"))
        XCTAssertTrue(BackgroundLaunchdJobs.isProtectedLabel("gui/501/com.example.foo", ownBundleID: nil))
        XCTAssertEqual(BackgroundLaunchdJobs.relatedCoalitionCandidateLabels(from: labels, bundleID: "com.anthropic.claude", explicitLoadedJobs: [], ownBundleID: "app.propermultitask.mac"), ["com.anthropic.claude.ShipIt"])
        XCTAssertTrue(BackgroundLaunchdJobs.relatedCoalitionCandidateLabels(from: labels, bundleID: "com.slack", explicitLoadedJobs: ["com.slack.ShipIt"], ownBundleID: nil).isEmpty)

        let details = BackgroundLaunchdJobs.parsePrintOutput("gui/501/com.anthropic.claude.ShipIt = {\n\tpath = (submitted by Claude[37152])\n\ttype = Submitted\n\tprogram = /Applications/Claude.app/Contents/ShipIt\n\tdomain = gui/501 [100025]\n}", label: "com.anthropic.claude.ShipIt")
        XCTAssertEqual(details.submitterPID, 37152)
        XCTAssertTrue(details.isSubmitted && details.matchesGUIDomain(uid: 501) && !details.matchesGUIDomain(uid: 50))
        XCTAssertTrue(BackgroundLaunchdJobs.isSafeToBootout(details: details, uid: 501, appBundlePath: "/Applications/Claude.app", requireProgramInsideBundle: true, ownBundleID: "app.propermultitask.mac", liveForegroundPIDs: [900], ownPID: 100, isSubmitterAlive: false))
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(details: details, uid: 501, appBundlePath: "/Applications/Claude.app", requireProgramInsideBundle: true, ownBundleID: "app.propermultitask.mac", liveForegroundPIDs: [900], ownPID: 100, isSubmitterAlive: true))

        let prefixCollision = LaunchdJobDetails(label: "com.example.ShipIt", domain: "gui/501 [100025]", type: "Submitted", program: "/Applications/Claude.app-other/ShipIt", pid: nil)
        let launchAgent = BackgroundLaunchdJobs.parsePrintOutput("gui/501/com.example.Agent = {\n\ttype = LaunchAgent\n\tprogram = /Applications/Example.app/Agent\n\tdomain = gui/501 [100025]\n\tpid = 915\n}", label: "com.example.Agent")
        let liveSubmitted = LaunchdJobDetails(label: "com.example.Helper", domain: "gui/501 [100025]", type: "Submitted", program: "/Applications/Example.app/Helper", pid: 915)
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(details: prefixCollision, uid: 501, appBundlePath: "/Applications/Claude.app", requireProgramInsideBundle: true, ownBundleID: nil, liveForegroundPIDs: [], ownPID: 100, isSubmitterAlive: false))
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(details: launchAgent, uid: 501, appBundlePath: "/Applications/Example.app", requireProgramInsideBundle: false, ownBundleID: nil, liveForegroundPIDs: [], ownPID: 100, isSubmitterAlive: false))
        XCTAssertFalse(BackgroundLaunchdJobs.isSafeToBootout(details: liveSubmitted, uid: 501, appBundlePath: "/Applications/Example.app", requireProgramInsideBundle: true, ownBundleID: nil, liveForegroundPIDs: [915], ownPID: 100, isSubmitterAlive: false))

        let claudeA = bg(0x1001, 5043, "com.anthropic.claude", "Claude", path: "/Applications/Claude.app")
        let claudeB = bg(0x1002, 6000, "com.anthropic.claude", "Claude", path: "/Applications/Claude.app")
        XCTAssertFalse(BackgroundLaunchdJobs.hasCompetingExitedInstance(for: claudeA, candidateLabel: "com.anthropic.claude.ShipIt", in: [claudeA]))
        XCTAssertTrue(BackgroundLaunchdJobs.hasCompetingExitedInstance(for: claudeA, candidateLabel: "com.anthropic.claude.ShipIt", in: [claudeA, claudeB]))
    }
}
