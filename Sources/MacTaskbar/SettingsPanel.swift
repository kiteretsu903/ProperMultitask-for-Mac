import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

struct ShelfCategoryManagerData {
    let applications: [ShelfApplication]
    let layout: ShelfCategoryLayout
    let members: [String: [ShelfApplication]]
    let names: [String: String]
    let hiddenApplications: Set<String>

    init(applications: [ShelfApplication], layout: ShelfCategoryLayout, hiddenApplications: Set<String>) {
        self.applications = applications
        self.layout = layout
        self.hiddenApplications = hiddenApplications
        let grouped = Dictionary(grouping: applications) { layout.assignments[$0.id] ?? ShelfCategoryLayout.otherID }
        let byID = Dictionary(uniqueKeysWithValues: applications.map { ($0.id, $0) })
        members = grouped.mapValues { values in
            let group = layout.assignments[values[0].id] ?? ShelfCategoryLayout.otherID
            return layout.orderedApplications(values.map(\.id), in: group).compactMap { byID[$0] }
        }
        names = Dictionary(uniqueKeysWithValues: layout.groups.map { ($0.id, $0.name) })
    }

    func groupName(for app: String) -> String? { layout.assignments[app].flatMap { names[$0] } }
}

/// Bind the native forms to the existing settings and action paths. No second
/// preference store, and no per-refresh invalidation when nothing changed.
@MainActor final class SettingsPanelModel: ObservableObject {
    let settings: Settings
    unowned let controller: TaskbarController
    weak var owner: SettingsWindow?
    @Published private(set) var revision = 0
    @Published var exclusionErrors: [ExclusionErrorScope: String] = [:]
    let excludedAppMetadata = ExcludedAppMetadataLoader()
    private var fingerprint = ""

    init(settings: Settings, controller: TaskbarController) {
        self.settings = settings
        self.controller = controller
        excludedAppMetadata.changed = { [weak self] in self?.objectWillChange.send() }
    }

