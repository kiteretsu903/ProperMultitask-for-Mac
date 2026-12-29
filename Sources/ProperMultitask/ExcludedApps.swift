import AppKit
import SwiftUI
import TaskbarCore
import UniformTypeIdentifiers

extension Settings {
    /// Bundle IDs survive app updates and location changes; App Panel is unaffected.
    var excludedTaskbarApps: [String] {
        get { defaults.stringArray(forKey: "excludedTaskbarApps") ?? [] }
        set {
            let ids = Set(newValue).sorted()
            guard ids != excludedTaskbarApps else { return }
            defaults.set(ids, forKey: "excludedTaskbarApps")
            changed?()
        }
    }

    var excludedWindowGestureApps: [String] {
        get { defaults.stringArray(forKey: "excludedWindowGestureApps") ?? [] }
        set {
            let ids = Set(newValue).sorted()
            guard ids != excludedWindowGestureApps else { return }
            defaults.set(ids, forKey: "excludedWindowGestureApps")
            changed?()
        }
    }
}

struct ExcludedTaskbarApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?

    init(id: String, name: String? = nil, icon: NSImage? = nil) {
        self.id = id
        self.name = name ?? id
        self.icon = icon
    }

    static func load(_ id: String) -> Self {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return Self(
                id: id,
                name: (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension,
                icon: NSWorkspace.shared.icon(forFile: url.path)
            )
        }
        return Self(id: id)
    }
}

/// SwiftUI may evaluate the list several times per status update. Path and icon
/// lookups belong on a worker, with one active batch and the latest requested IDs.
@MainActor final class ExcludedAppMetadataLoader {
    private let queue = DispatchQueue(label: "app.propermultitask.excluded-app-metadata", qos: .utility)
    private var requested = Set<String>()
    private var loading = false
    private(set) var entries: [String: ExcludedTaskbarApp] = [:]
    var changed: (() -> Void)?

    func request(_ ids: [String]) {
        requested = Set(ids)
        entries = entries.filter { requested.contains($0.key) }
        guard !loading else { return }
        let missing = requested.subtracting(entries.keys).sorted()
        guard !missing.isEmpty else { return }
        loading = true
        queue.async { [weak self] in
            let loaded = missing.map(ExcludedTaskbarApp.load)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for entry in loaded where self.requested.contains(entry.id) {
                    self.entries[entry.id] = entry
                }
                self.loading = false
                self.changed?()
                self.request(Array(self.requested))
            }
        }
    }
}

enum ExclusionErrorScope: Hashable {
    case taskbar
    case shelf
    case windowGesture
    case quitWindowless
}

extension SettingsPanelModel {
    func exclusionError(for scope: ExclusionErrorScope) -> String {
        exclusionErrors[scope] ?? ""
    }

    func setExclusionError(_ message: String, for scope: ExclusionErrorScope) {
        if message.isEmpty {
            exclusionErrors.removeValue(forKey: scope)
        } else {
            exclusionErrors[scope] = message
        }
    }

