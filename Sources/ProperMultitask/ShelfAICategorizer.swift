import Foundation
import TaskbarCore
#if canImport(FoundationModels)
import FoundationModels
#endif

enum ShelfAIAvailability: Equatable, Sendable {
    case available
    case unsupportedOS
    case deviceNotEligible
    case notEnabled
    case modelNotReady

    var shouldShowEntry: Bool {
        switch self {
        case .available, .notEnabled, .modelNotReady: return true
        case .unsupportedOS, .deviceNotEligible: return false
        }
    }

    var isAvailable: Bool { self == .available }

    var unavailableReason: String? {
        switch self {
        case .available, .unsupportedOS, .deviceNotEligible:
            return nil
        case .notEnabled:
            return L10n.tr("Turn on Apple Intelligence in System Settings to use automatic categorization.")
        case .modelNotReady:
            return L10n.tr("Apple Intelligence is still preparing its on-device model. Try again shortly.")
        }
    }

    static var current: ShelfAIAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.deviceNotEligible):
                return .deviceNotEligible
            case .unavailable(.appleIntelligenceNotEnabled):
                return .notEnabled
            case .unavailable(.modelNotReady):
                return .modelNotReady
            case .unavailable:
                return .modelNotReady
            }
        }
        #endif
        return .unsupportedOS
    }
}

/// Canonical modern desktop categories used for AI inference.
/// Display names are intentionally decoupled from raw keys so future app-wide
/// localization can map each key without changing persisted IDs or prompts.
enum ShelfModernCategory: String, CaseIterable, Sendable {
    case browsers
    case ai
    case developer
    case communication
    case productivity
    case design
    case media
    case reading
    case games
    case finance
    case securityNetwork = "security_network"
    case utilities
    case system

    var groupID: String { "category:ai:" + rawValue }

    var displayName: String {
        switch self {
        case .browsers: return L10n.tr("Browsers")
        case .ai: return L10n.tr("AI")
        case .developer: return L10n.tr("Developer")
        case .communication: return L10n.tr("Communication")
        case .productivity: return L10n.tr("Productivity")
        case .design: return L10n.tr("Design & Creativity")
        case .media: return L10n.tr("Media")
        case .reading: return L10n.tr("Reading & Learning")
        case .games: return L10n.tr("Games")
        case .finance: return L10n.tr("Finance")
        case .securityNetwork: return L10n.tr("Security & Network")
        case .utilities: return L10n.tr("Utilities")
        case .system: return L10n.tr("System")
        }
    }

    var promptScope: String {
        switch self {
        case .browsers:
            return "Web browsers handling http/https (Safari, Chrome, Firefox, Brave, Edge, Arc, Dia)"
        case .ai:
            return "AI assistants, local LLM runners, AI chat/image/voice/agent apps (ChatGPT, Claude, Gemini, LM Studio, Ollama, Mochi Diffusion); NOT firewalls, encryption vaults, subtitle tools, or drivers"
        case .developer:
            return "IDEs, code editors, terminals, compilers, containers, SDKs, Git/API/database tools (Xcode, VS Code, Cursor, Docker, OrbStack, Terminal)"
        case .communication:
            return "Messaging, email, voice/video calls, team chat and meetings (Slack, Discord, Zoom, Mail, Messages, WeChat, LINE, Teams, TencentMeeting, VooV); NOT calendar apps"
        case .productivity:
            return "Notes, calendars (Calendar, Google Calendar), tasks, office suites (Word, Excel, PowerPoint, Google Docs/Sheets/Drive, Pages), PDF tools, launchers (Alfred, Raycast), contacts, focus blockers"
        case .design:
            return "Graphic/UI design, 3D modeling, photo editing, illustration, vector/CAD (Figma, Cinema 4D, Blender, Photoshop, Lunacy, Photos)"
        case .media:
            return "Audio/video players, music, podcasts, video/audio/subtitle editing and generation (33字幕, ArcTime, Final Cut, Audacity, HandBrake), screen recording, media downloaders (Bili23), audio enhancers (eqMac)"
        case .reading:
            return "E-books (Kindle, calibre, Books), dictionaries and vocabulary/language learning (EuDic, Anki, 英语, 听力, 词典, 単語), academic reference (Zotero), news, maps, weather"
        case .games:
            return "Video games, chess, game launchers (Steam, Chess, Games)"
        case .finance:
            return "Trading, stocks, banking, budgeting, accounting (Stocks, 富途牛牛)"
        case .securityNetwork:
            return "VPNs (Astrill), firewalls (LuLu), antivirus (ESET), encrypted vaults (Cryptomator), password/2FA authenticators (Okta Verify, Passwords), remote desktop (AnyDesk, Windows App), network monitors"
        case .utilities:
            return "Third-party general utilities, virtualization (Parallels Desktop, UTM), hardware/display/printer/peripheral helpers, cleaners (AppCleaner), archivers, screenshot/clipboard/window utilities"
        case .system:
            return "Built-in macOS system apps and system utilities (System Settings, Activity Monitor, Disk Utility, Console, Calculator, Clock, AirPort Utility, Archive Utility)"
        }
    }
}

