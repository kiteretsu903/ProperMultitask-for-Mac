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
        names = Dictionary(uniqueKeysWithValues: layout.groups.map { ($0.id, $0.displayName) })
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

    var appPanelOnlyMode: Binding<Bool> {
        Binding(
            get: { self.settings.appPanelOnlyMode },
            set: { enabled in
                guard enabled != self.settings.appPanelOnlyMode else { return }
                if enabled {
                    if let owner = self.owner {
                        owner.confirmEnableAppPanelOnly()
                        self.objectWillChange.send()
                    } else {
                        self.settings.appPanelOnlyMode = true
                        self.refresh()
                    }
                } else {
                    self.settings.appPanelOnlyMode = false
                    self.refresh()
                }
            }
        )
    }

    func scaled(_ key: ReferenceWritableKeyPath<Settings, Double>, by factor: Double) -> Binding<Double> {
        Binding(get: { self.settings[keyPath: key] * factor }, set: { self.settings[keyPath: key] = $0 / factor })
    }

    var selectionColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: SelectionTint.color(hex: self.settings.selectionCustomColor) ?? .controlAccentColor) },
            set: { self.settings.selectionCustomColor = SelectionTint.hex(NSColor($0)) }
        )
    }

    var fullPreviewDelay: Binding<Double> {
        Binding(get: { self.settings.previewFullDelay / 1000 }, set: { self.settings.previewFullDelay = $0 * 1000 })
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
    var aiAvailability: ShelfAIAvailability { ShelfAIAvailability.current }
    var visibleNewApplicationGroupings: [ShelfNewApplicationGrouping] {
        let current = controller.shelf.categorySnapshot.state.newApplications
        if aiAvailability.shouldShowEntry || current == .appleIntelligence {
            return ShelfNewApplicationGrouping.allCases
        }
        return [.metadata, .other]
    }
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
        if shelf.categoryBusy { return L10n.tr("Saving categories…") }
        return shelf.categoryControlsReady ? nil : L10n.tr("Scanning installed apps…")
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
    var rectangleLayoutHelperUrl: Binding<Bool> {
        Binding(
            get: { self.controller.rectangle.layoutHelperUrlEnabled },
            set: { value in
                self.controller.rectangle.setLayoutHelperUrlEnabled(value, enableMaster: false, controller: self.controller)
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

    var windowGestureFeedback: GestureSettingsFeedback {
        settings.windowGestureSettings.enabled ? controller.windowGesture.settingsFeedback : .none
    }

    var shelfGestureFeedback: GestureSettingsFeedback {
        settings.shelfGestureEnabled ? controller.globalGesture.settingsFeedback : .none
    }

    var windowGestureShowsWarning: Bool {
        windowGestureFeedback.isWarning
    }

    var shelfGestureShowsWarning: Bool {
        shelfGestureFeedback.isWarning
    }

    var accessibilityRequired: Bool {
        !settings.appPanelOnlyMode
            || settings.shortcutSettings.appPanelMode == .doubleTapRightCommand
            || settings.shelfGestureEnabled
            || settings.windowGestureSettings.enabled
            || settings.shelfNotificationBadges
    }

    func sidebarWarning(for page: SettingsPage) -> Bool {
        switch page {
        case .general:
            return (accessibilityRequired && !accessibilityGranted)
                || (!settings.appPanelOnlyMode && settings.previews && !screenRecordingGranted)
        case .switcher:
            return controller.windowSwitcher.failed
        case .shortcuts:
            return shortcutNeedsRecovery || controller.globalShortcut.awaitingPermission
        case .gestures:
            return windowGestureShowsWarning || shelfGestureShowsWarning
        default:
            return false
        }
    }

    var accessibilityGranted: Bool { WindowControlPermission.granted }
    var screenRecordingGranted: Bool { controller.snapshots.permitted }
    var status: String { controller.notice }
    var stickiesCount: Int { controller.stickies.noteCount }
    var stickiesLoadError: String? { controller.stickies.loadError }
    var stickiesSaveError: String? { controller.stickies.saveError }
    var stickiesStatusMessage: String { controller.stickies.statusMessage }

    var sampleScreenWidth: CGFloat? { (owner?.window.screen ?? NSScreen.main)?.frame.width }
    var shelfPreviewAnchor: PanelPreviewAnchor? {
        controller.shelfPreviewAnchor(for: owner?.window.screen ?? NSScreen.main)
    }

    func refresh() {
        let s = settings
        let hiddenIDs = Array(controller.shelf.hiddenApplications).sorted()
        let metadataIDs = Array(
            Set(s.excludedTaskbarApps)
                .union(s.excludedWindowGestureApps)
                .union(s.excludedQuitAllApps)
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
            "\(String(describing: sampleScreenWidth))|\(controller.cachedRunningAppsSnapshot.badgeCount)",
            "\(s.vistaAero)|\(s.vistaEdition)|\(s.vistaMark)|\(String(describing:s.vistaImage.map(ObjectIdentifier.init)))",
            "\(s.theme)|\(s.backgroundOpacity)|\(s.layout)|\(s.barSize)|\(s.alignment)|\(s.buttonWidth)|\(s.renderingMode)|\(s.pointerLight)",
            "\(s.outerMargin)|\(s.capsuleGap)|\(s.showAppsLabel)|\(s.groupItemsByApp)|\(s.mergeMode)|\(s.showMergedAppName)|\(s.edgeToEdgeAppIcons)",
            "\(s.autoHideTaskbar)|\(s.allSpaces)|\(s.fullscreenRevealDelay)|\(s.keepTaskbarSpaceClear)",
            "\(s.previews)|\(s.previewHeight)|\(s.previewShowDelay)|\(s.previewHideDelay)|\(s.previewSmallQuality)|\(s.previewFullQuality)|\(s.previewFullDelay)|\(s.previewFullBackdrop)|\(s.previewImageCaching)|\(s.previewSmoothTransition)|\(s.previewStageManagerProtection)|\(controller.snapshots.protectedPreviewBytes)",
            "\(s.shelfAppearance)|\(s.shelfAnimation)|\(s.shelfConfiguration)|\(s.shelfNotificationBadges)|\(s.shelfShowMostUsed)",
            "\(controller.shelf.categoryUIRevision)",
            "\(s.taskbarNotificationBadges)",
            "\(s.selectionTintMode)|\(s.selectionCustomColor)|\(s.selectionStrength)",
            "\(s.appPanelOnlyMode)|\(s.showMenuBarIcon)|\(s.showDisplayStyleMenu)|\(s.missionControlOverlays)|\(s.middleClickClosesWindow)|\(s.unifyExclusions)",
            s.excludedTaskbarApps.joined(separator: "|"),
            s.excludedWindowGestureApps.joined(separator: "|"),
            s.pinnedTaskbarApps.joined(separator: "|"),
            overrideDigest,
            hiddenIDs.joined(separator: "|"),
            s.dismissedSetupAlerts.sorted().joined(separator: "|"),
            "\(s.dismissedAICategoryBanner)",
            "\(accessibilityGranted)|\(screenRecordingGranted)|\(rectangleAvailable)|\(restartAvailable)|\(s.autoRestartRectangle)|\(rectangleExternalChange)|\(rectangleCanReapply)|\(controller.rectangle.layoutHelperUrlEnabled)|\(rectangleLayoutHelperAvailable)|\(rectangleLayoutHelperNeedsMaster)|\(rectangleLayoutHelperRestartAvailable)|\(rectangleRestarting)|\(rectangleLayoutHelperError)|\(controller.rectangle.running != nil)",
            rectangleSummary, status, controller.loginLaunch.status,
            "\(s.shortcutSettings.fingerprint)|\(controller.windowSwitcher.failed)|\(controller.globalShortcut.statusFingerprint)|\(controller.canRetryShortcuts)",
            "\(s.shelfGestureEnabled)|\(s.shelfGestureDisplay)|\(controller.globalGesture.status)|\(controller.globalGesture.registered)|\(controller.globalGesture.settingsFeedback)|\(controller.canRetryOpeningGesture)",
            "\(s.windowGestureSettings)|\(controller.windowGesture.status)|\(controller.windowGesture.engineSummary)|\(controller.windowGesture.registered)|\(controller.windowGesture.settingsFeedback)|\(controller.windowGesture.systemConflict)|\(controller.windowGestureNeedsRecovery)|\(controller.windowGesture.systemSettings.occupiedSwipeFingers.sorted().map(String.init).joined(separator: ","))",
            "\(s.stickiesEnabled)|\(s.stickiesOpenTrigger.rawValue)|\(s.stickiesCardSize.rawValue)|\(String(describing:s.stickiesCardHeight))|\(controller.stickies.noteCount)|\(controller.stickies.loadError ?? "")|\(controller.stickies.saveError ?? "")|\(controller.stickies.statusMessage)",
            "\(s.runningAppsEnabled)|\(s.runningAppsOpenTrigger.rawValue)|\(s.runningAppsShowCountBadge)|\(s.stopBackgroundOnQuit)|\(s.excludedQuitAllApps.joined(separator: "|"))",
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
            .accessibilityValue(expanded ? L10n.tr("Expanded") : L10n.tr("Collapsed"))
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
                        Text(L10n.tr("Privacy"))
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                        Text(L10n.tr("All data, previews, and settings stay locally on your Mac."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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
            .accessibilityLabel(L10n.tr("Privacy"))
            .accessibilityValue(expanded ? L10n.tr("Expanded") : L10n.tr("Collapsed"))
            .accessibilityIdentifier("settings-disclosure-privacy")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    SourceCodeLink()
                    privacyNote(L10n.tr("No analytics, tracking, or telemetry. Keystrokes, window contents, and screen captures are never logged or uploaded."))
                    privacyNote(L10n.tr("Screen Recording renders live previews in memory only, never recorded or saved to disk."))
                    privacyNote(L10n.fmt("%@ is used only for window management, Dock badges, shortcuts, and gestures.", WindowControlPermission.name))
                    privacyNote(L10n.tr("Preferences and app lists stay local. Future optional update checks will not send user data."))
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

@MainActor struct AppPanelOnlyBanner: View {
    let title: String
    let turnOff: () -> Void

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 16))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.tr("Your existing settings are preserved and restored when you turn off App Panel only mode."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.tr("Turn Off App Panel Only Mode"), action: turnOff)
                        .controlSize(.small)
                        .accessibilityIdentifier("disable-app-panel-only-mode")
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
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
            case .runningApps: runningApps
            case .stickies: stickies
            case .switcher: SwitcherSettingsSections(model: model)
            case .shortcuts: ShortcutsSettingsSections(model: model)
            case .gestures: gestures
            case .exclusions: ExclusionsTabSections(model: model)
            case .advanced: advanced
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

    private func toggle(
        _ title: String,
        _ key: ReferenceWritableKeyPath<Settings, Bool>,
        subtitle: String? = nil,
        id: String
    ) -> some View {
        Toggle(isOn: model.binding(key)) {
            if let subtitle {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(title)
            }
        }
        .toggleStyle(.switch)
        .accessibilityIdentifier(id)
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

    private enum StatusBadgeState {
        case ok(String)
        case off(String)
        case issue(String)
    }

    private func statusLabel(_ state: StatusBadgeState) -> some View {
        Group {
            switch state {
            case .ok(let label):
                Circle()
                    .fill(Color(nsColor: .systemGreen))
                    .frame(width: 7, height: 7)
                    .padding(4)
                    .contentShape(Rectangle())
                    .help(label)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
            case .off(let label):
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(nsColor: .tertiaryLabelColor))
                        .frame(width: 7, height: 7)
                    Text(label)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            case .issue(let label):
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 12))
                    Text(label)
                        .font(.callout)
                        .foregroundStyle(.primary)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func requirementLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color(nsColor: .quaternaryLabelColor), in: Capsule())
    }

    private var general: some View {
        Group {
            Section {
                HStack {
                    Text(L10n.tr("Keyboard shortcuts"))
                    Spacer()
                    Text(model.controller.globalShortcut.summaryStatus).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("runtime-shortcut")
                HStack {
                    Text(L10n.tr("App Panel gesture"))
                    Spacer()
                    Text(model.shelfGestureFeedback.summary(enabled: settings.shelfGestureEnabled)).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("runtime-gesture")
                HStack {
                    Text(L10n.tr("Window gestures"))
                    Spacer()
                    Text(model.windowGestureFeedback.summary(enabled: settings.windowGestureSettings.enabled)).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("runtime-window-gesture")
                let gestureNeedsConfig = model.windowGestureShowsWarning || model.shelfGestureShowsWarning
                if model.shortcutNeedsRecovery || gestureNeedsConfig {
                    HStack(spacing: 8) {
                        Spacer()
                        if model.shortcutNeedsRecovery {
                            Button(L10n.tr("Configure Shortcuts…")) { model.owner?.navigation.select(.shortcuts) }
                                .controlSize(.small)
                                .accessibilityIdentifier("runtime-configure-inputs")
                        }
                        if gestureNeedsConfig {
                            Button(L10n.tr("Configure Gestures…")) { model.owner?.navigation.select(.gestures) }
                                .controlSize(.small)
                                .accessibilityIdentifier("runtime-configure-window-gestures")
                        }
                    }
                }
            } header: {
                sectionTitle(L10n.tr("Status"))
            }

            Section {
                DockPreferenceRow(settings: settings)
                let login = model.controller.loginLaunch
                Toggle(L10n.tr("Launch at login"), isOn: model.loginStartup)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("login-startup-enabled")
                    .disabled(!login.allowed)
                if !login.allowed || login.needsApproval || login.error != nil {
                    HStack(alignment: .center, spacing: 8) {
                        statusLabel(login.allowed ? .issue(login.status) : .off(login.status))
                            .accessibilityIdentifier("login-startup-status")
                        Spacer(minLength: 8)
                        if login.needsApproval {
                            Button(L10n.tr("Settings…")) { login.openSettings() }
                                .controlSize(.small)
                                .accessibilityIdentifier("login-startup-settings")
                        }
                        if login.canRetry {
                            Button(L10n.tr("Retry")) {
                                login.retry()
                                model.refresh()
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("login-startup-retry")
                        }
                    }
                }
                toggle(L10n.tr("Show ProperTaskbar in the menu bar"), \Settings.showMenuBarIcon, id: "show-menu-bar-icon")
            } header: {
                sectionTitle(L10n.tr("Startup & Menu Bar"))
            }

            Section {
                toggle(
                    "Liquid Glass",
                    \Settings.liquidGlassEnabled,
                    subtitle: SurfaceRenderingMode.supportsLiquidGlass ? nil : L10n.tr("Requires macOS 26 or later."),
                    id: "liquid-glass"
                )
                .disabled(!SurfaceRenderingMode.supportsLiquidGlass)
                toggle(L10n.tr("Cursor glow"), \Settings.pointerLight, id: "pointer-light")
            } header: {
                sectionTitle(L10n.tr("Appearance & Effects"))
            }

            Section {
                permissionDetailRow(
                    title: WindowControlPermission.name,
                    required: model.accessibilityRequired,
                    status: model.accessibilityGranted
                        ? .ok(L10n.tr("Enabled"))
                        : (model.accessibilityRequired ? .issue(L10n.tr("Not enabled")) : .off(L10n.tr("Not needed"))),
                    description: settings.appPanelOnlyMode
                        ? L10n.tr("Needed for Dock badges, Double-tap Right ⌘, and gestures.")
                        : L10n.tr("Needed for window management, Dock badges, shortcuts, and gestures."),
                    id: "general-permission-window-control"
                ) {
                    model.controller.permissionGuide.begin(.windows)
                }

                permissionDetailRow(
                    title: L10n.tr("Screen Recording"),
                    required: false,
                    status: settings.appPanelOnlyMode
                        ? .off(L10n.tr("Not needed"))
                        : (model.screenRecordingGranted ? .ok(L10n.tr("Enabled")) : (settings.previews ? .issue(L10n.tr("Not enabled")) : .off(L10n.tr("Off")))),
                    description: settings.appPanelOnlyMode
                        ? L10n.tr("Not needed in App Panel only mode.")
                        : L10n.tr("Provides live previews in the taskbar and Window Switcher. Thumbnails can be cached in memory."),
                    id: "general-permission-screen-recording"
                ) {
                    model.controller.permissionGuide.begin(.previews)
                }
                .disabled(settings.appPanelOnlyMode)
            } header: {
                if settings.dismissedSetupAlerts.isEmpty {
                    sectionTitle(L10n.tr("Permissions & System"))
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        sectionTitle(L10n.tr("Permissions & System"))
                        Spacer(minLength: 8)
                        Button(L10n.tr("Restore Alerts")) {
                            model.controller.restoreIgnoredSetupAlerts()
                            model.refresh()
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("restore-ignored-alerts")
                    }
                }
            } footer: {
                Text(L10n.tr("Status updates automatically when returning from System Settings."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                PrivacyDisclosureRow()
            }

            Section {
                Button(L10n.tr("Quit ProperTaskbar")) { NSApp.terminate(nil) }
            } header: {
                sectionTitle(L10n.tr("Application"))
            }
        }
    }

    private func permissionDetailRow(
        title: String,
        required: Bool,
        status: StatusBadgeState,
        description: String,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).fontWeight(.medium)
                    requirementLabel(required ? L10n.tr("Required") : L10n.tr("Optional"))
                }
                note(description)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                statusLabel(status)
                Button(L10n.tr("Settings…"), action: action)
                    .setupButton().controlSize(.small)
                    .accessibilityIdentifier(id)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 2)
    }

    private var taskbar: some View {
        Group {
            if settings.appPanelOnlyMode {
                AppPanelOnlyBanner(title: L10n.tr("Taskbar is unavailable in App Panel only mode.")) {
                    model.appPanelOnlyMode.wrappedValue = false
                }
            }

            Group {
                Section {
                    BarSample(model: model, grouping: false)
                    if settings.vistaAero {
                        Picker(L10n.tr("Style"), selection: model.binding(\Settings.vistaEdition)) {
                            ForEach(VistaEdition.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("vista-edition")
                        VistaOrbSettings(model:model)
                        note(L10n.tr("The taskbar stays translucent when windows are maximized. Turn off Vista Aero to restore your previous style."))
                    } else {
                        Picker(L10n.tr("Appearance"), selection: model.binding(\Settings.theme)) {
                            Text(L10n.tr("Follow System")).tag("system")
                            Text(L10n.tr("Dark")).tag("black")
                            Text(L10n.tr("Light")).tag("white")
                        }
                        .accessibilityIdentifier("taskbar-theme")

                        slider(L10n.tr("Background opacity"), model.scaled(\Settings.backgroundOpacity, by: 100), range: 0...100, unit: "%", id: "overlay-opacity")

                        Picker(L10n.tr("Style"), selection: model.binding(\Settings.layout)) {
                            ForEach(TaskbarLayout.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("taskbar-layout")
                    }

                    Picker(L10n.tr("Size"), selection: model.binding(\Settings.barSize)) {
                        ForEach(TaskbarSize.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("bar-size")

                    Picker(L10n.tr("Alignment"), selection: settings.vistaAero ? .constant(.left) : model.binding(\Settings.alignment)) {
                        Text(L10n.tr("Left")).tag(TaskbarAlignment.left)
                        Text(L10n.tr("Center")).tag(TaskbarAlignment.center)
                    }
                    .accessibilityIdentifier("taskbar-alignment")
                    .disabled(settings.vistaAero)

                    if SurfaceRenderingMode.supportsLiquidGlass {
                        toggle("Vista Aero", \Settings.vistaAero, id: "vista-aero")
                    }
                } header: {
                    sectionTitle(L10n.tr("Appearance"))
                }

                Section {
                    slider(
                        L10n.tr("Capsule width"),
                        model.binding(\Settings.buttonWidth),
                        range: Settings.buttonWidthRange,
                        id: "button-width"
                    )

                    if !settings.vistaAero {
                        toggle(L10n.tr("Show Apps label"), \Settings.showAppsLabel, id: "show-apps-label")
                    }

                    toggle(
                        L10n.tr("Show notification badges"),
                        \Settings.taskbarNotificationBadges,
                        subtitle: L10n.tr("Only available for apps shown in the Dock (pinned or running)."),
                        id: "taskbar-notification-badges"
                    )
                } header: {
                    sectionTitle(L10n.tr("Capsules"))
                }

                Section {
                    PinnedAppsSettings(model: model)
                } header: {
                    sectionTitle(L10n.tr("Pinned Apps"))
                }

                Section {
                    toggle(L10n.tr("Auto-hide taskbar"), \Settings.autoHideTaskbar, id: "auto-hide")
                    slider(L10n.tr("Reveal delay"), model.scaled(\Settings.fullscreenRevealDelay, by: 1000), range: 0...3000, step: 100, unit: "ms", id: "reveal-delay")
                    toggle(
                        L10n.tr("Reserve space for taskbar"),
                        \Settings.keepTaskbarSpaceClear,
                        subtitle: L10n.tr("Prevents maximized windows from overlapping the taskbar."),
                        id: "work-area"
                    )
                    if !model.status.isEmpty { note(model.status) }
                } header: {
                    sectionTitle(L10n.tr("Auto-Hide & Work Area"))
                }

                if !settings.vistaAero {
                    Section {
                        SettingsDisclosure(title: L10n.tr("Selected item"), symbol: "paintpalette") {
                            Picker(L10n.tr("Tint"), selection: model.binding(\Settings.selectionTintMode)) {
                                ForEach(SelectionTintMode.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .accessibilityIdentifier("selection-tint-source")
                            if settings.selectionTintMode == .custom {
                                ColorPicker(L10n.tr("Custom color"), selection: model.selectionColor, supportsOpacity: false)
                                    .accessibilityIdentifier("selection-tint-color")
                            }
                            if settings.selectionTintMode != .disabled {
                                slider(L10n.tr("Tint strength"), model.scaled(\Settings.selectionStrength, by: 100), range: 0...100, unit: "%", id: "selection-tint-strength")
                            }
                        }
                    }

                    Section {
                        SettingsDisclosure(title: L10n.tr("Spacing & icons"), symbol: "arrow.left.and.right") {
                            slider(L10n.tr("Outer margins"), model.binding(\Settings.outerMargin), range: 0...24, id: "outer-margins")
                            slider(L10n.tr("Between capsules"), model.binding(\Settings.capsuleGap), range: 0...TaskbarSpacing.maximumCapsuleGap, id: "capsule-gap")
                            toggle(L10n.tr("Icons fill capsule height"), \Settings.edgeToEdgeAppIcons, id: "edge-icons")
                        }
                    }
                }
            }
            .disabled(settings.appPanelOnlyMode)
        }
    }

    private var windows: some View {
        Group {
            if settings.appPanelOnlyMode {
                AppPanelOnlyBanner(title: L10n.tr("Window settings are unavailable in App Panel only mode.")) {
                    model.appPanelOnlyMode.wrappedValue = false
                }
            }

            Group {
                Section {
                    Picker(L10n.tr("Show windows from"), selection: model.binding(\Settings.allSpaces)) {
                        Text(L10n.tr("Current Desktop")).tag(false)
                        Text(L10n.tr("All Desktops")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("all-spaces")
                } header: {
                    sectionTitle(L10n.tr("Display Scope"))
                }

                Section {
                    BarSample(model: model, grouping: true)
                    Toggle(L10n.tr("Group windows by app"), isOn: model.groupItemsByApp)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("group-items")

                    Picker(L10n.tr("Merge windows"), selection: model.binding(\Settings.mergeMode)) {
                        ForEach(AppMergeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!settings.groupItemsByApp)
                    .accessibilityIdentifier("merge-mode")

                    toggle(L10n.tr("Show app name on merged items"), \Settings.showMergedAppName, id: "merged-name")
                        .disabled(!settings.groupItemsByApp || settings.mergeMode == .never)
                } header: {
                    sectionTitle(L10n.tr("Grouping & Merging"))
                }

                Section {
                    PerAppDisplaySettings(model: model)
                    toggle(L10n.tr("Show Display Style in right-click menu"), \Settings.showDisplayStyleMenu, id: "show-display-style-menu")
                } header: {
                    sectionTitle(L10n.tr("Per-App Display"))
                }

                Section {
                    toggle(
                        L10n.tr("Show app icons in Mission Control"),
                        \Settings.missionControlOverlays,
                        subtitle: L10n.tr("Hover over a window to show its close button."),
                        id: "mission-control-overlays"
                    )
                    toggle(L10n.tr("Middle-click to close window"), \Settings.middleClickClosesWindow, id: "middle-click-closes-window")
                } header: {
                    sectionTitle(L10n.tr("Actions"))
                }
            }
            .disabled(settings.appPanelOnlyMode)
        }
    }

    private var previews: some View {
        Group {
            if settings.appPanelOnlyMode {
                AppPanelOnlyBanner(title: L10n.tr("Window previews are unavailable in App Panel only mode.")) {
                    model.appPanelOnlyMode.wrappedValue = false
                }
            }

            Group {
                Section {
                    toggle(L10n.tr("Show previews on hover"), \Settings.previews, id: "preview-enabled")
                    slider(L10n.tr("Preview height"), model.binding(\Settings.previewHeight), range: PreviewLayout.heightRange, step: 10, id: "preview-height")
                        .disabled(!settings.previews)
                    if settings.previews {
                        HoverSample(height: settings.previewHeight, style: settings.style,
                                    showDelay: settings.previewShowDelay, hideDelay: settings.previewHideDelay)
                    }
                    Group {
                        slider(L10n.tr("Show delay"), model.binding(\Settings.previewShowDelay), range: 0...1500, step: 10, unit: "ms", id: "preview-show-delay")
                        slider(L10n.tr("Hide delay"), model.binding(\Settings.previewHideDelay), range: 0...1500, step: 10, unit: "ms", id: "preview-hide-delay")
                    }
                    .disabled(settings.appPanelOnlyMode || !settings.previews)
                    if settings.previews && !model.screenRecordingGranted {
                        VStack(alignment: .leading, spacing: 6) {
                            note(L10n.tr("Window previews need Screen Recording permission."))
                            Button(L10n.tr("Open Screen Recording Settings")) { model.controller.permissionGuide.begin(.previews) }
                                .accessibilityIdentifier("previews-open-screen-recording")
                        }
                    }
                } header: {
                    sectionTitle(L10n.tr("Hover Previews"))
                }

                Section {
                    Group {
                        Picker(L10n.tr("Thumbnail quality"), selection: model.binding(\Settings.previewSmallQuality)) {
                            ForEach(PreviewCaptureQuality.thumbnailOptions, id: \.self) { Text($0.thumbnailTitle).tag($0) }
                        }
                        .accessibilityIdentifier("preview-small-quality")

                        Picker(L10n.tr("Full-size quality"), selection: model.binding(\Settings.previewFullQuality)) {
                            ForEach(PreviewCaptureQuality.fullSizeOptions, id: \.self) { Text($0.fullSizeTitle).tag($0) }
                        }
                        .accessibilityIdentifier("preview-full-quality")

                        slider(L10n.tr("Full-size hover delay"), model.fullPreviewDelay, range: 0...2, step: 0.1, unit: "s", id: "preview-full-delay")
                    }
                    .disabled(!settings.previews)

                    toggle(
                        L10n.tr("Dim background during full-size preview"),
                        \Settings.previewFullBackdrop,
                        subtitle: L10n.tr("Softly dims other windows behind the full-size preview."),
                        id: "preview-full-backdrop"
                    )
                } header: {
                    sectionTitle(L10n.tr("Quality & Behavior"))
                }
            }
            .disabled(settings.appPanelOnlyMode)
        }
    }

    private var advanced: some View {
        Group {
            Section {
                Toggle(isOn: model.appPanelOnlyMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("App Panel only mode"))
                        Text(L10n.tr("Turns off the Taskbar, Window Previews, Stickies, and Taskbar shortcuts while keeping App Panel and Window Gestures active."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("app-panel-only-mode")

                if settings.appPanelOnlyMode {
                    note(L10n.tr("Tip: Pin ProperTaskbar to the macOS Dock to click its icon and open App Panel like Launchpad."))
                }
            } header: {
                sectionTitle(L10n.tr("Mode"))
            }

            Section {
                toggle(
                    L10n.tr("Preview image caching"),
                    \Settings.previewImageCaching,
                    subtitle: L10n.tr("Uses up to 128 MB. After 30 seconds of inactivity, only small snapshots for the enabled Window Switcher remain (up to 24 MB). Stage Manager protection is separate."),
                    id: "preview-image-caching"
                )
                .disabled(!settings.previews)
            } header: {
                sectionTitle(L10n.tr("Performance"))
            }
            .disabled(settings.appPanelOnlyMode)

            Section {
                Group {
                    toggle(
                        L10n.tr("Stage Manager compatibility"),
                        \Settings.previewStageManagerProtection,
                        subtitle: L10n.tr("Prevents distorted previews when Stage Manager is active."),
                        id: "preview-stage-manager-protection"
                    )
                    if model.controller.snapshots.protectedPreviewCount > 0 {
                        LabeledContent(
                            L10n.tr("Protected preview images"),
                            value: ByteCountFormatter.string(fromByteCount: Int64(model.controller.snapshots.protectedPreviewBytes), countStyle: .memory)
                        )
                        .accessibilityIdentifier("preview-protected-cache-usage")
                    }
                }
                .disabled(settings.appPanelOnlyMode || !settings.previews)

                Toggle(L10n.tr("Match Rectangle's bottom gap"), isOn: model.rectangleEnabled)
                    .toggleStyle(.switch)
                    .disabled(settings.appPanelOnlyMode || !model.rectangleAvailable)
                    .accessibilityIdentifier("rectangle-compatibility")
                Toggle(L10n.tr("Restart Rectangle automatically"), isOn: model.binding(\Settings.autoRestartRectangle))
                    .toggleStyle(.switch)
                    .disabled(settings.appPanelOnlyMode || (!model.rectangleAvailable && !model.restartAvailable))
                    .accessibilityIdentifier("rectangle-auto-restart")
                note(model.rectangleSummary)
                HStack(spacing: 8) {
                    if model.rectangleExternalChange {
                        Button(L10n.tr("Use Taskbar Gap")) { model.reapplyRectangleGap() }
                            .disabled(settings.appPanelOnlyMode || !model.rectangleCanReapply)
                            .accessibilityIdentifier("rectangle-reapply-gap")
                    }
                    Button(L10n.tr("Restart Rectangle")) { model.restartRectangleNow() }
                        .disabled(!model.restartAvailable)
                        .accessibilityIdentifier("rectangle-restart-now")
                }
            } header: {
                sectionTitle(L10n.tr("Compatibility"))
            }

            Section {
                toggle(L10n.tr("Smooth preview-to-window transition"), \Settings.previewSmoothTransition, id: "preview-smooth-transition")
            } header: {
                sectionTitle(L10n.tr("Preview Behavior"))
            }
            .disabled(settings.appPanelOnlyMode || !settings.previews)
        }
    }

    private var launchpad: some View {
        Group {
            Section {
                PanelSample(
                    configuration: settings.shelfConfiguration,
                    appearance: settings.shelfAppearance,
                    motion: settings.shelfAnimation,
                    style: settings.style,
                    alignment: settings.barAlignment,
                    showAppsLabel: settings.showAppsLabel,
                    liveAnchor: model.shelfPreviewAnchor,
                    fallbackScreenWidth: model.sampleScreenWidth
                )
                Picker(L10n.tr("Appearance"), selection: model.binding(\Settings.shelfAppearance)) {
                    ForEach(ShelfAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("shelf-appearance")
                Picker(L10n.tr("Animation"), selection: model.binding(\Settings.shelfAnimation)) {
                    ForEach(ShelfAnimation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(settings.appPanelOnlyMode)
                .accessibilityIdentifier("shelf-animation")
                if settings.appPanelOnlyMode {
                    note(L10n.tr("Uses a centered zoom and fade animation in App Panel only mode."))
                }
                toggle(
                    L10n.tr("Show notification badges"),
                    \Settings.shelfNotificationBadges,
                    subtitle: L10n.tr("Only available for apps shown in the Dock (pinned or running)."),
                    id: "shelf-notification-badges"
                )
                toggle(L10n.tr("Show Most used in List"), \Settings.shelfShowMostUsed, id: "shelf-show-most-used")
            } header: {
                VStack(alignment: .leading, spacing: 18) {
                    if model.aiAvailability.shouldShowEntry && !settings.dismissedAICategoryBanner {
                        ShelfAIHeroBanner(
                            availability: model.aiAvailability,
                            appCount: model.categoryManagerApplications.count,
                            ready: model.categoryControlsReady,
                            organize: { model.owner?.showAIOrganizer() },
                            dismiss: {
                                settings.dismissedAICategoryBanner = true
                                model.refresh()
                            }
                        )
                        .textCase(nil)
                    }
                    sectionTitle(L10n.tr("Appearance"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Picker(L10n.tr("Density"), selection: model.binding(\Settings.shelfConfiguration.density)) {
                    ForEach(ShelfDensity.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("shelf-density")
            } header: {
                sectionTitle(L10n.tr("Grid"))
            }

            Section {
                SettingsDisclosure(title: L10n.tr("Panel size"), symbol: "arrow.up.left.and.arrow.down.right") {
                    slider(L10n.tr("Width"), model.binding(\Settings.shelfConfiguration.width), range: 760...1440, step: 10, id: "shelf-setting-2")
                    slider(L10n.tr("Height"), model.binding(\Settings.shelfConfiguration.height), range: 570...1000, step: 10, id: "shelf-setting-3")
                    Button(L10n.tr("Reset Size & Grid")) { model.resetGrid() }
                        .accessibilityIdentifier("shelf-reset-grid")
                }
            }

            Section {
                Picker(L10n.tr("Grouping"), selection: model.categoryGrouping) {
                    ForEach(ShelfCategoryGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("category-grouping")
                .disabled(!model.categoryControlsReady)

                if model.customCategories {
                    Picker(L10n.tr("Newly installed apps"), selection: model.newApplicationGrouping) {
                        ForEach(model.visibleNewApplicationGroupings, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("category-new-apps")
                    .disabled(!model.categoryControlsReady)

                    Button(L10n.tr("Reset Categories…")) { model.owner?.confirmCategoryReset() }
                        .accessibilityIdentifier("category-reset")
                        .disabled(!model.categoryControlsReady)
                }

                if model.aiAvailability.shouldShowEntry {
                    Button(L10n.tr("Organize with Apple Intelligence…")) { model.owner?.showAIOrganizer() }
                        .accessibilityIdentifier("category-ai-organize")
                        .disabled(!model.categoryControlsReady || !model.aiAvailability.isAvailable)
                    if let reason = model.aiAvailability.unavailableReason {
                        note(reason).accessibilityIdentifier("category-ai-status")
                    }
                } else if model.customCategories,
                          model.controller.shelf.categorySnapshot.state.newApplications == .appleIntelligence {
                    note(L10n.tr("Apple Intelligence is unavailable on this Mac. New apps will be placed in Other."))
                        .accessibilityIdentifier("category-ai-status")
                }

                Button(L10n.tr("Manage Apps & Categories…")) { model.owner?.showCategoryManager() }
                    .accessibilityIdentifier("category-manage")
                    .disabled(!model.categoryControlsReady)

                if let status = model.categoryStatus {
                    note(status).accessibilityIdentifier("category-status")
                    if model.controller.shelf.categorySnapshot.loadError != nil {
                        Button(L10n.tr("Retry Loading Categories")) {
                            Task {
                                await model.controller.shelf.retryCategoryLoad()
                                model.refresh()
                            }
                        }
                        .disabled(model.controller.shelf.categoryBusy)
                    }
                }
            } header: {
                sectionTitle(L10n.tr("Categories"))
            }
        }
    }

    private var gestures: some View {
        Group {
            WindowGestureSettingsSection(model: model)

            Section {
                toggle(L10n.tr("Pinch gesture (4 or 5 fingers)"), \Settings.shelfGestureEnabled, id: "shelf-gesture-enabled")
                Picker(L10n.tr("Open on"), selection: model.binding(\Settings.shelfGestureDisplay)) {
                    ForEach(ShelfGestureDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!settings.shelfGestureEnabled)
                .accessibilityIdentifier("shelf-gesture-display")

                switch model.shelfGestureFeedback {
                case .none:
                    EmptyView()
                case .note(let message):
                    note(message)
                        .accessibilityIdentifier("shelf-gesture-status")
                case .warning(let message):
                    appPanelPinchWarningBanner(message: message)
                }
            } header: {
                sectionTitle(L10n.tr("App Panel Pinch"))
            }

            WindowGestureExclusionsSection(model: model)
        }
    }

    private func appPanelPinchWarningBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shelf-gesture-status")

                if model.controller.globalGesture.awaitingPermission {
                    Button(L10n.fmt("Open %@ Settings", WindowControlPermission.name)) { model.controller.permissionGuide.begin(.windows) }
                        .accessibilityIdentifier("shelf-gesture-permission")
                } else if !model.controller.globalGesture.registered,
                          model.controller.canRetryOpeningGesture {
                    Button(L10n.tr("Retry Gesture")) {
                        model.controller.retryOpeningGesture()
                        model.refresh()
                    }
                    .accessibilityIdentifier("shelf-gesture-retry")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var runningApps: some View {
        Group {
            if settings.appPanelOnlyMode {
                AppPanelOnlyBanner(title: L10n.tr("Running Apps is unavailable in App Panel only mode.")) {
                    model.appPanelOnlyMode.wrappedValue = false
                }
            }

            Group {
                Section {
                    toggle(
                        L10n.tr("Show Running Apps button"),
                        \Settings.runningAppsEnabled,
                        id: "running-apps-enabled"
                    )

                    Picker(L10n.tr("Open on"), selection: model.binding(\Settings.runningAppsOpenTrigger)) {
                        ForEach(PopoverOpenTrigger.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!settings.runningAppsEnabled)
                    .accessibilityIdentifier("running-apps-open-trigger")

                    toggle(
                        L10n.tr("Show running app count"),
                        \Settings.runningAppsShowCountBadge,
                        id: "running-apps-show-count"
                    )
                    .disabled(!settings.runningAppsEnabled)
                } header: {
                    sectionTitle(L10n.tr("Running Apps"))
                }

                if #available(macOS 27.0, *) {
                    Section {
                        toggle(
                            L10n.tr("Stop background activity when quitting"),
                            \Settings.stopBackgroundOnQuit,
                            subtitle: L10n.tr("Quitting an app from Running Apps, the taskbar, or window previews also stops any background helper processes it leaves running."),
                            id: "stop-background-on-quit"
                        )
                    } header: {
                        sectionTitle(L10n.tr("Quitting"))
                    }
                }

                Section {
                    KeptOnQuitWindowlessSettings(model: model)
                } header: {
                    sectionTitle(L10n.tr("Kept on Quit Windowless"))
                }

                Section {
                    HStack {
                        Text(L10n.tr("Toggle Running Apps"))
                        Spacer()
                        Text(model.controller.globalShortcut.runningAppsSummaryStatus)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityIdentifier("running-apps-shortcuts-status")

                    Button(L10n.tr("Configure in Shortcuts…")) {
                        model.owner?.navigation.select(.shortcuts)
                    }
                    .accessibilityIdentifier("running-apps-open-shortcuts-tab")
                } header: {
                    sectionTitle(L10n.tr("Shortcuts"))
                }
            }
            .disabled(settings.appPanelOnlyMode)
        }
    }

    private var stickies: some View {
        Group {
            if settings.appPanelOnlyMode {
                AppPanelOnlyBanner(title: L10n.tr("Stickies is unavailable in App Panel only mode.")) {
                    model.appPanelOnlyMode.wrappedValue = false
                }
            }

            Group {
                Section {
                    toggle(
                        L10n.tr("Enable Stickies"),
                        \Settings.stickiesEnabled,
                        subtitle: L10n.tr("Adds a Stickies icon next to Apps on the taskbar. Hover to browse notes or click to edit inline with Markdown."),
                        id: "stickies-enabled"
                    )

                    Picker(L10n.tr("Open on"), selection: model.binding(\Settings.stickiesOpenTrigger)) {
                        ForEach(PopoverOpenTrigger.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!settings.stickiesEnabled)
                    .accessibilityIdentifier("stickies-open-trigger")
                } header: {
                    sectionTitle(L10n.tr("Stickies"))
                }

                Section {
                    HStack {
                        Text(L10n.tr("Global shortcuts"))
                        Spacer()
                        Text(model.controller.globalShortcut.stickiesSummaryStatus)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityIdentifier("stickies-shortcuts-status")

                    Button(L10n.tr("Configure in Shortcuts…")) {
                        model.owner?.navigation.select(.shortcuts)
                    }
                    .accessibilityIdentifier("stickies-open-shortcuts-tab")
                } header: {
                    sectionTitle(L10n.tr("Shortcuts"))
                }

                Section {
                    Picker(L10n.tr("Card size"), selection: model.binding(\Settings.stickiesCardSize)) {
                        ForEach(StickyCardSize.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("stickies-card-size")
                    StickySample(size: settings.stickiesCardSize, height: settings.stickiesCardHeight, dark: settings.style.dark)
                } header: {
                    sectionTitle(L10n.tr("Appearance"))
                }

                Section {
                    LabeledContent(L10n.tr("Saved stickies"), value: "\(model.stickiesCount)")
                        .accessibilityIdentifier("stickies-count")

                    if let loadError = model.stickiesLoadError {
                        note(loadError)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("stickies-load-error")
                        Button(L10n.tr("Retry Loading Stickies")) {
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
                        Button(L10n.tr("Retry Saving Stickies")) {
                            Task {
                                await model.controller.stickies.retrySave()
                                model.refresh()
                            }
                        }
                        .accessibilityIdentifier("stickies-retry-save")
                    }

                    HStack(spacing: 10) {
                        Button(L10n.tr("Import…")) { model.controller.stickies.importStickies(from: model.owner?.window) }
                            .accessibilityIdentifier("stickies-import")
                        Button(L10n.tr("Export…")) { model.controller.stickies.exportStickies(from: model.owner?.window) }
                            .disabled(model.stickiesLoadError != nil)
                            .accessibilityIdentifier("stickies-export")
                    }

                    if !model.stickiesStatusMessage.isEmpty {
                        note(model.stickiesStatusMessage)
                            .accessibilityIdentifier("stickies-status-message")
                    }
                } header: {
                    sectionTitle(L10n.tr("Data"))
                }
            }
            .disabled(settings.appPanelOnlyMode)
        }
    }
}
