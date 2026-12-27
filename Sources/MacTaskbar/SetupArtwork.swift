import AppKit
import SwiftUI
import TaskbarCore

private struct BlueField: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.34, green: 0.41, blue: 0.64),
                                Color(red: 0.12, green: 0.20, blue: 0.37)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(RadialGradient(colors: [.mint.opacity(0.39), .clear], center: .topTrailing,
                                    startRadius: 0, endRadius: 400))
    }
}

struct SetupArtwork: View {
    enum Scene { case welcome, windows, dock }
    @ObservedObject var model: SettingsPanelModel
    let scene: Scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var panel = false
    @State private var pointing = false

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let w = proxy.size.width
            let settings = model.settings
            let configuration = settings.shelfConfiguration
            let scale = min(w * 0.76 / configuration.width, h * 0.60 / configuration.height)
            ZStack {
                BlueField()
                FinderSample(height: min(w * 0.64, h * (scene == .dock ? 0.47 : 0.54)))
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 7)
                    .offset(x: panel ? 60 : 0, y: scene == .welcome ? -24 : -12)
                    .opacity(panel ? 0.13 : 1)
                if scene == .welcome {
                    PanelCanvasSample(configuration: configuration, appearance: settings.shelfAppearance,
                                      style: settings.style, motion: settings.shelfAnimation)
                        .frame(width: configuration.width, height: configuration.height)
                        .clipShape(RoundedRectangle(cornerRadius: configuration.height * 0.06, style: .continuous))
                        .scaleEffect(scale).frame(width: w, height: h * 0.60)
                        .scaleEffect(panel ? 1 : 0.82, anchor: .bottom)
                        .opacity(panel ? 1 : 0)
                        .offset(y: -h * 0.085)
                }
                BarSample(model: model, grouping: false).bar(width: w)
                    .frame(width: w, height: h)
                    .offset(y: scene == .welcome ? -44 : 0)
                if scene == .welcome && !reduceMotion {
                    DemoPointer().opacity(pointing ? 1 : 0)
                        .position(x: pointing ? (settings.barAlignment == .left ? 34 : w * 0.25) : w * 0.44, y: h - (pointing ? 54 : 102))
                }
            }.frame(width: w, height: h).clipped()
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: reduceMotion) {
            panel = false; pointing = false
            guard scene == .welcome, !reduceMotion else { return }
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
    @State private var selected = Highlight.gestures
    @State private var automatic = true
    @State private var advanced = false

    var body: some View {
        VStack(spacing: 18) {
            Text(L10n.tr("You’re all set.")).font(.largeTitle.bold())
            BlueField().frame(height: 278)
                .overlay { sample(selected, changed: advanced).id(selected) }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .allowsHitTesting(false).accessibilityHidden(true)
            Picker("", selection: Binding(get: { selected }, set: { choice in
                automatic = false
                selected = choice
            })) {
                ForEach(Highlight.allCases, id: \.self) { item in Text(item.title).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            Text(selected.detail).font(.title3).multilineTextAlignment(.center)
        }.task(id: reduceMotion ? -1 : selected.rawValue) {
            advanced = false
            guard !reduceMotion else { return }
            do {
                repeat {
                    try await Task.sleep(for: .seconds(1.5))
                    withAnimation(.smooth(duration: 0.65)) { advanced = true }
                    try await Task.sleep(for: .seconds(3))
                    withAnimation(.smooth(duration: 0.45)) { advanced = false }
                    try await Task.sleep(for: .seconds(2.5))
                    if automatic {
                        selected = Highlight.allCases[(selected.rawValue + 1) % Highlight.allCases.count]
                        return
                    }
                } while !Task.isCancelled
            } catch { return }
        }
    }

    @ViewBuilder private func sample(_ item: Highlight, changed: Bool) -> some View {
        let style = model.settings.style
        switch item {
        case .gestures:
            FinderSample(height: 176).offset(x: changed ? -154 : 0)
            HStack(spacing: 4) {
                ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.82)).frame(width: 12, height: 12).shadow(radius: 2) }
            }.offset(x: changed ? -106 : 86, y: 16)
        case .switcher:
            HStack(spacing: 16) {
                ForEach([false, true], id: \.self) { selected in
                    SwitcherSizeSample(height: 117, style: style)
                        .opacity(selected == changed ? 1 : 0.55)
                        .scaleEffect(selected == changed ? 1 : 0.88)
                }
            }.fixedSize().offset(y: -13)
            Text("⌘  Tab").font(.headline).foregroundStyle(.white).offset(y: 105)
        case .running:
            VStack(spacing: 1) {
                ForEach(changed ? ["Maps", "Mail"] : ["Music", "Maps", "Mail"], id: \.self) { name in
                    let path = "/System/Applications/" + name + ".app"
                    let entry = RunningAppEntry(id: name, pid: nil, bundleID: "", name: name, bundlePath: path,
                                                section: .running, windowCount: 1, isHidden: false, isMinimizedOnly: false,
                                                isFrontmost: false, isFinder: false, canQuit: true, isSkippedOnQuitAll: false, coalitionPIDs: [])
                    RunningAppRowView(entry: entry, icon: NSWorkspace.shared.icon(forFile: path), style: style,
                                      optionKeyPressed: false, resetToken: UUID(), onOpen: {}, onAction: { _ in }, contextMenu: { AppMenu() })
                        .overlay(alignment: .trailing) {
                            if name == "Music" { Image(systemName: "xmark.circle.fill").padding(.trailing, 8) }
                        }
                }
            }.frame(width: 260).fixedSize().padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 8)
            if !reduceMotion { DemoPointer().offset(x: changed ? 120 : 56, y: changed ? -32 : 26).opacity(changed ? 0 : 1) }
        case .stickies:
            FinderSample(height: 176).offset(x: changed ? 12 : -68)
            StickySample(size: .standard, height: 120, dark: style.dark)
                .fixedSize().offset(x: 96, y: -5).opacity(changed || reduceMotion ? 1 : 0)
                .shadow(radius: changed ? 8 : 2)
        }
    }
}
