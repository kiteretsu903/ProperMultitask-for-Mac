import Foundation

public enum PopoverOpenTrigger: String, CaseIterable, Codable, Sendable {
    case hover
    case click

    public var title: String {
        switch self {
        case .hover: return L10n.tr("Hover")
        case .click: return L10n.tr("Click")
        }
    }
}

public enum RunningAppSectionKind: String, CaseIterable, Sendable {
    case noOpenWindows
    case running
    case background
}

public struct RunningAppEntry: Equatable, Identifiable, Sendable {
    public let id: String
    public let pid: Int32?
    public let processStartTime: TimeInterval?
    public let bundleID: String
    public let name: String
    public let bundlePath: String?
    public let section: RunningAppSectionKind
    public let windowCount: Int
    public let isHidden: Bool
    public let isMinimizedOnly: Bool
    public let isFrontmost: Bool
    public let isFinder: Bool
    public let canQuit: Bool
    public let isSkippedOnQuitAll: Bool
    public let coalitionPIDs: [Int32]

    public init(
        id: String,
        pid: Int32?,
        processStartTime: TimeInterval? = nil,
        bundleID: String,
        name: String,
        bundlePath: String?,
        section: RunningAppSectionKind,
        windowCount: Int,
        isHidden: Bool,
        isMinimizedOnly: Bool,
        isFrontmost: Bool,
        isFinder: Bool,
        canQuit: Bool,
        isSkippedOnQuitAll: Bool,
        coalitionPIDs: [Int32]
    ) {
        self.id = id
        self.pid = pid
        self.processStartTime = processStartTime
        self.bundleID = bundleID
        self.name = name
        self.bundlePath = bundlePath
        self.section = section
        self.windowCount = max(0, windowCount)
        self.isHidden = isHidden
        self.isMinimizedOnly = isMinimizedOnly
        self.isFrontmost = isFrontmost
        self.isFinder = isFinder
        self.canQuit = canQuit
        self.isSkippedOnQuitAll = isSkippedOnQuitAll
        self.coalitionPIDs = coalitionPIDs
    }
}

public struct RunningAppsSnapshot: Equatable, Sendable {
    public let noOpenWindows: [RunningAppEntry]
    public let running: [RunningAppEntry]
    public let background: [RunningAppEntry]
    public let hasWindowAccess: Bool

    public static let empty = Self(
        noOpenWindows: [],
        running: [],
        background: [],
        hasWindowAccess: false
    )

    public init(
        noOpenWindows: [RunningAppEntry],
        running: [RunningAppEntry],
        background: [RunningAppEntry],
        hasWindowAccess: Bool
    ) {
        self.noOpenWindows = hasWindowAccess ? noOpenWindows : []
        self.running = running
        self.background = background
        self.hasWindowAccess = hasWindowAccess
    }

    public var quitAllTargets: [RunningAppEntry] {
        noOpenWindows.filter { $0.canQuit && !$0.isSkippedOnQuitAll }
    }

    public var badgeCount: Int {
        countNonFinder(noOpenWindows) + countNonFinder(running) + countNonFinder(background)
    }

    private func countNonFinder(_ entries: [RunningAppEntry]) -> Int {
        entries.reduce(0) { $0 + ($1.isFinder ? 0 : 1) }
    }
}

public struct LiveRunningApp: Equatable, Sendable {
    public let pid: Int32
    public let processStartTime: TimeInterval?
    public let bundleID: String
    public let name: String
    public let bundlePath: String?
    public let isHidden: Bool
    public let isFrontmost: Bool

    public init(
        pid: Int32,
        processStartTime: TimeInterval? = nil,
        bundleID: String,
        name: String,
        bundlePath: String?,
        isHidden: Bool = false,
        isFrontmost: Bool = false
    ) {
        self.pid = pid
        self.processStartTime = processStartTime
        self.bundleID = bundleID
        self.name = name
        self.bundlePath = bundlePath
        self.isHidden = isHidden
        self.isFrontmost = isFrontmost
    }
}

public struct AppWindowSummary: Equatable, Sendable {
    public let totalCount: Int
    public let minimizedCount: Int

