import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class ShelfAIOrganizeController: ObservableObject {
    enum ModeChoice: String, CaseIterable, Identifiable {
        case freshModern
        case existingCategories
        var id: String { rawValue }
    }

    enum Phase {
        case setup
        case running(ShelfAIOrganizeProgress)
        case preview(ShelfAIOrganizeProposal)
    }

    static let changedFilterID = "preview:changed"
    static let allAppsFilterID = "preview:all"

    let model: SettingsPanelModel
    @Published var modeChoice: ModeChoice = .freshModern
    @Published var existingScope: ShelfAIExistingScope = .onlyOther
    @Published var phase: Phase = .setup
    @Published var selectedScope: String? = changedFilterID
    @Published var query = ""
    @Published var renameGroupID: String?
    @Published var renameText = ""
    @Published var applying = false
    @Published var errorMessage: String?
    @Published private(set) var snapshotApps: [ShelfApplication] = []
    @Published private(set) var snapshotRecords: [ShelfCategoryApplication] = []

    private var snapshotRevision: UInt64 = 0
    private var runToken: UInt64 = 0
    private var runTask: Task<Void, Never>?
    private var iconCache: [String: NSImage] = [:]

    init(model: SettingsPanelModel) {
        self.model = model
    }

    var canUseExistingMode: Bool {
        model.customCategories && model.categoryManagerLayout.groups.count > 1
    }

    var otherCountInCurrentLayout: Int {
        let layout = model.categoryManagerLayout
        return model.categoryManagerApplications.filter {
            (layout.assignments[$0.id] ?? ShelfCategoryLayout.otherID) == ShelfCategoryLayout.otherID
        }.count
    }

    var totalAppCount: Int {
        model.categoryManagerApplications.count
    }

    func prepareForOpen() {
        cancelTask()
        phase = .setup
        modeChoice = .freshModern
        existingScope = otherCountInCurrentLayout > 0 ? .onlyOther : .allApps
        selectedScope = Self.changedFilterID
        query = ""
        renameGroupID = nil
        renameText = ""
        applying = false
        errorMessage = nil
        snapshotApps = []
        snapshotRecords = []
        iconCache.removeAll()
    }

    func cancelTask() {
        runToken &+= 1
        runTask?.cancel()
        runTask = nil
    }

    func cancelRunAndResetToSetup() {
        cancelTask()
        phase = .setup
        errorMessage = nil
    }

    func start() {
        guard runTask == nil, !applying else { return }
        let availability = ShelfAIAvailability.current
        guard availability.isAvailable else {
            errorMessage = availability.unavailableReason ?? "Apple Intelligence is unavailable on this Mac."
            return
        }
        guard model.categoryControlsReady else {
            errorMessage = "Wait for the installed application scan to finish."
            return
        }

        let effectiveMode: ShelfAIOrganizeMode
        if modeChoice == .existingCategories, canUseExistingMode {
            if existingScope == .onlyOther, otherCountInCurrentLayout == 0 {
                errorMessage = "Other has no apps to classify. Switch to All apps to reorganize existing categories."
                return
            }
            effectiveMode = .existingCategories(existingScope)
        } else {
            effectiveMode = .freshModern
        }

        let apps = ShelfLibrary.sorted(model.categoryManagerApplications)
        let records = ShelfLibrary.categoryApplications(apps)
        let currentLayout = model.categoryManagerLayout
        let baseRevision = model.controller.shelf.categorySnapshot.revision

        runToken &+= 1
        let token = runToken
        snapshotApps = apps
        snapshotRecords = records
        snapshotRevision = baseRevision
        errorMessage = nil
        renameGroupID = nil
        renameText = ""
        query = ""
        phase = .running(.init(completed: 0, total: max(1, apps.count), phase: "Preparing…"))

        runTask = Task { [weak self] in
            guard let self else { return }
            do {
                let proposal = try await ShelfAICategorizer.organize(
                    mode: effectiveMode,
                    apps: apps,
                    currentLayout: currentLayout
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.runToken == token, case .running = self.phase else { return }
                        self.phase = .running(progress)
                    }
                }
                guard !Task.isCancelled, self.runToken == token else { return }
                self.runTask = nil
                self.selectedScope = proposal.changedCount(for: apps) > 0 ? Self.changedFilterID : Self.allAppsFilterID
                self.phase = .preview(proposal)
            } catch is CancellationError {
                guard self.runToken == token else { return }
                self.runTask = nil
                self.phase = .setup
            } catch {
                guard self.runToken == token else { return }
                self.runTask = nil
                self.errorMessage = error.localizedDescription
                self.phase = .setup
            }
        }
    }

    func moveApp(_ appID: String, to targetGroupID: String) {
        guard case var .preview(proposal) = phase, !applying else { return }
        do {
            try proposal.moveApp(appID, to: targetGroupID, installed: snapshotRecords)
            errorMessage = nil
            phase = .preview(proposal)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginRename(_ group: ShelfCategoryGroup) {
        guard group.id != ShelfCategoryLayout.otherID, !applying else { return }
        selectedScope = group.id
        renameGroupID = group.id
        renameText = group.name
        errorMessage = nil
    }

    func commitRename() {
        guard let groupID = renameGroupID, case var .preview(proposal) = phase, !applying else { return }
        do {
            try proposal.renameGroup(groupID, to: renameText, installed: snapshotRecords)
            renameGroupID = nil
            renameText = ""
            errorMessage = nil
            phase = .preview(proposal)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func apply(completion: @escaping @MainActor () -> Void) {
        guard case let .preview(proposal) = phase, !applying else { return }
        applying = true
        errorMessage = nil
        let newAppsPolicy: ShelfNewApplicationGrouping? = proposal.mode.isFreshModern ? .appleIntelligence : nil
        model.changeCategories(.applyLayout(proposal.layout, expectedRevision: snapshotRevision, newApplications: newAppsPolicy)) { [weak self] success in
            guard let self else { return }
            self.applying = false
            if success {
                completion()
            } else {
                self.errorMessage = self.model.controller.shelf.categoryError ?? "Could not save categories."
            }
        }
    }

    func icon(for app: ShelfApplication) -> NSImage {
        if let cached = iconCache[app.id] { return cached }
        if let shared = model.controller.shelf.cachedCategoryIcon(for: app) {
            iconCache[app.id] = shared
            return shared
        }
        let fallback = NSWorkspace.shared.icon(forFile: app.url.path)
        fallback.size = NSSize(width: 28, height: 28)
        iconCache[app.id] = fallback
        return fallback
    }
}

@MainActor final class ShelfAIOrganizeWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let controller: ShelfAIOrganizeController

    init(model: SettingsPanelModel) {
        controller = ShelfAIOrganizeController(model: model)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "Organize with Apple Intelligence"
        window.identifier = .init("category-ai-organizer")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 640, height: 420)
        window.contentViewController = NSHostingController(
            rootView: ShelfAIOrganizeView(controller: controller, close: { [weak self] in self?.close() })
        )
    }

    func show(parent: NSWindow) {
        controller.prepareForOpen()
        if window.sheetParent == nil {
            parent.beginSheet(window)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard !controller.applying else { return }
        controller.cancelTask()
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }
}

@MainActor private struct ShelfAIOrganizeView: View {
    @ObservedObject var controller: ShelfAIOrganizeController
    let close: () -> Void
    @FocusState private var renameFocused: Bool

    var body: some View {
        Group {
            switch controller.phase {
            case .setup:
                setupView
            case .running(let progress):
                runningView(progress)
            case .preview(let proposal):
                previewView(proposal)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
    }

    private var setupView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Organize with Apple Intelligence")
                            .font(.headline)
                        Text("Runs privately on your Mac. Review and adjust every category before applying.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    modeOptionCard(
                        choice: .freshModern,
                        title: "Fresh modern categories",
                        subtitle: "Rebuild all \(controller.totalAppCount) apps into balanced desktop categories (Browsers, AI, Developer, Security & Network, Utilities, System, and more). Empty and single-app categories are omitted or folded into Other."
                    )

                    if controller.canUseExistingMode {
                        modeOptionCard(
                            choice: .existingCategories,
                            title: "Sort into my existing categories",
                            subtitle: "Keep your current category list and grid positions, and assign apps into matching groups."
                        )

                        if controller.modeChoice == .existingCategories {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Apps to classify")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Picker("Apps to classify", selection: $controller.existingScope) {
                                    Text("Only apps in Other (\(controller.otherCountInCurrentLayout))")
                                        .tag(ShelfAIExistingScope.onlyOther)
                                    Text("All apps (\(controller.totalAppCount))")
                                        .tag(ShelfAIExistingScope.allApps)
                                }
                                .pickerStyle(.radioGroup)
                                .labelsHidden()
                                .disabled(controller.otherCountInCurrentLayout == 0)
                                if controller.otherCountInCurrentLayout == 0 {
                                    Text("Other is currently empty, so all apps will be classified.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, 26)
                            .padding(.top, 2)
                        }
                    }
                }

                if let error = controller.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(20)

            Divider()

            HStack {
                Text("Hidden apps are preserved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Organize") { controller.start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.totalAppCount == 0 || !controller.model.categoryControlsReady)
                    .accessibilityIdentifier("ai-organize-start")
            }
            .padding(14)
        }
    }

    private func modeOptionCard(choice: ShelfAIOrganizeController.ModeChoice, title: String, subtitle: String) -> some View {
        let selected = controller.modeChoice == choice
        return Button {
            controller.modeChoice = choice
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.1), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func runningView(_ progress: ShelfAIOrganizeProgress) -> some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(progress.phase)
                    .font(.headline)
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 320)
                Text("This runs locally on Apple Silicon and will not modify your saved categories until you apply.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            .padding(24)
            Spacer()
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { controller.cancelRunAndResetToSetup() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("ai-organize-cancel-run")
            }
            .padding(14)
        }
    }

    private func previewView(_ proposal: ShelfAIOrganizeProposal) -> some View {
        let apps = controller.snapshotApps
        let members = Dictionary(grouping: apps) { proposal.layout.assignments[$0.id] ?? ShelfCategoryLayout.otherID }
        let changedApps = apps.filter { proposal.didChange($0.id) }
        let isChangedScope = controller.selectedScope == ShelfAIOrganizeController.changedFilterID
        let isAllScope = controller.selectedScope == ShelfAIOrganizeController.allAppsFilterID
        let selectedGroup = proposal.layout.groups.first { $0.id == controller.selectedScope }
        let scopeApps: [ShelfApplication] = isChangedScope ? changedApps : isAllScope ? apps : (selectedGroup.flatMap { members[$0.id] } ?? [])
        let trimmedQuery = controller.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleApps = trimmedQuery.isEmpty ? scopeApps : scopeApps.filter { $0.name.localizedStandardContains(trimmedQuery) }
        let nonEmptyGroupCount = proposal.layout.groups.filter { $0.id != ShelfCategoryLayout.otherID || !(members[$0.id] ?? []).isEmpty }.count

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.accentColor)
                Text("Preview: \(nonEmptyGroupCount) categories · \(changedApps.count) \(changedApps.count == 1 ? "app" : "apps") changed")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Back") {
                    controller.phase = .setup
                    controller.errorMessage = nil
                }
                .disabled(controller.applying)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    List(selection: $controller.selectedScope) {
                        Section("Overview") {
                            HStack {
                                Text("Changed")
                                Spacer()
                                Text("\(changedApps.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.tag(ShelfAIOrganizeController.changedFilterID)
                            HStack {
                                Text("All Apps")
                                Spacer()
                                Text("\(apps.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.tag(ShelfAIOrganizeController.allAppsFilterID)
                        }
                        Section("Categories") {
                            ForEach(proposal.layout.groups) { group in
                                let groupApps = members[group.id] ?? []
                                let movedIn = groupApps.filter { proposal.didChange($0.id) }.count
                                let row = HStack(spacing: 6) {
                                    Text(group.name).lineLimit(1)
                                    Spacer()
                                    if movedIn > 0 {
                                        Text("+\(movedIn)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    Text("\(groupApps.count)")
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .tag(group.id)

                                if group.id != ShelfCategoryLayout.otherID {
                                    row.contextMenu {
                                        Button("Rename…") {
                                            controller.beginRename(group)
                                            renameFocused = true
                                        }
                                    }
                                } else {
                                    row
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)

                    if let group = selectedGroup, group.id != ShelfCategoryLayout.otherID, controller.renameGroupID == nil {
                        HStack {
                            Button("Rename Category…") {
                                controller.beginRename(group)
                                renameFocused = true
                            }
                            .controlSize(.small)
                            .disabled(controller.applying)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                    }

                    if controller.renameGroupID != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Category name", text: $controller.renameText)
                                .textFieldStyle(.roundedBorder)
                                .focused($renameFocused)
                                .onSubmit { controller.commitRename() }
                            HStack {
                                Button("Cancel") {
                                    controller.renameGroupID = nil
                                    controller.errorMessage = nil
                                }
                                .controlSize(.small)
                                Spacer()
                                Button("Save") { controller.commitRename() }
                                    .controlSize(.small)
                                    .disabled(controller.renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                    }
                }
                .frame(minWidth: 210, idealWidth: 240, maxWidth: 280)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(isChangedScope ? "Changed Apps" : isAllScope ? "All Apps" : (selectedGroup?.name ?? "Select a category"))
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Text(visibleApps.count == 1 ? "1 app" : "\(visibleApps.count) apps")
                            .foregroundStyle(.secondary)
                    }

                    TextField("Search apps", text: $controller.query)
                        .textFieldStyle(.roundedBorder)

                    List(visibleApps, id: \.id) { app in
                        let currentGroupID = proposal.layout.assignments[app.id] ?? ShelfCategoryLayout.otherID
                        let currentGroupName = proposal.groupName(for: currentGroupID)
                        let previousName = proposal.previousName(for: app.id)
                        HStack(spacing: 10) {
                            Image(nsImage: controller.icon(for: app))
                                .resizable()
                                .frame(width: 26, height: 26)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name).lineLimit(1)
                                if let previousName {
                                    Text("from \(previousName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Menu {
                                ForEach(proposal.layout.groups.filter { $0.id != currentGroupID }) { target in
                                    Button(target.name) {
                                        controller.moveApp(app.id, to: target.id)
                                    }
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(currentGroupName).lineLimit(1)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                )
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .disabled(controller.applying)
                        }
                        .frame(height: 36)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .overlay {
                        if visibleApps.isEmpty {
                            Text(trimmedQuery.isEmpty ? "No apps in this view" : "No matching apps")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
            .disabled(controller.applying)

            Divider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let error = controller.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if proposal.fallbackCount > 0 {
                        Text("\(proposal.fallbackCount) \(proposal.fallbackCount == 1 ? "app" : "apps") could not be classified and kept a fallback category.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(proposal.mode.isFreshModern
                         ? "Switches to Custom grouping and enables Apple Intelligence for newly installed apps."
                         : "Updates assignments in your existing custom categories.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(controller.applying)
                Button(controller.applying ? "Applying…" : "Apply Categories") {
                    controller.apply(completion: close)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(controller.applying)
                .accessibilityIdentifier("ai-organize-apply")
            }
            .padding(12)
        }
        .onChange(of: controller.selectedScope) { _, scope in
            if controller.renameGroupID != scope {
                controller.renameGroupID = nil
            }
        }
    }
}
