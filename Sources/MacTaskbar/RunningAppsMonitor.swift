import AppKit
import Darwin
import TaskbarCore

/// Dynamically loaded macOS 27+ LaunchServices SPIs for querying and stopping
/// Foreground `(exited-with-subordinates)` apps. All symbols are resolved eagerly
/// in `init()` so `shared` is immutable and Sendable; missing symbols degrade
/// cleanly to empty results or false.
private final class LaunchServicesBackgroundAPI: @unchecked Sendable {
    static let shared = LaunchServicesBackgroundAPI()

    struct QueriedBackgroundApp: @unchecked Sendable {
        let record: ExitedBackgroundApp
        let asnRef: AnyObject
    }

    private typealias CopyMatchingApplicationsFn = @convention(c) (Int32, CFDictionary) -> Unmanaged<CFArray>?
    private typealias CopyApplicationInformationFn = @convention(c) (Int32, CFTypeRef, CFArray?) -> Unmanaged<CFDictionary>?
    private typealias ASNToUInt64Fn = @convention(c) (CFTypeRef) -> UInt64
    private typealias KillApplicationFn = @convention(c) (Int32, CFTypeRef, UInt32) -> Int32

    private static let defaultSessionID: Int32 = -2
    private static let includeExitedKey = "LSApplicationCopyMatchingApplicationsIncludeExitedApplicationsKey"
    private static let exitedWithSubordinatesKey = "LSApplicationExitedButHasRemainingCoalitionPIDsOrNonForegroundChildrenApplicationsKey"
    private static let coalitionPIDsKey = "LSApplicationCoalitionPIDsKey"
    private static let childASNsKey = "LSApplicationChildApplicationASNsArrayKey"
    private static let relatedASNsKey = "LSApplicationRelatedApplicationASNsArrayKey"
    private static let relatedCoalitionPIDsKey = "LSApplicationRelatedApplicationCoalitionPIDsArrayKey"
    private static let allRelatedCoalitionPIDsKey = "LSApplicationAllRelatedApplicationCoalitionPIDsArrayKey"

    private static let requestedInfoKeys: [CFString] = [
        "ApplicationType" as CFString,
        "CFBundleIdentifier" as CFString,
        "LSDisplayName" as CFString,
        "LSBundlePath" as CFString,
        "pid" as CFString,
        exitedWithSubordinatesKey as CFString,
        coalitionPIDsKey as CFString,
        childASNsKey as CFString,
        relatedASNsKey as CFString,
        relatedCoalitionPIDsKey as CFString,
        allRelatedCoalitionPIDsKey as CFString,
    ]
    private static let pidOnlyKeys: [CFString] = ["pid" as CFString]

    // Verified on macOS 27.3 via lsappinfo and live unentitled test:
    // 0x02 = hard, 0x04 = force, 0x08 = childapps, 0x10 = coalition.
    private static let killSubordinatesFlags: UInt32 = 0x08 | 0x10
    private static let forceKillSubordinatesFlags: UInt32 = 0x02 | 0x04 | 0x08 | 0x10

    private let handle: UnsafeMutableRawPointer?
    private let copyMatchingApplications: CopyMatchingApplicationsFn?
    private let copyApplicationInformation: CopyApplicationInformationFn?
    private let asnToUInt64: ASNToUInt64Fn?
    private let killApplication: KillApplicationFn?