enum ShelfAIExistingScope: String, CaseIterable, Equatable, Sendable {
    case onlyOther
    case allApps

    var title: String {
        switch self {
        case .onlyOther: return L10n.tr("Only apps in Other")
        case .allApps: return L10n.tr("All apps")
        }
    }
}

enum ShelfAIOrganizeMode: Equatable, Sendable {
    case freshModern
    case existingCategories(ShelfAIExistingScope)

    var isFreshModern: Bool {
        if case .freshModern = self { return true }
        return false
    }
}

struct ShelfAIOrganizeProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
    let phase: String

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

struct ShelfAIOrganizeProposal: Equatable, Sendable {
    let mode: ShelfAIOrganizeMode
    var layout: ShelfCategoryLayout
    let previousAssignments: [String: String]
    let previousGroupNames: [String: String]
    let fallbackCount: Int

    func groupName(for groupID: String) -> String {
        layout.groups.first(where: { $0.id == groupID })?.displayName ?? L10n.tr("Other")
    }

    func didChange(_ appID: String) -> Bool {
        let nextID = layout.assignments[appID] ?? ShelfCategoryLayout.otherID
        switch mode {
        case .existingCategories:
            return nextID != previousAssignments[appID]
        case .freshModern:
            let nextName = groupName(for: nextID)
            let prevName = previousGroupNames[appID] ?? L10n.tr("Other")
            return nextName.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                != prevName.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    func previousName(for appID: String) -> String? {
        guard didChange(appID) else { return nil }
        return previousGroupNames[appID]
    }

    func changedCount(for apps: [ShelfApplication]) -> Int {
        apps.reduce(0) { $0 + (didChange($1.id) ? 1 : 0) }
    }

    mutating func moveApp(_ appID: String, to targetGroupID: String, installed: [ShelfCategoryApplication]) throws {
        try layout.apply(.moveApps([appID], to: targetGroupID), installed: installed)
    }

    mutating func renameGroup(_ groupID: String, to name: String, installed: [ShelfCategoryApplication]) throws {
        try layout.apply(.rename(groupID, name), installed: installed)
    }
}

struct ShelfAppClassificationContext: Sendable {
    let id: String
    let name: String
    let englishName: String?
    let appleCategory: String?
    let isWebBrowser: Bool
    let hints: String
    let path: String

    static func inspect(_ app: ShelfApplication) -> Self {
        let fm = FileManager.default
        let canonical = app.url.resolvingSymlinksInPath().standardizedFileURL
        let wrapped = canonical.appendingPathComponent("WrappedBundle")
        let payload = fm.fileExists(atPath: wrapped.path) ? wrapped.resolvingSymlinksInPath() : canonical
        let contents = payload.appendingPathComponent("Contents")
        let metadataRoot = fm.fileExists(atPath: contents.path) ? contents : payload
        let platformInfo = metadataRoot.appendingPathComponent("Info-macos.plist")
        let infoURL = fm.fileExists(atPath: platformInfo.path) ? platformInfo : metadataRoot.appendingPathComponent("Info.plist")

        let info: [String: Any]
        if let data = try? Data(contentsOf: infoURL),
           let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            info = plist
        } else {
            info = [:]
        }

        let baseName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? canonical.deletingPathExtension().lastPathComponent
        let englishName = (!baseName.isEmpty && baseName != app.name) ? baseName : nil
        let shortCategory = app.category?.replacingOccurrences(of: "public.app-category.", with: "")

        var handlesHTTP = false
        var handlesHTML = false
        var hintParts: [String] = []

        if let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] {
            var schemes: [String] = []
            for entry in urlTypes {
                if let list = entry["CFBundleURLSchemes"] as? [String] {
                    for raw in list {
                        let scheme = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if !scheme.isEmpty, scheme.count <= 16, !schemes.contains(scheme) {
                            schemes.append(scheme)
                        }
                    }
                }
            }
            if schemes.contains("http") && schemes.contains("https") {
                handlesHTTP = true
            } else if !schemes.isEmpty {
                hintParts.append("url:\(schemes.prefix(2).joined(separator: ","))")
            }
        }

        if let docTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] {
            var extensions: [String] = []
            for entry in docTypes {
                if let utis = entry["LSItemContentTypes"] as? [String],
                   utis.contains(where: { $0.lowercased() == "public.html" }) {
                    handlesHTML = true
                }
                if let list = entry["CFBundleTypeExtensions"] as? [String] {
                    for raw in list {
                        let ext = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if ext == "html" || ext == "htm" { handlesHTML = true }
                        if extensions.count < 4, !ext.isEmpty, ext != "*", ext.count <= 12, !extensions.contains(ext) {
                            extensions.append(ext)
                        }
                    }
                }
            }
            if !extensions.isEmpty {
                hintParts.append("ext:\(extensions.joined(separator: ","))")
            }
        }