    func binding<Value>(_ key: ReferenceWritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: key] }, set: { self.settings[keyPath: key] = $0 })
    }

    var groupItemsByApp: Binding<Bool> {
        Binding(get: { self.settings.groupItemsByApp }, set: { self.controller.setGroupItemsByApp($0) })
    }

    var overlay: Binding<Double> {
        Binding(get: { self.settings.backgroundOpacity * 100 }, set: { self.settings.backgroundOpacity = $0 / 100 })
    }

    var selectionStrength: Binding<Double> {
        Binding(get: { self.settings.selectionStrength * 100 }, set: { self.settings.selectionStrength = $0 / 100 })
    }

    var selectionColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: SelectionTint.color(hex: self.settings.selectionCustomColor) ?? .controlAccentColor) },
            set: { self.settings.selectionCustomColor = SelectionTint.hex(NSColor($0)) }
        )
    }

    var revealDelay: Binding<Double> {
        Binding(get: { self.settings.fullscreenRevealDelay * 1000 }, set: { self.settings.fullscreenRevealDelay = $0 / 1000 })
    }

    var fullPreviewDelay: Binding<Double> {
        Binding(get: { self.settings.previewFullDelay / 1000 }, set: { self.settings.previewFullDelay = $0 * 1000 })
    }

    var previewCacheUsage: String {
        guard settings.previewCacheBudget != .off else { return "Off" }
        return String(format: "%.1f MB of %d MB", Double(controller.snapshots.cachedBytes) / 1048576, settings.previewCacheBudget.rawValue)
    }

    func clearPreviewCache() {
        controller.snapshots.clearCachedImages()
        refresh()
    }

    func grid(_ key: WritableKeyPath<ShelfConfiguration, Int>) -> Binding<Double> {
        Binding(
            get: { Double(self.settings.shelfConfiguration[keyPath: key]) },
            set: { value in
                var config = self.settings.shelfConfiguration
                config[keyPath: key] = Int(value.rounded())
                self.settings.shelfConfiguration = config
            }
        )
    }

    func dimension(_ key: WritableKeyPath<ShelfConfiguration, Double>) -> Binding<Double> {
        Binding(
            get: { self.settings.shelfConfiguration[keyPath: key] },
            set: { value in
                var config = self.settings.shelfConfiguration
                config[keyPath: key] = value
                self.settings.shelfConfiguration = config
            }
        )
    }

    func resetGrid() { settings.shelfConfiguration = .init() }

    var categoryGrouping: Binding<ShelfCategoryGrouping> {
        Binding(
            get: { self.controller.shelf.categorySnapshot.state.grouping },
            set: { self.changeCategories(.grouping($0)) }
        )
    }

    var newApplicationGrouping: Binding<ShelfNewApplicationGrouping> {
        Binding(
            get: { self.controller.shelf.categorySnapshot.state.newApplications },
            set: { self.changeCategories(.newApplications($0)) }
        )
    }

    var customCategories: Bool { controller.shelf.customCategories }
    var categoryControlsReady: Bool { controller.shelf.categoryControlsReady }
    var categoryManagerLayout: ShelfCategoryLayout {
        if customCategories { return controller.shelf.categorySnapshot.state.custom! }
        return .baseline(ShelfLibrary.categoryApplications(controller.shelf.categoryApplications))
    }
    var categoryGroups: [ShelfCategoryGroup] { categoryManagerLayout.groups }
    var categoryManagerApplications: [ShelfApplication] { controller.shelf.categoryApplications }
    var categoryManagerData: ShelfCategoryManagerData {
        .init(
            applications: categoryManagerApplications,
            layout: categoryManagerLayout,
            hiddenApplications: controller.shelf.categorySnapshot.state.hiddenApplications
        )
    }
    var categoryStatus: String? {
        let shelf = controller.shelf
        if let error = shelf.categoryError { return error }
        if shelf.categoryBusy { return "Saving categories…" }
        return shelf.categoryControlsReady ? nil : "Scanning installed apps…"
    }

    func changeCategories(_ command: ShelfCategoryCommand, completion: ((Bool) -> Void)? = nil) {
        Task { @MainActor in
            let success = await controller.shelf.changeCategories(command)
            refresh()
            completion?(success)
        }
    }

    var rectangleEnabled: Binding<Bool> {
        Binding(
            get: { self.controller.rectangle.enabled },
            set: { value in
                self.controller.rectangle.setEnabled(value, controller: self.controller)
                self.refresh()
            }
        )
    }

    var rectangleAvailable: Bool {
        let r = controller.rectangle
        return r.canEnable || (r.enabled && !r.restarting)
    }

    var rectangleSummary: String { controller.rectangle.summary(controller) }
    var restartAvailable: Bool {
        let r = controller.rectangle
        return r.gapNeedsRestart && !r.isSettling && !r.externalChange && !r.hasPreferenceError
    }
    var rectangleExternalChange: Bool { controller.rectangle.externalChange }
    var rectangleCanReapply: Bool { controller.rectangle.canEnable }
    var rectangleAutoExpand: Bool { controller.rectangle.shouldAutoExpand }
    var rectangleLayoutHelperUrl: Binding<Bool> {
        Binding(
            get: { self.controller.rectangle.layoutHelperUrlEnabled },
            set: { value in
                self.controller.rectangle.setLayoutHelperUrlEnabled(value, controller: self.controller)
                self.refresh()
            }
        )
    }
    var rectangleLayoutHelperAvailable: Bool { controller.rectangle.layoutHelperCanToggle }
    var rectangleLayoutHelperNeedsMaster: Bool { controller.rectangle.layoutHelperNeedsMaster }
    var rectangleLayoutHelperRestartAvailable: Bool {
        let r = controller.rectangle
        return r.layoutHelperNeedsRestart && !r.isSettling && r.layoutHelperErrorMessage.isEmpty
    }
    var rectangleLayoutHelperError: String { controller.rectangle.layoutHelperErrorMessage }
    var rectangleRestarting: Bool { controller.rectangle.restarting }

    func reapplyRectangleGap() {
        controller.rectangle.reapply(controller)
        refresh()
    }

    func restartRectangleNow() {
        Task { @MainActor in
            _ = await controller.rectangle.restart(controller, abortIfSettingsOpen: false)
            refresh()
        }
    }

    var loginStartup: Binding<Bool> {
        Binding(
            get: { self.controller.loginLaunch.enabled },
            set: { self.controller.loginLaunch.setEnabled($0); self.refresh() }
        )
    }

    var shortcutNeedsRecovery: Bool {
        controller.shortcutNeedsRecovery
    }

    var hasAttentionIssues: Bool {
        let limited = !accessibilityGranted || (settings.previews && !screenRecordingGranted)
        let inputIssue = shortcutNeedsRecovery ||
            (settings.shelfGestureEnabled && controller.globalGesture.needsAttention && controller.globalGesture.status != "Paused") ||
            (settings.windowGestureSettings.enabled && controller.windowGesture.needsAttention && controller.windowGesture.status != "Paused")
        return limited || inputIssue || controller.loginLaunch.needsApproval || controller.loginLaunch.error != nil
    }

    var runningSummary: String {
        hasAttentionIssues ? "Attention needed" : "Running"
    }

    var accessibilityGranted: Bool { AXIsProcessTrusted() }
    var screenRecordingGranted: Bool { controller.snapshots.permitted }
    var status: String { controller.notice }
    var stickiesCount: Int { controller.stickies.noteCount }
    var stickiesLoadError: String? { controller.stickies.loadError }
    var stickiesSaveError: String? { controller.stickies.saveError }
    var stickiesStatusMessage: String { controller.stickies.statusMessage }

    func refresh() {
        let s = settings
        let hiddenIDs = Array(controller.shelf.hiddenApplications).sorted()
        let metadataIDs = Array(
            Set(s.excludedTaskbarApps)
                .union(s.excludedWindowGestureApps)
                .union(s.pinnedTaskbarApps)
                .union(s.taskbarAppDisplayOverrides.keys)
                .union(hiddenIDs)
        )
        excludedAppMetadata.request(metadataIDs)

        let overrideDigest = s.taskbarAppDisplayOverrides
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.rawValue)" }
            .joined(separator: ",")
        let values: [String] = [
            "\(s.vistaAero)|\(s.vistaEdition)|\(s.vistaMark)|\(String(describing:s.vistaImage.map(ObjectIdentifier.init)))",
            "\(s.theme)|\(s.backgroundOpacity)|\(s.layout)|\(s.barSize)|\(s.alignment)|\(s.buttonWidth)|\(s.renderingMode)|\(s.pointerLight)",
            "\(s.floatingGap)|\(s.floatingCapsuleGap)|\(s.showAppsLabel)|\(s.groupItemsByApp)|\(s.mergeMode)|\(s.showMergedAppName)|\(s.edgeToEdgeAppIcons)",
            "\(s.autoHideTaskbar)|\(s.allSpaces)|\(s.fullscreenRevealDelay)|\(s.keepTaskbarSpaceClear)",
            "\(s.previews)|\(s.previewHeight)|\(s.previewShowDelay)|\(s.previewHideDelay)|\(s.previewSmallQuality)|\(s.previewFullQuality)|\(s.previewFullDelay)|\(s.previewCacheLifespan)|\(s.previewSmoothTransition)|\(s.previewStageManagerProtection)|\(s.previewCacheBudget)|\(controller.snapshots.cachedBytes)|\(controller.snapshots.protectedPreviewBytes)",
            "\(s.shelfAppearance)|\(s.shelfAnimation)|\(s.shelfConfiguration)|\(s.shelfNotificationBadges)",
            "\(controller.shelf.categoryUIRevision)",
            "\(s.itemWidthMode)|\(s.keepItemWidthsStable)|\(s.taskbarNotificationBadges)",
            "\(s.selectionTintMode)|\(s.selectionCustomColor)|\(s.selectionStrength)",
            "\(s.showMenuBarIcon)|\(s.showDisplayStyleMenu)|\(s.middleClickClosesWindow)|\(s.unifyExclusions)",
            s.excludedTaskbarApps.joined(separator: "|"),
            s.excludedWindowGestureApps.joined(separator: "|"),
            s.pinnedTaskbarApps.joined(separator: "|"),
            overrideDigest,
            hiddenIDs.joined(separator: "|"),
            s.dismissedSetupAlerts.sorted().joined(separator: "|"),
            "\(accessibilityGranted)|\(screenRecordingGranted)|\(rectangleAvailable)|\(restartAvailable)|\(s.autoRestartRectangle)|\(rectangleExternalChange)|\(rectangleCanReapply)|\(rectangleAutoExpand)|\(controller.rectangle.layoutHelperUrlEnabled)|\(rectangleLayoutHelperAvailable)|\(rectangleLayoutHelperNeedsMaster)|\(rectangleLayoutHelperRestartAvailable)|\(rectangleRestarting)|\(rectangleLayoutHelperError)|\(controller.rectangle.running != nil)",
            rectangleSummary, status, runningSummary, controller.loginLaunch.status,
            "\(controller.displays.count)|\(controller.panels.count)",
            "\(s.shortcutSettings.fingerprint)|\(controller.globalShortcut.statusFingerprint)|\(controller.canRetryShortcuts)",
            "\(s.shelfGestureEnabled)|\(s.shelfGestureDisplay)|\(controller.globalGesture.status)|\(controller.globalGesture.registered)|\(controller.canRetryOpeningGesture)|\(controller.globalGesture.systemSettings.summary)",
            "\(s.windowGestureSettings)|\(controller.windowGesture.status)|\(controller.windowGesture.engineSummary)|\(controller.windowGesture.registered)|\(controller.windowGesture.needsAttention)|\(controller.windowGesture.systemConflict)|\(controller.windowGesture.systemSettings.occupiedSwipeFingers.sorted().map(String.init).joined(separator: ","))",
            "\(s.stickiesEnabled)|\(s.stickiesCardSize.rawValue)|\(controller.stickies.noteCount)|\(controller.stickies.loadError ?? "")|\(controller.stickies.saveError ?? "")|\(controller.stickies.statusMessage)",
        ]
        let next = values.joined(separator: "\n")
        guard next != fingerprint else { return }
        fingerprint = next
        revision &+= 1
    }
}

