import AppKit
import SwiftUI
import TaskbarCore

extension View {
    @ViewBuilder func setupButton(primary: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if primary { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else if primary { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }
}

@MainActor final class Onboarding: NSObject, ObservableObject, NSWindowDelegate {
    enum Page: Int, CaseIterable { case welcome, permissions, configuration, gestures, highlights }
    let pages: [Page]
    let swipeFingers: Int?
    let gestureUnavailableReason: String?
    let hasRectangle: Bool
    let hasLayoutHelper: Bool
    @Published var matchGap = true
    @Published var restartAutomatically = true
    @Published var layoutHelper = true
    @Published private(set) var applying = false
    var index: Int { pages.firstIndex(of: page)! }
    unowned let delegate: ApplicationDelegate
    let model: SettingsPanelModel
    let window: NSWindow
    @Published private(set) var page: Page
    @Published var showPickerHelp = false
    private var started = false
    var hidesTaskbar: Bool { page == .welcome || page == .permissions }

    init(delegate: ApplicationDelegate) {
        // The picker restores the previous regular app on Allow. An accessory
        // would send both buttons back to System Settings.
        if #available(macOS 15, *) { NSApp.setActivationPolicy(.regular) }
        self.delegate = delegate
        let controller = delegate.controller!
        model = SettingsPanelModel(settings: controller.settings, controller: controller)
        hasRectangle = controller.rectangle.installed
        let trackpad = ShelfGestureSystemSettings.read()
        if #available(macOS 15, *) { swipeFingers = trackpad.availableSwipeFingers }
        else { swipeFingers = hasRectangle ? trackpad.availableSwipeFingers : nil }
        hasLayoutHelper = swipeFingers != nil && controller.rectangle.supportsLayoutHelper
        if !trackpad.hasTrackpad {
            gestureUnavailableReason = L10n.tr("No trackpad connected")
        } else if trackpad.availableSwipeFingers == nil {
            gestureUnavailableReason = L10n.tr("macOS is using both three- and four-finger gestures.")
        } else if swipeFingers == nil {
            gestureUnavailableReason = L10n.tr("Requires macOS 15 Window Tiling or Rectangle.")
        } else {
            gestureUnavailableReason = nil
        }
        pages = swipeFingers == nil ? Page.allCases.filter { $0 != .gestures } : Page.allCases
        page = controller.settings.resumePermissions ? .permissions : .welcome
        let visible = NSScreen.main!.visibleFrame
        let size = NSSize(width: min(740, visible.width - 24), height: min(516, visible.height - 80))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled,.closable,.fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "ProperMultitask"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = .moveToActiveSpace
        window.isMovableByWindowBackground = true
        window.delegate = self
        let host = NSHostingController(rootView: SetupPages(setup: self, model: model).frame(width: size.width, height: size.height))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.setContentSize(size)
        window.center()
    }

    func show() {
        if !window.isVisible { model.controller.permissionGuide.end() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if model.settings.resumePermissions { window.orderFrontRegardless() }
    }

    func move(to next: Page) {
        let wasHidden = hidesTaskbar
        if page == .permissions { model.controller.permissionGuide.end(); showPickerHelp = false }
        if NSApp.currentEvent?.type != .keyDown { window.makeFirstResponder(window) }
        page = next
        if next == .permissions || next == .welcome { model.settings.resumePermissions = next == .permissions }
        if next == .configuration {
            var dismissed = model.settings.dismissedSetupAlerts
            for (permission, id) in [(SetupPermission.windows, SetupAlertID.accessibility), (.previews, .screenRecording)] {
                if permission.granted(model.controller) { dismissed.remove(id.rawValue) }
                else { dismissed.insert(id.rawValue) }
            }
            model.settings.dismissedSetupAlerts = dismissed
            model.settings.dismissedPreviewPermissionHint = dismissed.contains(SetupAlertID.screenRecording.rawValue)
        }
        if started {
            if wasHidden && !hidesTaskbar { model.controller.rebuildTaskbarAfterHiding() }
            model.controller.render()
        } else if !hidesTaskbar {
            started = true
            var gestures = model.settings.windowGestureSettings
            if let swipeFingers {
                gestures.fingers = swipeFingers
            } else {
                gestures.enabled = false
            }
            model.settings.windowGestureSettings = gestures
            delegate.start(launchedAtLogin: false)
        }
    }

    func getStarted() async {
        guard !applying else { return }
        applying = true
        let c = model.controller
        let r = c.rectangle
        let applyGap = model.settings.taskbarEnabled && matchGap
        let applyHelper = model.settings.windowGesturesEnabled && hasLayoutHelper && layoutHelper
        if hasRectangle && r.installed && (applyGap || applyHelper) {
            let launch = r.running == nil
            model.settings.autoRestartRectangle = restartAutomatically
            if applyGap { r.setEnabled(true, controller: c) }
            if applyHelper {
                r.setLayoutHelperUrlEnabled(true, enableMaster: true, controller: c)
            }
            if restartAutomatically {
                _ = await r.settle(c, parentWindow: window)
            } else {
                _ = await r.flush(c)
            }
            if launch && r.running == nil { c.launchRectangleInBackground() }
        } else if c.windowGesture.needsRectangleLaunch {
            c.launchRectangleInBackground()
        }
        finish()
        c.showSettings(page: .general)
        c.settingsWindow?.window.orderFrontRegardless()
    }

    private func finish() {
        if hidesTaskbar { move(to: .configuration) }
        model.settings.onboardingComplete = true
        model.settings.resumePermissions = false
        window.orderOut(nil)
        window.contentViewController = nil
        model.controller.onboarding = nil
        if #available(macOS 15, *) { NSApp.setActivationPolicy(.accessory) }
        model.controller.render()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !applying { finish() }
        return false
    }
}

private struct SetupPages: View {
    @ObservedObject var setup: Onboarding
    @State private var showModules = false
    @ObservedObject var model: SettingsPanelModel
    private var settings: Settings { model.settings }

    var body: some View {
        GeometryReader { proxy in
            let split = setup.page == .configuration && proxy.size.width >= 680
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if split {
                        SetupArtwork(model: model, scene: .dock)
                            .frame(width: proxy.size.width * 0.41)
                            .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: 18, style: .continuous))
                    }
                    ScrollView {
                        VStack(spacing: 14) {
                            switch setup.page {
                            case .welcome:
                                SetupArtwork(model: model, scene: .welcome)
                                    .frame(height: min(340, proxy.size.height * 0.65))
                                    .overlay(alignment: .bottom) {
                                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).offset(y: 34)
                                    }.padding(.bottom, 37)
                                Text(L10n.tr("Welcome to ProperMultitask")).font(.largeTitle.bold())
                                Text(L10n.tr("A proper desktop experience for your Mac.")).font(.title3).foregroundStyle(.secondary)
                            case .permissions:
                                SetupArtwork(model: model, scene: .windows).frame(height: min(setup.showPickerHelp ? 166 : 233, proxy.size.height * 0.45))
                                Text(L10n.tr("Permissions")).font(.largeTitle.bold()).padding(.vertical, setup.showPickerHelp ? 0 : 7)
                                VStack(spacing: 17) {
                                    permissionRow(.windows)
                                    Divider()
                                    permissionRow(.previews)
                                }.padding(.horizontal, 34)
                                if !setup.showPickerHelp {
                                    Label(L10n.tr("Your data stays on your Mac."), systemImage: "lock").foregroundStyle(.secondary).padding(.top, 6)
                                }
                            case .configuration:
                                if !split { SetupArtwork(model: model, scene: .dock).frame(height: 180) }
                                configuration.padding(.horizontal, 26).frame(minHeight: split ? proxy.size.height - 82 : 0)
                            case .gestures:
                                if let fingers = setup.swipeFingers {
                                    Text(L10n.tr("Trackpad Gestures")).font(.largeTitle.bold()).padding(.top, setup.hasLayoutHelper ? 24 : 34)
                                    Text(fingers == 3 ? L10n.tr("Point at a window and swipe with three fingers.") :
                                            L10n.tr("Point at a window and swipe with four fingers."))
                                        .font(.title3).foregroundStyle(.secondary).padding(.top, -8)
                                    WindowGestureStageView(settings: settings.windowGestureSettings,
                                                           resolvedEngine: model.controller.windowGesture.resolvedEngine,
                                                           hoveredDirection: nil)
                                        .aspectRatio(1.6, contentMode: .fit)
                                        .frame(height: setup.hasLayoutHelper ? 236 : 264)
                                        .padding(.vertical, 6)
                                        .opacity(settings.windowGesturesEnabled ? 1 : 0.78)
                                    VStack(spacing: 12) {
                                        option(L10n.tr("Window swipe gestures"), model.binding(\Settings.windowGesturesEnabled))
                                        if setup.hasLayoutHelper {
                                            Divider()
                                            option(L10n.tr("Rectangle’s Layout Helper"), $setup.layoutHelper)
                                                .disabled(!settings.windowGesturesEnabled)
                                        }
                                    }.frame(maxWidth: 350).padding(.top, 6)
                                }
                            case .highlights:
                                Highlights(model: model, customizing: showModules)
                                    .padding(.top, 34).padding(.horizontal, 24)
                            }
                        }.frame(maxWidth: .infinity).padding(.bottom, 8)
                    }.scrollBounceBehavior(.basedOnSize)
                        .id(setup.page)
                }
                if setup.page == .permissions && setup.showPickerHelp {
                    VStack(spacing: 4) {
                        if #available(macOS 15, *) {
                            PreviewPickerGuidance()
                        } else {
                            Text(L10n.tr("We never capture audio or save screen recordings.")).bold()
                        }
                    }.multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                footer
            }.ignoresSafeArea()
        }
        .disabled(setup.applying)
        .animation(.easeOut(duration: 0.16), value: setup.page)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.controller.loginLaunch.refresh()
            model.refresh()
        }
    }

    private func permissionRow(_ permission: SetupPermission) -> some View {
        HStack(spacing: 15) {
            Image(systemName: permission == .windows ? "macwindow.on.rectangle" : "rectangle.inset.filled.on.rectangle")
                .font(.title).foregroundStyle(.tint).frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(permission.title).font(.headline)
                    if permission == .previews { Text(L10n.tr("Optional")).font(.caption).foregroundStyle(.secondary) }
                }
                Text(permission == .windows
                     ? L10n.tr("Switch and organize windows across your Mac.")
                     : L10n.tr("See live previews in the taskbar and Window Switcher."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if permission.granted(model.controller) {
                Label(L10n.tr("Enabled"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button(L10n.tr("Enable")) { model.controller.permissionGuide.begin(permission) }
                    .setupButton().controlSize(.large)
                    .accessibilityLabel(L10n.tr("Enable") + " " + permission.title)
            }
        }
    }

    private func option(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch)
        }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: setup.hasRectangle ? 12 : 18) {
            Text(L10n.tr("Make It Yours")).font(.largeTitle.bold())
            DockPreferenceRow(settings: settings)
            Divider()
            Picker(L10n.tr("Appearance"), selection: Binding(
                get: { settings.shelfAppearance },
                set: { appearance in
                    settings.shelfAppearance = appearance
                    settings.theme = switch appearance {
                    case .light: "white"
                    case .dark: "black"
                    case .system: "system"
                    }
                }
            )) {
                ForEach([ShelfAppearance.light, .dark, .system], id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            Picker(L10n.tr("Taskbar Size"), selection: model.binding(\Settings.barSize)) {
                ForEach(TaskbarSize.allCases, id: \.self) { size in Text(size.title).tag(size) }
            }.pickerStyle(.segmented)
            Picker(L10n.tr("Alignment"), selection: model.binding(\Settings.alignment)) {
                Text(L10n.tr("Left")).tag(TaskbarAlignment.left)
                Text(L10n.tr("Center")).tag(TaskbarAlignment.center)
            }.pickerStyle(.segmented).disabled(settings.vistaAero)
            Divider()
            if setup.hasRectangle {
                option(L10n.tr("Rectangle Compatibility"), $setup.matchGap)
                Text(L10n.tr("Keep snapped windows above the taskbar.")).font(.callout).foregroundStyle(.secondary).padding(.top, -8)
                option(L10n.tr("Restart Rectangle automatically"), $setup.restartAutomatically)
                Divider()
            }
            let login = model.controller.loginLaunch
            Toggle(L10n.tr("Launch at login"), isOn: model.loginStartup).toggleStyle(.switch)
            if login.needsApproval || login.error != nil {
                Text(login.status).font(.callout)
                if login.needsApproval { Button(L10n.tr("Settings…")) { login.openSettings() }.setupButton() }
            }
        }
    }

    private var footer: some View {
        HStack {
            if setup.index > 0 {
                Button(L10n.tr("Back")) { setup.move(to: setup.pages[setup.index - 1]) }.setupButton()
            }
            Spacer()
            if setup.page == .highlights {
                Button(L10n.tr("Customize Modules…")) { showModules = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showModules, arrowEdge: .top) {
                        ModuleChoices(model: model, gestureUnavailableReason: setup.gestureUnavailableReason)
                    }
            }
            Button(setup.page == .highlights ? L10n.tr("Get Started") : L10n.tr("Continue")) {
                if setup.page == .highlights { Task { await setup.getStarted() } }
                else { setup.move(to: setup.pages[setup.index + 1]) }
            }.keyboardShortcut(.defaultAction).setupButton(primary: true)
        }.overlay {
            HStack(spacing: 6) {
                ForEach(setup.pages, id: \.self) { item in
                    Circle().fill(.primary.opacity(item == setup.page ? 0.8 : 0.16)).frame(width: 6, height: 6)
                }
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.fmt("Step %lld of %lld", setup.index + 1, setup.pages.count))
        }.controlSize(.large).padding(.horizontal, 24).padding(.vertical, 18)
    }
}