        let isWebBrowser = handlesHTTP && handlesHTML && shortCategory != "developer-tools"
        if isWebBrowser {
            hintParts.insert("web-browser", at: 0)
        } else if handlesHTTP {
            hintParts.insert("url:http,https", at: 0)
        }

        if let infoString = (info["CFBundleGetInfoString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !infoString.isEmpty, infoString.count <= 60, !infoString.lowercased().contains("copyright") {
            hintParts.append("info:\(infoString)")
        }

        return Self(
            id: app.id,
            name: app.name,
            englishName: englishName,
            appleCategory: shortCategory,
            isWebBrowser: isWebBrowser,
            hints: hintParts.joined(separator: ";"),
            path: canonical.path
        )
    }

    func promptLine(key: String) -> String {
        var line = "\(key): \(name)"
        if let englishName { line += " (\(englishName))" }
        line += " [\(id)]"
        if let appleCategory, !appleCategory.isEmpty { line += " (apple:\(appleCategory))" }
        if !hints.isEmpty { line += " {\(hints)}" }
        return line
    }
}

enum ShelfAIProposalBuilder {
    private static let builtInAppleCategories: [String: ShelfModernCategory] = [
        // Browsers
        "com.apple.Safari": .browsers,
        "com.apple.SafariTechnologyPreview": .browsers,
        // AI
        "com.apple.GenerativePlaygroundApp": .ai,
        "com.apple.siri.launcher": .ai,
        // Developer
        "com.apple.dt.Xcode": .developer,
        "com.apple.Terminal": .developer,
        "com.apple.ScriptEditor2": .developer,
        "com.apple.Automator": .developer,
        "com.apple.Instruments": .developer,
        "com.apple.RealityComposerPro": .developer,
        "com.apple.CreateML": .developer,
        "com.apple.FileMerge": .developer,
        "com.apple.AccessibilityInspector": .developer,
        // Communication
        "com.apple.mail": .communication,
        "com.apple.MobileSMS": .communication,
        "com.apple.FaceTime": .communication,
        "com.apple.mobilephone": .communication,
        // Productivity
        "com.apple.Notes": .productivity,
        "com.apple.iCal": .productivity,
        "com.apple.reminders": .productivity,
        "com.apple.AddressBook": .productivity,
        "com.apple.freeform": .productivity,
        "com.apple.Pages": .productivity,
        "com.apple.Numbers": .productivity,
        "com.apple.Keynote": .productivity,
        "com.apple.Stickies": .productivity,
        "com.apple.TextEdit": .productivity,
        "com.apple.Preview": .productivity,
        "com.apple.shortcuts": .productivity,
        "com.apple.journal": .productivity,
        // Design & Creativity
        "com.apple.Photos": .design,
        "com.apple.PhotoBooth": .design,
        "com.apple.Motion": .design,
        // Media
        "com.apple.Music": .media,
        "com.apple.TV": .media,
        "com.apple.podcasts": .media,
        "com.apple.QuickTimePlayerX": .media,
        "com.apple.VoiceMemos": .media,
        "com.apple.iMovieApp": .media,
        "com.apple.garageband10": .media,
        "com.apple.FinalCut": .media,
        "com.apple.Compressor": .media,
        "com.apple.Logic10": .media,
        "com.apple.DVDPlayer": .media,
        // Reading & Learning
        "com.apple.iBooksX": .reading,
        "com.apple.Dictionary": .reading,
        "com.apple.news": .reading,
        "com.apple.Tips": .reading,
        "com.apple.grapher": .reading,
        "com.apple.weather": .reading,
        "com.apple.Maps": .reading,
        "com.apple.Translate": .reading,
        // Games
        "com.apple.Chess": .games,
        "com.apple.games": .games,
        // Finance
        "com.apple.stocks": .finance,
        // Security & Network
        "com.apple.Passwords": .securityNetwork,
        "com.apple.ScreenSharing": .securityNetwork,
        // System
        "com.apple.systempreferences": .system,
        "com.apple.ActivityMonitor": .system,
        "com.apple.Console": .system,
        "com.apple.DiskUtility": .system,
        "com.apple.SystemProfiler": .system,
        "com.apple.keychainaccess": .system,
        "com.apple.MigrateAssistant": .system,
        "com.apple.audio.AudioMIDISetup": .system,
        "com.apple.ColorSyncUtility": .system,
        "com.apple.DigitalColorMeter": .system,
        "com.apple.VoiceOverUtility": .system,
        "com.apple.airport.airportutility": .system,
        "com.apple.BluetoothFileExchange": .system,
        "com.apple.printcenter": .system,
        "com.apple.Image_Capture": .system,
        "com.apple.screenshot.launcher": .system,
        "com.apple.screencaptureui": .system,
        "com.apple.Magnifier": .system,
        "com.apple.backup.launcher": .system,
        "com.apple.exposelauncher": .system,
        "com.apple.calculator": .system,
        "com.apple.FontBook": .system,
        "com.apple.AppStore": .system,
        "com.apple.clock": .system,
        "com.apple.Home": .system,
        "com.apple.findmy": .system,
        "com.apple.ScreenContinuity": .system,
        "com.apple.AboutThisMacLauncher": .system,
        "com.apple.apps.launcher": .system,
        "com.apple.archiveutility": .system,
        "com.apple.DeskCam": .system,
        "com.apple.DirectoryUtility": .system,
        "com.apple.ExpansionSlotUtility": .system,
        "com.apple.appleseed.FeedbackAssistant": .system,
        "com.apple.FolderActionsSetup": .system,
        "com.apple.IPAInstaller": .system,
        "com.apple.campo": .system,
        "com.apple.Ticket-Viewer": .system,
        "com.apple.helpviewer": .system,
        "com.apple.wifi.diagnostics": .system
    ]