@MainActor struct SettingsDisclosure<Content: View>: View {
    let title: String
    let symbol: String
    let autoExpand: Bool
    let content: () -> Content
    @State private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, symbol: String, autoExpand: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.autoExpand = autoExpand
        self.content = content
        _expanded = State(initialValue: autoExpand)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 12)
                    Label(title, systemImage: symbol)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("settings-disclosure-" + symbol)

            if expanded {
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding(.top, 12)
                    .padding(.leading, 20)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: autoExpand) { _, shouldExpand in
            if shouldExpand && !expanded {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded = true }
            }
        }
    }
}

@MainActor private struct PrivacyDisclosureRow: View {
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Privacy")
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                        Text("All data, previews, and preferences stay locally on your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Privacy")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("settings-disclosure-privacy")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    privacyNote("Mac Taskbar includes no analytics, tracking, or telemetry. It never collects, logs, or uploads personal data, keystrokes, window contents, or screen captures.")
                    privacyNote("Screen Recording renders live hover previews in memory only; nothing is ever recorded or written to disk.")
                    privacyNote("\(WindowControlPermission.name) is used solely to manage windows, read Dock badge counts in memory when notification badges are enabled, and listen for configured global keyboard shortcuts and gestures.")
                    privacyNote("Preferences, layouts, and app lists stay locally on your Mac. Optional app update checks, if enabled in a future release, will not collect or upload user data.")
                }
                .padding(.top, 10)
                .padding(.leading, 28)
                .transition(.opacity)
            }
        }
        .padding(.vertical, 2)
    }

    private func privacyNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor struct SettingsPageView: View {
    @ObservedObject var model: SettingsPanelModel
    let page: SettingsPage
    private var settings: Settings { model.settings }

    var body: some View {
        Form {
            switch page {
            case .general: general
            case .taskbar: taskbar
            case .windows: windows
            case .previews: previews
            case .launchpad: launchpad
            case .stickies: stickies
            case .shortcuts: ShortcutsSettingsSections(model: model)
            case .gestures: gestures
            case .exclusions: ExclusionsTabSections(model: model)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings-page-" + page.rawValue)
    }

    private func note(_ value: String) -> some View {
        Text(value)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline)
    }

    private func toggle(_ title: String, _ key: ReferenceWritableKeyPath<Settings, Bool>, id: String) -> some View {
        Toggle(title, isOn: model.binding(key)).toggleStyle(.switch).accessibilityIdentifier(id)
    }

    private func slider(
        _ title: String,
        _ value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1,
        unit: String = "pt",
        id: String
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            Slider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, ($0 / step).rounded() * step)) }
                ),
                in: range
            )
            .labelsHidden()
            .frame(width: 160)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)

            Text(
                "\(step < 1 ? value.wrappedValue.formatted(.number.precision(.fractionLength(1))) : String(Int(value.wrappedValue.rounded())))\(unit.isEmpty || unit == "%" ? "" : " ")\(unit)"
            )
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 56, alignment: .trailing)
        }
    }

    private func statusLabel(ok: Bool, okText: String, issueText: String, neutral: Bool = false) -> some View {
        HStack(spacing: 5) {
            if !ok && !neutral {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 12))
            }
            Text(ok ? okText : issueText)
                .font(.callout)
                .foregroundStyle(ok || neutral ? .secondary : .primary)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func requirementLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary.opacity(0.75))
    }

    private var general: some View {
        Group {
            Section {
                HStack {
                    Text("Service status")
                    Spacer()
                    statusLabel(
                        ok: !model.hasAttentionIssues,
                        okText: "Running",
                        issueText: "Attention needed"
                    )
                    .accessibilityIdentifier("runtime-summary")
                }
                LabeledContent("Active surfaces", value: "\(model.controller.displays.count) displays, \(model.controller.panels.count) taskbars")
                HStack {
                    Text("Keyboard shortcuts")
                    Spacer()
                    Text(model.controller.globalShortcut.summaryStatus).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("runtime-shortcut")
                HStack {
                    Text("App Panel gesture")
                    Spacer()
                    Text(model.controller.globalGesture.status).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("runtime-gesture")
                HStack {
                    Text("Window gestures")
                    Spacer()
                    Text(model.controller.windowGesture.status).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("runtime-window-gesture")
                let gestureNeedsConfig = (settings.shelfGestureEnabled && model.controller.globalGesture.needsAttention) ||
                    (settings.windowGestureSettings.enabled && model.controller.windowGesture.needsAttention)
                if model.shortcutNeedsRecovery || gestureNeedsConfig {
                    HStack(spacing: 8) {
                        Spacer()
                        if model.shortcutNeedsRecovery {
                            Button("Configure Shortcuts…") { model.owner?.navigation.select(.shortcuts) }
                                .controlSize(.small)
                                .accessibilityIdentifier("runtime-configure-inputs")
                        }
                        if gestureNeedsConfig {
                            Button("Configure Gestures…") { model.owner?.navigation.select(.gestures) }
                                .controlSize(.small)
                                .accessibilityIdentifier("runtime-configure-window-gestures")
                        }
                    }
                }
            } header: {
                sectionTitle("Status")
            }

            Section {
                let login = model.controller.loginLaunch
                Toggle("Launch at login", isOn: model.loginStartup)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("login-startup-enabled")
                    .disabled(!login.allowed)
                if !login.allowed || login.needsApproval || login.error != nil {
                    HStack(alignment: .center, spacing: 8) {
                        statusLabel(ok: false, okText: "", issueText: login.status, neutral: !login.allowed)
                            .accessibilityIdentifier("login-startup-status")
                        Spacer(minLength: 8)
                        if login.needsApproval {
                            Button("Settings…") { login.openSettings() }
                                .controlSize(.small)
                                .accessibilityIdentifier("login-startup-settings")
                        }
                        if login.canRetry {
                            Button("Retry") {
                                login.retry()
                                model.refresh()
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("login-startup-retry")
                        }
                    }
                }
                toggle("Show Mac Taskbar in the menu bar", \Settings.showMenuBarIcon, id: "show-menu-bar-icon")
            } header: {
                sectionTitle("Startup & Menu Bar")
            }

            Section {
                toggle("Liquid Glass", \Settings.liquidGlassEnabled, id: "liquid-glass")
                    .disabled(!SurfaceRenderingMode.supportsLiquidGlass)
                if !SurfaceRenderingMode.supportsLiquidGlass {
                    note("Requires macOS 26 or later.")
                }
                toggle("Pointer light", \Settings.pointerLight, id: "pointer-light")
            } header: {
                sectionTitle("Appearance & Effects")
            }

            Section {
                permissionDetailRow(
                    title: WindowControlPermission.name,
                    required: true,
                    granted: model.accessibilityGranted,
                    okText: "Enabled",
                    missingText: "Not enabled",
                    description: "Needed for window management, maximized-window work area, fullscreen detection, Dock badges, global shortcuts, and trackpad gestures.",
                    id: "general-permission-window-control"
                ) {
                    SettingsWindow.openAX()
                }

                permissionDetailRow(
                    title: "Screen Recording",
                    required: false,
                    granted: model.screenRecordingGranted,
                    okText: "Enabled",
                    missingText: settings.previews ? "Not enabled" : "Off",
                    neutralWhenMissing: !settings.previews,
                    description: "Only needed for live window previews when hovering over taskbar items.",
                    id: "general-permission-screen-recording"
                ) {
                    model.owner?.openSC()
                }

                let pinchActive = settings.shelfGestureEnabled
                let windowActive = settings.windowGestureSettings.enabled
                let anyActive = pinchActive || windowActive
                let conflict = (pinchActive && model.controller.globalGesture.systemSettings.openingConflict) ||
                    (windowActive && model.controller.windowGesture.systemConflict)
                let unknown = pinchActive && model.controller.globalGesture.systemSettings.openingUnknown
                let occupiedFingers = model.controller.windowGesture.systemSettings.occupiedSwipeFingers.sorted()
                let swipeSummary = occupiedFingers.isEmpty
                    ? "No 3/4-finger system swipes"
                    : "System swipe fingers: \(occupiedFingers.map(String.init).joined(separator: ", "))"
                let gestureSummary = windowActive
                    ? "\(model.controller.globalGesture.systemSettings.summary), \(swipeSummary)"
                    : model.controller.globalGesture.systemSettings.summary

                permissionDetailRow(
                    title: "Trackpad Gestures",
                    required: false,
                    granted: !conflict && !unknown,
                    okText: anyActive ? "Ready" : "Off",
                    missingText: conflict ? "Conflict" : "Check settings",
                    neutralWhenMissing: !anyActive,
                    description: gestureSummary,
                    id: "general-open-trackpad-settings"
                ) {
                    SettingsWindow.openTrackpadSettings()
                }

                HStack(alignment: .center, spacing: 8) {
                    Text("Status updates automatically when returning from System Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if !settings.dismissedSetupAlerts.isEmpty {
                        Button("Restore Alerts") {
                            model.controller.restoreIgnoredSetupAlerts()
                            model.refresh()
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("restore-ignored-alerts")
                    }
                    Button("Refresh") {
                        model.controller.globalGesture.refreshSystemSettings()
                        model.controller.windowGesture.refreshSystemSettings()
                        model.controller.loginLaunch.refresh()
                        model.controller.refreshSetupAlerts()
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("refresh-setup-status")
                }
            } header: {
                sectionTitle("Permissions & System")
            }

            Section {
                PrivacyDisclosureRow()
            }

            Section {
                Button("Quit Mac Taskbar") { NSApp.terminate(nil) }
            } header: {
                sectionTitle("Application")
            }
        }
    }

    private func permissionDetailRow(
        title: String,
        required: Bool,
        granted: Bool,
        okText: String,
        missingText: String,
        neutralWhenMissing: Bool = false,
        description: String,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).fontWeight(.medium)
                    requirementLabel(required ? "Required" : "Optional")
                }
                note(description)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                statusLabel(ok: granted, okText: okText, issueText: missingText, neutral: neutralWhenMissing)
                Button("Settings…", action: action)
                    .controlSize(.small)
                    .accessibilityIdentifier(id)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 2)
    }

    private var taskbar: some View {
        Group {
            Section {
                toggle("Vista Aero", \Settings.vistaAero, id: "vista-aero")
                if settings.vistaAero {
                    Picker("Style", selection: model.binding(\Settings.vistaEdition)) {
                        ForEach(VistaEdition.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("vista-edition")
                    VistaOrbSettings(model:model)
                    note("The taskbar stays translucent when windows are maximized. Turn off Vista Aero to restore your previous style.")
                } else {
                    Picker("Appearance", selection: model.binding(\Settings.theme)) {
                        Text("Follow System").tag("system")
                        Text("Dark").tag("black")
                        Text("Light").tag("white")
                    }
                    .accessibilityIdentifier("taskbar-theme")

                    slider("Background opacity", model.overlay, range: 0...100, unit: "%", id: "overlay-opacity")

                    Picker("Style", selection: model.binding(\Settings.layout)) {
                        ForEach(TaskbarLayout.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("taskbar-layout")
                }

                Picker("Size", selection: model.binding(\Settings.barSize)) {
                    ForEach(TaskbarSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("bar-size")

                Picker("Alignment", selection: settings.vistaAero ? .constant(.left) : model.binding(\Settings.alignment)) {
                    Text("Left").tag(TaskbarAlignment.left)
                    Text("Center").tag(TaskbarAlignment.center)
                }
                .accessibilityIdentifier("taskbar-alignment")
                .disabled(settings.vistaAero)
            } header: {
                sectionTitle("Appearance")
            }

            Section {
                Picker("Item width", selection: model.binding(\Settings.itemWidthMode)) {
                    ForEach(TaskbarWidthMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("item-width-mode")

                slider(
                    settings.itemWidthMode == .adaptive ? "Maximum width" : "Capsule width",
                    model.binding(\Settings.buttonWidth),
                    range: Settings.buttonWidthRange,
                    id: "button-width"
                )

                if settings.itemWidthMode == .adaptive {
                    toggle("Keep item widths stable", \Settings.keepItemWidthsStable, id: "stable-item-widths")
                }

                if !settings.vistaAero {
                    toggle("Show Apps label", \Settings.showAppsLabel, id: "show-apps-label")
                }

                toggle("Show notification badges", \Settings.taskbarNotificationBadges, id: "taskbar-notification-badges")
                note("Only available for apps shown in the Dock (pinned or running).")
            } header: {
                sectionTitle("Capsules")
            }

            Section {
                PinnedAppsSettings(model: model)
            } header: {
                sectionTitle("Pinned Apps")
            }

            Section {
                toggle("Auto-hide taskbar", \Settings.autoHideTaskbar, id: "auto-hide")
                slider("Reveal delay", model.revealDelay, range: 0...3000, step: 100, unit: "ms", id: "reveal-delay")
                toggle("Reserve space for taskbar", \Settings.keepTaskbarSpaceClear, id: "work-area")
                note("Prevents maximized windows from overlapping the taskbar.")
                if !model.status.isEmpty { note(model.status) }
            } header: {
                sectionTitle("Auto-Hide & Work Area")
            }

            if !settings.vistaAero {
                Section {
                    SettingsDisclosure(title: "Selected item", symbol: "paintpalette") {
                        Picker("Tint", selection: model.binding(\Settings.selectionTintMode)) {
                            ForEach(SelectionTintMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("selection-tint-source")
                        if settings.selectionTintMode == .custom {
                            ColorPicker("Custom color", selection: model.selectionColor, supportsOpacity: false)
                                .accessibilityIdentifier("selection-tint-color")
                        }
                        if settings.selectionTintMode != .disabled {
                            slider("Tint strength", model.selectionStrength, range: 0...100, unit: "%", id: "selection-tint-strength")
                        }
                    }
                }

                Section {
                    SettingsDisclosure(title: "Spacing & icons", symbol: "arrow.left.and.right") {
                        slider("Outer margins", model.binding(\Settings.floatingGap), range: 0...24, id: "outer-margins")
                        slider("Between capsules", model.binding(\Settings.floatingCapsuleGap), range: 0...TaskbarSpacing.maximumCapsuleGap, id: "capsule-gap")
                        toggle("Icons fill capsule height", \Settings.edgeToEdgeAppIcons, id: "edge-icons")
                    }
                }
            }

            Section {
                SettingsDisclosure(
                    title: "Rectangle compatibility",
                    symbol: "rectangle.split.2x2",
                    autoExpand: model.rectangleAutoExpand
                ) {
                    Toggle("Match Rectangle's bottom gap", isOn: model.rectangleEnabled)
                        .toggleStyle(.switch)
                        .disabled(!model.rectangleAvailable)
                        .accessibilityIdentifier("rectangle-compatibility")
                    Toggle("Restart Rectangle automatically", isOn: model.binding(\Settings.autoRestartRectangle))
                        .toggleStyle(.switch)
                        .disabled(!model.rectangleAvailable && !model.restartAvailable)
                        .accessibilityIdentifier("rectangle-auto-restart")
                    note(model.rectangleSummary)
                    HStack(spacing: 8) {
                        if model.rectangleExternalChange {
                            Button("Use Taskbar Gap") { model.reapplyRectangleGap() }
                                .disabled(!model.rectangleCanReapply)
                                .accessibilityIdentifier("rectangle-reapply-gap")
                        }
                        Button("Restart Rectangle") { model.restartRectangleNow() }
                            .disabled(!model.restartAvailable)
                            .accessibilityIdentifier("rectangle-restart-now")
                    }
                }
            }
        }
    }

    private var windows: some View {
        Group {
            Section {
                Picker("Show windows from", selection: model.binding(\Settings.allSpaces)) {
                    Text("Current Desktop").tag(false)
                    Text("All Desktops").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("all-spaces")
            } header: {
                sectionTitle("Display Scope")
            }

            Section {
                Toggle("Group windows by app", isOn: model.groupItemsByApp)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("group-items")

                Picker("Merge windows", selection: model.binding(\Settings.mergeMode)) {
                    ForEach(AppMergeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!settings.groupItemsByApp)
                .accessibilityIdentifier("merge-mode")

                toggle("Show app name on merged items", \Settings.showMergedAppName, id: "merged-name")
                    .disabled(!settings.groupItemsByApp || settings.mergeMode == .never)
            } header: {
                sectionTitle("Grouping & Merging")
            }

            Section {
                PerAppDisplaySettings(model: model)
                toggle("Show Display Style in right-click menu", \Settings.showDisplayStyleMenu, id: "show-display-style-menu")
            } header: {
                sectionTitle("Per-App Display")
            }

            Section {
                toggle("Middle-click to close window", \Settings.middleClickClosesWindow, id: "middle-click-closes-window")
            } header: {
                sectionTitle("Actions")
            }
        }
    }

    private var previews: some View {
        Group {
            Section {
                toggle("Show previews on hover", \Settings.previews, id: "preview-enabled")
                slider("Preview height", model.binding(\Settings.previewHeight), range: PreviewLayout.heightRange, step: 10, id: "preview-height")
                    .disabled(!settings.previews)
                if settings.previews && !model.screenRecordingGranted {
                    VStack(alignment: .leading, spacing: 6) {
                        note("Window previews need Screen Recording permission.")
                        Button("Open Screen Recording Settings") { model.owner?.openSC() }
                            .accessibilityIdentifier("previews-open-screen-recording")
                    }
                }
            } header: {
                sectionTitle("Hover Previews")
            }

            Section {
                Picker("Thumbnail quality", selection: model.binding(\Settings.previewSmallQuality)) {
                    ForEach(PreviewCaptureQuality.thumbnailOptions, id: \.self) { Text($0.thumbnailTitle).tag($0) }
                }
                .accessibilityIdentifier("preview-small-quality")

                Picker("Full-size quality", selection: model.binding(\Settings.previewFullQuality)) {
                    ForEach(PreviewCaptureQuality.fullSizeOptions, id: \.self) { Text($0.fullSizeTitle).tag($0) }
                }
                .accessibilityIdentifier("preview-full-quality")

                slider("Full-size hover delay", model.fullPreviewDelay, range: 0...2, step: 0.1, unit: "s", id: "preview-full-delay")
                toggle("Smooth preview-to-window transition", \Settings.previewSmoothTransition, id: "preview-smooth-transition")
                toggle("Stage Manager compatibility", \Settings.previewStageManagerProtection, id: "preview-stage-manager-protection")
                note("Prevents distorted previews when Stage Manager is active.")
                if model.controller.snapshots.protectedPreviewCount > 0 {
                    LabeledContent(
                        "Protected preview images",
                        value: ByteCountFormatter.string(fromByteCount: Int64(model.controller.snapshots.protectedPreviewBytes), countStyle: .memory)
                    )
                    .accessibilityIdentifier("preview-protected-cache-usage")
                }
            } header: {
                sectionTitle("Quality & Behavior")
            }
            .disabled(!settings.previews)

            Section {
                Picker("Preview memory limit", selection: model.binding(\Settings.previewCacheBudget)) {
                    ForEach(PreviewCacheBudget.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("preview-cache-budget")

                if settings.previewCacheBudget != .off {
                    LabeledContent("Cached images", value: model.previewCacheUsage)
                        .accessibilityIdentifier("preview-cache-usage")
                    Button("Clear preview cache") { model.clearPreviewCache() }
                        .disabled(model.controller.snapshots.cachedBytes == 0)
                        .accessibilityIdentifier("preview-cache-clear")
                    slider("Image cache lifespan", model.binding(\Settings.previewCacheLifespan), range: 0...60, step: 10, unit: "s", id: "preview-cache-lifespan")
                }
            } header: {
                sectionTitle("Memory & Cache")
            }
            .disabled(!settings.previews)

            Section {
                SettingsDisclosure(title: "Timing", symbol: "clock") {
                    slider("Show delay", model.binding(\Settings.previewShowDelay), range: 0...1500, step: 10, unit: "ms", id: "preview-show-delay")
                    slider("Hide delay", model.binding(\Settings.previewHideDelay), range: 0...1500, step: 10, unit: "ms", id: "preview-hide-delay")
                }
                .disabled(!settings.previews)
            }
        }
    }

    private var launchpad: some View {
        Group {
            Section {
                HStack {
                    Text("Keyboard shortcut")
                    Spacer()
                    Text(model.controller.globalShortcut.appPanelSummaryStatus)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("shelf-shortcut-status")

                Button("Configure in Shortcuts…") {
                    model.owner?.navigation.select(.shortcuts)
                }
                .accessibilityIdentifier("shelf-open-shortcuts-tab")

                HStack {
                    Text("Four-finger pinch")
                    Spacer()
                    Text(settings.shelfGestureEnabled ? model.controller.globalGesture.status : "Off")
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("shelf-gesture-status")

                Button("Configure in Gestures…") {
                    model.owner?.navigation.select(.gestures)
                }
                .accessibilityIdentifier("shelf-open-gestures-tab")
            } header: {
                sectionTitle("Shortcuts & Gestures")
            }

            Section {
                Picker("Appearance", selection: model.binding(\Settings.shelfAppearance)) {
                    ForEach(ShelfAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("shelf-appearance")
                Picker("Animation", selection: model.binding(\Settings.shelfAnimation)) {
                    ForEach(ShelfAnimation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("shelf-animation")
                toggle("Show notification badges", \Settings.shelfNotificationBadges, id: "shelf-notification-badges")
                note("Only available for apps shown in the Dock (pinned or running).")
            } header: {
                sectionTitle("Appearance")
            }

            Section {
                Picker("Grouping", selection: model.categoryGrouping) {
                    ForEach(ShelfCategoryGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("category-grouping")
                .disabled(!model.categoryControlsReady)

                if model.customCategories {
                    Picker("Newly installed apps", selection: model.newApplicationGrouping) {
                        ForEach(ShelfNewApplicationGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("category-new-apps")
                    .disabled(!model.categoryControlsReady)

                    Button("Reset Categories…") { model.owner?.confirmCategoryReset() }
                        .accessibilityIdentifier("category-reset")
                        .disabled(!model.categoryControlsReady)
                }

                Button("Manage Apps & Categories…") { model.owner?.showCategoryManager() }
                    .accessibilityIdentifier("category-manage")
                    .disabled(!model.categoryControlsReady)

                if let status = model.categoryStatus {
                    note(status).accessibilityIdentifier("category-status")
                    if model.controller.shelf.categorySnapshot.loadError != nil {
                        Button("Retry Loading Categories") {
                            Task {
                                await model.controller.shelf.retryCategoryLoad()
                                model.refresh()
                            }
                        }
                        .disabled(model.controller.shelf.categoryBusy)
                    }
                }
            } header: {
                sectionTitle("Categories")
            }

            Section {
                slider("Columns", model.grid(\ShelfConfiguration.columns), range: 6...12, unit: "", id: "shelf-setting-0")
                slider("Rows", model.grid(\ShelfConfiguration.rows), range: 4...7, unit: "", id: "shelf-setting-1")
            } header: {
                sectionTitle("Grid")
            }

            Section {
                SettingsDisclosure(title: "Panel size", symbol: "arrow.up.left.and.arrow.down.right") {
                    slider("Width", model.dimension(\ShelfConfiguration.width), range: 760...1440, step: 10, id: "shelf-setting-2")
                    slider("Height", model.dimension(\ShelfConfiguration.height), range: 570...1000, step: 10, id: "shelf-setting-3")
                    Button("Reset Size & Grid") { model.resetGrid() }
                        .accessibilityIdentifier("shelf-reset-grid")
                }
            }
        }
    }

    private var gestures: some View {
        Group {
            WindowGestureSettingsSection(model: model)

            Section {
                toggle("Four-finger pinch gesture", \Settings.shelfGestureEnabled, id: "shelf-gesture-enabled")
                Picker("Open on", selection: model.binding(\Settings.shelfGestureDisplay)) {
                    ForEach(ShelfGestureDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!settings.shelfGestureEnabled)
                .accessibilityIdentifier("shelf-gesture-display")
                note(model.controller.globalGesture.status)
                    .accessibilityIdentifier("shelf-gesture-status")

                if settings.shelfGestureEnabled, !model.accessibilityGranted {
                    Button("Open \(WindowControlPermission.name) Settings") { SettingsWindow.openAX() }
                        .accessibilityIdentifier("shelf-gesture-permission")
                }
                if model.controller.canRetryOpeningGesture {
                    Button(model.controller.globalGesture.registered ? "Reconnect Gesture" : "Retry Gesture") {
                        model.controller.retryOpeningGesture()
                        model.refresh()
                    }
                    .accessibilityIdentifier("shelf-gesture-retry")
                }
            } header: {
                sectionTitle("App Panel Pinch")
            }

            Section {
                let occupiedFingers = model.controller.windowGesture.systemSettings.occupiedSwipeFingers.sorted()
                let swipeSummary = occupiedFingers.isEmpty
                    ? "No 3/4-finger system swipes"
                    : "System swipe fingers: \(occupiedFingers.map(String.init).joined(separator: ", "))"
                note("\(model.controller.globalGesture.systemSettings.summary), \(swipeSummary)")
                HStack(spacing: 8) {
                    Button("Open Trackpad Settings") { SettingsWindow.openTrackpadSettings() }
                        .accessibilityIdentifier("gestures-system-settings")
                    Button("Check System Gestures") {
                        model.controller.globalGesture.refreshSystemSettings()
                        model.controller.windowGesture.refreshSystemSettings()
                        model.controller.refreshSetupAlerts()
                        model.refresh()
                    }
                    .accessibilityIdentifier("gestures-check-system")
                }
            } header: {
                sectionTitle("System Trackpad")
            }

            WindowGestureExclusionsSection(model: model)
        }
    }

    private var stickies: some View {
        Group {
            Section {
                toggle("Enable Stickies", \Settings.stickiesEnabled, id: "stickies-enabled")
                note("Adds a Stickies icon next to Apps on the taskbar. Hover to browse notes or click to edit inline with Markdown.")
            } header: {
                sectionTitle("Stickies")
            }

            Section {
                HStack {
                    Text("Global shortcuts")
                    Spacer()
                    Text(model.controller.globalShortcut.stickiesSummaryStatus)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityIdentifier("stickies-shortcuts-status")

                Button("Configure in Shortcuts…") {
                    model.owner?.navigation.select(.shortcuts)
                }
                .accessibilityIdentifier("stickies-open-shortcuts-tab")
            } header: {
                sectionTitle("Shortcuts")
            }

            Section {
                Picker("Card size", selection: model.binding(\Settings.stickiesCardSize)) {
                    ForEach(StickyCardSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("stickies-card-size")
            } header: {
                sectionTitle("Appearance")
            }

            Section {
                LabeledContent("Saved stickies", value: "\(model.stickiesCount)")
                    .accessibilityIdentifier("stickies-count")

                if let loadError = model.stickiesLoadError {
                    note(loadError)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("stickies-load-error")
                    Button("Retry Loading Stickies") {
                        Task {
                            await model.controller.stickies.retryLoad()
                            model.refresh()
                        }
                    }
                    .accessibilityIdentifier("stickies-retry-load")
                } else if let saveError = model.stickiesSaveError {
                    note(saveError)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("stickies-save-error")
                    Button("Retry Saving Stickies") {
                        Task {
                            await model.controller.stickies.retrySave()
                            model.refresh()
                        }
                    }
                    .accessibilityIdentifier("stickies-retry-save")
                }

                HStack(spacing: 10) {
                    Button("Import…") { model.controller.stickies.importStickies(from: model.owner?.window) }
                        .accessibilityIdentifier("stickies-import")
                    Button("Export…") { model.controller.stickies.exportStickies(from: model.owner?.window) }
                        .disabled(model.stickiesLoadError != nil)
                        .accessibilityIdentifier("stickies-export")
                }

                if !model.stickiesStatusMessage.isEmpty {
                    note(model.stickiesStatusMessage)
                        .accessibilityIdentifier("stickies-status-message")
                }
            } header: {
                sectionTitle("Data")
            }
        }
    }
}