    func resolvedApps(for ids: [String]) -> [ExcludedTaskbarApp] {
        ids.map { excludedAppMetadata.entries[$0] ?? ExcludedTaskbarApp(id: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func orderedApps(for ids: [String]) -> [ExcludedTaskbarApp] {
        ids.map { excludedAppMetadata.entries[$0] ?? ExcludedTaskbarApp(id: $0) }
    }

    func runningRegularApps(excluding excludedIDs: Set<String>) -> [ExcludedTaskbarApp] {
        let ownBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var result: [ExcludedTaskbarApp] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let id = app.bundleIdentifier, !id.isEmpty,
                  id != ownBundleID,
                  !excludedIDs.contains(id),
                  seen.insert(id).inserted else { continue }
            let name = app.localizedName ?? id
            result.append(ExcludedTaskbarApp(id: id, name: name, icon: app.icon))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func pickApplicationBundleIDs(
        title: String,
        prompt: String,
        scope: ExclusionErrorScope? = nil,
        multiple: Bool = true,
        onPick: @escaping ([String]) -> Void
    ) {
        let picker = NSOpenPanel()
        picker.title = title
        picker.prompt = prompt
        picker.allowedContentTypes = [.applicationBundle]
        picker.allowsMultipleSelection = multiple
        picker.canChooseDirectories = false
        picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK else { return }
            var ids: [String] = []
            var invalid = false
            for url in picker.urls {
                guard url.pathExtension.lowercased() == "app",
                      let id = Bundle(url: url)?.bundleIdentifier,
                      !id.isEmpty else {
                    invalid = true
                    continue
                }
                ids.append(id)
            }
            if let scope {
                self.setExclusionError(invalid ? L10n.tr("Choose an application with a bundle identifier.") : "", for: scope)
            }
            if !ids.isEmpty { onPick(ids) }
        }
        if let window = owner?.window {
            picker.beginSheetModal(for: window, completionHandler: completion)
        } else {
            picker.begin(completionHandler: completion)
        }
    }

    // MARK: Taskbar & Unified Exclusions

    var excludedApps: [ExcludedTaskbarApp] {
        resolvedApps(for: settings.excludedTaskbarApps)
    }

    var hiddenShelfApps: [ExcludedTaskbarApp] {
        resolvedApps(for: Array(controller.shelf.hiddenApplications))
    }

    var unifiedExcludedApps: [ExcludedTaskbarApp] {
        resolvedApps(for: Array(Set(settings.excludedTaskbarApps).union(controller.shelf.hiddenApplications)))
    }

    var unifyExclusions: Binding<Bool> {
        Binding(
            get: { self.settings.unifyExclusions },
            set: { self.setUnifyExclusions($0) }
        )
    }

    func setUnifyExclusions(_ enabled: Bool) {
        settings.unifyExclusions = enabled
        guard enabled else { refresh(); return }
        controller.reconcileUnifiedExclusions()
        refresh()
    }

    func excludeTaskbarAppIDs(_ ids: [String]) {
        controller.excludeAppsFromTaskbar(ids)
        setExclusionError("", for: .taskbar)
        refresh()
    }

    func removeExcludedApp(_ id: String) {
        settings.excludedTaskbarApps.removeAll { $0 == id }
        setExclusionError("", for: .taskbar)
        refresh()
    }

    func chooseExcludedApps() {
        pickApplicationBundleIDs(title: L10n.tr("Exclude apps from the taskbar"), prompt: L10n.tr("Exclude"), scope: .taskbar) { [weak self] ids in
            self?.excludeTaskbarAppIDs(ids)
        }
    }

    func hideShelfAppIDs(_ ids: [String]) {
        let catalogIDs = Set(controller.shelf.categoryApplications.map(\.id))
        let valid = ids.filter { catalogIDs.contains($0) && !controller.shelf.hiddenApplications.contains($0) }
        guard !valid.isEmpty else {
            if !ids.isEmpty {
                setExclusionError(L10n.tr("Selected app was not found in the App Panel list."), for: .shelf)
            }
            return
        }
        setExclusionError("", for: .shelf)
        changeCategories(.visibility(valid, hidden: true))
    }

    func unhideShelfApp(_ id: String) {
        setExclusionError("", for: .shelf)
        guard controller.shelf.hiddenApplications.contains(id) else { return }
        changeCategories(.visibility([id], hidden: false))
    }

    func chooseHiddenShelfApps() {
        pickApplicationBundleIDs(title: L10n.tr("Hide apps from App Panel"), prompt: L10n.tr("Hide"), scope: .shelf) { [weak self] ids in
            self?.hideShelfAppIDs(ids)
        }
    }

    func removeUnifiedExcludedApp(_ id: String) {
        settings.excludedTaskbarApps.removeAll { $0 == id }
        setExclusionError("", for: .taskbar)
        if controller.shelf.hiddenApplications.contains(id) {
            changeCategories(.visibility([id], hidden: false))
        } else {
            refresh()
        }
    }

    func chooseUnifiedExcludedApps() {
        pickApplicationBundleIDs(title: L10n.tr("Exclude apps from Taskbar and App Panel"), prompt: L10n.tr("Exclude"), scope: .taskbar) { [weak self] ids in
            self?.excludeTaskbarAppIDs(ids)
        }
    }

    // MARK: Window Gesture Exclusions

    var excludedWindowGestureApps: [ExcludedTaskbarApp] {
        resolvedApps(for: settings.excludedWindowGestureApps)
    }

    func excludeWindowGestureAppIDs(_ ids: [String]) {
        let valid = ids.filter { !$0.isEmpty }
        guard !valid.isEmpty else { return }
        settings.excludedWindowGestureApps = Array(Set(settings.excludedWindowGestureApps).union(valid))
        setExclusionError("", for: .windowGesture)
        refresh()
    }

    func removeExcludedWindowGestureApp(_ id: String) {
        settings.excludedWindowGestureApps.removeAll { $0 == id }
        setExclusionError("", for: .windowGesture)
        refresh()
    }

    func chooseExcludedWindowGestureApps() {
        pickApplicationBundleIDs(title: L10n.tr("Exclude apps from Window Gestures"), prompt: L10n.tr("Exclude"), scope: .windowGesture) { [weak self] ids in
            self?.excludeWindowGestureAppIDs(ids)
        }
    }

    // MARK: Pinned Taskbar Apps

    var pinnedApps: [ExcludedTaskbarApp] {
        orderedApps(for: settings.pinnedTaskbarApps)
    }

    func addPinnedApps(_ ids: [String]) {
        controller.pinApps(ids)
        refresh()
    }

    func unpinApp(_ id: String) {
        controller.unpinApp(id)
        refresh()
    }

    func movePinnedApp(_ id: String, offset: Int) {
        var pinned = settings.pinnedTaskbarApps
        guard let index = pinned.firstIndex(of: id) else { return }
        let target = index + offset
        guard pinned.indices.contains(target) else { return }
        pinned.swapAt(index, target)
        settings.pinnedTaskbarApps = pinned
        refresh()
    }

    func choosePinnedApps() {
        pickApplicationBundleIDs(title: L10n.tr("Pin apps to the taskbar"), prompt: L10n.tr("Pin")) { [weak self] ids in
            self?.addPinnedApps(ids)
        }
    }

    // MARK: Per-App Display Overrides

    var displayOverrideApps: [(app: ExcludedTaskbarApp, mode: TaskbarAppDisplayOverride)] {
        let overrides = settings.taskbarAppDisplayOverrides
        return resolvedApps(for: Array(overrides.keys)).compactMap { app in
            overrides[app.id].map { (app, $0) }
        }
    }

    func setDisplayOverride(_ mode: TaskbarAppDisplayOverride?, for id: String) {
        controller.setAppDisplayOverride(mode, for: id)
        refresh()
    }

    func chooseDisplayOverrideApps() {
        pickApplicationBundleIDs(title: L10n.tr("Add per-app display override"), prompt: L10n.tr("Add")) { [weak self] ids in
            guard let self else { return }
            for id in ids where self.settings.taskbarAppDisplayOverrides[id] == nil {
                self.controller.setAppDisplayOverride(.alwaysMerge, for: id)
            }
            self.refresh()
        }
    }

    // MARK: Kept on Quit Windowless

    var keptOnQuitWindowlessApps: [ExcludedTaskbarApp] {
        resolvedApps(for: settings.excludedQuitAllApps)
    }

    func addKeptOnQuitWindowlessApps(_ ids: [String], clearError: Bool = true) {
        let trimmed = ids
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let nonFinder = trimmed.filter { !RunningAppsGrouping.isFinderBundleID($0) }
        guard !nonFinder.isEmpty else {
            if trimmed.contains(where: RunningAppsGrouping.isFinderBundleID) {
                setExclusionError(L10n.tr("Finder is never quit by Quit Windowless."), for: .quitWindowless)
            }
            return
        }
        var updated = settings.excludedQuitAllApps
        var seenLower = Set(updated.map { $0.lowercased() })
        for id in nonFinder where seenLower.insert(id.lowercased()).inserted {
            updated.append(id)
        }
        settings.excludedQuitAllApps = updated
        if clearError {
            setExclusionError("", for: .quitWindowless)
        }
        refresh()
    }

    func removeKeptOnQuitWindowlessApp(_ id: String) {
        let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        settings.excludedQuitAllApps.removeAll { $0.lowercased() == lower }
        setExclusionError("", for: .quitWindowless)
        refresh()
    }

    func chooseKeptOnQuitWindowlessApps() {
        pickApplicationBundleIDs(
            title: L10n.tr("Keep apps on Quit Windowless"),
            prompt: L10n.tr("Add"),
            scope: .quitWindowless
        ) { [weak self] ids in
            self?.addKeptOnQuitWindowlessApps(ids, clearError: false)
        }
    }
}

@MainActor private struct AppEntryRow: View {
    let app: ExcludedTaskbarApp
    let actionSymbol: String
    let actionHelp: String
    let accessibilityLabel: String
    let accessibilityID: String
    var muted: Bool = false
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                } else {
                    Image(systemName: "app").frame(width: 22, height: 22)
                }
            }
            .saturation(muted ? 0.5 : 1)
            .opacity(muted ? 0.8 : 1)

            Text(app.name)
                .lineLimit(1)
                .foregroundStyle(muted ? .secondary : .primary)
                .help(app.id)
            Spacer()
            Button(action: action) {
                Image(systemName: actionSymbol)
                    .foregroundStyle(muted ? .secondary : .primary)
            }
            .buttonStyle(.borderless)
            .help(actionHelp)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier(accessibilityID)
        }
        .frame(height: 26)
    }
}

