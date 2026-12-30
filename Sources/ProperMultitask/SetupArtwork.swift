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

struct ArrangementSample: View {

    var body: some View {
        BlueField()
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
    case taskbar, panel, switcher, gestures, clipboard

    var page: SettingsPage {
        switch self {
        case .taskbar: .taskbar
        case .panel: .launchpad
        case .switcher: .switcher
        case .gestures: .gestures
        case .clipboard: .clipboard
        }
    }

    var key: ReferenceWritableKeyPath<Settings, Bool> {
        switch self {
        case .taskbar, .clipboard: \.taskbarEnabled
        case .panel: \.appPanelEnabled
        case .switcher: \.windowSwitcherEnabled
        case .gestures: \.windowGesturesEnabled
        }
    }
}

struct ModuleChoices: View {
    @ObservedObject var model: SettingsPanelModel
    let gestureUnavailableReason: String?

    var body: some View {
        VStack(spacing: 10) {
            ForEach(Highlight.allCases.filter { $0.page.isModule }, id: \.self) { module in
                if module != .taskbar { Divider() }
                let unavailable = module == .gestures ? gestureUnavailableReason : nil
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
    let gestureUnavailableReason: String?
    let customizing: Bool
    @State private var selected = Highlight.taskbar
    @State private var automatic = true
    @State private var advanced = false
    @State private var pointingAtLink = false

    private var settings: Settings { model.settings }
    private var shortcut: String {
        model.keyboardLayout.switcherTitle(for: settings.shortcutSettings.switcherShortcut)
    }

    private var detail: String {
        if selected == .gestures, let gestureUnavailableReason { return gestureUnavailableReason }
        if selected == .clipboard && !settings.taskbarEnabled { return L10n.tr("Clipboard requires Taskbar.") }
        guard settings[keyPath: selected.key] else { return L10n.fmt("%@ is turned off.", selected.page.title) }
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
        case .gestures:
            return settings.windowGestureSettings.fingers == 3
                ? L10n.tr("Point at a window and swipe with three fingers.")
                : L10n.tr("Point at a window and swipe with four fingers.")
        case .clipboard:
            return model.controller.clipboard.options.enabled
                ? L10n.tr("Open Clipboard to reuse copied text, images, and files.")
                : L10n.tr("Turn on Clipboard History to reuse copied text, images, and files.")
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(L10n.tr("You’re all set.")).font(.largeTitle.bold())
            BlueField().frame(height: 272)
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
                            if settings[keyPath: next.key] {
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
            }.environment(\.colorScheme, bar.dark ? .dark : .light)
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
        case .gestures:
            let count = settings.windowGestureSettings.fingers
            FinderSample(height: 194, layout: .documents)
                .shadow(color: .black.opacity(0.3), radius: 13, y: 6)
                .offset(x: changed ? -162 : 162, y: -18)
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").opacity(changed ? 1 : 0.35)
                ForEach(0..<count, id: \.self) { i in
                    Circle().frame(width: 10, height: 10)
                        .offset(y: i == 0 || i == count - 1 ? 2 : -2)
                }
                Image(systemName: "chevron.right").opacity(changed ? 0.35 : 1)
            }
            .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 13).frame(height: 32)
            .background(.black.opacity(0.52), in: Capsule())
            .offset(x: changed ? -32 : 32, y: 109)
        case .clipboard:
            let bar = settings.barStyle
            let clipboard = model.controller.clipboard
            let width = 3 * clipboard.cardStride + 2 * StickyStripLayout.chromeInset
            let height = (clipboard.options.height ?? clipboard.options.width)
                + 2 * (PreviewLayout.selectionInset + StickyStripLayout.chromeInset)
            GeometryReader { proxy in
                let scale = min((proxy.size.width - 32) / width, (proxy.size.height - bar.metrics.barHeight - 32) / height)
                VStack(spacing: 8) {
                    ZStack {
                        FinderSample(height: 154, layout: .documents)
                            .shadow(radius: 6, y: 4)
                            .opacity(changed ? 0 : 1)
                        ClipboardSample(model: clipboard, highlightLink: pointingAtLink)
                            .frame(width: width, height: height)
                            .scaleEffect(scale * (changed ? 1 : 0.94), anchor: .bottom)
                            .frame(width: width * scale, height: height * scale, alignment: .bottom)
                            .opacity(changed ? 1 : 0)
                            .animation(.smooth(duration: 0.32).delay(changed ? 0.5 : 0), value: changed)
                    }
                    BarButtonSample(style: bar, button: .clipboard, title: "", width: bar.metrics.controlHeight, selected: changed)
                        .frame(width: bar.metrics.controlHeight, height: bar.metrics.controlHeight)
                        .padding(.horizontal, 36).frame(height: bar.metrics.barHeight)
                        .background(TaskbarBackdropMaterial(style: bar))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            DemoPointer().offset(x: changed ? 0 : 104, y: pointingAtLink ? -74 : (changed ? 0 : -36))
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.colorScheme, bar.dark ? .dark : .light)
            }
        }
    }
}

struct SwipeOverview: View {
    let fingers: Int
    let enabled: Bool
    @State private var hover: Int?
    @State private var first = 0
    @State private var start = Date()

