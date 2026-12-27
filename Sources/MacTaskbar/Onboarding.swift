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
    enum Page: Int, CaseIterable { case welcome, permissions, configuration, highlights }
    unowned let delegate: ApplicationDelegate
    let model: SettingsPanelModel
    let window: NSWindow
    @Published private(set) var page: Page
    @Published var showPickerHelp = false
    private var started = false
    var hidesTaskbar: Bool { page == .welcome || page == .permissions }

    init(delegate: ApplicationDelegate) {
        self.delegate = delegate
        let controller = delegate.controller!
        model = SettingsPanelModel(settings: controller.settings, controller: controller)
        page = controller.settings.resumePermissions ? .permissions : .welcome
        let visible = NSScreen.main!.visibleFrame
        let size = NSSize(width: min(740, visible.width - 24), height: min(516, visible.height - 80))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled,.closable,.fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "ProperTaskbar"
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
            delegate.start(launchedAtLogin: false)
        }
    }

    func finish() {
        if hidesTaskbar { move(to: .configuration) }
        model.settings.onboardingComplete = true
        model.settings.resumePermissions = false
        window.orderOut(nil)
        window.contentViewController = nil
        model.controller.onboarding = nil
        model.controller.render()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { finish(); return false }
}

private struct SetupPages: View {
    @ObservedObject var setup: Onboarding
    @ObservedObject var model: SettingsPanelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settings: Settings { model.settings }

    var body: some View {
        GeometryReader { proxy in
            let split = setup.page == .configuration && proxy.size.width >= 680
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if split { SetupArtwork(model: model, scene: .dock).frame(width: proxy.size.width * 0.41) }
                    ScrollView {
                        VStack(spacing: 14) {
                            switch setup.page {
                            case .welcome:
                                SetupArtwork(model: model, scene: .welcome)
                                    .frame(height: min(340, proxy.size.height * 0.65))
                                    .overlay(alignment: .bottom) {
                                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).offset(y: 34)
                                    }.padding(.bottom, 37)
                                Text(L10n.tr("Welcome to ProperTaskbar")).font(.largeTitle.bold())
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
                            case .highlights:
                                Highlights(model: model).padding(.top, 34).padding(.horizontal, 24)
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: setup.page)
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

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.tr("Make It Yours")).font(.largeTitle.bold())
            DockPreferenceRow(settings: settings)
            Divider()
            Picker(L10n.tr("Taskbar Size"), selection: model.binding(\Settings.barSize)) {
                ForEach(TaskbarSize.allCases, id: \.self) { size in Text(size.title).tag(size) }
            }.pickerStyle(.segmented)
            Picker(L10n.tr("Alignment"), selection: model.binding(\Settings.alignment)) {
                Text(L10n.tr("Left")).tag(TaskbarAlignment.left)
                Text(L10n.tr("Center")).tag(TaskbarAlignment.center)
            }.pickerStyle(.segmented).disabled(settings.vistaAero)
            Divider()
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
            if let previous = Onboarding.Page(rawValue: setup.page.rawValue - 1) {
                Button(L10n.tr("Back")) { setup.move(to: previous) }.setupButton()
            }
            Spacer()
            Button(setup.page == .highlights ? L10n.tr("Get Started") : L10n.tr("Continue")) {
                if let next = Onboarding.Page(rawValue: setup.page.rawValue + 1) { setup.move(to: next) }
                else { setup.finish(); model.controller.showSettings(page: .general) }
            }.keyboardShortcut(.defaultAction).setupButton(primary: true)
        }.overlay {
            HStack(spacing: 6) {
                ForEach(Onboarding.Page.allCases, id: \.self) { item in
                    Circle().fill(.primary.opacity(item == setup.page ? 0.8 : 0.16)).frame(width: 6, height: 6)
                }
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.fmt("Step %lld of %lld", setup.page.rawValue + 1, Onboarding.Page.allCases.count))
        }.controlSize(.large).padding(.horizontal, 24).padding(.vertical, 18)
    }
}