    /// Deterministic fast path for fresh modern categorization.
    static func fastPathCategory(for context: ShelfAppClassificationContext) -> ShelfModernCategory? {
        if let builtIn = builtInAppleCategories[context.id] {
            return builtIn
        }
        if context.id.hasPrefix("com.apple."),
           context.path.hasPrefix("/System/Applications/Utilities/")
            || context.path.hasPrefix("/System/Library/CoreServices/Applications/") {
            return .system
        }
        if context.isWebBrowser {
            return .browsers
        }
        return nil
    }

    /// Builds a validated fresh layout from modern category assignments.
    /// Empty categories are omitted; single-app categories are folded into Other.
    static func buildFreshLayout(
        apps: [ShelfCategoryApplication],
        assignedCategories: [String: ShelfModernCategory?]
    ) throws -> ShelfCategoryLayout {
        var counts: [ShelfModernCategory: Int] = [:]
        for app in apps {
            if let category = assignedCategories[app.id] ?? nil {
                counts[category, default: 0] += 1
            }
        }
        let activeCategories = ShelfModernCategory.allCases
            .filter { (counts[$0] ?? 0) >= 2 }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let activeSet = Set(activeCategories)

        var groups = activeCategories.map {
            ShelfCategoryGroup(id: $0.groupID, name: $0.displayName, sourceCategoryID: nil)
        }
        groups.append(ShelfCategoryGroup(
            id: ShelfCategoryLayout.otherID,
            name: "Other",
            sourceCategoryID: ShelfCategoryLayout.otherID
        ))

        var assignments: [String: String] = [:]
        for app in apps {
            if let category = assignedCategories[app.id] ?? nil, activeSet.contains(category) {
                assignments[app.id] = category.groupID
            } else {
                assignments[app.id] = ShelfCategoryLayout.otherID
            }
        }

        let layout = ShelfCategoryLayout(groups: groups, assignments: assignments, deletedSources: [], placement: nil)
        try layout.validate()
        return layout
    }

    /// Applies updated group assignments onto an existing custom layout while preserving
    /// group order, manual app orders, source bindings, and grid placement.
    static func buildExistingLayout(
        base: ShelfCategoryLayout,
        installed: [ShelfCategoryApplication],
        updatedAssignments: [String: String]
    ) throws -> ShelfCategoryLayout {
        var next = base
        let validGroups = Set(next.groups.map(\.id))
        let installedIDs = Set(installed.map(\.id))
        for appID in updatedAssignments.keys.sorted() {
            guard installedIDs.contains(appID),
                  let target = updatedAssignments[appID],
                  validGroups.contains(target),
                  next.assignments[appID] != nil,
                  next.assignments[appID] != target else { continue }
            try next.apply(.moveApps([appID], to: target), installed: installed)
        }
        try next.validate()
        return next
    }
}