    private init() {
        guard #available(macOS 27.0, *) else {
            self.handle = nil
            self.copyMatchingApplications = nil
            self.copyApplicationInformation = nil
            self.asnToUInt64 = nil
            self.killApplication = nil
            return
        }
        let framework = dlopen("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices", RTLD_LAZY)
        self.handle = framework
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let ptr = framework.flatMap({ dlsym($0, name) }) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }
        self.copyMatchingApplications = symbol("_LSCopyMatchingApplications", CopyMatchingApplicationsFn.self)
        self.copyApplicationInformation = symbol("_LSCopyApplicationInformation", CopyApplicationInformationFn.self)
        self.asnToUInt64 = symbol("_LSASNToUInt64", ASNToUInt64Fn.self)
        self.killApplication = symbol("_LSKillApplication", KillApplicationFn.self)
    }

    var isSupported: Bool {
        copyMatchingApplications != nil && copyApplicationInformation != nil && asnToUInt64 != nil
    }

    func queryExitedForegroundApps() -> [QueriedBackgroundApp] {
        guard #available(macOS 27.0, *),
              let copyMatchingApplications,
              let copyApplicationInformation,
              let asnToUInt64 else {
            return []
        }

        let criteria: [CFString: Any] = [Self.includeExitedKey as CFString: kCFBooleanTrue as Any]
        guard let asns = copyMatchingApplications(Self.defaultSessionID, criteria as CFDictionary)?
            .takeRetainedValue() as? [AnyObject] else {
            return []
        }

        let selfPID = getpid()
        let infoKeys = Self.requestedInfoKeys as CFArray
        let pidKeys = Self.pidOnlyKeys as CFArray
        var results: [QueriedBackgroundApp] = []

        for asn in asns {
            guard let info = copyApplicationInformation(Self.defaultSessionID, asn, infoKeys)?
                .takeRetainedValue() as? [String: Any] else { continue }
            guard (info["ApplicationType"] as? String) == "Foreground" else { continue }
            guard (info[Self.exitedWithSubordinatesKey] as? NSNumber)?.boolValue == true else { continue }

            let bundleID = (info["CFBundleIdentifier"] as? String) ?? ""
            let bundlePath = info["LSBundlePath"] as? String
            let displayName = (info["LSDisplayName"] as? String) ?? ""
            if bundleID.isEmpty && displayName.isEmpty && (bundlePath?.isEmpty ?? true) {
                continue
            }

            let exitedPID = (info["pid"] as? NSNumber)?.int32Value
            var subordinatePIDs: Set<Int32> = []
            for key in [Self.coalitionPIDsKey, Self.allRelatedCoalitionPIDsKey, Self.relatedCoalitionPIDsKey] {
                if let numbers = info[key] as? [NSNumber] {
                    for number in numbers {
                        let pid = number.int32Value
                        if pid > 0 && pid != selfPID {
                            subordinatePIDs.insert(pid)
                        }
                    }
                }
            }
            for key in [Self.childASNsKey, Self.relatedASNsKey] {
                if let childASNs = info[key] as? [AnyObject] {
                    for childASN in childASNs {
                        guard let childInfo = copyApplicationInformation(Self.defaultSessionID, childASN, pidKeys)?
                            .takeRetainedValue() as? [String: Any],
                              let pid = (childInfo["pid"] as? NSNumber)?.int32Value,
                              pid > 0, pid != selfPID else { continue }
                        subordinatePIDs.insert(pid)
                    }
                }
            }

            let asnValue = asnToUInt64(asn)
            let record = ExitedBackgroundApp(
                asn: asnValue,
                exitedPID: exitedPID,
                bundleID: bundleID,
                name: displayName,
                bundlePath: bundlePath,
                coalitionPIDs: Array(subordinatePIDs).sorted()
            )
            results.append(QueriedBackgroundApp(record: record, asnRef: asn))
        }

        return results
    }

    func killExitedApp(asnRef: AnyObject, force: Bool) -> Bool {
        guard #available(macOS 27.0, *), let killApplication else { return false }
        let flags = force ? Self.forceKillSubordinatesFlags : Self.killSubordinatesFlags
        return killApplication(Self.defaultSessionID, asnRef, flags) == 0
    }
}

@MainActor
final class RunningAppsMonitor {
    var onChange: (() -> Void)?

    private static let backgroundActivitySettingsURL = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    private let backgroundQueue = DispatchQueue(label: "app.mactaskbar.running-apps.background", qos: .utility)

    private var workspaceTokens: [NSObjectProtocol] = []
    private var pendingQuitObserver: NSObjectProtocol?
    private var pendingBackgroundStops = PendingBackgroundStopQueue()
    private var pendingExpiryWork: DispatchWorkItem?
    private var postExitStopWorkItems: [UUID: DispatchWorkItem] = [:]
    private var backgroundApps: [ExitedBackgroundApp] = []
    private var backgroundASNRefs: [String: AnyObject] = [:]
    private var backgroundRefreshInFlight = false
    private var backgroundRefreshPending = false
    private var followUpWorkItems: [DispatchWorkItem] = []
    private var iconCache: [String: NSImage] = [:]
    private var active = false
    private var stopped = false