@MainActor private struct QuickAddRunningAppsMenu: View {
    let runningApps: [ExcludedTaskbarApp]
    let buttonTitle: String
    let accessibilityID: String
    let onSelect: (String) -> Void

    var body: some View {
        if !runningApps.isEmpty {
            Menu(buttonTitle) {
                ForEach(runningApps) { app in
                    Button(app.name) { onSelect(app.id) }
                }
            }
            .fixedSize()
            .accessibilityIdentifier(accessibilityID)
        }
    }
}

@MainActor struct PinnedAppsSettings: View {
    @ObservedObject var model: SettingsPanelModel

    var body: some View {
        let pinned = model.pinnedApps
        let quickApps = model.runningRegularApps(excluding: Set(model.settings.pinnedTaskbarApps))
        VStack(alignment: .leading, spacing: 10) {
            if pinned.isEmpty {
                Text(L10n.tr("No pinned apps")).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(pinned.enumerated()), id: \.element.id) { index, app in
                        HStack(spacing: 8) {
                            if let icon = app.icon {
                                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                            } else {
                                Image(systemName: "app").frame(width: 22, height: 22)
                            }
                            Text(app.name).lineLimit(1).help(app.id)
                            Spacer()
                            Button { model.movePinnedApp(app.id, offset: -1) } label: {
                                Image(systemName: "arrow.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                            .help(L10n.tr("Move up"))
                            .accessibilityIdentifier("pin-move-up-" + app.id)

                            Button { model.movePinnedApp(app.id, offset: 1) } label: {
                                Image(systemName: "arrow.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == pinned.count - 1)
                            .help(L10n.tr("Move down"))
                            .accessibilityIdentifier("pin-move-down-" + app.id)

                            Button { model.unpinApp(app.id) } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.fmt("Unpin %@", app.name))
                            .accessibilityLabel(L10n.fmt("Unpin %@", app.name))
                            .accessibilityIdentifier("remove-pinned-" + app.id)
                        }
                        .frame(height: 26)
                    }
                }
                .accessibilityIdentifier("pinned-apps-list")
            }
            HStack(spacing: 8) {
                Button(L10n.tr("Add Apps…")) { model.choosePinnedApps() }
                    .accessibilityIdentifier("add-pinned-apps")
                QuickAddRunningAppsMenu(
                    runningApps: quickApps,
                    buttonTitle: L10n.tr("Pin Running App…"),
                    accessibilityID: "pin-running-app",
                    onSelect: { model.addPinnedApps([$0]) }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor struct PerAppDisplaySettings: View {
    @ObservedObject var model: SettingsPanelModel

    var body: some View {
        let overrides = model.displayOverrideApps
        let quickApps = model.runningRegularApps(excluding: Set(model.settings.taskbarAppDisplayOverrides.keys))
        VStack(alignment: .leading, spacing: 10) {
            if overrides.isEmpty {
                Text(L10n.tr("No per-app overrides")).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(overrides, id: \.app.id) { entry in
                        HStack(spacing: 8) {
                            if let icon = entry.app.icon {
                                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                            } else {
                                Image(systemName: "app").frame(width: 22, height: 22)
                            }
                            Text(entry.app.name).lineLimit(1).help(entry.app.id)
                            Spacer()
                            Picker(
                                L10n.tr("Style"),
                                selection: Binding(
                                    get: { entry.mode },
                                    set: { model.setDisplayOverride($0, for: entry.app.id) }
                                )
                            ) {
                                ForEach(TaskbarAppDisplayOverride.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                            .accessibilityIdentifier("override-mode-" + entry.app.id)

                            Button { model.setDisplayOverride(nil, for: entry.app.id) } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.fmt("Use global display style for %@", entry.app.name))
                            .accessibilityIdentifier("remove-override-" + entry.app.id)
                        }
                        .frame(height: 26)
                    }
                }
                .accessibilityIdentifier("per-app-override-list")
            }
            HStack(spacing: 8) {
                Button(L10n.tr("Add App…")) { model.chooseDisplayOverrideApps() }
                    .accessibilityIdentifier("add-override-app")
                QuickAddRunningAppsMenu(
                    runningApps: quickApps,
                    buttonTitle: L10n.tr("Add Running App…"),
                    accessibilityID: "override-running-app",
                    onSelect: { model.setDisplayOverride(.alwaysMerge, for: $0) }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor struct KeptOnQuitWindowlessSettings: View {
    @ObservedObject var model: SettingsPanelModel

    var body: some View {
        let kept = model.keptOnQuitWindowlessApps
        let excludedLower = Set(model.settings.excludedQuitAllApps.map { $0.lowercased() })
        let quickApps = model.runningRegularApps(excluding: Set(model.settings.excludedQuitAllApps))
            .filter { !RunningAppsGrouping.isFinderBundleID($0.id) && !excludedLower.contains($0.id.lowercased()) }
        let error = model.exclusionError(for: .quitWindowless)

        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("These apps stay running when you use Quit Windowless."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if kept.isEmpty {
                Text(L10n.tr("No apps kept on Quit Windowless"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("kept-quit-windowless-empty")
            } else {
                VStack(spacing: 6) {
                    ForEach(kept) { app in
                        AppEntryRow(
                            app: app,
                            actionSymbol: "minus.circle",
                            actionHelp: L10n.fmt("Remove %@ from Kept on Quit Windowless", app.name),
                            accessibilityLabel: L10n.fmt("Remove %@ from kept on quit windowless", app.name),
                            accessibilityID: "remove-kept-quit-windowless-" + app.id
                        ) {
                            model.removeKeptOnQuitWindowlessApp(app.id)
                        }
                    }
                }
                .accessibilityIdentifier("kept-quit-windowless-list")
            }

            HStack(spacing: 8) {
                Button(L10n.tr("Add App…")) { model.chooseKeptOnQuitWindowlessApps() }
                    .accessibilityIdentifier("add-kept-quit-windowless-app")
                QuickAddRunningAppsMenu(
                    runningApps: quickApps,
                    buttonTitle: L10n.tr("Add Running App…"),
                    accessibilityID: "add-running-kept-quit-windowless-app",
                    onSelect: { model.addKeptOnQuitWindowlessApps([$0]) }
                )
            }

            if !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("kept-quit-windowless-error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.refresh() }
    }
}

@MainActor struct ExclusionsTabSections: View {
    @ObservedObject var model: SettingsPanelModel

    private var bothModulesEnabled: Bool {
        model.settings.taskbarEnabled && model.settings.appPanelEnabled
    }

    var body: some View {
        Group {
            Section {
                Toggle(L10n.tr("Use one list for Taskbar and App Panel"), isOn: model.unifyExclusions)
                    .toggleStyle(.switch)
                    .disabled(!bothModulesEnabled)
                    .accessibilityIdentifier("exclusions-unify-toggle")
                Text(
                    !bothModulesEnabled
                        ? L10n.tr("Available when both Taskbar and App Panel are enabled.")
                        : (model.settings.unifyExclusions
                            ? L10n.tr("Excluded apps are hidden from both the Taskbar and the App Panel.")
                            : L10n.tr("Manage Taskbar exclusions and App Panel hidden apps separately."))
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if bothModulesEnabled && model.settings.unifyExclusions {
                unifiedSection
            } else {
                taskbarSection
                appPanelSection
            }
        }
        .onAppear { model.refresh() }
    }

    private var unifiedSection: some View {
        let excluded = model.unifiedExcludedApps
        let excludedIDs = Set(excluded.map(\.id))
        let running = model.runningRegularApps(excluding: excludedIDs)
        return Section(L10n.tr("Excluded from Taskbar & App Panel")) {
            if excluded.isEmpty {
                Text(L10n.tr("No excluded apps")).foregroundStyle(.secondary)
            } else {
                ForEach(excluded) { app in
                    AppEntryRow(
                        app: app,
                        actionSymbol: "minus.circle",
                        actionHelp: L10n.fmt("Show %@ in Taskbar and App Panel", app.name),
                        accessibilityLabel: L10n.fmt("Remove %@ from unified exclusions", app.name),
                        accessibilityID: "remove-unified-excluded-" + app.id
                    ) {
                        model.removeUnifiedExcludedApp(app.id)
                    }
                }
            }

            Button(L10n.tr("Add Apps…")) { model.chooseUnifiedExcludedApps() }
                .accessibilityIdentifier("add-unified-excluded-apps")

            runningAppsSubsection(running: running, accessibilityPrefix: "quick-exclude-unified-") { id in
                model.excludeTaskbarAppIDs([id])
            }

            let error = model.exclusionError(for: .taskbar)
            if !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var taskbarSection: some View {
        let excluded = model.excludedApps
        let excludedIDs = Set(model.settings.excludedTaskbarApps)
        let running = model.runningRegularApps(excluding: excludedIDs)
        let enabled = model.settings.taskbarEnabled
        return Section(L10n.tr("Taskbar Exclusions")) {
            if !enabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("Taskbar is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable Taskbar")) {
                        model.settings.taskbarEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("exclusions-enable-taskbar")
                }
            }
            Group {
                if excluded.isEmpty {
                    Text(L10n.tr("No apps excluded from the taskbar")).foregroundStyle(.secondary)
                } else {
                    ForEach(excluded) { app in
                        AppEntryRow(
                            app: app,
                            actionSymbol: "minus.circle",
                            actionHelp: L10n.fmt("Show %@ in the taskbar", app.name),
                            accessibilityLabel: L10n.fmt("Remove %@ from excluded apps", app.name),
                            accessibilityID: "remove-excluded-" + app.id
                        ) {
                            model.removeExcludedApp(app.id)
                        }
                    }
                }

                Button(L10n.tr("Add Apps…")) { model.chooseExcludedApps() }
                    .accessibilityIdentifier("add-excluded-apps")

                runningAppsSubsection(running: running, accessibilityPrefix: "quick-exclude-taskbar-") { id in
                    model.excludeTaskbarAppIDs([id])
                }

                let error = model.exclusionError(for: .taskbar)
                if !error.isEmpty {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!enabled)
        }
    }

    private var appPanelSection: some View {
        let hidden = model.hiddenShelfApps
        let hiddenIDs = model.controller.shelf.hiddenApplications
        let catalogIDs = Set(model.controller.shelf.categoryApplications.map(\.id))
        let running = model.runningRegularApps(excluding: hiddenIDs).filter { catalogIDs.contains($0.id) }
        let enabled = model.settings.appPanelEnabled
        return Section(L10n.tr("App Panel Hidden Apps")) {
            if !enabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("App Panel is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable App Panel")) {
                        model.settings.appPanelEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("exclusions-enable-app-panel")
                }
            }
            Group {
                if hidden.isEmpty {
                    Text(L10n.tr("No hidden apps in App Panel")).foregroundStyle(.secondary)
                } else {
                    ForEach(hidden) { app in
                        AppEntryRow(
                            app: app,
                            actionSymbol: "minus.circle",
                            actionHelp: L10n.fmt("Show %@ in the App Panel", app.name),
                            accessibilityLabel: L10n.fmt("Unhide %@ in the App Panel", app.name),
                            accessibilityID: "remove-shelf-hidden-" + app.id
                        ) {
                            model.unhideShelfApp(app.id)
                        }
                        .disabled(!model.categoryControlsReady)
                    }
                }

                Button(L10n.tr("Add Apps…")) { model.chooseHiddenShelfApps() }
                    .disabled(!model.categoryControlsReady)
                    .accessibilityIdentifier("add-shelf-hidden-apps")

                runningAppsSubsection(running: running, accessibilityPrefix: "quick-hide-shelf-") { id in
                    model.hideShelfAppIDs([id])
                }
                .disabled(!model.categoryControlsReady)

                if enabled {
                    let shelfError = model.exclusionError(for: .shelf)
                    if !shelfError.isEmpty {
                        Text(shelfError).font(.caption).foregroundStyle(.secondary)
                    } else if let status = model.categoryStatus {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!enabled)
        }
    }

    fileprivate static func runningAppsList(
        running: [ExcludedTaskbarApp],
        accessibilityPrefix: String,
        onExclude: @escaping (String) -> Void
    ) -> some View {
        Group {
            if !running.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Running Apps"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(running) { app in
                        AppEntryRow(
                            app: app,
                            actionSymbol: "plus.circle",
                            actionHelp: L10n.fmt("Exclude %@", app.name),
                            accessibilityLabel: L10n.fmt("Exclude %@", app.name),
                            accessibilityID: accessibilityPrefix + app.id,
                            muted: true
                        ) {
                            onExclude(app.id)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func runningAppsSubsection(
        running: [ExcludedTaskbarApp],
        accessibilityPrefix: String,
        onExclude: @escaping (String) -> Void
    ) -> some View {
        Self.runningAppsList(running: running, accessibilityPrefix: accessibilityPrefix, onExclude: onExclude)
    }
}

@MainActor struct WindowGestureExclusionsSection: View {
    @ObservedObject var model: SettingsPanelModel

    var body: some View {
        let excluded = model.excludedWindowGestureApps
        let excludedIDs = Set(model.settings.excludedWindowGestureApps)
        let running = model.runningRegularApps(excluding: excludedIDs)
        let title = excluded.isEmpty ? L10n.tr("Excluded apps") : L10n.fmt("Excluded apps (%lld)", excluded.count)
        return Section {
            SettingsDisclosure(title: title, symbol: "hand.raised.slash", autoExpand: !excluded.isEmpty) {
                Text(L10n.tr("Swipes over windows from these apps will not trigger window snapping or minimizing."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if excluded.isEmpty {
                    Text(L10n.tr("No apps excluded from window gestures")).foregroundStyle(.secondary)
                } else {
                    ForEach(excluded) { app in
                        AppEntryRow(
                            app: app,
                            actionSymbol: "minus.circle",
                            actionHelp: L10n.fmt("Allow window gestures for %@", app.name),
                            accessibilityLabel: L10n.fmt("Remove %@ from window gesture exclusions", app.name),
                            accessibilityID: "remove-window-gesture-excluded-" + app.id
                        ) {
                            model.removeExcludedWindowGestureApp(app.id)
                        }
                    }
                }

                Button(L10n.tr("Add Apps…")) { model.chooseExcludedWindowGestureApps() }
                    .accessibilityIdentifier("add-window-gesture-excluded-apps")

                let error = model.exclusionError(for: .windowGesture)
                if !error.isEmpty {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("window-gesture-excluded-error")
                }

                ExclusionsTabSections.runningAppsList(
                    running: running,
                    accessibilityPrefix: "quick-exclude-window-gesture-"
                ) { id in
                    model.excludeWindowGestureAppIDs([id])
                }
            }
        }
        .onAppear { model.refresh() }
    }
}