enum ShelfAICategorizerError: Error, LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        }
    }
}

enum ShelfAICategorizer {
    private static let otherKey = "other"

    static func organize(
        mode: ShelfAIOrganizeMode,
        apps: [ShelfApplication],
        currentLayout: ShelfCategoryLayout,
        onProgress: @escaping @Sendable (ShelfAIOrganizeProgress) -> Void
    ) async throws -> ShelfAIOrganizeProposal {
        let availability = ShelfAIAvailability.current
        guard availability.isAvailable else {
            throw ShelfAICategorizerError.unavailable(
                availability.unavailableReason ?? L10n.tr("Apple Intelligence is unavailable on this Mac.")
            )
        }

        let sortedApps = ShelfLibrary.sorted(apps)
        let records = ShelfLibrary.categoryApplications(sortedApps)
        let groupNamesByID = Dictionary(uniqueKeysWithValues: currentLayout.groups.map { ($0.id, $0.displayName) })
        var previousAssignments: [String: String] = [:]
        var previousGroupNames: [String: String] = [:]
        for app in sortedApps {
            let prevID = currentLayout.assignments[app.id] ?? ShelfCategoryLayout.otherID
            previousAssignments[app.id] = prevID
            previousGroupNames[app.id] = groupNamesByID[prevID] ?? L10n.tr("Other")
        }

        switch mode {
        case .freshModern:
            return try await organizeFresh(
                apps: sortedApps,
                records: records,
                previousAssignments: previousAssignments,
                previousGroupNames: previousGroupNames,
                onProgress: onProgress
            )
        case .existingCategories(let scope):
            return try await organizeIntoExisting(
                apps: sortedApps,
                records: records,
                baseLayout: currentLayout,
                scope: scope,
                previousAssignments: previousAssignments,
                previousGroupNames: previousGroupNames,
                onProgress: onProgress
            )
        }
    }

