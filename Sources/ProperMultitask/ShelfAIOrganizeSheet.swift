import AppKit
import SwiftUI
import TaskbarCore

enum ShelfAIArtwork {
    static var symbolName: String {
        NSImage(systemSymbolName: "apple.intelligence", accessibilityDescription: nil) != nil
            ? "apple.intelligence"
            : "sparkles"
    }

    static var gradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.23, green: 0.51, blue: 0.98),
                Color(red: 0.68, green: 0.34, blue: 0.96),
                Color(red: 0.94, green: 0.31, blue: 0.58),
                Color(red: 0.98, green: 0.56, blue: 0.24),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var softFill: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.23, green: 0.51, blue: 0.98).opacity(0.09),
                Color(red: 0.68, green: 0.34, blue: 0.96).opacity(0.08),
                Color(red: 0.94, green: 0.31, blue: 0.58).opacity(0.07),
                Color(red: 0.98, green: 0.56, blue: 0.24).opacity(0.07),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var softBorder: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.23, green: 0.51, blue: 0.98).opacity(0.32),
                Color(red: 0.68, green: 0.34, blue: 0.96).opacity(0.28),
                Color(red: 0.94, green: 0.31, blue: 0.58).opacity(0.26),
                Color(red: 0.98, green: 0.56, blue: 0.24).opacity(0.24),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

@MainActor struct ShelfAIHeroBanner: View {
    let availability: ShelfAIAvailability
    let appCount: Int
    let ready: Bool
    let organize: () -> Void
    let dismiss: () -> Void
    @State private var hoveringDismiss = false

    private var subtitleText: String {
        if let reason = availability.unavailableReason {
            return reason
        }
        if appCount > 0 {
            return L10n.fmt("Automatically sort your %lld apps into clean, modern categories on your Mac.", appCount)
        }
        return L10n.tr("Automatically sort your apps into clean, modern categories on your Mac.")
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ShelfAIArtwork.softFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(ShelfAIArtwork.softBorder, lineWidth: 0.75)
                        )
                    Image(systemName: ShelfAIArtwork.symbolName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(ShelfAIArtwork.gradient)
                }
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("Organize Apps with Apple Intelligence"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitleText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.trailing, 8)

                Spacer(minLength: 4)