    public init(totalCount: Int, minimizedCount: Int = 0) {
        let clampedTotal = max(0, totalCount)
        self.totalCount = clampedTotal
        self.minimizedCount = max(0, min(clampedTotal, minimizedCount))
    }

    public var isMinimizedOnly: Bool {
        totalCount > 0 && minimizedCount == totalCount
    }
}

public struct ExitedBackgroundApp: Equatable, Sendable {
    public let asn: UInt64
    public let exitedPID: Int32?
    public let bundleID: String
    public let name: String
    public let bundlePath: String?
    public let coalitionPIDs: [Int32]
    public let loadedJobs: [String]
    public let relatedCoalitionIDs: [UInt64]

    public init(
        asn: UInt64,
        exitedPID: Int32? = nil,
        bundleID: String,
        name: String,
        bundlePath: String?,
        coalitionPIDs: [Int32],
        loadedJobs: [String] = [],
        relatedCoalitionIDs: [UInt64] = []
    ) {
        self.asn = asn
        self.exitedPID = exitedPID
        self.bundleID = bundleID
        self.name = name
        self.bundlePath = bundlePath
        self.coalitionPIDs = coalitionPIDs
        self.loadedJobs = loadedJobs
        self.relatedCoalitionIDs = relatedCoalitionIDs
    }
}

public struct LaunchdJobDetails: Equatable, Sendable {
    public let label: String
    public let domain: String?
    public let type: String?
    public let program: String?
    public let pid: Int32?
    public let submitterPID: Int32?

    public init(
        label: String,
        domain: String?,
        type: String?,
        program: String?,
        pid: Int32?,
        submitterPID: Int32? = nil
    ) {
        self.label = label
        self.domain = domain
        self.type = type
        self.program = program
        self.pid = pid
        self.submitterPID = submitterPID
    }

    public var isSubmitted: Bool {
        type?.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Submitted") == .orderedSame
    }

    public func matchesGUIDomain(uid: uid_t) -> Bool {
        guard let domain = domain?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        let expectedPrefix = "gui/\(uid)"
        guard domain.hasPrefix(expectedPrefix) else { return false }
        let suffixIndex = domain.index(domain.startIndex, offsetBy: expectedPrefix.count)
        return suffixIndex == domain.endIndex || domain[suffixIndex].isWhitespace
    }
}

