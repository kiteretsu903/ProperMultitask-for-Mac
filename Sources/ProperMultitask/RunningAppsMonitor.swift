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
    private static let coalitionNonAppPIDsKey = "LSApplicationCoalitionNonApplicationPIDsKey"
    private static let coalitionNonForegroundAppPIDsKey = "LSApplicationCoalitionNonForegroundApplicationPIDsKey"
    private static let childASNsKey = "LSApplicationChildApplicationASNsArrayKey"
    private static let relatedASNsKey = "LSApplicationRelatedApplicationASNsArrayKey"
    private static let relatedCoalitionIDsKey = "LSApplicationRelatedCoalitionsIDsArrayKey"
    private static let relatedCoalitionPIDsKey = "LSApplicationRelatedApplicationCoalitionPIDsArrayKey"
    private static let allRelatedCoalitionPIDsKey = "LSApplicationAllRelatedApplicationCoalitionPIDsArrayKey"
    private static let loadedJobsKey = "LSApplicationLoadedJobsArrayKey"

    private static let requestedInfoKeys: [CFString] = [
        "ApplicationType" as CFString,
        "CFBundleIdentifier" as CFString,
        "LSDisplayName" as CFString,
        "LSBundlePath" as CFString,
        "pid" as CFString,
        exitedWithSubordinatesKey as CFString,
        coalitionPIDsKey as CFString,
        coalitionNonAppPIDsKey as CFString,
        coalitionNonForegroundAppPIDsKey as CFString,
        childASNsKey as CFString,
        relatedASNsKey as CFString,
        relatedCoalitionIDsKey as CFString,
        relatedCoalitionPIDsKey as CFString,
        allRelatedCoalitionPIDsKey as CFString,
        loadedJobsKey as CFString,
    ]
    private static let pidOnlyKeys: [CFString] = ["pid" as CFString]

    // Verified on macOS 27.3 LaunchServices disassembly:
    // 0x02 = hard (SIGKILL), 0x04 = force (_LSApplicationQuitting),
    // 0x08 = childapps, 0x10 = coalition, 0x20 = launchdjobs (fails unentitled
    // with OSLaunchdErrorDomain 144, so submitted jobs are unloaded via launchctl),
    // 0x40 = skipMainPID (main app already exited), 0x80 = nonForegroundOnly.
    private static let killSubordinatesFlags: UInt32 = 0x08 | 0x10 | 0x40 | 0x80
    private static let forceKillSubordinatesFlags: UInt32 = 0x02 | 0x04 | 0x08 | 0x10 | 0x40 | 0x80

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

    func queryExitedForegroundApps(prefilter: Bool = false) -> [QueriedBackgroundApp] {
        guard #available(macOS 27.0, *),
              let copyMatchingApplications,
              let copyApplicationInformation,
              let asnToUInt64 else {
            return []
        }

        var criteria: [CFString: Any] = [Self.includeExitedKey as CFString: kCFBooleanTrue as Any]
        // Only prefilter display refreshes. Stop checks need the complete set of competing instances.
        if prefilter {
            criteria["ApplicationType" as CFString] = "Foreground" as CFString
            criteria[Self.exitedWithSubordinatesKey as CFString] = kCFBooleanTrue as Any
        }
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
            for key in [
                Self.coalitionPIDsKey,
                Self.coalitionNonForegroundAppPIDsKey,
                Self.coalitionNonAppPIDsKey,
                Self.allRelatedCoalitionPIDsKey,
                Self.relatedCoalitionPIDsKey,
            ] {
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

            var loadedJobsSet: Set<String> = []
            if let jobs = info[Self.loadedJobsKey] as? [String] {
                for job in jobs {
                    let trimmed = job.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        loadedJobsSet.insert(trimmed)
                    }
                }
            }

            var relatedCoalitionSet: Set<UInt64> = []
            if let numbers = info[Self.relatedCoalitionIDsKey] as? [NSNumber] {
                for number in numbers {
                    let value = number.uint64Value
                    if value > 0 {
                        relatedCoalitionSet.insert(value)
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
                coalitionPIDs: Array(subordinatePIDs).sorted(),
                loadedJobs: Array(loadedJobsSet).sorted(),
                relatedCoalitionIDs: Array(relatedCoalitionSet).sorted()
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
    var onBackgroundStopFailure: ((RunningAppEntry) -> Void)?

    private static let backgroundActivitySettingsURL = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    private let backgroundQueue = DispatchQueue(label: "app.propermultitask.running-apps.background", qos: .utility)

    private var workspaceTokens: [NSObjectProtocol] = []
    private var pendingQuitObserver: NSObjectProtocol?
    private var pendingBackgroundStops = PendingBackgroundStopQueue()
    private var pendingExpiryWork: DispatchWorkItem?
    private var postExitStopWorkItems: [UUID: DispatchWorkItem] = [:]
    private var backgroundApps: [ExitedBackgroundApp] = []
    private var backgroundASNRefs: [String: AnyObject] = [:]
    private var quittingProcesses: [Int32: (entry: RunningAppEntry, deadline: DispatchTime)] = [:]
    private var postExitStops: [Int32: PendingBackgroundStop] = [:]
    private var stoppingBackgroundIDs: Set<String> = []
    private var stopVerificationWorkItems: [String: DispatchWorkItem] = [:]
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
        for workItem in stopVerificationWorkItems.values {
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
            for workItem in stopVerificationWorkItems.values {
                workItem.cancel()
            }
            stopVerificationWorkItems.removeAll()
            stoppingBackgroundIDs.removeAll()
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
        postExitStops.removeAll()
        quittingProcesses.removeAll()
        for workItem in stopVerificationWorkItems.values {
            workItem.cancel()
        }
        stopVerificationWorkItems.removeAll()
        stoppingBackgroundIDs.removeAll()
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
        verifiedWindowLaunches: [Int32: TimeInterval],
        hasWindowAccess: Bool,
        excludedQuitAllBundleIDs: Set<String>
    ) -> RunningAppsSnapshot {
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var verifiedWindowPIDs: Set<Int32> = []
        let liveApps: [LiveRunningApp] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 0 else {
                return nil
            }
            let pid = app.processIdentifier
            let launch = ProcessLaunch.kernelTime(pid)
            if let launch, launch == verifiedWindowLaunches[pid] {
                verifiedWindowPIDs.insert(pid)
            }
            let bundleID = app.bundleIdentifier ?? ""
            let bundlePath = app.bundleURL?.path
            let name = Self.displayName(for: app)
            return LiveRunningApp(
                pid: pid,
                processStartTime: launch,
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
            excludedQuitAllBundleIDs: excludedQuitAllBundleIDs,
            quittingProcesses: quittingProcesses.mapValues(\.entry),
            stoppingBackgroundIDs: stoppingBackgroundIDs,
            postExitStops: postExitStops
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
            let started = DispatchTime.now()
            let queried = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps(prefilter: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finishBackgroundRefresh(queried, started: started)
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
        if quitRunningApplication(app, force: force, stopBackgroundAfterExit: stopBackgroundAfterExit) {
            trackQuittingApps([entry])
            onChange?()
        }
    }

    private func trackQuittingApps(_ entries: [RunningAppEntry]) {
        let deadline = DispatchTime.now() + 5
        for entry in entries {
            if let pid = entry.pid { quittingProcesses[pid] = (entry, deadline) }
        }
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            guard let self, !self.stopped else { return }
            let previousCount = self.quittingProcesses.count
            var needsRefresh = false
            for (pid, quit) in self.quittingProcesses where quit.deadline == deadline {
                // Show a cancelled quit immediately. For an exited app, wait for fresh helper data.
                if self.active, LaunchServicesBackgroundAPI.shared.isSupported,
                   ProcessLaunch.kernelTime(pid) != quit.entry.processStartTime {
                    needsRefresh = true
                } else {
                    self.quittingProcesses.removeValue(forKey: pid)
                }
            }
            if needsRefresh { self.refreshBackgroundApps() }
            if self.active, previousCount != self.quittingProcesses.count { self.onChange?() }
        }
    }

    func stopBackgroundApp(_ entry: RunningAppEntry, force: Bool) {
        guard !stopped, !entry.isFinder, entry.section == .background else { return }
        guard !stoppingBackgroundIDs.contains(entry.id) else { return }
        guard backgroundASNRefs[entry.id] != nil else {
            refreshBackgroundApps()
            return
        }
        let targetID = entry.id
        let targetBundleID = entry.bundleID
        stoppingBackgroundIDs.insert(targetID)
        stopVerificationWorkItems.removeValue(forKey: targetID)?.cancel()
        onChange?()

        let liveRegularSnapshot = Self.liveRegularAppsSnapshot()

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
                        self?.finishBackgroundStop(entry: entry, failed: false, refreshedBackground: liveBackground)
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
            guard eligibilityCheck.background.contains(where: { $0.id == targetID }) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishBackgroundStop(entry: entry, failed: false, refreshedBackground: liveBackground)
                    }
                }
                return
            }
            guard !coalitionContainsForegroundApp else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishBackgroundStop(entry: entry, failed: true, refreshedBackground: liveBackground)
                    }
                }
                return
            }

            let dispatchedStop = Self.stopLiveBackgroundTarget(
                liveTarget,
                allExitedBackground: liveBackground.map(\.record),
                force: force
            )
            let verifyDelays: [TimeInterval] = dispatchedStop ? [0.25, 0.40, 0.55, 0.80, 3.0] : [0.15]
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scheduleBackgroundStopVerification(
                        entry: entry,
                        targetBundleID: targetBundleID,
                        delays: verifyDelays
                    )
                }
            }
        }
    }

    func quitAllWindowless(_ targets: [RunningAppEntry], stopBackgroundAfterExit: Bool) {
        var accepted: [RunningAppEntry] = []
        for target in targets where target.section == .noOpenWindows && !target.isFinder && target.canQuit && !target.isSkippedOnQuitAll {
            guard let app = verifiedRunningApp(for: target) else { continue }
            if quitRunningApplication(app, force: false, stopBackgroundAfterExit: stopBackgroundAfterExit) {
                accepted.append(target)
            }
        }
        if !accepted.isEmpty {
            trackQuittingApps(accepted)
            onChange?()
        }
    }

    func openBackgroundActivitySettings() {
        guard let url = URL(string: Self.backgroundActivitySettingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    func icon(for entry: RunningAppEntry, appIcons: [TaskbarAppIdentity: NSImage]) -> NSImage {
        if let pid = entry.pid, let launch = entry.processStartTime,
           let prepared = appIcons[TaskbarAppIdentity(pid: pid, launched: launch)] {
            return prepared
        }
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
        // A slow quit can leave its helpers winding down past the original deadline.
        if note.name == NSWorkspace.didTerminateApplicationNotification,
           let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let quit = quittingProcesses[app.processIdentifier], LaunchServicesBackgroundAPI.shared.isSupported {
            trackQuittingApps([quit.entry])
        }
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
        postExitStops[pending.pid] = pending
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
            finishPostExitStop(pending)
            return
        }

        backgroundQueue.async { [weak self] in
            if let expectedStartTime = pending.processStartTime,
               ProcessLaunch.kernelTime(pending.pid) == expectedStartTime {
                DispatchQueue.main.async { self?.finishPostExitStop(pending) }
                return
            }
            if let runningSamePID = NSRunningApplication(processIdentifier: pending.pid),
               !runningSamePID.isTerminated,
               runningSamePID.activationPolicy == .regular {
                DispatchQueue.main.async { self?.finishPostExitStop(pending) }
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
                } else {
                    DispatchQueue.main.async { self?.finishPostExitStop(pending, refreshedBackground: liveBackground) }
                }
                return
            }

            let coalitionContainsForegroundApp = liveTarget.record.coalitionPIDs.contains { pid in
                guard let runningApp = NSRunningApplication(processIdentifier: pid), !runningApp.isTerminated else {
                    return false
                }
                return runningApp.activationPolicy == .regular
            }
            guard !coalitionContainsForegroundApp else {
                DispatchQueue.main.async { self?.finishPostExitStop(pending, refreshedBackground: liveBackground) }
                return
            }

            let dispatched = Self.stopLiveBackgroundTarget(
                liveTarget,
                allExitedBackground: liveBackground.map(\.record),
                force: pending.force
            )
            self?.backgroundQueue.asyncAfter(deadline: .now() + (dispatched ? 1 : 0)) { [weak self] in
                let queried = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps()
                DispatchQueue.main.async {
                    self?.finishPostExitStop(pending, refreshedBackground: queried)
                }
            }
        }
    }

    private func finishPostExitStop(
        _ pending: PendingBackgroundStop,
        refreshedBackground: [LaunchServicesBackgroundAPI.QueriedBackgroundApp]? = nil
    ) {
        guard postExitStops[pending.pid] == pending else { return }
        postExitStops.removeValue(forKey: pending.pid)
        guard active else { return }
        if let refreshedBackground {
            applyBackgroundRefreshResult(refreshedBackground, visibilityChanged: true)
        } else {
            onChange?()
        }
    }

    private func finishBackgroundRefresh(_ queried: [LaunchServicesBackgroundAPI.QueriedBackgroundApp], started: DispatchTime) {
        guard !stopped, active else {
            backgroundRefreshInFlight = false
            return
        }
        backgroundRefreshInFlight = false
        let previousCount = quittingProcesses.count
        quittingProcesses = quittingProcesses.filter { $0.value.deadline > started }
        applyBackgroundRefreshResult(queried, visibilityChanged: previousCount != quittingProcesses.count)

        if backgroundRefreshPending {
            backgroundRefreshPending = false
            refreshBackgroundApps()
        }
    }

    private func applyBackgroundRefreshResult(
        _ queried: [LaunchServicesBackgroundAPI.QueriedBackgroundApp],
        visibilityChanged: Bool = false
    ) {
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
        if changed || visibilityChanged {
            onChange?()
        }
    }

    private func scheduleBackgroundStopVerification(
        entry: RunningAppEntry,
        targetBundleID: String,
        delays: [TimeInterval]
    ) {
        guard !stopped, active, stoppingBackgroundIDs.contains(entry.id) else { return }
        guard let delay = delays.first else {
            finishBackgroundStop(entry: entry, failed: true, refreshedBackground: nil)
            return
        }
        let remainingDelays = Array(delays.dropFirst())
        let targetID = entry.id
        stopVerificationWorkItems.removeValue(forKey: targetID)?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stopVerificationWorkItems.removeValue(forKey: targetID)
                guard !self.stopped, self.active, self.stoppingBackgroundIDs.contains(targetID) else { return }
                self.backgroundQueue.async { [weak self] in
                    let liveBackground = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps()
                    let stillPresent = liveBackground.contains {
                        $0.record.asn != 0 &&
                            "asn:\($0.record.asn)" == targetID &&
                            $0.record.bundleID == targetBundleID
                    }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, !self.stopped, self.active, self.stoppingBackgroundIDs.contains(targetID) else {
                                return
                            }
                            if !stillPresent {
                                self.finishBackgroundStop(entry: entry, failed: false, refreshedBackground: liveBackground)
                            } else if !remainingDelays.isEmpty {
                                self.applyBackgroundRefreshResult(liveBackground)
                                self.scheduleBackgroundStopVerification(
                                    entry: entry,
                                    targetBundleID: targetBundleID,
                                    delays: remainingDelays
                                )
                            } else {
                                self.finishBackgroundStop(entry: entry, failed: true, refreshedBackground: liveBackground)
                                self.scheduleBackgroundFollowUpRefresh()
                            }
                        }
                    }
                }
            }
        }
        stopVerificationWorkItems[targetID] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func finishBackgroundStop(
        entry: RunningAppEntry,
        failed: Bool,
        refreshedBackground: [LaunchServicesBackgroundAPI.QueriedBackgroundApp]?
    ) {
        stopVerificationWorkItems.removeValue(forKey: entry.id)?.cancel()
        let wasStopping = stoppingBackgroundIDs.remove(entry.id) != nil
        if let refreshedBackground {
            applyBackgroundRefreshResult(refreshedBackground, visibilityChanged: wasStopping)
        } else if active && wasStopping {
            onChange?()
        }
        guard active, wasStopping, failed else { return }
        onBackgroundStopFailure?(entry)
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

    private nonisolated static func stopLiveBackgroundTarget(
        _ liveTarget: LaunchServicesBackgroundAPI.QueriedBackgroundApp,
        allExitedBackground: [ExitedBackgroundApp],
        force: Bool
    ) -> Bool {
        let verifiedTargets: [(pid: Int32, startTime: TimeInterval)] = liveTarget.record.coalitionPIDs.compactMap { pid in
            guard let startTime = ProcessLaunch.kernelTime(pid) else { return nil }
            return (pid, startTime)
        }

        var dispatchedAny = false
        if !verifiedTargets.isEmpty || force {
            if LaunchServicesBackgroundAPI.shared.killExitedApp(asnRef: liveTarget.asnRef, force: force),
               !verifiedTargets.isEmpty {
                dispatchedAny = true
            }
        }
        if !verifiedTargets.isEmpty {
            if terminateVerifiedSameUIDProcesses(verifiedTargets, force: force) {
                dispatchedAny = true
            }
        }
        if !liveTarget.record.loadedJobs.isEmpty || !liveTarget.record.relatedCoalitionIDs.isEmpty {
            if bootoutVerifiedSubmittedLaunchdJobs(
                for: liveTarget.record,
                allExitedBackground: allExitedBackground
            ) {
                dispatchedAny = true
            }
        }
        return dispatchedAny
    }

    private nonisolated static func liveRegularAppsSnapshot() -> [LiveRunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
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
    }

    private nonisolated static func bootoutVerifiedSubmittedLaunchdJobs(
        for record: ExitedBackgroundApp,
        allExitedBackground: [ExitedBackgroundApp]
    ) -> Bool {
        let uid = getuid()
        let ownPID = getpid()
        let ownBundleID = Bundle.main.bundleIdentifier
        var candidatePairs: [(label: String, requireProgramInsideBundle: Bool)] = []
        var seenLabels: Set<String> = []

        for rawLabel in record.loadedJobs {
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !BackgroundLaunchdJobs.isProtectedLabel(label, ownBundleID: ownBundleID) else { continue }
            if seenLabels.insert(label.lowercased()).inserted {
                candidatePairs.append((label, false))
            }
        }

        if !record.relatedCoalitionIDs.isEmpty,
           !record.bundleID.isEmpty,
           !BackgroundLaunchdJobs.hasCompetingExitedInstance(
               for: record,
               candidateLabel: "",
               in: allExitedBackground
           ),
           let listResult = runLaunchctl(arguments: ["list"], timeout: 2.0),
           listResult.status == 0 {
            let listLabels = BackgroundLaunchdJobs.parseListLabels(listResult.output)
            let relatedCandidates = BackgroundLaunchdJobs.relatedCoalitionCandidateLabels(
                from: listLabels,
                bundleID: record.bundleID,
                explicitLoadedJobs: record.loadedJobs,
                ownBundleID: ownBundleID
            )
            for label in relatedCandidates where seenLabels.insert(label.lowercased()).inserted {
                candidatePairs.append((label, true))
            }
        }

        var bootedAny = false
        for candidate in candidatePairs {
            let serviceTarget = "gui/\(uid)/\(candidate.label)"
            guard let printResult = runLaunchctl(arguments: ["print", serviceTarget], timeout: 2.0),
                  printResult.status == 0 else {
                continue
            }
            let details = BackgroundLaunchdJobs.parsePrintOutput(printResult.output, label: candidate.label)
            let isSubmitterConfirmedExited = details.submitterPID.map(Self.isProcessConfirmedAbsent) ?? false

            // Revalidate parent app eligibility, LaunchServices ownership, and live
            // foreground apps immediately before bootout so a relaunched app or
            // competing exited instance cannot have its job unloaded.
            let freshBackground = LaunchServicesBackgroundAPI.shared.queryExitedForegroundApps()
            guard let freshTarget = freshBackground.first(where: {
                $0.record.asn == record.asn && $0.record.bundleID == record.bundleID
            }) else {
                return bootedAny
            }
            let freshLiveRegular = liveRegularAppsSnapshot()
            let freshEligibility = RunningAppsGrouping.build(
                liveApps: freshLiveRegular,
                windowsByPID: [:],
                verifiedWindowPIDs: [],
                backgroundApps: [freshTarget.record],
                hasWindowAccess: false,
                excludedQuitAllBundleIDs: []
            )
            let freshForegroundPIDs = Set(freshLiveRegular.map(\.pid))
            let freshCoalitionHasForeground = freshTarget.record.coalitionPIDs.contains { freshForegroundPIDs.contains($0) }
            guard freshEligibility.background.contains(where: { $0.id == "asn:\(record.asn)" }),
                  !freshCoalitionHasForeground else {
                return bootedAny
            }
            if candidate.requireProgramInsideBundle {
                guard !freshTarget.record.relatedCoalitionIDs.isEmpty,
                      !BackgroundLaunchdJobs.hasCompetingExitedInstance(
                          for: freshTarget.record,
                          candidateLabel: candidate.label,
                          in: freshBackground.map(\.record)
                      ) else {
                    continue
                }
            } else {
                let loweredLabel = candidate.label.lowercased()
                guard freshTarget.record.loadedJobs.contains(where: {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == loweredLabel
                }) else {
                    continue
                }
            }

            if let jobPID = details.pid,
               let runningApp = NSRunningApplication(processIdentifier: jobPID),
               !runningApp.isTerminated,
               runningApp.activationPolicy == .regular {
                continue
            }
            guard BackgroundLaunchdJobs.isSafeToBootout(
                details: details,
                uid: uid,
                appBundlePath: freshTarget.record.bundlePath,
                requireProgramInsideBundle: candidate.requireProgramInsideBundle,
                ownBundleID: ownBundleID,
                liveForegroundPIDs: freshForegroundPIDs,
                ownPID: ownPID,
                isSubmitterAlive: !isSubmitterConfirmedExited
            ) else {
                continue
            }
            if let bootoutResult = runLaunchctl(arguments: ["bootout", serviceTarget], timeout: 2.0),
               bootoutResult.status == 0 {
                bootedAny = true
            }
        }
        return bootedAny
    }

    private nonisolated static func runLaunchctl(
        arguments: [String],
        timeout: TimeInterval
    ) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exited.signal()
        }

        do {
            try process.run()
        } catch {
            return nil
        }

        let readerDone = DispatchSemaphore(value: 0)
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let box = DataBox()
        let readHandle = stdoutPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            box.data = readHandle.readDataToEndOfFile()
            readerDone.signal()
        }

        let waitResult = exited.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 0.5)
            try? readHandle.close()
            _ = readerDone.wait(timeout: .now() + 0.5)
            return nil
        }

        guard readerDone.wait(timeout: .now() + 1.0) == .success else {
            try? readHandle.close()
            return nil
        }
        let output = String(data: box.data, encoding: .utf8) ?? ""
        return (process.terminationStatus, output)
    }

    private nonisolated static func isProcessConfirmedAbsent(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 {
            return false
        }
        return errno == ESRCH
    }

    @discardableResult
    private nonisolated static func terminateVerifiedSameUIDProcesses(
        _ targets: [(pid: Int32, startTime: TimeInterval)],
        force: Bool
    ) -> Bool {
        let currentUID = getuid()
        let currentPID = getpid()
        let signalToSend: Int32 = force ? SIGKILL : SIGTERM
        var signaledAny = false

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
                if handledByAppKit {
                    signaledAny = true
                }
            }
            if !handledByAppKit {
                // Re-verify process start time immediately before signaling.
                guard isVerifiedCurrentUserProcess(
                    pid: target.pid,
                    expectedUID: currentUID,
                    expectedStartTime: target.startTime
                ) else { continue }
                if kill(target.pid, signalToSend) == 0 {
                    signaledAny = true
                }
            }
        }
        return signaledAny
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