                Button(L10n.tr("Organize…"), action: organize)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!ready || !availability.isAvailable)
                    .padding(.trailing, 18)
                    .accessibilityIdentifier("category-ai-hero-organize")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ShelfAIArtwork.softFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ShelfAIArtwork.softBorder, lineWidth: 0.75)
            )

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hoveringDismiss ? .primary : .secondary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle().fill(Color.primary.opacity(hoveringDismiss ? 0.08 : 0))
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .contentShape(.focusEffect, Circle())
            .onHover { hoveringDismiss = $0 }
            .padding(6)
            .help(L10n.tr("Dismiss"))
            .accessibilityLabel(L10n.tr("Dismiss Apple Intelligence banner"))
            .accessibilityIdentifier("category-ai-hero-dismiss")
        }
    }
}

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

    let model: SettingsPanelModel
    @Published var modeChoice: ModeChoice = .freshModern
    @Published var existingScope: ShelfAIExistingScope = .onlyOther
    @Published var phase: Phase = .setup
    @Published var openedCategoryID: String?
    @Published var query = ""
    @Published var renamingGroupID: String?
    @Published var renameText = ""
    @Published var applying = false
    @Published var errorMessage: String?
    @Published private(set) var snapshotApps: [ShelfApplication] = []
    @Published private(set) var snapshotRecords: [ShelfCategoryApplication] = []

    var onPhaseSizeChange: ((NSSize) -> Void)?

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
        modeChoice = .freshModern
        existingScope = otherCountInCurrentLayout > 0 ? .onlyOther : .allApps
        openedCategoryID = nil
        query = ""
        renamingGroupID = nil
        renameText = ""
        applying = false
        errorMessage = nil
        snapshotApps = []
        snapshotRecords = []
        iconCache.removeAll()
        phase = .setup
    }

    func targetWindowSize(for phase: Phase) -> NSSize {
        switch phase {
        case .setup:
            return NSSize(width: 470, height: canUseExistingMode ? 310 : 230)
        case .running:
            return NSSize(width: 420, height: 220)
        case .preview:
            return NSSize(width: 700, height: 520)
        }
    }

    private func setPhase(_ next: Phase) {
        phase = next
        onPhaseSizeChange?(targetWindowSize(for: next))
    }

    func cancelTask() {
        runToken &+= 1
        runTask?.cancel()
        runTask = nil
    }

    func cancelRunAndReset(closeIfSingleMode: () -> Void) {
        cancelTask()
        errorMessage = nil
        if canUseExistingMode {
            setPhase(.setup)
        } else {
            closeIfSingleMode()
        }
    }

    func start() {
        guard runTask == nil, !applying else { return }
        let availability = ShelfAIAvailability.current
        guard availability.isAvailable else {
            errorMessage = availability.unavailableReason ?? L10n.tr("Apple Intelligence is unavailable on this Mac.")
            return
        }
        guard model.categoryControlsReady else {
            errorMessage = L10n.tr("Wait for the installed application scan to finish.")
            return
        }

        let effectiveMode: ShelfAIOrganizeMode
        if modeChoice == .existingCategories, canUseExistingMode {
            if existingScope == .onlyOther, otherCountInCurrentLayout == 0 {
                errorMessage = L10n.tr("Other has no apps to sort. Switch to All apps instead.")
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
        openedCategoryID = nil
        renamingGroupID = nil
        renameText = ""
        query = ""
        setPhase(.running(.init(completed: 0, total: max(1, apps.count), phase: L10n.tr("Preparing…"))))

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
                self.openedCategoryID = nil
                self.setPhase(.preview(proposal))
            } catch is CancellationError {
                guard self.runToken == token else { return }
                self.runTask = nil
                self.setPhase(.setup)
            } catch {
                guard self.runToken == token else { return }
                self.runTask = nil
                self.errorMessage = error.localizedDescription
                self.setPhase(.setup)
            }
        }
    }

    func openCategory(_ id: String) {
        openedCategoryID = id
        query = ""
        renamingGroupID = nil
        renameText = ""
        errorMessage = nil
    }

    func closeCategory() {
        openedCategoryID = nil
        query = ""
        renamingGroupID = nil
        renameText = ""
        errorMessage = nil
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
        renamingGroupID = group.id
        renameText = group.name
        errorMessage = nil
    }

    func commitRename() {
        guard let groupID = renamingGroupID, case var .preview(proposal) = phase, !applying else { return }
        do {
            try proposal.renameGroup(groupID, to: renameText, installed: snapshotRecords)
            renamingGroupID = nil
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
                self.errorMessage = self.model.controller.shelf.categoryError ?? L10n.tr("Could not save categories.")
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
        fallback.size = NSSize(width: 32, height: 32)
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
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 310),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = L10n.tr("Apple Intelligence")
        window.identifier = .init("category-ai-organizer")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 420, height: 220)
        let hosting = NSHostingController(
            rootView: ShelfAIOrganizeView(controller: controller, close: { [weak self] in self?.close() })
        )
        hosting.sizingOptions = []
        window.contentViewController = hosting
        controller.onPhaseSizeChange = { [weak self] target in
            self?.resize(to: target, animate: true)
        }
    }

    func show(parent: NSWindow) {
        controller.prepareForOpen()
        let shouldAutoStart = !controller.canUseExistingMode && controller.totalAppCount > 0
        if shouldAutoStart {
            controller.start()
        }
        resize(to: controller.targetWindowSize(for: controller.phase), animate: false)
        if window.sheetParent == nil {
            parent.beginSheet(window)
            window.makeFirstResponder(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func resize(to contentSize: NSSize, animate: Bool) {
        let minWidth = min(contentSize.width, 420)
        let minHeight = min(contentSize.height, 220)
        window.contentMinSize = NSSize(width: minWidth, height: minHeight)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        let current = window.frame
        frame.origin.x = current.midX - frame.width / 2
        frame.origin.y = current.maxY - frame.height
        window.setFrame(frame, display: true, animate: animate && window.isVisible)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var setupView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: ShelfAIArtwork.symbolName)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(ShelfAIArtwork.gradient)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Organize with Apple Intelligence"))
                            .font(.system(size: 15, weight: .semibold))
                        Text(L10n.tr("Runs privately on your Mac."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(spacing: 8) {
                    setupChoiceRow(
                        choice: .freshModern,
                        title: L10n.tr("New categories"),
                        subtitle: L10n.fmt("Create a fresh set of categories for all %lld apps.", controller.totalAppCount)
                    )

                    if controller.canUseExistingMode {
                        setupChoiceRow(
                            choice: .existingCategories,
                            title: L10n.tr("Keep my categories"),
                            subtitle: L10n.tr("Sort apps into your current custom groups.")
                        )

                        if controller.modeChoice == .existingCategories {
                            HStack(spacing: 10) {
                                Picker(L10n.tr("Scope"), selection: $controller.existingScope) {
                                    Text(L10n.fmt("Other only (%lld)", controller.otherCountInCurrentLayout))
                                        .tag(ShelfAIExistingScope.onlyOther)
                                    Text(L10n.fmt("All apps (%lld)", controller.totalAppCount))
                                        .tag(ShelfAIExistingScope.allApps)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .fixedSize()
                                Spacer(minLength: 0)
                            }
                            .padding(.leading, 32)
                            .padding(.top, 2)
                        }
                    }
                }

                if let error = controller.errorMessage {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(22)

            Divider()

            HStack {
                Spacer()
                Button(L10n.tr("Cancel"), action: close)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Organize")) { controller.start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.totalAppCount == 0 || !controller.model.categoryControlsReady)
                    .accessibilityIdentifier("ai-organize-start")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func setupChoiceRow(choice: ShelfAIOrganizeController.ModeChoice, title: String, subtitle: String) -> some View {
        let selected = controller.modeChoice == choice
        return Button {
            controller.modeChoice = choice
            controller.errorMessage = nil
        } label: {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.6))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func runningView(_ progress: ShelfAIOrganizeProgress) -> some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: ShelfAIArtwork.symbolName)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(ShelfAIArtwork.gradient)
                Text(L10n.tr("Organizing your apps…"))
                    .font(.system(size: 15, weight: .semibold))
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 260)
                Text(progress.completed > 0 ? L10n.fmt("%lld of %lld apps", progress.completed, progress.total) : progress.phase)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            Spacer()
            Divider()
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) {
                    controller.cancelRunAndReset(closeIfSingleMode: close)
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("ai-organize-cancel-run")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func previewView(_ proposal: ShelfAIOrganizeProposal) -> some View {
        let apps = controller.snapshotApps
        let members = Dictionary(grouping: apps) { proposal.layout.assignments[$0.id] ?? ShelfCategoryLayout.otherID }
        let visibleGroups = proposal.layout.groups.filter { group in
            group.id != ShelfCategoryLayout.otherID || !(members[group.id] ?? []).isEmpty
        }

        return VStack(spacing: 0) {
            if let openID = controller.openedCategoryID,
               let group = proposal.layout.groups.first(where: { $0.id == openID }) {
                categoryDetailView(group: group, apps: members[group.id] ?? [], proposal: proposal)
            } else {
                categoryGridOverview(groups: visibleGroups, members: members, totalApps: apps.count, proposal: proposal)
            }

            Divider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let error = controller.errorMessage {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if proposal.fallbackCount > 0 {
                        Text(proposal.fallbackCount == 1
                             ? L10n.tr("1 app kept a fallback category.")
                             : L10n.fmt("%lld apps kept a fallback category.", proposal.fallbackCount))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Text(proposal.mode.isFreshModern
                         ? L10n.tr("Applies as Custom categories and sorts new apps with Apple Intelligence.")
                         : L10n.tr("Updates assignments in your existing custom categories."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("Cancel"), action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(controller.applying)
                Button(controller.applying ? L10n.tr("Applying…") : L10n.tr("Apply")) {
                    controller.apply(completion: close)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(controller.applying)
                .accessibilityIdentifier("ai-organize-apply")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func categoryGridOverview(
        groups: [ShelfCategoryGroup],
        members: [String: [ShelfApplication]],
        totalApps: Int,
        proposal: ShelfAIOrganizeProposal
    ) -> some View {
        let columns = [GridItem(.adaptive(minimum: 195, maximum: 230), spacing: 12)]

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: ShelfAIArtwork.symbolName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ShelfAIArtwork.gradient)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.fmt("%lld Categories", groups.count))
                        .font(.system(size: 15, weight: .semibold))
                    Text(L10n.fmt("%lld apps · Click any category to review or adjust", totalApps))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if controller.canUseExistingMode {
                    Button(L10n.tr("Options")) {
                        controller.closeCategory()
                        controller.phase = .setup
                        controller.onPhaseSizeChange?(controller.targetWindowSize(for: .setup))
                    }
                    .controlSize(.small)
                    .disabled(controller.applying)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(groups) { group in
                        ShelfAIPreviewCategoryCard(
                            group: group,
                            apps: members[group.id] ?? [],
                            iconForApp: { controller.icon(for: $0) },
                            open: { controller.openCategory(group.id) },
                            rename: group.id == ShelfCategoryLayout.otherID ? nil : {
                                controller.openCategory(group.id)
                                controller.beginRename(group)
                                renameFocused = true
                            }
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(controller.applying)
        }
    }

    private func categoryDetailView(
        group: ShelfCategoryGroup,
        apps: [ShelfApplication],
        proposal: ShelfAIOrganizeProposal
    ) -> some View {
        let trimmed = controller.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleApps = trimmed.isEmpty ? apps : apps.filter { $0.name.localizedStandardContains(trimmed) }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    controller.closeCategory()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.tr("Categories"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }
                .buttonStyle(.plain)
                .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 6, style: .continuous))

                if controller.renamingGroupID == group.id {
                    TextField(L10n.tr("Category name"), text: $controller.renameText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 210)
                        .focused($renameFocused)
                        .onSubmit { controller.commitRename() }
                    Button(L10n.tr("Save")) { controller.commitRename() }
                        .controlSize(.small)
                        .disabled(controller.renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(L10n.tr("Cancel")) {
                        controller.renamingGroupID = nil
                        controller.errorMessage = nil
                    }
                    .controlSize(.small)
                } else {
                    Text(group.displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    if group.id != ShelfCategoryLayout.otherID {
                        Button {
                            controller.beginRename(group)
                            renameFocused = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contentShape(.focusEffect, Circle())
                        .help(L10n.tr("Rename category"))
                        .disabled(controller.applying)
                    }
                }

                Spacer()

                Text(apps.count == 1 ? L10n.tr("1 app") : L10n.fmt("%lld apps", apps.count))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            if apps.count > 10 {
                TextField(L10n.tr("Filter apps"), text: $controller.query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visibleApps, id: \.id) { app in
                        ShelfAIPreviewAppRow(
                            app: app,
                            icon: controller.icon(for: app),
                            currentGroupID: group.id,
                            targets: proposal.layout.groups.filter { $0.id != group.id },
                            disabled: controller.applying,
                            moveTo: { targetID in controller.moveApp(app.id, to: targetID) }
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if visibleApps.isEmpty {
                    Text(trimmed.isEmpty ? L10n.tr("No apps in this category") : L10n.tr("No matching apps"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

@MainActor private struct ShelfAIPreviewCategoryCard: View {
    let group: ShelfCategoryGroup
    let apps: [ShelfApplication]
    let iconForApp: (ShelfApplication) -> NSImage
    let open: () -> Void
    let rename: (() -> Void)?
    @State private var hovered = false

    private var displayedApps: [ShelfApplication] {
        apps.count > 6 ? Array(apps.prefix(5)) : apps
    }

    private var overflowCount: Int {
        max(0, apps.count - 5)
    }

    var body: some View {
        let card = Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(group.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(apps.count)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                let iconColumns = Array(repeating: GridItem(.fixed(32), spacing: 8), count: 3)
                LazyVGrid(columns: iconColumns, alignment: .leading, spacing: 8) {
                    ForEach(displayedApps, id: \.id) { app in
                        Image(nsImage: iconForApp(app))
                            .resizable()
                            .frame(width: 32, height: 32)
                            .accessibilityHidden(true)
                    }
                    if apps.count > 6 {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                            Text("+\(overflowCount)")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 32, height: 32)
                    }
                }
                .frame(minHeight: 72, alignment: .topLeading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.065 : 0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.primary.opacity(hovered ? 0.14 : 0.07), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { hovered = $0 }

        if let rename {
            card.contextMenu {
                Button(L10n.tr("Rename…"), action: rename)
            }
        } else {
            card
        }
    }
}

@MainActor private struct ShelfAIPreviewAppRow: View {
    let app: ShelfApplication
    let icon: NSImage
    let currentGroupID: String
    let targets: [ShelfCategoryGroup]
    let disabled: Bool
    let moveTo: (String) -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text(app.name)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                ForEach(targets) { target in
                    Button(target.displayName) { moveTo(target.id) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.tr("Move"))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(!disabled)
            .disabled(disabled)
            .accessibilityLabel(L10n.fmt("Move %@ to another category", app.name))
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.045 : 0))
        )
        .onHover { hovered = $0 }
    }
}