    init() {}

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            center.removeObserver(token)
        }
        if let pendingQuitObserver {
            center.removeObserver(pendingQuitObserver)
        }
        pendingExpiryWork?.cancel()
        for workItem in followUpWorkItems {
            workItem.cancel()
        }
        for workItem in postExitStopWorkItems.values {
            workItem.cancel()
        }
    }

    func setActive(_ isActive: Bool) {
        guard !stopped, active != isActive else { return }
        active = isActive
        if isActive {
            installWorkspaceObservers()
            refreshBackgroundApps()
        } else {
            removeWorkspaceObservers()
            for workItem in followUpWorkItems {
                workItem.cancel()
            }
            followUpWorkItems.removeAll()
            backgroundRefreshPending = false
            backgroundApps.removeAll()
            backgroundASNRefs.removeAll()
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        active = false
        removeWorkspaceObservers()
        if let pendingQuitObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(pendingQuitObserver)
            self.pendingQuitObserver = nil
        }
        pendingExpiryWork?.cancel()
        pendingExpiryWork = nil
        pendingBackgroundStops.removeAll()
        for workItem in followUpWorkItems {
            workItem.cancel()
        }
        followUpWorkItems.removeAll()
        for workItem in postExitStopWorkItems.values {
            workItem.cancel()
        }
        postExitStopWorkItems.removeAll()
    }

    private func installWorkspaceObservers() {
        guard workspaceTokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.handleWorkspaceNotification(note)
                }
            }
            workspaceTokens.append(token)
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            center.removeObserver(token)
        }
        workspaceTokens.removeAll()
    }

    func snapshot(
        windows: [TrackedWindow],
        verifiedWindowPIDs: Set<Int32>,
        hasWindowAccess: Bool,
        excludedQuitAllBundleIDs: Set<String>
    ) -> RunningAppsSnapshot {
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let liveApps: [LiveRunningApp] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 0 else {
                return nil
            }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier ?? ""
            let bundlePath = app.bundleURL?.path
            let name = Self.displayName(for: app)
            return LiveRunningApp(
                pid: pid,
                processStartTime: ProcessLaunch.kernelTime(pid),
                bundleID: bundleID,
                name: name,
                bundlePath: bundlePath,
                isHidden: app.isHidden,
                isFrontmost: app.isActive || pid == frontmostPID
            )
        }

        let windowsByPID: [Int32: AppWindowSummary]
        if hasWindowAccess {
            var counts: [Int32: (total: Int, minimized: Int)] = [:]
            for window in windows {
                let pid = window.identity.pid
                var current = counts[pid] ?? (0, 0)
                current.total += 1
                if window.minimized {
                    current.minimized += 1
                }
                counts[pid] = current
            }
            windowsByPID = counts.mapValues { AppWindowSummary(totalCount: $0.total, minimizedCount: $0.minimized) }
        } else {
            windowsByPID = [:]
        }

        if iconCache.count > 128 {
            iconCache.removeAll(keepingCapacity: true)
        }

        return RunningAppsGrouping.build(
            liveApps: liveApps,
            windowsByPID: windowsByPID,
            verifiedWindowPIDs: verifiedWindowPIDs,
            backgroundApps: backgroundApps,
            hasWindowAccess: hasWindowAccess,
            excludedQuitAllBundleIDs: excludedQuitAllBundleIDs
        )
    }

    func refreshBackgroundApps() {
        guard !stopped, active, LaunchServicesBackgroundAPI.shared.isSupported else { return }
        if backgroundRefreshInFlight {
            backgroundRefreshPending = true
            return
        }
        backgroundRefreshInFlight = true
        backgroundQueue.async { [weak self] in
            let queried = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finishBackgroundRefresh(queried)
                }
            }
        }
    }

    func openApp(_ entry: RunningAppEntry) {
        if let app = verifiedRunningApp(for: entry) {
            let matchingInstances = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated &&
                    $0.activationPolicy == .regular &&
                    !entry.bundleID.isEmpty &&
                    $0.bundleIdentifier == entry.bundleID
            }
            // For a specific PID of a multi-instance app, target that exact PID rather
            // than letting LaunchServices route reopen to another running instance.
            if matchingInstances.count > 1 {
                if app.isHidden { _ = app.unhide() }
                _ = app.activate(options: [])
                return
            }

            if let url = resolvedBundleURL(for: entry, runningApp: app) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.hides = false
                config.createsNewApplicationInstance = false
                NSWorkspace.shared.openApplication(at: url, configuration: config)
                return
            }

            if app.isHidden { _ = app.unhide() }
            _ = app.activate(options: [])
            return
        }

        guard let url = resolvedBundleURL(for: entry, runningApp: nil) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.hides = false
        if entry.section == .background, !entry.bundleID.isEmpty {
            let normalizedTargetPath = url.standardizedFileURL.path.lowercased()
            let hasOtherLiveInstance = NSWorkspace.shared.runningApplications.contains {
                !$0.isTerminated &&
                    $0.activationPolicy == .regular &&
                    $0.bundleIdentifier == entry.bundleID &&
                    $0.bundleURL?.standardizedFileURL.path.lowercased() != normalizedTargetPath
            }
            config.createsNewApplicationInstance = hasOtherLiveInstance
        }
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    func setAppHidden(_ entry: RunningAppEntry, hidden: Bool) {
        guard !entry.isFinder, let app = verifiedRunningApp(for: entry) else { return }
        if hidden {
            _ = app.hide()
        } else {
            _ = app.unhide()
        }
    }

    func bundleURL(for entry: RunningAppEntry) -> URL? {
        let app = verifiedRunningApp(for: entry)
        return resolvedBundleURL(for: entry, runningApp: app)
    }

    @discardableResult
    func quitRunningApplication(
        _ app: NSRunningApplication,
        force: Bool,
        stopBackgroundAfterExit: Bool
    ) -> Bool {
        let bundleID = app.bundleIdentifier ?? ""
        let pid = app.processIdentifier
        guard !RunningAppsGrouping.isFinderBundleID(bundleID),
              pid > 0,
              pid != getpid(),
              !app.isTerminated else {
            return false
        }

        let processStartTime = ProcessLaunch.kernelTime(pid)
        let bundlePath = app.bundleURL?.path
        let ok = force ? app.forceTerminate() : app.terminate()
        guard ok else { return false }

        if !stopBackgroundAfterExit {
            pendingBackgroundStops.remove(pid: pid)
            syncPendingQuitObserverAndExpiry()
            return true
        }

        if !stopped,
           #available(macOS 27.0, *),
           LaunchServicesBackgroundAPI.shared.isSupported {
            let now = ProcessInfo.processInfo.systemUptime
            let pending = PendingBackgroundStop(
                pid: pid,
                processStartTime: processStartTime,
                bundleID: bundleID,
                bundlePath: bundlePath,
                force: force,
                expiresAt: now + PendingBackgroundStopQueue.expiryWindow
            )
            if app.isTerminated {
                pendingBackgroundStops.remove(pid: pid)
                syncPendingQuitObserverAndExpiry()
                schedulePostExitBackgroundStopChecks(for: pending)
            } else if pendingBackgroundStops.register(pending, now: now) {
                syncPendingQuitObserverAndExpiry()
            }
        }
        return true
    }

    func quitApp(_ entry: RunningAppEntry, force: Bool, stopBackgroundAfterExit: Bool) {
        guard !entry.isFinder, entry.canQuit,
              let app = verifiedRunningApp(for: entry) else { return }
        _ = quitRunningApplication(app, force: force, stopBackgroundAfterExit: stopBackgroundAfterExit)
    }

    func stopBackgroundApp(_ entry: RunningAppEntry, force: Bool) {
        guard !entry.isFinder, entry.section == .background else { return }
        guard backgroundASNRefs[entry.id] != nil else {
            refreshBackgroundApps()
            return
        }
        let targetID = entry.id
        let targetBundleID = entry.bundleID
        let liveRegularSnapshot: [LiveRunningApp] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 0 else {
                return nil
            }
            return LiveRunningApp(
                pid: app.processIdentifier,
                processStartTime: nil,
                bundleID: app.bundleIdentifier ?? "",
                name: Self.displayName(for: app),
                bundlePath: app.bundleURL?.path
            )
        }

        backgroundQueue.async { [weak self] in
            // Revalidate live LaunchServices membership and live foreground overlap
            // right before stopping so stale entries, live foreground apps, or
            // recycled subordinate PIDs are never signaled.
            let liveBackground = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps()
            guard let liveTarget = liveBackground.first(where: {
                $0.record.asn != 0 &&
                    "asn:\($0.record.asn)" == targetID &&
                    $0.record.bundleID == targetBundleID
            }) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.applyBackgroundRefreshResult(liveBackground)
                    }
                }
                return
            }

            let eligibilityCheck = RunningAppsGrouping.build(
                liveApps: liveRegularSnapshot,
                windowsByPID: [:],
                verifiedWindowPIDs: [],
                backgroundApps: [liveTarget.record],
                hasWindowAccess: false,
                excludedQuitAllBundleIDs: []
            )
            let coalitionContainsForegroundApp = liveTarget.record.coalitionPIDs.contains { pid in
                guard let runningApp = NSRunningApplication(processIdentifier: pid), !runningApp.isTerminated else {
                    return false
                }
                return runningApp.activationPolicy == .regular
            }
            guard eligibilityCheck.background.contains(where: { $0.id == targetID }),
                  !coalitionContainsForegroundApp else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.applyBackgroundRefreshResult(liveBackground)
                    }
                }
                return
            }

            let verifiedTargets: [(pid: Int32, startTime: TimeInterval)] = liveTarget.record.coalitionPIDs.compactMap { pid in
                guard let startTime = ProcessLaunch.kernelTime(pid) else { return nil }
                return (pid, startTime)
            }

            let stoppedViaLS = LaunchServicesBackgroundAPI.shared.killExitedApp(asnRef: liveTarget.asnRef, force: force)
            if !stoppedViaLS {
                Self.terminateVerifiedSameUIDProcesses(verifiedTargets, force: force)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scheduleBackgroundFollowUpRefresh()
                }
            }
        }
    }

    func quitAllWindowless(_ targets: [RunningAppEntry], stopBackgroundAfterExit: Bool) {
        for target in targets where target.section == .noOpenWindows && !target.isFinder && target.canQuit && !target.isSkippedOnQuitAll {
            guard let app = verifiedRunningApp(for: target) else { continue }
            _ = quitRunningApplication(app, force: false, stopBackgroundAfterExit: stopBackgroundAfterExit)
        }
    }

    func openBackgroundActivitySettings() {
        guard let url = URL(string: Self.backgroundActivitySettingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    func icon(for entry: RunningAppEntry) -> NSImage {
        let cacheKey = iconCacheKey(for: entry)
        if let cached = iconCache[cacheKey] {
            return cached
        }

        if let pid = entry.pid,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           let liveIcon = app.icon {
            iconCache[cacheKey] = liveIcon
            return liveIcon
        }

        if let path = entry.bundlePath, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            let bundleIcon = NSWorkspace.shared.icon(forFile: path)
            iconCache[cacheKey] = bundleIcon
            return bundleIcon
        }

        if !entry.bundleID.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
            let resolvedIcon = NSWorkspace.shared.icon(forFile: url.path)
            iconCache[cacheKey] = resolvedIcon
            return resolvedIcon
        }

        return TaskbarIconCache.fallbackApplicationIcon
    }

    private func handleWorkspaceNotification(_ note: Notification) {
        guard !stopped, active else { return }
        if note.name == NSWorkspace.didLaunchApplicationNotification ||
            note.name == NSWorkspace.didTerminateApplicationNotification {
            refreshBackgroundApps()
            scheduleBackgroundFollowUpRefresh()
        }
        onChange?()
    }

    private func syncPendingQuitObserverAndExpiry() {
        let now = ProcessInfo.processInfo.systemUptime
        pendingBackgroundStops.pruneExpired(at: now)
        pendingExpiryWork?.cancel()
        pendingExpiryWork = nil

        if pendingBackgroundStops.isEmpty {
            if let token = pendingQuitObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(token)
                pendingQuitObserver = nil
            }
            return
        }

        if pendingQuitObserver == nil {
            pendingQuitObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.handlePendingQuitTermination(note)
                }
            }
        }

        if let earliestExpiry = pendingBackgroundStops.earliestExpiry {
            let delay = max(0.05, earliestExpiry - now)
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.syncPendingQuitObserverAndExpiry()
                }
            }
            pendingExpiryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func handlePendingQuitTermination(_ note: Notification) {
        guard !stopped else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.isTerminated else {
            syncPendingQuitObserverAndExpiry()
            return
        }
        let pid = app.processIdentifier
        let matched = pendingBackgroundStops.consumeTermination(
            pid: pid,
            bundleID: app.bundleIdentifier ?? "",
            bundlePath: app.bundleURL?.path,
            at: now
        )
        syncPendingQuitObserverAndExpiry()
        if let matched {
            schedulePostExitBackgroundStopChecks(for: matched)
        }
    }

    private func schedulePostExitBackgroundStopChecks(
        for pending: PendingBackgroundStop,
        delays: [TimeInterval] = [0.20, 0.60]
    ) {
        guard !stopped,
              let delay = delays.first,
              #available(macOS 27.0, *),
              LaunchServicesBackgroundAPI.shared.isSupported else {
            return
        }
        let remainingDelays = Array(delays.dropFirst())
        let token = UUID()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.postExitStopWorkItems.removeValue(forKey: token)
                guard !self.stopped else { return }
                self.performPostExitBackgroundStopCheck(for: pending, remainingDelays: remainingDelays)
            }
        }
        postExitStopWorkItems[token] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func performPostExitBackgroundStopCheck(
        for pending: PendingBackgroundStop,
        remainingDelays: [TimeInterval]
    ) {
        guard !stopped else { return }
        if let expectedStartTime = pending.processStartTime,
           ProcessLaunch.kernelTime(pending.pid) == expectedStartTime {
            return
        }

        backgroundQueue.async { [weak self] in
            if let expectedStartTime = pending.processStartTime,
               ProcessLaunch.kernelTime(pending.pid) == expectedStartTime {
                return
            }
            if let runningSamePID = NSRunningApplication(processIdentifier: pending.pid),
               !runningSamePID.isTerminated,
               runningSamePID.activationPolicy == .regular {
                return
            }

            let liveBackground = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps()
            // Capture fresh live regular apps after LaunchServices IPC completes so a
            // newly relaunched foreground instance is never matched against stale state.
            let liveRegularSnapshot: [LiveRunningApp] = NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 0 else {
                    return nil
                }
                return LiveRunningApp(
                    pid: app.processIdentifier,
                    processStartTime: nil,
                    bundleID: app.bundleIdentifier ?? "",
                    name: Self.displayName(for: app),
                    bundlePath: app.bundleURL?.path
                )
            }
            guard let liveTarget = liveBackground.first(where: {
                pending.matchesExitedBackgroundApp($0.record, liveRegularApps: liveRegularSnapshot)
            }) else {
                if !remainingDelays.isEmpty {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.schedulePostExitBackgroundStopChecks(for: pending, delays: remainingDelays)
                        }
                    }
                }
                return
            }

            let coalitionContainsForegroundApp = liveTarget.record.coalitionPIDs.contains { pid in
                guard let runningApp = NSRunningApplication(processIdentifier: pid), !runningApp.isTerminated else {
                    return false
                }
                return runningApp.activationPolicy == .regular
            }
            guard !coalitionContainsForegroundApp else { return }

            let verifiedTargets: [(pid: Int32, startTime: TimeInterval)] = liveTarget.record.coalitionPIDs.compactMap { pid in
                guard let startTime = ProcessLaunch.kernelTime(pid) else { return nil }
                return (pid, startTime)
            }

            let stoppedViaLS = LaunchServicesBackgroundAPI.shared.killExitedApp(
                asnRef: liveTarget.asnRef,
                force: pending.force
            )
            if !stoppedViaLS {
                Self.terminateVerifiedSameUIDProcesses(verifiedTargets, force: pending.force)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped, self.active else { return }
                    self.scheduleBackgroundFollowUpRefresh()
                }
            }
        }
    }

    private func finishBackgroundRefresh(_ queried: [LaunchServicesBackgroundAPI.QueriedBackgroundApp]) {
        guard !stopped, active else {
            backgroundRefreshInFlight = false
            return
        }
        backgroundRefreshInFlight = false
        applyBackgroundRefreshResult(queried)

        if backgroundRefreshPending {
            backgroundRefreshPending = false
            refreshBackgroundApps()
        }
    }

    private func applyBackgroundRefreshResult(_ queried: [LaunchServicesBackgroundAPI.QueriedBackgroundApp]) {
        guard !stopped, active else { return }
        var newRecords: [ExitedBackgroundApp] = []
        var newASNRefs: [String: AnyObject] = [:]
        newRecords.reserveCapacity(queried.count)
        for item in queried {
            newRecords.append(item.record)
            if item.record.asn != 0 {
                newASNRefs["asn:\(item.record.asn)"] = item.asnRef
            }
        }

        let changed = backgroundApps != newRecords
        backgroundApps = newRecords
        backgroundASNRefs = newASNRefs
        if changed {
            onChange?()
        }
    }

    private func scheduleBackgroundFollowUpRefresh() {
        guard !stopped, active, LaunchServicesBackgroundAPI.shared.isSupported else { return }
        for item in followUpWorkItems {
            item.cancel()
        }
        followUpWorkItems.removeAll()

        for delay in [0.25, 1.0] {
            let workItem = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.refreshBackgroundApps()
                }
            }
            followUpWorkItems.append(workItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }
    }

    private func verifiedRunningApp(for entry: RunningAppEntry) -> NSRunningApplication? {
        guard let pid = entry.pid,
              let expectedStartTime = entry.processStartTime,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              app.activationPolicy == .regular,
              (app.bundleIdentifier ?? "") == entry.bundleID,
              ProcessLaunch.kernelTime(pid) == expectedStartTime else {
            return nil
        }
        return app
    }

    private func resolvedBundleURL(for entry: RunningAppEntry, runningApp: NSRunningApplication?) -> URL? {
        if let url = runningApp?.bundleURL {
            return url
        }
        if let path = entry.bundlePath, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if !entry.bundleID.isEmpty {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID)
        }
        return nil
    }

    private func iconCacheKey(for entry: RunningAppEntry) -> String {
        if let path = entry.bundlePath, !path.isEmpty {
            return "path:\(path)"
        }
        if !entry.bundleID.isEmpty {
            return "bundle:\(entry.bundleID)"
        }
        return entry.id
    }

    private nonisolated static func displayName(for app: NSRunningApplication) -> String {
        if let localized = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !localized.isEmpty {
            return localized
        }
        if let bundleName = app.bundleURL?.deletingPathExtension().lastPathComponent, !bundleName.isEmpty {
            return bundleName
        }
        if let execName = app.executableURL?.lastPathComponent, !execName.isEmpty {
            return execName
        }
        return app.bundleIdentifier ?? L10n.tr("Unknown App")
    }

    private nonisolated static func terminateVerifiedSameUIDProcesses(
        _ targets: [(pid: Int32, startTime: TimeInterval)],
        force: Bool
    ) {
        let currentUID = getuid()
        let currentPID = getpid()
        let signalToSend: Int32 = force ? SIGKILL : SIGTERM

        for target in targets where target.pid > 0 && target.pid != currentPID {
            guard isVerifiedCurrentUserProcess(
                pid: target.pid,
                expectedUID: currentUID,
                expectedStartTime: target.startTime
            ) else { continue }
            var handledByAppKit = false
            if let runningApp = NSRunningApplication(processIdentifier: target.pid), !runningApp.isTerminated {
                guard runningApp.activationPolicy != .regular,
                      !RunningAppsGrouping.isFinderBundleID(runningApp.bundleIdentifier ?? "") else { continue }
                handledByAppKit = force ? runningApp.forceTerminate() : runningApp.terminate()
            }
            if !handledByAppKit {
                // Re-verify process start time immediately before signaling.
                guard isVerifiedCurrentUserProcess(
                    pid: target.pid,
                    expectedUID: currentUID,
                    expectedStartTime: target.startTime
                ) else { continue }
                _ = kill(target.pid, signalToSend)
            }
        }
    }

    private nonisolated static func isVerifiedCurrentUserProcess(
        pid: Int32,
        expectedUID: uid_t,
        expectedStartTime: TimeInterval
    ) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_start_tvsec > 0 else {
            return false
        }
        let startTime = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return info.pbi_uid == expectedUID && startTime == expectedStartTime
    }
}