    private struct Frame {
        let direction: Int
        let emphasis, travel, centered, contacts, minimizing: CGFloat

        init(seconds: Double, first: Int, hover: Int?, playing: Bool) {
            let elapsed = max(0, seconds) / 2.5
            direction = hover ?? (first + Int(elapsed)) % 4
            let t = playing ? elapsed.truncatingRemainder(dividingBy: 1) : 0
            func ease(_ begin: Double, _ end: Double) -> CGFloat {
                let x = min(1, max(0, (t - begin) / (end - begin)))
                return x * x * (3 - 2 * x)
            }
            emphasis = ease(0.07, 0.25) * (1 - ease(0.84, 1))
            travel = ease(0.09, 0.28)
            let appear = ease(0, 0.09)
            let settle = ease(0.14, 0.41)
            centered = appear * (1 - settle)
            contacts = playing ? appear * (1 - ease(0.78, 0.96)) : 1
            minimizing = settle
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !enabled)) { tick in
            let frame = Frame(seconds: tick.date.timeIntervalSince(start), first: first, hover: hover, playing: enabled)
            VStack(spacing: 27) {
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { i in
                        example(i, frame)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { hover = i }
                                else if hover == i {
                                    hover = nil
                                    first = (i + 1) % 4
                                }
                                start = Date()
                            }
                    }
                }
                pad(frame)
            }
        }
        .opacity(enabled ? 1 : 0.55)
        .onChange(of: enabled) { start = Date() }
    }

    private func pad(_ frame: Frame) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let heights: [CGFloat] = fingers == 3 ? [3, -4, 1] : [1, -6, -3, 6]
        return ZStack {
            shape.fill(.linearGradient(colors: [Color(white: 0.986), Color(white: 0.948)], startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(.black.opacity(0.17), lineWidth: 0.75)
            HStack(spacing: 7) {
                ForEach(0..<fingers, id: \.self) { i in
                    Circle().fill(Color(red: 0.60, green: 0.67, blue: 0.73))
                        .frame(width: 15, height: 15).offset(y: heights[i])
                }
            }
            .offset(x: [-32, 32, 0, 0][frame.direction] * frame.travel,
                    y: [0, 0, -24, 24][frame.direction] * frame.travel)
            .opacity(frame.contacts)
        }.frame(width: 158, height: 98)
    }

    private var wallpaper:some View {
        ZStack {
            LinearGradient(colors:[Color(red:0.68,green:0.76,blue:0.82),Color(red:0.41,green:0.52,blue:0.63)],startPoint:.topLeading,endPoint:.bottomTrailing)
            Ellipse().fill(.linearGradient(colors:[.white.opacity(0.34),.clear],startPoint:.top,endPoint:.center))
                .frame(width:262,height:124).rotationEffect(.degrees(-21)).offset(x:15,y:68)
            Ellipse().fill(.linearGradient(colors:[Color(red:0.26,green:0.35,blue:0.48).opacity(0.38),.clear],startPoint:.top,endPoint:.center))
                .frame(width:247,height:100).rotationEffect(.degrees(14)).offset(x:-18,y:76)
        }
    }
    private func window(_ wide: Bool, centered: CGFloat) -> some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:1.6){
                    ForEach([Color.red,.yellow,.green],id:\.self){color in Circle().fill(color).frame(width:3.1,height:3.1)}
                }.padding(.bottom,4)
                ForEach(0..<5,id:\.self){n in
                    HStack(spacing:2){
                        RoundedRectangle(cornerRadius:0.8).fill(.blue.opacity(0.65)).frame(width:2.8,height:2.8)
                        Capsule().fill(.secondary.opacity(0.35)).frame(width:n==1 ? 7:9,height:1.8)
                    }
                }
                Spacer(minLength:0)
            }.padding(4).frame(width:22).background(.indigo.opacity(0.08))
            VStack(spacing:5){
                HStack(spacing:3){
                    Image(systemName:"chevron.left")
                    Image(systemName:"chevron.right")
                    Spacer()
                    Image(systemName:"square.grid.2x2")
                    Image(systemName:"magnifyingglass")
                }.font(.system(size:4.5,weight:.semibold)).foregroundStyle(.secondary).padding(.horizontal,5).frame(height:11)
                ForEach(0..<3,id:\.self){row in
                    HStack(spacing:4.5){
                        ForEach(0..<(wide ? 7:3),id:\.self){j in
                            VStack(spacing:1.5){
                                Image(systemName:"folder.fill").font(.system(size:8)).foregroundStyle(.linearGradient(colors:[Color(red:0.49,green:0.78,blue:0.96),Color(red:0.24,green:0.55,blue:0.82)],startPoint:.top,endPoint:.bottom))
                                Capsule().fill(.secondary.opacity(0.45)).frame(width:6,height:1.2)
                            }.opacity(row==2 && j > (wide ? 3:0) ? 0:1)
                        }
                    }
                }
                Spacer(minLength:0)
            }.frame(maxWidth:.infinity)
        }.frame(width: wide ? 136 : 66, height: 76)
        .background(Color(nsColor: .windowBackgroundColor),in:RoundedRectangle(cornerRadius:6))
        .clipShape(RoundedRectangle(cornerRadius:6))
        .shadow(color:.black.opacity(0.24),radius:3,y:2)
        .scaleEffect(x: 1 + (wide ? -0.397 : 0.242) * centered, y: 1 - 0.276 * centered)
    }

    private func example(_ i: Int, _ frame: Frame) -> some View {
        let current = frame.direction == i
        let emphasis = current ? frame.emphasis : 0
        let muted = current ? 0 : frame.emphasis
        let centered = current ? frame.centered : 0
        let titles = [L10n.tr("Left Half"), L10n.tr("Right Half"), L10n.tr("Maximize"), L10n.tr("Minimize")]
        return VStack(spacing: 10) {
            ZStack {
                wallpaper.overlay(.white.opacity(0.12 * emphasis))
                if i < 3 {
                    window(i == 2, centered: centered)
                        .offset(x: (i == 2 ? 0 : i == 0 ? -35 : 35) * (1 - centered))
                } else {
                    let live = current && enabled ? frame.contacts : 0
                    Group {
                        RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.18))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.78), lineWidth: 0.8))
                            .frame(width: 66, height: 40).offset(y: -11)
                        Image(systemName: "arrow.down").font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white).shadow(color: .black.opacity(0.16), radius: 2, y: 1).offset(y: 9)
                    }.opacity(1 - live)
                    if live > 0 {
                        window(false, centered: 1)
                            .scaleEffect(x: 1 - 0.8 * frame.minimizing, y: 1 - 0.94 * frame.minimizing)
                            .offset(y: -5 + 36 * frame.minimizing)
                            .opacity(live * min(1, (1 - frame.minimizing) * 3))
                    }
                    Capsule().fill(.white).frame(width: 34, height: 5).shadow(radius: 2).offset(y: 31)
                }
            }
            .frame(width: 148, height: 88)
            .overlay(.white.opacity(0.19 * muted))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .shadow(color: .black.opacity(0.13 + 0.12 * emphasis), radius: 6 + 5 * emphasis, y: 3 + 3 * emphasis)
            .scaleEffect(1 + 0.07 * emphasis)
            HStack(spacing: 6) {
                Image(systemName: ["arrow.left", "arrow.right", "arrow.up", "arrow.down"][i])
                    .font(.system(size: 14, weight: .semibold))
                    .scaleEffect(0.94 + 0.1 * emphasis).opacity(0.55 + 0.35 * emphasis - 0.07 * muted)
                Text(titles[i]).font(.system(size: 13, weight: .medium))
                    .opacity(0.75 + 0.16 * emphasis - 0.17 * muted)
            }.foregroundStyle(.primary)
        }.fixedSize()
    }
}
