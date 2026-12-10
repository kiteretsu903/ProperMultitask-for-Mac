import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

struct ShelfCategoryManagerData {
    let applications: [ShelfApplication]
    let layout: ShelfCategoryLayout
    let members: [String:[ShelfApplication]]
    let names: [String:String]
    let hiddenApplications: Set<String>
    init(applications: [ShelfApplication], layout: ShelfCategoryLayout, hiddenApplications: Set<String> = []) {
        self.applications = applications; self.layout = layout
        self.hiddenApplications = hiddenApplications
        let grouped = Dictionary(grouping:applications) { layout.assignments[$0.id] ?? ShelfCategoryLayout.otherID }
        let byID = Dictionary(uniqueKeysWithValues:applications.map { ($0.id,$0) })
        members = grouped.mapValues { values in
            let group = layout.assignments[values[0].id] ?? ShelfCategoryLayout.otherID
            return layout.orderedApplications(values.map(\.id),in:group).compactMap { byID[$0] }
        }
        names = Dictionary(uniqueKeysWithValues:layout.groups.map { ($0.id,$0.name) })
    }
    func groupName(for app: String) -> String? { layout.assignments[app].flatMap { names[$0] } }
}

/// Bind the native forms to the existing settings and action paths. No second
/// preference store, and no per-refresh invalidation when nothing changed.
@MainActor final class SettingsPanelModel: ObservableObject {
    let settings: Settings
    weak var controller: TaskbarController?
    weak var owner: SettingsWindow?
    @Published private(set) var revision = 0
    @Published var excludedAppError = ""
    let excludedAppMetadata = ExcludedAppMetadataLoader()
    private var fingerprint = ""
    init(settings: Settings, controller: TaskbarController? = nil) {
        self.settings = settings; self.controller = controller
        excludedAppMetadata.changed = { [weak self] in self?.objectWillChange.send() }
    }
    func binding<Value>(_ key: ReferenceWritableKeyPath<Settings,Value>) -> Binding<Value> {
        Binding(get:{ self.settings[keyPath:key] },set:{ value in
            if key == \Settings.groupItemsByApp, let grouped = value as? Bool, let controller = self.controller {
                controller.setGroupItemsByApp(grouped)
            } else { self.settings[keyPath:key] = value }
            self.refresh()
        })
    }
    var overlay: Binding<Double> {
        Binding(get:{ self.settings.backgroundOpacity*100 },set:{ self.settings.backgroundOpacity = $0/100; self.refresh() })
    }
    var selectionStrength: Binding<Double> {
        Binding(get:{ self.settings.selectionStrength*100 },set:{ self.settings.selectionStrength = $0/100; self.refresh() })
    }
    var selectionColor: Binding<Color> {
        Binding(get:{ Color(nsColor:SelectionTint.color(hex:self.settings.selectionCustomColor) ?? .controlAccentColor) },set:{
            self.settings.selectionCustomColor = SelectionTint.hex(NSColor($0)); self.refresh()
        })
    }
    var revealDelay: Binding<Double> {
        Binding(get:{ self.settings.fullscreenRevealDelay*1000 },set:{ self.settings.fullscreenRevealDelay = ($0/100).rounded()/10; self.refresh() })
    }
    var fullPreviewDelay: Binding<Double> {
        Binding(get:{ self.settings.previewFullDelay/1000 },set:{ self.settings.previewFullDelay = $0*1000; self.refresh() })
    }
    var previewCacheUsage: String {
        guard settings.previewCacheBudget != .off else { return "Off" }
        let bytes = controller?.snapshots.cachedBytes ?? 0
        return String(format:"%.1f MiB of %d MiB",Double(bytes)/1048576,settings.previewCacheBudget.rawValue)
    }
    func clearPreviewCache() { controller?.snapshots.clearCachedImages(); refresh() }
    func grid(_ key: WritableKeyPath<ShelfConfiguration,Int>) -> Binding<Double> {
        Binding(get:{ Double(self.settings.shelfConfiguration[keyPath:key]) },set:{ value in
            var config = self.settings.shelfConfiguration; config[keyPath:key] = Int(value.rounded())
            self.settings.shelfConfiguration = config; self.refresh()
        })
    }
    func dimension(_ key: WritableKeyPath<ShelfConfiguration,Double>) -> Binding<Double> {
        Binding(get:{ self.settings.shelfConfiguration[keyPath:key] },set:{ value in
            var config = self.settings.shelfConfiguration; config[keyPath:key] = (value/10).rounded()*10
            self.settings.shelfConfiguration = config; self.refresh()
        })
    }
    func resetGrid() { settings.shelfConfiguration = .init(); refresh() }
    var categoryGrouping: Binding<ShelfCategoryGrouping> {
        Binding(get:{ self.controller?.shelf.categorySnapshot.state.grouping ?? .automatic },set:{
            self.changeCategories(.grouping($0))
        })
    }
    var newApplicationGrouping: Binding<ShelfNewApplicationGrouping> {
        Binding(get:{ self.controller?.shelf.categorySnapshot.state.newApplications ?? .metadata },set:{
            self.changeCategories(.newApplications($0))
        })
    }
    var customCategories: Bool { controller?.shelf.customCategories ?? false }
    var categoryControlsReady: Bool { controller?.shelf.categoryControlsReady ?? false }
    var categoryManagerLayout: ShelfCategoryLayout? {
        guard let shelf = controller?.shelf else { return nil }
        if shelf.customCategories { return shelf.categorySnapshot.state.custom }
        return .baseline(ShelfLibrary.categoryApplications(shelf.categoryApplications))
    }
    var categoryGroups: [ShelfCategoryGroup] { categoryManagerLayout?.groups ?? [] }
    var categoryManagerApplications: [ShelfApplication] { controller?.shelf.categoryApplications ?? [] }
    var categoryManagerData: ShelfCategoryManagerData {
        let applications = categoryManagerApplications
        let layout = customCategories ? controller?.shelf.categorySnapshot.state.custom : nil
        return .init(applications:applications,layout:layout ?? .baseline(ShelfLibrary.categoryApplications(applications)),
                     hiddenApplications:controller?.shelf.categorySnapshot.state.hiddenApplications ?? [])
    }
    var categoryStatus: String? {
        guard let shelf = controller?.shelf else { return nil }
        if let error = shelf.categoryError { return error }
        if shelf.categoryBusy { return "Saving groups…" }
        return shelf.categoryControlsReady ? nil : "Scanning installed apps…"
    }
    func changeCategories(_ command: ShelfCategoryCommand, completion: ((Bool) -> Void)? = nil) {
        guard let shelf = controller?.shelf, shelf.categoryControlsReady else { completion?(false); return }
        Task { [weak self] in
            let success = await shelf.changeCategories(command)
            self?.refresh(); completion?(success)
        }
    }
    var rectangleEnabled: Binding<Bool> {
        Binding(get:{ self.controller?.rectangle.enabled ?? false },set:{ value in
            guard let controller = self.controller else { return }
            controller.rectangle.setEnabled(value,controller:controller); self.refresh()
        })
    }
    var rectangleAvailable: Bool {
        guard let r = controller?.rectangle else { return false }
        return r.canEnable || (r.enabled && !r.restarting)
    }
    var rectangleSummary: String { controller.map { $0.rectangle.summary($0) } ?? "Rectangle is not available." }
    var restartAvailable: Bool { controller.map { $0.rectangle.needsRestart && !$0.rectangle.restarting } ?? false }
    var loginStartup: Binding<Bool> {
        Binding(get:{ self.controller?.loginLaunch.enabled ?? false },set:{ self.controller?.loginLaunch.setEnabled($0); self.refresh() })
    }
    var shortcutNeedsRecovery: Bool {
        guard let c = controller else { return false }
        return c.globalShortcut.restorationRequired || (settings.shelfShortcutEnabled && !c.globalShortcut.registered && c.globalShortcut.status != "Paused")
    }
    var runningSummary: String {
        guard let c = controller else { return "Status unavailable" }
        let limited = !accessibilityGranted || (settings.previews && !screenRecordingGranted)
        let inputIssue = shortcutNeedsRecovery ||
            (settings.shelfGestureEnabled && c.globalGesture.needsAttention && c.globalGesture.status != "Paused")
        return limited || inputIssue || c.loginLaunch.needsApproval || c.loginLaunch.error != nil
            ? "Running — attention needed" : "Running normally"
    }
    var accessibilityGranted: Bool { AXIsProcessTrusted() }
    var screenRecordingGranted: Bool { controller?.snapshots.permitted ?? CGPreflightScreenCaptureAccess() }
    var status: String {
        guard let c = controller else { return "" }
        if !c.notice.isEmpty { return c.notice }
        return settings.keepTaskbarSpaceClear && !settings.autoHideTaskbar
            ? "Fill/snap adjustment is on. \(c.workArea.pausedCount) conflicting windows paused."
            : "The taskbar overlays the bottom edge. Dock settings are unchanged."
    }
    func refresh() {
        let s = settings
        excludedAppMetadata.request(s.excludedTaskbarApps)
        let values: [String] = [
            "\(s.theme)|\(s.backgroundOpacity)|\(s.layout)|\(s.barSize)|\(s.alignment)|\(s.buttonWidth)|\(s.renderingMode)",
            "\(s.floatingGap)|\(s.floatingCapsuleGap)|\(s.showAppsLabel)|\(s.groupItemsByApp)|\(s.mergeMode)|\(s.showMergedAppName)|\(s.edgeToEdgeAppIcons)",
            "\(s.autoHideTaskbar)|\(s.allSpaces)|\(s.fullscreenRevealDelay)|\(s.keepTaskbarSpaceClear)",
            "\(s.previews)|\(s.previewHeight)|\(s.previewShowDelay)|\(s.previewHideDelay)|\(s.previewSmallQuality)|\(s.previewFullQuality)|\(s.previewFullDelay)|\(s.previewCacheLifespan)|\(s.previewSmoothTransition)|\(s.previewStageManagerProtection)|\(s.previewCacheBudget)|\(controller?.snapshots.cachedBytes ?? 0)|\(controller?.snapshots.protectedPreviewBytes ?? 0)",
            "\(s.shelfAppearance)|\(s.shelfAnimation)|\(s.shelfConfiguration)",
            "\(controller?.shelf.categoryUIRevision ?? 0)",
            "\(s.itemWidthMode)|\(s.keepItemWidthsStable)",
            "\(s.selectionTintMode)|\(s.selectionCustomColor)|\(s.selectionStrength)",
            s.excludedTaskbarApps.joined(separator:"|"),
            "\(accessibilityGranted)|\(screenRecordingGranted)|\(rectangleAvailable)|\(restartAvailable)",
            rectangleSummary,status,runningSummary,controller?.loginLaunch.status ?? "",
            "\(controller?.displays.count ?? 0)|\(controller?.panels.count ?? 0)",
            "\(s.shelfShortcutEnabled)|\(s.shelfShortcutMode.rawValue)|\(s.shelfShortcut?.title ?? "")|\(controller?.globalShortcut.status ?? "")",
            "\(s.shelfGestureEnabled)|\(s.shelfGestureDisplay)|\(controller?.globalGesture.status ?? "")"
        ]
        let next = values.joined(separator:"\n")
        guard next != fingerprint else { return }
        fingerprint = next; revision &+= 1
    }
}

