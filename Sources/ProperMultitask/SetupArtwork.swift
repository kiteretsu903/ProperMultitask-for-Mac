import AppKit
import SwiftUI
import TaskbarCore

struct DemoWallpaper: View {
    @Environment(\.colorScheme) private var colorScheme
    private static let light = Bundle.main.image(forResource: "Teal.avif")
    private static let dark = Bundle.main.image(forResource: "Night.avif")

    var body: some View {
        Color.clear.overlay {
            if let image = colorScheme == .dark ? Self.dark : Self.light {
                Image(nsImage: image).resizable().scaledToFill().accessibilityHidden(true)
            }
        }.clipped()
    }
}

struct ArrangementSample: View {

    var body: some View {
        DemoWallpaper()
            .keyframeAnimator(initialValue: CGFloat(0), repeating: true) { field, amount in
                field.overlay {
                    ForEach([false, true], id: \.self) { pictures in
                        let direction: CGFloat = pictures ? 1 : -1
                        FinderSample(height: 116, layout: pictures ? .pictures : .documents)
                            .shadow(color: .black.opacity(0.22), radius: 8, y: 5)
                            .offset(x: direction * (32 + 74 * amount), y: direction * 10 * (1 - amount))
                    }
                }
            } keyframes: { _ in
                LinearKeyframe(0, duration: 1.25)
                CubicKeyframe(1, duration: 1.15, startVelocity: 0, endVelocity: 0)
                LinearKeyframe(1, duration: 2.55)
                CubicKeyframe(0, duration: 1.15, startVelocity: 0, endVelocity: 0)
                LinearKeyframe(0, duration: 0.4)
            }
            .accessibilityHidden(true)
    }
}

struct SetupArtwork: View {
    enum Scene { case welcome, windows, dock }
    @ObservedObject var model: SettingsPanelModel
    let scene: Scene
    @State private var panel = false
    @State private var pointing = false

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let w = proxy.size.width
            let settings = model.settings
            let configuration = settings.shelfConfiguration
            let scale = min(w * (scene == .dock ? 0.90 : 0.76) / configuration.width, h * 0.60 / configuration.height)
            let showPanel = scene == .dock || panel
            ZStack {
                DemoWallpaper()
                if scene != .dock {
                    FinderSample(height: min(w * 0.64, h * 0.54))
                        .shadow(color: .black.opacity(0.22), radius: 14, y: 7)
                        .offset(x: panel ? 60 : 0, y: scene == .welcome ? -24 : -12)
                        .opacity(panel ? 0.13 : 1)
                }
                if scene != .windows {
                    PanelCanvasSample(configuration: configuration, appearance: settings.shelfAppearance,
                                      style: settings.style, motion: settings.shelfAnimation)
                        .frame(width: configuration.width, height: configuration.height)
                        .clipShape(RoundedRectangle(cornerRadius: configuration.height * 0.06, style: .continuous))
                        .scaleEffect(scale).frame(width: w, height: h * 0.60)
                        .scaleEffect(showPanel ? 1 : 0.82, anchor: .bottom)
                        .opacity(showPanel ? 1 : 0)
                        .offset(y: -h * 0.085)
                }
                let barWidth = scene == .dock ? w - 32 : w
                BarSample(model: model, grouping: false).bar(width: barWidth)
                    .frame(width: barWidth, height: h)
                    .offset(y: scene == .welcome ? -44 : scene == .dock ? -18 : 0)
                if scene == .welcome {
                    DemoPointer().opacity(pointing ? 1 : 0)
                        .position(x: pointing ? (settings.barAlignment == .left ? 34 : w * 0.25) : w * 0.44, y: h - (pointing ? 54 : 102))
                }
            }.frame(width: w, height: h).clipped()
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task {
            panel = false; pointing = false
            guard scene == .welcome else { return }
            do {
                while true {
                    try await Task.sleep(for: .seconds(2.8))
                    withAnimation(.easeInOut(duration: 0.78)) { pointing = true }
                    try await Task.sleep(for: .seconds(1))
                    withAnimation(.smooth(duration: 0.45)) { panel = true }
                    try await Task.sleep(for: .seconds(3.4))
                    withAnimation(.smooth(duration: 0.45)) { panel = false; pointing = false }
                }
            } catch { return }
        }
    }
}

private enum Highlight: Int, CaseIterable {
    case taskbar, panel, switcher, stickies, clipboard

    var page: SettingsPage {
        switch self {
        case .taskbar: .taskbar
        case .panel: .launchpad
        case .switcher: .switcher
        case .stickies: .stickies
        case .clipboard: .clipboard
        }
    }
}

