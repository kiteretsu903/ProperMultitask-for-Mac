import AppKit
import SwiftUI
import TaskbarCore

private struct BlueField: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.125, green: 0.302, blue: 0.604),
                                Color(red: 0.063, green: 0.141, blue: 0.325)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(RadialGradient(colors: [.cyan.opacity(0.42), .clear], center: .topTrailing,
                                    startRadius: 0, endRadius: 400))
    }
}

struct SetupArtwork: View {
    enum Scene { case welcome, windows, dock }
    @ObservedObject var model: SettingsPanelModel
    let scene: Scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var panel = false

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let w = proxy.size.width
            let settings = model.settings
            let configuration = settings.shelfConfiguration
            let scale = min(w * 0.76 / configuration.width, h * 0.60 / configuration.height)
            ZStack {
                BlueField()
                if scene == .dock {
                    FinderSample(height: min(155, h * 0.6)).offset(y: -18)
                } else {
                    FinderSample(height: h * 0.53).offset(x: -h * 0.26, y: -h * 0.06)
                    FinderSample(height: h * 0.55).offset(x: h * 0.24, y: h * 0.025)
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 7)
                }
                if scene == .welcome {
                    PanelCanvasSample(configuration: configuration, appearance: settings.shelfAppearance,
                                      style: settings.style, motion: settings.shelfAnimation)
                        .frame(width: configuration.width, height: configuration.height)
                        .scaleEffect(scale).frame(width: w, height: h * 0.60)
                        .scaleEffect(panel || reduceMotion ? 1 : 0.82, anchor: .bottom)
                        .opacity(panel || reduceMotion ? 1 : 0)
                        .offset(y: -h * 0.07)
                }
                BarSample(model: model, grouping: false).bar(width: w)
                    .frame(width: w, height: h)
                    .offset(y: scene == .welcome ? -44 : 0)
            }.frame(width: w, height: h).clipped()
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: reduceMotion) {
            guard scene == .welcome, !reduceMotion else { return }
            do {
                while true {
                    try await Task.sleep(for: .seconds(panel ? 3 : 2))
                    withAnimation(.smooth(duration: 0.45)) { panel.toggle() }
                }
            } catch { return }
        }
    }
}

private enum Highlight: Int, CaseIterable {
    case gestures, switcher, running, stickies
    var title: String {
        switch self {
        case .gestures: L10n.tr("Trackpad Gestures")
        case .switcher: L10n.tr("Window Switcher")
        case .running: L10n.tr("Running Apps")
        case .stickies: L10n.tr("Stickies")
        }
    }
    var detail: String {
        switch self {
        case .gestures: L10n.tr("Arrange windows with a three-finger swipe. Works with Rectangle.")
        case .switcher: L10n.tr("Switch between individual windows with ⌘ Tab.")
        case .running: L10n.tr("See what’s running and quit apps you no longer need.")
        case .stickies: L10n.tr("Float notes above other windows.")
        }
    }
}

struct Highlights: View {
    let model: SettingsPanelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering: Highlight?
    @State private var playing: Highlight?
    @State private var advanced = false

    var body: some View {
        VStack(spacing: 14) {
            Text(L10n.tr("You’re all set.")).font(.largeTitle.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 18)], spacing: 14) {
                ForEach(Highlight.allCases, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        BlueField().frame(height: 108)
                            .overlay { sample(item, changed: advanced && playing == item) }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .allowsHitTesting(false).accessibilityHidden(true)
                        Text(item.title).font(.headline)
                        Text(item.detail).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hovering = item }
                            else if hovering == item { hovering = nil }
                        }
                }
            }
            Text(L10n.tr("Customize gestures and the window switcher in Settings."))
                .font(.callout).foregroundStyle(.secondary)
        }.task(id: reduceMotion ? -1 : hovering?.rawValue ?? 4) {
            advanced = false
            guard !reduceMotion else { return }
            do {
                repeat {
                    for item in hovering.map({ [$0] }) ?? Highlight.allCases {
                        playing = item
                        try await Task.sleep(for: .milliseconds(350))
                        withAnimation(.smooth(duration: 0.4)) { advanced = true }
                        try await Task.sleep(for: .seconds(1))
                        withAnimation(.smooth(duration: 0.35)) { advanced = false }
                        try await Task.sleep(for: .milliseconds(400))
                    }
                } while hovering == nil
            } catch { return }
        }
    }

    @ViewBuilder private func sample(_ item: Highlight, changed: Bool) -> some View {
        let style = model.settings.style
        switch item {
        case .gestures:
            FinderSample(height: 88).offset(x: changed ? -80 : 0)
            HStack(spacing: 4) {
                ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.82)).frame(width: 12, height: 12).shadow(radius: 2) }
            }.offset(x: changed ? -54 : 45, y: 16)
        case .switcher:
            HStack(spacing: 16) {
                ForEach([false, true], id: \.self) { selected in
                    SwitcherSizeSample(height: 92, style: style)
                        .opacity(selected == changed ? 1 : 0.55)
                        .scaleEffect(selected == changed ? 1 : 0.88)
                }
            }.fixedSize().scaleEffect(0.62)
        case .running:
            VStack(spacing: 1) {
                ForEach(["Music", "Maps", "Mail"], id: \.self) { name in
                    let path = "/System/Applications/" + name + ".app"
                    let entry = RunningAppEntry(id: name, pid: nil, bundleID: "", name: name, bundlePath: path,
                                                section: .running, windowCount: 1, isHidden: false, isMinimizedOnly: false,
                                                isFrontmost: false, isFinder: false, canQuit: true, isSkippedOnQuitAll: false, coalitionPIDs: [])
                    RunningAppRowView(entry: entry, icon: NSWorkspace.shared.icon(forFile: path), style: style,
                                      optionKeyPressed: false, resetToken: UUID(), onOpen: {}, onAction: { _ in }, contextMenu: { AppMenu() })
                        .opacity(changed && name == "Music" ? 0 : 1)
                }
            }.frame(width: 260).fixedSize().padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .scaleEffect(0.63).offset(y: changed ? -12 : 0)
        case .stickies:
            FinderSample(height: 88).offset(x: -28)
            StickySample(size: .standard, height: 120, dark: style.dark)
                .fixedSize().scaleEffect(0.46).offset(x: changed ? 60 : 30, y: changed ? -7 : 8)
                .shadow(radius: changed ? 8 : 2)
        }
    }
}