public enum BackgroundLaunchdJobs {
    public static func isProtectedLabel(_ label: String, ownBundleID: String?) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains(where: \.isWhitespace) else {
            return true
        }
        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("com.apple.") || lowered.hasPrefix("application.") {
            return true
        }
        if let own = ownBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !own.isEmpty,
           (lowered == own || lowered.hasPrefix(own + ".")) {
            return true
        }
        return false
    }

    public static func parseListLabels(_ output: String) -> [String] {
        var labels: [String] = []
        var seen: Set<String> = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let label = String(parts[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, label != "Label", seen.insert(label).inserted else { continue }
            labels.append(label)
        }
        return labels
    }

    public static func parsePrintOutput(_ output: String, label: String) -> LaunchdJobDetails {
        var domain: String?
        var type: String?
        var program: String?
        var firstArgument: String?
        var pid: Int32?
        var submitterPID: Int32?
        var inArgumentsBlock = false

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if inArgumentsBlock {
                if line == "\t}" || line.trimmingCharacters(in: .whitespaces) == "}" {
                    inArgumentsBlock = false
                    continue
                }
                if firstArgument == nil, line.hasPrefix("\t\t") {
                    let trimmedArg = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedArg.isEmpty {
                        firstArgument = trimmedArg
                    }
                }
                continue
            }

            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t") else { continue }
            let body = line.dropFirst()
            if body.trimmingCharacters(in: .whitespaces) == "arguments = {" {
                inArgumentsBlock = true
                continue
            }
            guard let sep = body.range(of: " = ") else { continue }
            let key = body[..<sep.lowerBound].trimmingCharacters(in: .whitespaces)
            let value = body[sep.upperBound...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "domain":
                domain = value
            case "type":
                type = value
            case "program":
                program = value
            case "path":
                submitterPID = parseSubmitterPID(from: value)
            case "pid":
                if let parsed = Int32(value), parsed > 0 {
                    pid = parsed
                }
            default:
                break
            }
        }

        return LaunchdJobDetails(
            label: label,
            domain: domain,
            type: type,
            program: program ?? firstArgument,
            pid: pid,
            submitterPID: submitterPID
        )
    }

    private static func parseSubmitterPID(from pathValue: String) -> Int32? {
        // Format: "(submitted by AppName[12345])"
        guard pathValue.hasPrefix("(submitted by "),
              let openBracket = pathValue.lastIndex(of: "["),
              let closeBracket = pathValue.lastIndex(of: "]"),
              openBracket < closeBracket else {
            return nil
        }
        let pidSlice = pathValue[pathValue.index(after: openBracket)..<closeBracket]
        guard let parsed = Int32(pidSlice), parsed > 0 else { return nil }
        return parsed
    }

    public static func relatedCoalitionCandidateLabels(
        from listLabels: [String],
        bundleID: String,
        explicitLoadedJobs: [String],
        ownBundleID: String?
    ) -> [String] {
        let normalizedBundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedBundleID.isEmpty else { return [] }
        let explicitSet = Set(explicitLoadedJobs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var results: [String] = []
        var seen: Set<String> = []
        for rawLabel in listLabels {
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !isProtectedLabel(label, ownBundleID: ownBundleID) else { continue }
            let lowered = label.lowercased()
            guard !explicitSet.contains(lowered) else { continue }
            guard lowered == normalizedBundleID || lowered.hasPrefix(normalizedBundleID + ".") else { continue }
            if seen.insert(lowered).inserted {
                results.append(label)
            }
        }
        return results
    }

    public static func hasCompetingExitedInstance(
        for target: ExitedBackgroundApp,
        candidateLabel: String,
        in allExited: [ExitedBackgroundApp]
    ) -> Bool {
        let targetBundleID = target.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetPath = normalizedPath(target.bundlePath)
        let loweredLabel = candidateLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for other in allExited where other.asn != target.asn {
            if other.loadedJobs.contains(where: {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == loweredLabel
            }) {
                return true
            }
            let otherBundleID = other.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let otherPath = normalizedPath(other.bundlePath)
            if let targetPath, let otherPath, targetPath == otherPath {
                return true
            }
            if !targetBundleID.isEmpty, targetBundleID == otherBundleID,
               targetPath == nil || otherPath == nil || targetPath == otherPath {
                return true
            }
        }
        return false
    }

    public static func isSafeToBootout(
        details: LaunchdJobDetails,
        uid: uid_t,
        appBundlePath: String?,
        requireProgramInsideBundle: Bool,
        ownBundleID: String?,
        liveForegroundPIDs: Set<Int32>,
        ownPID: Int32,
        isSubmitterAlive: Bool
    ) -> Bool {
        guard !isProtectedLabel(details.label, ownBundleID: ownBundleID),
              details.matchesGUIDomain(uid: uid),
              details.isSubmitted,
              !isSubmitterAlive else {
            return false
        }
        if let pid = details.pid {
            guard pid > 0, pid != ownPID, !liveForegroundPIDs.contains(pid) else {
                return false
            }
        }
        if requireProgramInsideBundle {
            guard let bundlePath = normalizedPath(appBundlePath),
                  let programPath = normalizedPath(details.program) else {
                return false
            }
            let prefix = bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/"
            guard programPath.hasPrefix(prefix) else {
                return false
            }
        }
        return true
    }

    private static func normalizedPath(_ path: String?) -> String? {
        guard let path else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path.lowercased()
    }
}

public enum RunningAppsGrouping {
    public static let finderBundleID = "com.apple.finder"

    /// System processes that may report `.regular` activation policy or Foreground
    /// LaunchServices type but are never shown as user Dock apps.
    public static let excludedSystemBundleIDs: Set<String> = [
        "com.apple.campo",
        "com.apple.siri",
        "com.apple.loginwindow",
        "com.apple.dock",
        "com.apple.windowmanager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.spotlight",
        "com.apple.screensaver.engine",
        "com.apple.usernotificationcenter",
        "com.apple.universalcontrol",
        "com.apple.coreservices.uiagent",
        "com.apple.coreservicesuiagent",
        "com.apple.securityagent",
        "com.apple.powerchime",
        "com.apple.airplayuiagent",
        "com.apple.textinputmenuagent",
        "com.apple.textinputswitcher",
    ]