@MainActor struct SettingsDisclosure<Content: View>: View {
    let title: String
    let symbol: String
    var expansionHeight: CGFloat = 0
    var onExpansion: (Bool) -> Void = { _ in }
    @ViewBuilder let content: () -> Content
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            Button {
                let isExpanded = !expanded
                withAnimation(reduceMotion ? nil : .easeInOut(duration:0.18)) { expanded = isExpanded }
                // Let SwiftUI commit the new form content before AppKit resizes its host.
                DispatchQueue.main.async { onExpansion(isExpanded) }
            } label: {
                HStack(spacing:8) {
                    Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold))
                        .foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 90 : 0)).frame(width:12)
                    Label(title,systemImage:symbol)
                    Spacer(minLength:0)
                }.frame(minHeight:20).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("settings-disclosure-"+symbol)
            if expanded {
                VStack(alignment:.leading,spacing:12) { content() }
                    .padding(.top,12).padding(.leading,20).transition(.opacity)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
            .onChange(of:expansionHeight) { _, _ in
                if expanded { DispatchQueue.main.async { onExpansion(true) } }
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
            case .advanced: advanced
            }
        }.formStyle(.grouped)
            .frame(minWidth:520)
            .accessibilityIdentifier("settings-page-"+page.rawValue)
    }
    private func disclosure<Content: View>(_ title: String, symbol: String, extraHeight: CGFloat,
                                           @ViewBuilder content: @escaping () -> Content) -> some View {
        SettingsDisclosure(title:title,symbol:symbol,expansionHeight:extraHeight,onExpansion:{ expanded in
            model.owner?.setExpansionHeight(page:page,key:symbol,height:expanded ? extraHeight : 0)
        },content:content)
    }
    private func note(_ value: String) -> some View {
        Text(value).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    private func toggle(_ title: String, _ key: ReferenceWritableKeyPath<Settings,Bool>, id: String) -> some View {
        Toggle(title,isOn:model.binding(key)).toggleStyle(.switch).accessibilityIdentifier(id)
    }
    private func slider(_ title: String, _ value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1,
                        unit: String = "pt", id: String) -> some View {
        HStack(spacing:12) {
            Text(title)
            Spacer(minLength:12)
            Slider(value:Binding(get:{ value.wrappedValue },set:{ value.wrappedValue = min(range.upperBound,max(range.lowerBound,($0/step).rounded()*step)) }),in:range)
                .labelsHidden().frame(width:160).accessibilityLabel(title).accessibilityIdentifier(id)
            Text("\(step < 1 ? value.wrappedValue.formatted(.number.precision(.fractionLength(1))) : String(Int(value.wrappedValue.rounded())))\(unit.isEmpty || unit == "%" ? "" : " ")\(unit)")
                .monospacedDigit().foregroundStyle(.secondary).frame(width:56,alignment:.trailing)
        }
    }
    private var taskbar: some View {
        Group {
            Section {
                Picker("Appearance",selection:model.binding(\Settings.theme)) {
                    Text("Follow System").tag("system"); Text("Dark").tag("black"); Text("Light").tag("white")
                }.accessibilityIdentifier("taskbar-theme")
                VStack(alignment:.leading,spacing:5) {
                    slider("Overlay opacity",model.overlay,range:0...100,unit:"%",id:"overlay-opacity")
                    note("Adds a dark or light tint over the background.")
                }
            }
            Section {
                Picker("Style",selection:model.binding(\Settings.layout)) {
                    ForEach(TaskbarLayout.allCases,id:\.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("taskbar-layout")
                Picker("Size",selection:model.binding(\Settings.barSize)) {
                    ForEach(TaskbarSize.allCases,id:\.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("bar-size")
                Picker("Alignment",selection:model.binding(\Settings.alignment)) {
                    Text("Left").tag(TaskbarAlignment.left); Text("Center").tag(TaskbarAlignment.center)
                }.accessibilityIdentifier("taskbar-alignment")
                Picker("Item width",selection:model.binding(\Settings.itemWidthMode)) {
                    ForEach(TaskbarWidthMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("item-width-mode")
                slider(settings.itemWidthMode == .adaptive ? "Maximum width" : "Capsule width",model.binding(\Settings.buttonWidth),range:Settings.buttonWidthRange,id:"button-width")
                if settings.itemWidthMode == .adaptive {
                    VStack(alignment:.leading,spacing:5) {
                        toggle("Keep item widths stable",\Settings.keepItemWidthsStable,id:"stable-item-widths")
                        note("Size items when they first appear, then keep their widths as titles change.")
                    }
                }
            }
            Section {
                disclosure("Selected item",symbol:"paintpalette",extraHeight:settings.selectionTintMode.settingsHeight) {
                    Picker("Tint",selection:model.binding(\Settings.selectionTintMode)) {
                        ForEach(SelectionTintMode.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("selection-tint-source")
                    if settings.selectionTintMode == .custom {
                        ColorPicker("Custom color",selection:model.selectionColor,supportsOpacity:false)
                            .accessibilityIdentifier("selection-tint-color")
                    }
                    if settings.selectionTintMode != .disabled {
                        slider("Tint strength",model.selectionStrength,range:0...100,unit:"%",id:"selection-tint-strength")
                    }
                }
            }
            Section {
                disclosure("Spacing & icons",symbol:"arrow.left.and.right",extraHeight:140) {
                    slider("Outer margins",model.binding(\Settings.floatingGap),range:0...24,id:"outer-margins")
                    slider("Between capsules",model.binding(\Settings.floatingCapsuleGap),range:0...TaskbarSpacing.maximumCapsuleGap,id:"capsule-gap")
                    toggle("Icons fill capsule height",\Settings.edgeToEdgeAppIcons,id:"edge-icons")
                    note("When off, app icons use 80% of the capsule height.")
                }
            }
            Section {
                toggle("Show Apps label",\Settings.showAppsLabel,id:"show-apps-label")
                toggle("Group windows by app",\Settings.groupItemsByApp,id:"group-items")
                Picker("Merge windows",selection:model.binding(\Settings.mergeMode)) {
                    ForEach(AppMergeMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }.disabled(!settings.groupItemsByApp).accessibilityIdentifier("merge-mode")
                toggle("Show app name on merged items",\Settings.showMergedAppName,id:"merged-name")
                    .disabled(!settings.groupItemsByApp || settings.mergeMode == .never)
            }
            Section {
                disclosure("Excluded apps",symbol:"app.badge",extraHeight:250) {
                    ExcludedAppsSettings(model:model)
                }
            }
        }
        .onChange(of:settings.itemWidthMode) { _, mode in
            model.owner?.setExpansionHeight(page:.taskbar,key:"adaptive-widths",height:mode == .adaptive ? 65 : 0)
        }
        .onAppear {
            model.owner?.setExpansionHeight(page:.taskbar,key:"adaptive-widths",height:settings.itemWidthMode == .adaptive ? 65 : 0)
        }
    }
    private var windows: some View {
        Group {
            Section {
                toggle("Auto-hide outside fullscreen",\Settings.autoHideTaskbar,id:"auto-hide")
                toggle("Show windows from all desktops",\Settings.allSpaces,id:"all-spaces")
                VStack(alignment:.leading,spacing:5) {
                    slider("Reveal delay",model.revealDelay,range:0...3000,step:100,unit:"ms",id:"reveal-delay")
                    note("Hold the pointer at the bottom edge to reveal the taskbar.")
                }
            }
            Section {
                VStack(alignment:.leading,spacing:5) {
                    toggle("Keep maximized windows clear",\Settings.keepTaskbarSpaceClear,id:"work-area")
                    note("Applies to fill and snap actions. Paused during auto-hide.")
                    note(model.status)
                }
            }
            Section {
                disclosure("Rectangle compatibility",symbol:"rectangle.split.2x2",extraHeight:110) {
                    Toggle("Match Rectangle’s bottom gap",isOn:model.rectangleEnabled).toggleStyle(.switch)
                        .disabled(!model.rectangleAvailable).accessibilityIdentifier("rectangle-compatibility")
                    note("The previous gap is restored when disabled.")
                    note(model.rectangleSummary)
                    Button("Restart Rectangle…") { model.owner?.restartRectangle() }.disabled(!model.restartAvailable)
                }
            }
        }
    }
    private var previews: some View {
        Group {
            Section {
                toggle("Show previews on hover",\Settings.previews,id:"preview-enabled")
                VStack(alignment:.leading,spacing:5) {
                    slider("Preview height",model.binding(\Settings.previewHeight),range:PreviewLayout.heightRange,step:10,id:"preview-height")
                    note("Width follows each window’s proportions.")
                }
            }
            Section {
                toggle("Protect previews from Stage Manager distortion",\Settings.previewStageManagerProtection,id:"preview-stage-manager-protection")
                note("Keep the last clear image when Stage Manager returns a shrunken or nearly empty capture. Bring a window to the front once if its preview is missing. On by default; active only when system Stage Manager is on.")
                note("Active only while system Stage Manager is on, checked when opening or switching previews, or when window focus changes. The last clear thumbnail and full-size image stay in memory, exempt from normal cache limits, expiry, Clear cache and memory reclamation. No disk backups. Protected images can exceed the chosen cache limit; released when the window closes, protection is turned off, Stage Manager is detected off or the app quits.")
                if let snapshots=model.controller?.snapshots, snapshots.protectedPreviewCount > 0 {
                    LabeledContent("Protected preview images",value:ByteCountFormatter.string(fromByteCount:Int64(snapshots.protectedPreviewBytes),countStyle:.memory))
                        .accessibilityIdentifier("preview-protected-cache-usage")
                }
                Picker("Thumbnail quality",selection:model.binding(\Settings.previewSmallQuality)) {
                    ForEach(PreviewCaptureQuality.thumbnailOptions,id:\.self) { Text($0.thumbnailTitle).tag($0) }
                }.accessibilityIdentifier("preview-small-quality")
                Picker("Full-size quality",selection:model.binding(\Settings.previewFullQuality)) {
                    ForEach(PreviewCaptureQuality.fullSizeOptions,id:\.self) { Text($0.fullSizeTitle).tag($0) }
                }.accessibilityIdentifier("preview-full-quality")
                slider("Full-size hover delay",model.fullPreviewDelay,range:0...2,step:0.1,unit:"s",id:"preview-full-delay")
                note("Hold over a thumbnail to see the window at its actual size. It appears when its image is ready.")
                VStack(alignment:.leading,spacing:5) {
                    toggle("Smooth preview-to-window transition",\Settings.previewSmoothTransition,id:"preview-smooth-transition")
                    note("Keep the full-size preview visible until the window is ready. Turn off if switching windows freezes or feels delayed.")
                }
            }
            Section {
                Picker("Preview memory limit",selection:model.binding(\Settings.previewCacheBudget)) {
                    ForEach(PreviewCacheBudget.allCases,id:\.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("preview-cache-budget")
                if settings.previewCacheBudget != .off {
                    LabeledContent("Cached images",value:model.previewCacheUsage)
                        .accessibilityIdentifier("preview-cache-usage")
                    Button("Clear preview cache") { model.clearPreviewCache() }
                        .disabled((model.controller?.snapshots.cachedBytes ?? 0) == 0)
                        .accessibilityIdentifier("preview-cache-clear")
                    note("This limit and Clear cache apply to the regular in-memory preview cache. While Stage Manager protection is active, its last clear images are exempt from the limit, expiry, clearing and memory reclamation. All preview images stay in memory; nothing is backed up to disk. The limit does not bound the app’s total memory.")
                    slider("Image cache lifespan",model.binding(\Settings.previewCacheLifespan),range:0...60,step:10,unit:"s",id:"preview-cache-lifespan")
                    note("Reuse captures within this interval. Zero captures a fresh image on each request.")
                }
            }
            Section {
                disclosure("Timing",symbol:"clock",extraHeight:100) {
                    slider("Show delay",model.binding(\Settings.previewShowDelay),range:0...1500,step:10,unit:"ms",id:"preview-show-delay")
                    slider("Hide delay",model.binding(\Settings.previewHideDelay),range:0...1500,step:10,unit:"ms",id:"preview-hide-delay")
                    note("On first hover, the preview also waits for its image to be ready.")
                }.disabled(!settings.previews)
            }
        }
    }
    private var launchpad: some View {
        Group {
            Section("Open App Panel") {
                toggle("Global keyboard shortcut",\Settings.shelfShortcutEnabled,id:"shelf-shortcut-enabled")
                Picker("Mode",selection:model.binding(\Settings.shelfShortcutMode)) {
                    ForEach(ShelfShortcutMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }.disabled(!settings.shelfShortcutEnabled).accessibilityIdentifier("shelf-shortcut-mode")
                if settings.shelfShortcutMode == .custom {
                    HStack {
                        Text("Shortcut"); Spacer()
                        ShelfShortcutRecorder(value:settings.shelfShortcut,changed:{ settings.shelfShortcut = $0; model.refresh() },
                                              recordingChanged:{ model.controller?.recordOpeningShortcut($0) })
                            .frame(width:170,height:28)
                        Button("Reset to F4") { settings.shelfShortcut = nil; model.refresh() }
                            .accessibilityIdentifier("shelf-shortcut-default")
                    }.disabled(!settings.shelfShortcutEnabled)
                }
                note(model.controller?.globalShortcut.status ?? "Off")
                    .accessibilityIdentifier("shelf-shortcut-status")
                if model.controller?.canRetryOpeningShortcut == true {
                    Button("Retry Shortcut") {
                        model.controller?.retryOpeningShortcut()
                        model.refresh()
                    }.accessibilityIdentifier("shelf-shortcut-retry")
                }
                if settings.shelfShortcutMode == .custom {
                    note("Opens on the pointer’s display, ready to search. Press again to close. When enabled, replaces the matching Launchpad shortcut; disabling, switching modes, or quitting restores it.")
                    note("Record a keyboard shortcut or a standard function key such as F4. If the key performs a system action, use Fn/Globe to send the function key.")
                } else {
                    note("Opens on the pointer’s display, ready to search. Double-tap Right ⌘ again to close. Left ⌘ and ⌘ shortcuts still work normally, and Launchpad shortcuts remain untouched.")
                }
            }
            Section("Trackpad gesture") {
                toggle("Four-finger pinch gesture",\Settings.shelfGestureEnabled,id:"shelf-gesture-enabled")
                Picker("Open on",selection:model.binding(\Settings.shelfGestureDisplay)) {
                    ForEach(ShelfGestureDisplay.allCases,id:\.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("shelf-gesture-display")
                note("Choose the display for opening. An open panel stays on its current display until closed.")
                note(model.controller?.globalGesture.status ?? "Off").accessibilityIdentifier("shelf-gesture-status")
                if settings.shelfGestureEnabled {
                    note(model.controller?.globalGesture.systemSettings.summary ?? "System gesture settings unavailable.")
                    HStack {
                        Button("Open Trackpad Settings") { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Trackpad-Settings.extension")!) }.accessibilityIdentifier("shelf-gesture-system-settings")
                        Button("Check System Gestures") { model.controller?.globalGesture.refreshSystemSettings(); model.refresh() }.accessibilityIdentifier("shelf-gesture-check-system")
                    }
                }
                note("Pinch your thumb and three fingers together to open. Spread them apart to close an open panel. When the panel is closed, spreading keeps the system action. Two-finger gestures and directional swipes stay available.")
                if settings.shelfGestureEnabled, !model.accessibilityGranted {
                    Button("Open Accessibility Settings") { model.owner?.openAX() }.accessibilityIdentifier("shelf-gesture-permission")
                }
                if model.controller?.canRetryOpeningGesture == true {
                    Button(model.controller?.globalGesture.registered == true ? "Reconnect Gesture" : "Retry Gesture") { model.controller?.retryOpeningGesture(); model.refresh() }.accessibilityIdentifier("shelf-gesture-retry")
                }
            }
            Section {
                Picker("Appearance",selection:model.binding(\Settings.shelfAppearance)) {
                    ForEach(ShelfAppearance.allCases,id:\.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("shelf-appearance")
                Picker("Animation",selection:model.binding(\Settings.shelfAnimation)) {
                    ForEach(ShelfAnimation.allCases,id:\.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("shelf-animation")
            }
            Section("Categories") {
                Picker("Grouping",selection:model.categoryGrouping) {
                    ForEach(ShelfCategoryGrouping.allCases,id:\.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("category-grouping").disabled(!model.categoryControlsReady)
                if model.customCategories {
                    note("Starts from your automatic categories. Switching to Automatic keeps your custom groups.")
                    Picker("Newly installed apps",selection:model.newApplicationGrouping) {
                        ForEach(ShelfNewApplicationGrouping.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("category-new-apps").disabled(!model.categoryControlsReady)
                    note("Only new apps use this choice. Existing assignments stay as you set them.")
                    Button("Reset Groups…") { model.owner?.confirmCategoryReset() }
                        .accessibilityIdentifier("category-reset").disabled(!model.categoryControlsReady)
                } else {
                    note("Uses each app’s category. Group names and app membership are fixed; card positions can be arranged.")
                }
                Button("Manage Apps…") { model.owner?.showCategoryManager() }
                    .accessibilityIdentifier("category-manage").disabled(!model.categoryControlsReady)
                if let status = model.categoryStatus {
                    Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("category-status")
                    if model.controller?.shelf.categorySnapshot.loadError != nil {
                        Button("Retry Loading Groups") {
                            Task { await model.controller?.shelf.retryCategoryLoad(); model.refresh() }
                        }.disabled(model.controller?.shelf.categoryBusy == true)
                    }
                }
            }
            Section {
                slider("Columns",model.grid(\ShelfConfiguration.columns),range:6...12,unit:"",id:"shelf-setting-0")
                slider("Rows",model.grid(\ShelfConfiguration.rows),range:4...7,unit:"",id:"shelf-setting-1")
            }
            Section {
                disclosure("Panel size",symbol:"arrow.up.left.and.arrow.down.right",extraHeight:140) {
                    slider("Width",model.dimension(\ShelfConfiguration.width),range:760...1440,step:10,id:"shelf-setting-2")
                    slider("Height",model.dimension(\ShelfConfiguration.height),range:570...1000,step:10,id:"shelf-setting-3")
                    note("Fits smaller displays automatically. Position follows the taskbar alignment.")
                    Button("Reset Size & Grid") { model.resetGrid() }.accessibilityIdentifier("shelf-reset-grid")
                }
            }
        }
    }
    private var general: some View {
        Group {
            Section("Startup") {
                Toggle("Launch at login",isOn:model.loginStartup).accessibilityIdentifier("login-startup-enabled")
                    .disabled(model.controller?.loginLaunch.allowed != true)
                note(model.controller?.loginLaunch.status ?? "Status unavailable").accessibilityIdentifier("login-startup-status")
                note("Starts the taskbar quietly. App Panel and settings stay closed.")
                if model.controller?.loginLaunch.needsApproval == true {
                    Button("Open Login Items Settings") { model.controller?.loginLaunch.openSettings() }
                        .accessibilityIdentifier("login-startup-settings")
                }
                if model.controller?.loginLaunch.canRetry == true {
                    Button("Retry Login Startup") { model.controller?.loginLaunch.retry(); model.refresh() }
                        .accessibilityIdentifier("login-startup-retry")
                }
            }
            Section("Running status") {
                Label(model.runningSummary,systemImage:"circle.fill").accessibilityIdentifier("runtime-summary")
                if let c = model.controller { note("\(c.displays.count) displays · \(c.panels.count) taskbars") }
                permissionRow("Window control",granted:model.accessibilityGranted,id:"general-permission-window-control") { model.owner?.openAX() }
                permissionRow("Screen Recording",granted:model.screenRecordingGranted,id:"general-permission-screen-recording") { model.owner?.openSC() }
                if !model.screenRecordingGranted { note(settings.previews ? "Window previews need Screen Recording permission." : "Window previews are turned off.") }
                HStack { Text("App Panel shortcut"); Spacer(); Text(model.controller?.globalShortcut.status ?? "Off").foregroundStyle(.secondary) }
                    .accessibilityIdentifier("runtime-shortcut")
                HStack { Text("App Panel gesture"); Spacer(); Text(model.controller?.globalGesture.status ?? "Off").foregroundStyle(.secondary) }
                    .accessibilityIdentifier("runtime-gesture")
                if model.shortcutNeedsRecovery || settings.shelfGestureEnabled {
                    Button("Configure App Panel Inputs…") { model.owner?.show(page:.launchpad) }
                        .accessibilityIdentifier("runtime-configure-inputs")
                }
            }
        }
    }
    private var advanced: some View {
        Group {
            Section {
                toggle("Liquid Glass",\Settings.liquidGlassEnabled,id:"liquid-glass")
                    .disabled(!SurfaceRenderingMode.supportsLiquidGlass)
                note(SurfaceRenderingMode.supportsLiquidGlass
                     ? "Uses the system glass appearance for the taskbar, previews and App Panel. Glass highlights may use HDR."
                     : "Liquid Glass requires macOS 26 or later.")
            }
            Section {
                permissionRow("Window control",granted:model.accessibilityGranted,id:"permission-window-control") { model.owner?.openAX() }
                    .help(WindowControlPermission.name)
                permissionRow("Screen Recording",granted:model.screenRecordingGranted,id:"permission-screen-recording") { model.owner?.openSC() }
            }
            Section {
                Button("Quit Mac Taskbar") { NSApp.terminate(nil) }
            }
        }
    }
    private func permissionRow(_ title: String, granted: Bool, id: String, action: @escaping () -> Void) -> some View {
        HStack(spacing:12) {
            Text(title); Spacer()
            Label(granted ? "Enabled" : "Not enabled",systemImage:granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? Color.secondary : Color.orange).font(.caption)
            Button("Open Settings…",action:action).accessibilityIdentifier(id)
        }
    }
}