    /// Background incremental classification for newly installed apps in Custom mode.
    /// Assigns strictly into existing custom groups and never creates new groups.
    static func classifyNewApps(
        _ newApps: [ShelfApplication],
        existingLayout: ShelfCategoryLayout,
        allApps: [ShelfApplication]
    ) async -> [String: String] {
        guard !newApps.isEmpty, ShelfAIAvailability.current.isAvailable else { return [:] }
        let nonOtherGroups = existingLayout.groups.filter { $0.id != ShelfCategoryLayout.otherID }
        guard !nonOtherGroups.isEmpty else { return [:] }

        let contexts = newApps.map(ShelfAppClassificationContext.inspect)
        let (groupChoices, groupDescriptions, keyToGroupID) = existingGroupPromptContext(
            layout: existingLayout,
            allApps: allApps
        )

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let batchSize = recommendedBatchSize()
            var resolved: [String: String] = [:]
            for start in stride(from: 0, to: contexts.count, by: batchSize) {
                if Task.isCancelled { return [:] }
                let slice = Array(contexts[start..<min(start + batchSize, contexts.count)])
                do {
                    let (batchMap, _) = try await classifyExistingBatchWithFallback(
                        batch: slice,
                        groupChoices: groupChoices,
                        groupDescriptions: groupDescriptions,
                        keyToGroupID: keyToGroupID,
                        fallbackGroupForApp: { _ in ShelfCategoryLayout.otherID }
                    )
                    for (appID, groupID) in batchMap where groupID != ShelfCategoryLayout.otherID {
                        resolved[appID] = groupID
                    }
                } catch {
                    break
                }
            }
            return resolved
        }
        #endif
        return [:]
    }

    private static func organizeFresh(
        apps: [ShelfApplication],
        records: [ShelfCategoryApplication],
        previousAssignments: [String: String],
        previousGroupNames: [String: String],
        onProgress: @escaping @Sendable (ShelfAIOrganizeProgress) -> Void
    ) async throws -> ShelfAIOrganizeProposal {
        onProgress(.init(completed: 0, total: max(1, apps.count), phase: L10n.tr("Inspecting installed apps…")))
        try Task.checkCancellation()

        var assigned: [String: ShelfModernCategory?] = [:]
        var toClassify: [ShelfAppClassificationContext] = []
        for app in apps {
            let context = ShelfAppClassificationContext.inspect(app)
            if let direct = ShelfAIProposalBuilder.fastPathCategory(for: context) {
                assigned[app.id] = direct
            } else {
                toClassify.append(context)
            }
        }

        var completed = apps.count - toClassify.count
        var fallbackCount = 0
        onProgress(.init(completed: completed, total: max(1, apps.count), phase: L10n.tr("Classifying apps with Apple Intelligence…")))

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let batchSize = recommendedBatchSize()
            for start in stride(from: 0, to: toClassify.count, by: batchSize) {
                try Task.checkCancellation()
                let slice = Array(toClassify[start..<min(start + batchSize, toClassify.count)])
                let (batchMap, batchFallbacks) = try await classifyFreshBatchWithFallback(batch: slice)
                for (appID, category) in batchMap {
                    assigned[appID] = category
                }
                fallbackCount += batchFallbacks
                completed += slice.count
                onProgress(.init(
                    completed: completed,
                    total: max(1, apps.count),
                    phase: L10n.fmt("Classifying apps (%lld of %lld)…", completed, apps.count)
                ))
            }
        }
        #endif

        try Task.checkCancellation()
        let layout = try ShelfAIProposalBuilder.buildFreshLayout(apps: records, assignedCategories: assigned)
        return ShelfAIOrganizeProposal(
            mode: .freshModern,
            layout: layout,
            previousAssignments: previousAssignments,
            previousGroupNames: previousGroupNames,
            fallbackCount: fallbackCount
        )
    }

    private static func organizeIntoExisting(
        apps: [ShelfApplication],
        records: [ShelfCategoryApplication],
        baseLayout: ShelfCategoryLayout,
        scope: ShelfAIExistingScope,
        previousAssignments: [String: String],
        previousGroupNames: [String: String],
        onProgress: @escaping @Sendable (ShelfAIOrganizeProgress) -> Void
    ) async throws -> ShelfAIOrganizeProposal {
        let targets: [ShelfApplication]
        switch scope {
        case .onlyOther:
            targets = apps.filter { (baseLayout.assignments[$0.id] ?? ShelfCategoryLayout.otherID) == ShelfCategoryLayout.otherID }
        case .allApps:
            targets = apps
        }

        if targets.isEmpty || baseLayout.groups.count <= 1 {
            return ShelfAIOrganizeProposal(
                mode: .existingCategories(scope),
                layout: baseLayout,
                previousAssignments: previousAssignments,
                previousGroupNames: previousGroupNames,
                fallbackCount: 0
            )
        }

        onProgress(.init(completed: 0, total: targets.count, phase: L10n.tr("Inspecting installed apps…")))
        try Task.checkCancellation()

        let contexts = targets.map(ShelfAppClassificationContext.inspect)
        let (groupChoices, groupDescriptions, keyToGroupID) = existingGroupPromptContext(
            layout: baseLayout,
            allApps: apps
        )

        var updated: [String: String] = [:]
        var completed = 0
        var fallbackCount = 0
        onProgress(.init(completed: 0, total: targets.count, phase: L10n.tr("Classifying apps with Apple Intelligence…")))

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let batchSize = recommendedBatchSize()
            for start in stride(from: 0, to: contexts.count, by: batchSize) {
                try Task.checkCancellation()
                let slice = Array(contexts[start..<min(start + batchSize, contexts.count)])
                let (batchMap, batchFallbacks) = try await classifyExistingBatchWithFallback(
                    batch: slice,
                    groupChoices: groupChoices,
                    groupDescriptions: groupDescriptions,
                    keyToGroupID: keyToGroupID,
                    fallbackGroupForApp: { appID in baseLayout.assignments[appID] ?? ShelfCategoryLayout.otherID }
                )
                for (appID, groupID) in batchMap {
                    updated[appID] = groupID
                }
                fallbackCount += batchFallbacks
                completed += slice.count
                onProgress(.init(
                    completed: completed,
                    total: targets.count,
                    phase: L10n.fmt("Classifying apps (%lld of %lld)…", completed, targets.count)
                ))
            }
        }
        #endif

        try Task.checkCancellation()
        let layout = try ShelfAIProposalBuilder.buildExistingLayout(
            base: baseLayout,
            installed: records,
            updatedAssignments: updated
        )
        return ShelfAIOrganizeProposal(
            mode: .existingCategories(scope),
            layout: layout,
            previousAssignments: previousAssignments,
            previousGroupNames: previousGroupNames,
            fallbackCount: fallbackCount
        )
    }

    private static func existingGroupPromptContext(
        layout: ShelfCategoryLayout,
        allApps: [ShelfApplication]
    ) -> (choices: [String], descriptions: String, keyToGroupID: [String: String]) {
        let appNamesByID = Dictionary(uniqueKeysWithValues: allApps.map { ($0.id, $0.name) })
        var membersByGroup: [String: [String]] = [:]
        for app in allApps {
            let groupID = layout.assignments[app.id] ?? ShelfCategoryLayout.otherID
            membersByGroup[groupID, default: []].append(appNamesByID[app.id] ?? app.name)
        }

        var choices: [String] = []
        var lines: [String] = []
        var keyToGroupID: [String: String] = [:]
        let maxExamplesPerGroup = layout.groups.count > 16 ? 2 : 4
        var exampleBudget = 1800

        func trimmed(_ value: String, limit: Int) -> String {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count > limit else { return clean }
            return String(clean.prefix(limit - 1)) + "…"
        }

        for (index, group) in layout.groups.enumerated() {
            let key = group.id == ShelfCategoryLayout.otherID ? otherKey : "g\(index)"
            let label = trimmed(group.name, limit: 36)
            choices.append(key)
            keyToGroupID[key] = group.id
            if group.id == ShelfCategoryLayout.otherID {
                lines.append("- \(key) (\(label)): Catch-all only when no other category fits.")
            } else {
                let examples = (membersByGroup[group.id] ?? [])
                    .prefix(maxExamplesPerGroup)
                    .map { trimmed($0, limit: 28) }
                    .joined(separator: ", ")
                if !examples.isEmpty, examples.count <= exampleBudget {
                    exampleBudget -= examples.count
                    lines.append("- \(key) (\(label)): e.g. \(examples)")
                } else {
                    lines.append("- \(key) (\(label))")
                }
            }
        }
        return (choices, lines.joined(separator: "\n"), keyToGroupID)
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func isSubdivisibleBatchError(_ error: Error) -> Bool {
        if error is DecodingError { return true }
        if #available(macOS 27.0, *) {
            if error is GeneratedContent.ParsingError { return true }
            if let lmError = error as? LanguageModelError {
                switch lmError {
                case .contextSizeExceeded, .guardrailViolation, .refusal:
                    return true
                case .rateLimited, .unsupportedCapability, .unsupportedTranscriptContent,
                     .unsupportedGenerationGuide, .unsupportedLanguageOrLocale, .timeout:
                    return false
                @unknown default:
                    return false
                }
            }
        }
        if let genError = error as? LanguageModelSession.GenerationError {
            switch genError {
            case .exceededContextWindowSize, .guardrailViolation, .refusal, .decodingFailure:
                return true
            case .assetsUnavailable, .unsupportedGuide, .unsupportedLanguageOrLocale,
                 .rateLimited, .concurrentRequests:
                return false
            @unknown default:
                return false
            }
        }
        return false
    }

    @available(macOS 26.0, *)
    private static func recommendedBatchSize() -> Int {
        if #available(macOS 26.4, *) {
            return SystemLanguageModel.default.contextSize >= 6000 ? 15 : 10
        }
        return 10
    }

    @available(macOS 26.0, *)
    private static func classifyFreshBatchWithFallback(
        batch: [ShelfAppClassificationContext]
    ) async throws -> ([String: ShelfModernCategory?], Int) {
        try Task.checkCancellation()
        do {
            let raw = try await runFreshBatch(batch)
            return (raw, 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard isSubdivisibleBatchError(error) else { throw error }
            if batch.count > 1 {
                let mid = batch.count / 2
                let (left, leftFallbacks) = try await classifyFreshBatchWithFallback(batch: Array(batch[..<mid]))
                let (right, rightFallbacks) = try await classifyFreshBatchWithFallback(batch: Array(batch[mid...]))
                return (left.merging(right) { _, new in new }, leftFallbacks + rightFallbacks)
            }
            return ([batch[0].id: nil], 1)
        }
    }

    @available(macOS 26.0, *)
    private static func runFreshBatch(
        _ batch: [ShelfAppClassificationContext]
    ) async throws -> [String: ShelfModernCategory?] {
        let allowedKeys = ShelfModernCategory.allCases.map(\.rawValue) + [otherKey]
        let decoded = try await runConstrainedClassification(
            batch: batch,
            allowedKeys: allowedKeys,
            instructions: freshInstructions
        )
        var result: [String: ShelfModernCategory?] = [:]
        for (appID, rawKey) in decoded {
            result[appID] = ShelfModernCategory(rawValue: rawKey)
        }
        return result
    }

    @available(macOS 26.0, *)
    private static let freshInstructions: String = {
        let rules = ShelfModernCategory.allCases
            .map { "- \($0.rawValue): \($0.promptScope)" }
            .joined(separator: "\n")
        return """
        Classify each macOS application into exactly one category key below.
        Category keys:
        \(rules)
        - \(otherKey): Only if an app clearly does not fit any category above.

        Rules:
        - Apple's built-in (apple:...) tag is often inaccurate or overly broad (for example, subtitle or media apps tagged developer-tools, browsers tagged productivity, or security tools tagged utilities). Always prioritize what the app actually does based on its name (including Chinese, Japanese, and Korean names), bundle ID, and file/URL hints.
        - Put subtitle editors/makers (e.g. 字幕, ArcTime), media downloaders, and video/audio editors in media.
        - Put dictionaries, flashcards, e-books, and language-listening/learning apps (e.g. 听力, 英语, 词典, 単語) in reading.
        - Put calendar apps (including Google Calendar) in productivity, NOT communication.
        - Put VPNs, firewalls, antivirus, encrypted vaults, 2FA authenticators, and remote desktop apps in security_network.
        - Put third-party virtualization, cleaner, and hardware/display helpers in utilities; reserve system for built-in macOS apps.
        """
    }()

    @available(macOS 26.0, *)
    private static func classifyExistingBatchWithFallback(
        batch: [ShelfAppClassificationContext],
        groupChoices: [String],
        groupDescriptions: String,
        keyToGroupID: [String: String],
        fallbackGroupForApp: (String) -> String
    ) async throws -> ([String: String], Int) {
        try Task.checkCancellation()
        let instructions = """
        Classify each macOS application into the single best matching existing category key below.
        Allowed category keys:
        \(groupDescriptions)

        Use the app's real-world purpose (from its name, bundle ID, Apple category hint, and file/URL hints) and the example apps in each category. Choose \(otherKey) only when no other category fits.
        """
        do {
            let decoded = try await runConstrainedClassification(
                batch: batch,
                allowedKeys: groupChoices,
                instructions: instructions
            )
            var result: [String: String] = [:]
            for (appID, key) in decoded {
                result[appID] = keyToGroupID[key] ?? fallbackGroupForApp(appID)
            }
            return (result, 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard isSubdivisibleBatchError(error) else { throw error }
            if batch.count > 1 {
                let mid = batch.count / 2
                let (left, lf) = try await classifyExistingBatchWithFallback(
                    batch: Array(batch[..<mid]),
                    groupChoices: groupChoices,
                    groupDescriptions: groupDescriptions,
                    keyToGroupID: keyToGroupID,
                    fallbackGroupForApp: fallbackGroupForApp
                )
                let (right, rf) = try await classifyExistingBatchWithFallback(
                    batch: Array(batch[mid...]),
                    groupChoices: groupChoices,
                    groupDescriptions: groupDescriptions,
                    keyToGroupID: keyToGroupID,
                    fallbackGroupForApp: fallbackGroupForApp
                )
                return (left.merging(right) { _, new in new }, lf + rf)
            }
            let appID = batch[0].id
            return ([appID: fallbackGroupForApp(appID)], 1)
        }
    }

    @available(macOS 26.0, *)
    private static func runConstrainedClassification(
        batch: [ShelfAppClassificationContext],
        allowedKeys: [String],
        instructions: String
    ) async throws -> [String: String] {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        let choiceSchema = DynamicGenerationSchema(
            name: "CategoryChoice",
            description: "Allowed category key",
            anyOf: allowedKeys
        )
        var properties: [DynamicGenerationSchema.Property] = []
        var keyToAppID: [String: String] = [:]
        var promptLines: [String] = []
        properties.reserveCapacity(batch.count)
        promptLines.reserveCapacity(batch.count)

        for (index, app) in batch.enumerated() {
            let key = "a\(index)"
            keyToAppID[key] = app.id
            properties.append(.init(
                name: key,
                description: app.name,
                schema: DynamicGenerationSchema(referenceTo: "CategoryChoice"),
                isOptional: false
            ))
            promptLines.append(app.promptLine(key: key))
        }

        let root = DynamicGenerationSchema(
            name: "AppCategoryBatch",
            description: "Category key for each app",
            properties: properties
        )
        let schema = try GenerationSchema(root: root, dependencies: [choiceSchema])
        let session = LanguageModelSession(model: model, instructions: instructions)
        let options = GenerationOptions(samplingMode: .greedy, temperature: 0.0)
        let prompt = "Classify these \(batch.count) macOS apps:\n" + promptLines.joined(separator: "\n")
        let response = try await session.respond(to: prompt, schema: schema, options: options)
        let decoded = try JSONDecoder().decode([String: String].self, from: Data(response.content.jsonString.utf8))
        var mapped: [String: String] = [:]
        mapped.reserveCapacity(batch.count)
        for (key, appID) in keyToAppID {
            if let value = decoded[key] {
                mapped[appID] = value
            }
        }
        return mapped
    }
    #endif
}