    public static func isExcludedSystemBundleID(_ bundleID: String) -> Bool {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return excludedSystemBundleIDs.contains(normalized)
    }

    public static func isFinderBundleID(_ bundleID: String) -> Bool {
        bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == finderBundleID
    }

    public static func build(
        liveApps: [LiveRunningApp],
        windowsByPID: [Int32: AppWindowSummary],
        verifiedWindowPIDs: Set<Int32>,
        backgroundApps: [ExitedBackgroundApp],
        hasWindowAccess: Bool,
        excludedQuitAllBundleIDs: Set<String>,
        quittingProcesses: [Int32: RunningAppEntry] = [:],
        stoppingBackgroundIDs: Set<String> = [],
        postExitStops: [Int32: PendingBackgroundStop] = [:]
    ) -> RunningAppsSnapshot {
        let normalizedExcludedQuitAll = Set(
            excludedQuitAllBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        var seenLivePIDs: Set<Int32> = []
        var livePathsByBundleID: [String: Set<String>] = [:]
        var liveBundleIDsWithoutPath: Set<String> = []
        var liveBundlePaths: Set<String> = []

        var noOpenWindows: [RunningAppEntry] = []
        var running: [RunningAppEntry] = []

        for app in liveApps {
            guard app.pid > 0, seenLivePIDs.insert(app.pid).inserted else { continue }
            guard !isExcludedSystemBundleID(app.bundleID) else { continue }

            let normalizedBundleID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedPath = normalizeBundlePath(app.bundlePath)
            if !normalizedBundleID.isEmpty {
                if let normalizedPath {
                    livePathsByBundleID[normalizedBundleID, default: []].insert(normalizedPath)
                } else {
                    liveBundleIDsWithoutPath.insert(normalizedBundleID)
                }
            }
            if let normalizedPath {
                liveBundlePaths.insert(normalizedPath)
            }

            // After force quit, the kernel can drop the launch time before Workspace drops the row.
            if let start = quittingProcesses[app.pid]?.processStartTime, app.processStartTime == nil || start == app.processStartTime { continue }
            let isFinder = isFinderBundleID(app.bundleID)
            let summary = hasWindowAccess ? (windowsByPID[app.pid] ?? AppWindowSummary(totalCount: 0)) : AppWindowSummary(totalCount: 0)
            let isConfirmedWindowless = hasWindowAccess && verifiedWindowPIDs.contains(app.pid) && summary.totalCount == 0 && !isFinder
            let section: RunningAppSectionKind = isConfirmedWindowless ? .noOpenWindows : .running
            let isSkippedOnQuitAll = !isFinder && !normalizedBundleID.isEmpty && normalizedExcludedQuitAll.contains(normalizedBundleID)

            let entry = RunningAppEntry(
                id: "pid:\(app.pid)",
                pid: app.pid,
                processStartTime: app.processStartTime,
                bundleID: app.bundleID,
                name: resolvedDisplayName(name: app.name, bundlePath: app.bundlePath, bundleID: app.bundleID),
                bundlePath: app.bundlePath,
                section: section,
                windowCount: summary.totalCount,
                isHidden: app.isHidden,
                isMinimizedOnly: summary.isMinimizedOnly,
                isFrontmost: app.isFrontmost,
                isFinder: isFinder,
                canQuit: !isFinder,
                isSkippedOnQuitAll: isSkippedOnQuitAll,
                coalitionPIDs: []
            )

            if section == .noOpenWindows {
                noOpenWindows.append(entry)
            } else {
                running.append(entry)
            }
        }

        var seenBackgroundIDs: Set<String> = []
        var background: [RunningAppEntry] = []

        for bg in backgroundApps {
            guard !isExcludedSystemBundleID(bg.bundleID), !isFinderBundleID(bg.bundleID) else { continue }
            let entryID = backgroundEntryID(asn: bg.asn, bundleID: bg.bundleID, bundlePath: bg.bundlePath)
            guard seenBackgroundIDs.insert(entryID).inserted, !stoppingBackgroundIDs.contains(entryID) else { continue }
            if let pid = bg.exitedPID {
                if let quit = quittingProcesses[pid],
                   bg.matches(pid: pid, bundleID: quit.bundleID, bundlePath: quit.bundlePath) { continue }
                if let stop = postExitStops[pid],
                   bg.matches(pid: stop.pid, bundleID: stop.bundleID, bundlePath: stop.bundlePath) { continue }
            }

            if let exitedPID = bg.exitedPID, seenLivePIDs.contains(exitedPID) {
                continue
            }
            if bg.coalitionPIDs.contains(where: { seenLivePIDs.contains($0) }) {
                continue
            }

            let normalizedBundleID = bg.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedPath = normalizeBundlePath(bg.bundlePath)
            if !normalizedBundleID.isEmpty {
                if let livePaths = livePathsByBundleID[normalizedBundleID] {
                    if normalizedPath == nil || livePaths.contains(normalizedPath!) {
                        continue
                    }
                } else if liveBundleIDsWithoutPath.contains(normalizedBundleID) {
                    continue
                }
            } else if let normalizedPath, liveBundlePaths.contains(normalizedPath) {
                continue
            }

            let sanitizedCoalitionPIDs = Array(Set(bg.coalitionPIDs.filter { $0 > 0 })).sorted()
            background.append(
                RunningAppEntry(
                    id: entryID,
                    pid: nil,
                    processStartTime: nil,
                    bundleID: bg.bundleID,
                    name: resolvedDisplayName(name: bg.name, bundlePath: bg.bundlePath, bundleID: bg.bundleID),
                    bundlePath: bg.bundlePath,
                    section: .background,
                    windowCount: 0,
                    isHidden: false,
                    isMinimizedOnly: false,
                    isFrontmost: false,
                    isFinder: false,
                    canQuit: true,
                    isSkippedOnQuitAll: false,
                    coalitionPIDs: sanitizedCoalitionPIDs
                )
            )
        }

        return RunningAppsSnapshot(
            noOpenWindows: sortEntries(noOpenWindows),
            running: sortEntries(running),
            background: sortEntries(background),
            hasWindowAccess: hasWindowAccess
        )
    }

    private static func backgroundEntryID(asn: UInt64, bundleID: String, bundlePath: String?) -> String {
        if asn != 0 {
            return "asn:\(asn)"
        }
        let normalizedBundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedPath = normalizeBundlePath(bundlePath) ?? ""
        return "asn:0:\(normalizedBundleID):\(normalizedPath)"
    }

    private static func normalizeBundlePath(_ path: String?) -> String? {
        guard let path else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path.lowercased()
    }

    private static func resolvedDisplayName(name: String, bundlePath: String?, bundleID: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let bundlePath, !bundlePath.isEmpty {
            let fallback = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            if !fallback.isEmpty { return fallback }
        }
        let trimmedID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedID.isEmpty ? L10n.tr("Unknown App") : trimmedID
    }

    private static func sortEntries(_ entries: [RunningAppEntry]) -> [RunningAppEntry] {
        entries.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}

public struct PendingBackgroundStop: Equatable, Sendable {
    public let pid: Int32
    public let processStartTime: TimeInterval?
    public let bundleID: String
    public let bundlePath: String?
    public let force: Bool
    public let expiresAt: TimeInterval

    public init(
        pid: Int32,
        processStartTime: TimeInterval?,
        bundleID: String,
        bundlePath: String?,
        force: Bool,
        expiresAt: TimeInterval
    ) {
        self.pid = pid
        self.processStartTime = processStartTime
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.force = force
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: TimeInterval) -> Bool {
        now >= expiresAt
    }

    public func matchesExitedBackgroundApp(
        _ candidate: ExitedBackgroundApp,
        liveRegularApps: [LiveRunningApp]
    ) -> Bool {
        guard candidate.matches(pid: pid, bundleID: bundleID, bundlePath: bundlePath),
              !liveRegularApps.contains(where: { $0.pid == pid }) else { return false }
        let eligibility = RunningAppsGrouping.build(
            liveApps: liveRegularApps,
            windowsByPID: [:],
            verifiedWindowPIDs: [],
            backgroundApps: [candidate],
            hasWindowAccess: false,
            excludedQuitAllBundleIDs: []
        )
        return !eligibility.background.isEmpty
    }
}

extension ExitedBackgroundApp {
    fileprivate func matches(pid: Int32, bundleID: String, bundlePath: String?) -> Bool {
        guard pid > 0,
              exitedPID == pid,
              !RunningAppsGrouping.isFinderBundleID(bundleID),
              !RunningAppsGrouping.isFinderBundleID(self.bundleID),
              !RunningAppsGrouping.isExcludedSystemBundleID(self.bundleID) else {
            return false
        }

        let targetBundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidateBundleID = self.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetPath = Self.normalizedPath(bundlePath)
        let candidatePath = Self.normalizedPath(self.bundlePath)

        if !targetBundleID.isEmpty && !candidateBundleID.isEmpty {
            guard targetBundleID == candidateBundleID else { return false }
            if let targetPath, let candidatePath, targetPath != candidatePath {
                return false
            }
        } else if let targetPath, let candidatePath {
            guard targetPath == candidatePath else { return false }
        } else {
            return false
        }

        return true
    }

    private static func normalizedPath(_ path: String?) -> String? {
        guard let path else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path.lowercased()
    }
}

public struct PendingBackgroundStopQueue: Equatable, Sendable {
    public static let expiryWindow: TimeInterval = 15

    public private(set) var entriesByPID: [Int32: PendingBackgroundStop] = [:]

    public init() {}

    public var isEmpty: Bool { entriesByPID.isEmpty }

    public var earliestExpiry: TimeInterval? {
        entriesByPID.values.map(\.expiresAt).min()
    }

    @discardableResult
    public mutating func register(_ stop: PendingBackgroundStop, now: TimeInterval) -> Bool {
        pruneExpired(at: now)
        guard stop.pid > 0,
              !stop.isExpired(at: now),
              !RunningAppsGrouping.isFinderBundleID(stop.bundleID) else {
            return false
        }
        if let existing = entriesByPID[stop.pid],
           existing.processStartTime == stop.processStartTime {
            entriesByPID[stop.pid] = PendingBackgroundStop(
                pid: stop.pid,
                processStartTime: stop.processStartTime ?? existing.processStartTime,
                bundleID: stop.bundleID.isEmpty ? existing.bundleID : stop.bundleID,
                bundlePath: stop.bundlePath ?? existing.bundlePath,
                force: stop.force || existing.force,
                expiresAt: max(stop.expiresAt, existing.expiresAt)
            )
        } else {
            entriesByPID[stop.pid] = stop
        }
        return true
    }

    public mutating func remove(pid: Int32) {
        entriesByPID.removeValue(forKey: pid)
    }

    public mutating func pruneExpired(at now: TimeInterval) {
        entriesByPID = entriesByPID.filter { !$0.value.isExpired(at: now) }
    }

    public mutating func consumeTermination(
        pid: Int32,
        bundleID: String,
        bundlePath: String?,
        at now: TimeInterval
    ) -> PendingBackgroundStop? {
        pruneExpired(at: now)
        guard let pending = entriesByPID[pid] else { return nil }

        let expectedID = pending.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actualID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !expectedID.isEmpty, !actualID.isEmpty, expectedID != actualID {
            return nil
        }
        if let expectedPath = pending.bundlePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           let actualPath = bundlePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expectedPath.isEmpty, !actualPath.isEmpty,
           URL(fileURLWithPath: expectedPath).standardizedFileURL.path.lowercased() !=
               URL(fileURLWithPath: actualPath).standardizedFileURL.path.lowercased() {
            return nil
        }

        entriesByPID.removeValue(forKey: pid)
        return pending
    }

    public mutating func removeAll() {
        entriesByPID.removeAll()
    }
}