struct ModuleChoices: View {
    @ObservedObject var model: SettingsPanelModel
    let gestureUnavailableReason: String?

    private static let modules: [(page: SettingsPage, key: ReferenceWritableKeyPath<Settings, Bool>)] = [
        (.taskbar, \.taskbarEnabled), (.launchpad, \.appPanelEnabled),
        (.switcher, \.windowSwitcherEnabled), (.gestures, \.windowGesturesEnabled)
    ]

    var body: some View {
        VStack(spacing: 10) {
            ForEach(Self.modules, id: \.page) { module in
                if module.page != .taskbar { Divider() }
                let unavailable = module.page == .gestures ? gestureUnavailableReason : nil
                HStack(spacing: 10) {
                    SettingsSidebarIcon(style: module.page.iconStyle, selected: false,
                                        dimmed: !model.settings[keyPath: module.key])
                    VStack(alignment: .leading, spacing: 3) {
                        Text(module.page.title).fontWeight(.medium)
                        if let unavailable {
                            Text(unavailable).foregroundStyle(.secondary).font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Toggle(module.page.title, isOn: model.binding(module.key))
                        .toggleStyle(.switch).labelsHidden().disabled(unavailable != nil)
                        .accessibilityIdentifier("setup-module-" + module.page.rawValue)
                }
            }
        }.frame(width: 272).padding(18)
    }
}

struct Highlights: View {
    @ObservedObject var model: SettingsPanelModel
    let customizing: Bool
    @State private var selected = Highlight.taskbar
    @State private var automatic = true
    @State private var advanced = false
    @State private var pointingAtLink = false

    private var settings: Settings { model.settings }
    private var shortcut: String {
        model.keyboardLayout.switcherTitle(for: settings.shortcutSettings.switcherShortcut)
    }

    private func enabled(_ item: Highlight) -> Bool {
        !model.sidebarDimmed(for: item.page) && (item != .stickies || settings.stickiesEnabled)
    }

    private var detail: String {
        if selected == .stickies && !settings.taskbarEnabled { return L10n.tr("Stickies requires Taskbar.") }
        if selected == .clipboard && !settings.taskbarEnabled { return L10n.tr("Clipboard requires Taskbar.") }
        guard enabled(selected) else { return L10n.fmt("%@ is turned off.", selected.page.title) }
        switch selected {
        case .taskbar: return L10n.tr("Hover over a taskbar button to preview its window.")
        case .panel:
            let shortcuts = settings.shortcutSettings
            if shortcuts.appPanelMode == .doubleTapRightCommand {
                return L10n.tr("Double-tap Right ⌘ to open App Panel.")
            }
            if let key = shortcuts.activeBinding(for: .toggleAppPanel) {
                return L10n.fmt("Open App Panel with %@.", model.keyboardLayout.title(for: key))
            }
            return L10n.tr("Browse, search, organize, and launch installed apps.")
        case .switcher: return L10n.fmt("Switch windows visually with %@.", shortcut)
        case .stickies: return L10n.tr("Open Stickies from the taskbar to write and edit notes.")
        case .clipboard:
            return model.controller.clipboard.options.enabled
                ? L10n.tr("Open Clipboard to reuse copied text, images, and files.")
                : L10n.tr("Turn on Clipboard History to reuse copied text, images, and files.")
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(L10n.tr("You’re all set.")).font(.largeTitle.bold())
            Color.clear.frame(height: 272)
                .background { DemoWallpaper() }
                .overlay { sample(selected, changed: advanced).id(selected) }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .allowsHitTesting(false).accessibilityHidden(true)
            Picker(L10n.tr("Modules"), selection: Binding(get: { selected }, set: { choice in
                automatic = false
                selected = choice
            })) {
                ForEach(Highlight.allCases, id: \.self) { item in Text(item.page.title).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            Text(detail).font(.title3).multilineTextAlignment(.center)
        }.task(id: customizing ? nil : selected) {
            guard !customizing else { return }
            advanced = false
            pointingAtLink = false
            do {
                repeat {
                    try await Task.sleep(for: .seconds(1.2))
                    withAnimation(.smooth(duration: 0.55)) { advanced = true }
                    if selected == .clipboard {
                        try await Task.sleep(for: .seconds(1))
                        withAnimation(.smooth(duration: 0.4)) { pointingAtLink = true }
                        try await Task.sleep(for: .seconds(1.6))
                    } else {
                        try await Task.sleep(for: .seconds(2.6))
                    }
                    withAnimation(.smooth(duration: 0.45)) {
                        advanced = false
                        pointingAtLink = false
                    }
                    try await Task.sleep(for: .seconds(1.2))
                    if automatic {
                        let items = Highlight.allCases
                        for offset in 1..<items.count {
                            let next = items[(selected.rawValue + offset) % items.count]
                            if enabled(next) {
                                selected = next
                                return
                            }
                        }
                    }
                } while !Task.isCancelled
            } catch { return }
        }
    }

    @ViewBuilder private func sample(_ item: Highlight, changed: Bool) -> some View {
        let style = settings.style
        switch item {
        case .taskbar:
            let bar = settings.barStyle
            let title = L10n.tr("Documents")
            VStack(spacing: 9) {
                ZStack {
                    FinderSample(height: 154, layout: .pictures)
                        .shadow(radius: 6, y: 4)
                        .opacity(changed ? 0.2 : 1)
                    HoverSample.preview(height: 110, style: style)
                        .opacity(changed ? 1 : 0)
                        .scaleEffect(changed ? 1 : 0.92, anchor: .bottom)
                }
                BarButtonSample(style: bar, button: .window(LayoutItem(app: "Finder", windows: [title])),
                                title: title, width: 164, selected: changed)
                    .frame(width: 164, height: bar.metrics.controlHeight)
                    .padding(.horizontal, 36).frame(height: bar.metrics.barHeight)
                    .background(TaskbarBackdropMaterial(style: bar))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay { DemoPointer().offset(x: changed ? 12 : 112, y: changed ? 0 : -54) }
                    .environment(\.colorScheme, bar.dark ? .dark : .light)
            }
        case .panel:
            let config = settings.shelfConfiguration
            PanelCanvasSample(configuration: config, appearance: settings.shelfAppearance,
                              style: style, motion: settings.shelfAnimation)
                .frame(width: config.width, height: config.height)
                .clipShape(RoundedRectangle(cornerRadius: config.height * 0.06, style: .continuous))
                .scaleEffect(min(460 / config.width, 226 / config.height) * (changed ? 1 : 0.84))
                .opacity(changed ? 1 : 0.72)
        case .switcher:
            HStack(spacing: 16) {
                ForEach([false, true], id: \.self) { selected in
                    SwitcherSizeSample(height: 117, style: style)
                        .opacity(selected == changed ? 1 : 0.55)
                        .scaleEffect(selected == changed ? 1 : 0.88)
                }
            }.fixedSize().offset(y: -13)
            Text(shortcut).font(.headline).foregroundStyle(.white).offset(y: 105)
        case .stickies, .clipboard:
            let bar = settings.barStyle
            GeometryReader { proxy in
                VStack(spacing: 8) {
                    ZStack {
                        FinderSample(height: 154, layout: .documents)
                            .shadow(radius: 6, y: 4)
                            .opacity(changed ? 0 : 1)
                        Group {
                            if item == .stickies {
                                StickySample(size: .standard, height: 154, dark: style.dark)
                                    .shadow(radius: 6, y: 4)
                                    .scaleEffect(changed ? 1 : 0.94, anchor: .bottom)
                            } else {
                                let clipboard = model.controller.clipboard
                                let width = 3 * clipboard.cardStride + 2 * StickyStripLayout.chromeInset
                                let height = (clipboard.options.height ?? clipboard.options.width)
                                    + 2 * (PreviewLayout.selectionInset + StickyStripLayout.chromeInset)
                                let scale = min((proxy.size.width - 32) / width,
                                                (proxy.size.height - bar.metrics.barHeight - 32) / height)
                                ClipboardSample(model: clipboard, highlightLink: pointingAtLink)
                                    .frame(width: width, height: height)
                                    .scaleEffect(scale * (changed ? 1 : 0.94), anchor: .bottom)
                                    .frame(width: width * scale, height: height * scale, alignment: .bottom)
                            }
                        }
                            .environment(\.colorScheme, style.dark ? .dark : .light)
                            .opacity(changed ? 1 : 0)
                            .animation(.smooth(duration: 0.32).delay(changed ? 0.5 : 0), value: changed)
                    }
                    BarButtonSample(style: bar, button: item == .stickies ? .stickies : .clipboard, title: "",
                                    width: bar.metrics.controlHeight, selected: changed)
                        .frame(width: bar.metrics.controlHeight, height: bar.metrics.controlHeight)
                        .padding(.horizontal, 36).frame(height: bar.metrics.barHeight)
                        .background(TaskbarBackdropMaterial(style: bar))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            DemoPointer().offset(x: changed ? 0 : 104, y: pointingAtLink ? -74 : (changed ? 0 : -36))
                        }
                        .environment(\.colorScheme, bar.dark ? .dark : .light)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
