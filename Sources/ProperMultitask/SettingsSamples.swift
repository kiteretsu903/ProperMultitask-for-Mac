import AppKit
import GenieWarpMesh
import SwiftUI
import TaskbarCore

private enum SampleArt {
    @MainActor static let finder = TaskbarIconCache.prepare(
        NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
    ) ?? TaskbarIconCache.fallbackApplicationIcon
    static let desktop: CGImage? = {
        let file = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1200
        ] as CFDictionary)
    }()
}

private struct SampleDesktop: View {
    var body: some View {
        if let image = SampleArt.desktop {
            GeometryReader { proxy in
                Image(decorative: image, scale: 2).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            }
        }
    }
}

struct FinderSample: View {
    private var radius: CGFloat {
        if #available(macOS 26, *) { return height * 0.074 }
        return height * 0.045
    }
    let height: CGFloat
    enum Layout { case standard, documents, pictures }
    var layout: Layout = .standard
    var body: some View {
        content.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
    var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: height * 0.024) {
                ForEach([Color.red, .yellow, .green], id: \.self) { color in
                    Circle().fill(color).frame(width: height * 0.035)
                }
                Spacer()
                Image(systemName: "square.grid.2x2")
                Image(systemName: "magnifyingglass")
            }
            .foregroundStyle(.secondary).font(.system(size: height * 0.054))
            .padding(.horizontal, height * 0.06).frame(height: height * 0.16)
            .background(.primary.opacity(0.05))
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: height * 0.055) {
                    ForEach(["clock", "desktopcomputer", "doc", "arrow.down.circle", "icloud"], id: \.self) { icon in
                        HStack(spacing: height * 0.02) {
                            Image(systemName: icon).foregroundStyle(.blue).frame(width: height * 0.065)
                            Capsule().fill(.secondary.opacity(0.4)).frame(width: height * 0.13, height: height * 0.019)
                        }
                    }
                }
                .font(.system(size: height * 0.048))
                .frame(width: height * 0.30).frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, height * 0.08).background(.primary.opacity(0.04))
                Grid(horizontalSpacing: height * 0.075, verticalSpacing: height * 0.14) {
                    ForEach(0..<2) { row in
                        GridRow {
                            ForEach(0..<3) { column in
                                VStack(spacing: height * 0.025) {
                                    if layout == .pictures {
                                        Image(systemName: "photo.fill").symbolRenderingMode(.monochrome)
                                            .foregroundStyle([Color.teal, .indigo, .orange, .green, .pink, .blue][3 * row + column])
                                            .font(.system(size: height * 0.17))
                                    } else {
                                        Image(systemName: "folder.fill").foregroundStyle(.cyan)
                                            .font(.system(size: height * (layout == .standard ? 0.14 : 0.17)))
                                    }
                                    Capsule().fill(.secondary.opacity(0.5)).frame(width: height * 0.11, height: height * 0.016)
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
        }
        .frame(width: (height * (layout == .standard ? 1.25 : 1.72)).rounded(), height: height)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SwitcherSizeSample: View {
    @Environment(\.colorScheme) private var colorScheme
    let height: CGFloat
    let style: TaskbarStyle

    var body: some View {
        let contour = SwitcherLayout.cardContour
        let inset = SwitcherLayout.previewInset
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: SwitcherLayout.labelGap) {
                Image(nsImage: SampleArt.finder).resizable()
                    .frame(width: SwitcherLayout.iconSize, height: SwitcherLayout.iconSize)
                Text(L10n.tr("Documents")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, contour.padding).frame(height: contour.span)
            FinderSample(height: height).content
                .environment(\.colorScheme, colorScheme)
                .clipShape(PreviewCardGeometry.innerShape)
                .shadow(color: .black.opacity(style.usesLiquidGlass ? (style.dark ? 0.2 : 0.13) : 0), radius: 3, y: 1)
                .padding([.horizontal, .bottom], inset)
        }
        .background {
            if !style.usesLiquidGlass {
                SwitcherShape(contour: contour).fill(.white.opacity(style.dark ? 0.11 : 0.42))
            }
        }
        .padding(SwitcherLayout.selectionInset)
        .background {
            SwitcherHighlight(shape: SwitcherShape(contour: SwitcherLayout.selectionContour), style: style)
        }
        .padding(SwitcherLayout.margin)
        .background(SwitcherPlate(style: style))
        .environment(\.colorScheme, style.dark ? .dark : .light)
        .padding(.vertical, 14).frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}

struct HoverSample: View {
    let height: CGFloat
    let style: TaskbarStyle
    let delay: Double
    @State private var hovering: Bool?
    @State private var visible = true

    static func preview(height: CGFloat, style: TaskbarStyle) -> some View {
        FinderSample(height: height).content
            .clipShape(PreviewCardGeometry.innerShape)
            .padding([.horizontal, .bottom], PreviewLayout.cardInset)
            .padding(.top, SwitcherLayout.cardContour.span)
            .overlay(alignment: .topLeading) {
                PreviewWindowTitle(icon: SampleArt.finder, title: L10n.tr("Documents"), style: style)
                    .environment(\.colorScheme, style.dark ? .dark : .light)
                    .padding(PreviewLayout.titlePadding)
            }
            .fixedSize().padding(PreviewLayout.selectionInset)
            .background {
                PreviewPlate(style: style, shape: PreviewCardGeometry.plateShape)
                    .environment(\.colorScheme, style.dark ? .dark : .light)
            }
            .shadow(color: .black.opacity(0.14), radius: 7, y: 2)
    }

    var body: some View {
        VStack(spacing: 10) {
            Self.preview(height: height, style: style)
                .opacity(visible ? 1 : 0)
                .overlay {
                    if !visible {
                        Text(L10n.tr("Hover to try the delay."))
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
            Image(nsImage: SampleArt.finder).resizable().frame(width: 32, height: 32)
                .padding(4).contentShape(Rectangle())
                .onHover { inside in
                    if inside || hovering == true { hovering = inside }
                }
                .help(L10n.tr("Hover to try the delay."))
        }
        .padding(.top, 8).frame(maxWidth: .infinity)
        .onChange(of: height) { visible = true; hovering = nil }
        .task(id: hovering) {
            guard let hovering else { return }
            do {
                try await Task.sleep(for: .milliseconds(delay))
                visible = hovering
            } catch { return }
        }
    }
}

struct BarButtonSample: View {
    let style: TaskbarStyle
    let button: Button
    let title: String
    let width: CGFloat
    let selected: Bool
    enum Button {
        case shelf, running(Int), stickies, clipboard, overflow, window(LayoutItem)
    }

    @Environment(\.displayScale) private var displayScale

    private static let icons: [String: NSImage] = [
        "Finder": SampleArt.finder,
        "Music": TaskbarIconCache.prepare(NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app")),
        "Maps": TaskbarIconCache.prepare(NSWorkspace.shared.icon(forFile: "/System/Applications/Maps.app"))
    ].compactMapValues { $0 }

    var body: some View {
        let (identifier, symbol, count, launcher): (String, String?, Int, Bool) = switch button {
        case .shelf: ("taskbar-app-shelf", "square.grid.3x3.fill", 0, true)
        case .running(let badge): ("taskbar-running-apps", "square.stack", badge, true)
        case .clipboard: ("taskbar-clipboard", "doc.on.clipboard", 0, true)
        case .stickies: ("taskbar-stickies", "note.text", 0, true)
        case .overflow: ("overflow", "ellipsis", 0, false)
        case .window(let item): (item.app, nil, item.windows.count, false)
        }
        let appIcon = symbol == nil
        let icon = if let symbol { NSImage(systemSymbolName: symbol, accessibilityDescription: nil) } else { Self.icons[identifier] }
        let height = if case .shelf = button { style.launcherHeight } else { style.metrics.controlHeight }
        let geometry = TaskbarControlGeometry(size: CGSize(width: width, height: height), style: style, text: title,
            count: count, showsSingleCount: launcher, compact: title.isEmpty, launcher: launcher,
            appIcon: appIcon, displayScale: displayScale)
        let value = TaskbarControlPresentation(geometry: geometry, style: style, icon: icon, template: !appIcon,
            text: title, count: count, showsSingleCount: launcher, notificationBadge: nil,
            label: title, identifier: identifier, enabled: true, selected: selected, launcher: launcher,
            showsRunningIndicator: false, pressed: false, hovered: false, countHovered: false)
        TaskbarControlContent(value: value)
            .background {
                if !geometry.isStandaloneIcon && !value.isOrb { TaskbarControlPlate(value: value) }
            }
    }
}

struct BarSample: View {
    @ObservedObject var model: SettingsPanelModel
    let grouping: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            bar(width: proxy.size.width)
        }
        .frame(height: 108)
        .background(SampleDesktop())
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    func bar(width: CGFloat) -> some View {
        let settings = model.settings
        let style = settings.barStyle
        let metrics = style.metrics
        let scale = style.size.scale
        let label = settings.showAppsLabel && !style.isVista
        let appPanelEnabled = settings.appPanelEnabled
        let launcher = appPanelEnabled ? style.launcherWidth(showLabel: label) : 0
        let count = settings.runningAppsShowCountBadge ? model.controller.cachedRunningAppsSnapshot.badgeCount : 0
        let runningWidth = TaskButton.utilityCapsuleWidth(count: count, showsCount: settings.runningAppsShowCountBadge, style: style)
        let leading = (appPanelEnabled ? launcher + metrics.spacing : 0)
            + (settings.runningAppsEnabled ? runningWidth + metrics.spacing : 0)
            + (settings.stickiesEnabled ? metrics.controlHeight + metrics.spacing : 0)
            + (model.controller.clipboard.options.button ? metrics.controlHeight + metrics.spacing : 0)
        let available = (model.sampleScreenWidth ?? width) - metrics.horizontalInsets - leading
        let documents = L10n.tr("Documents")
        let items = [LayoutItem(app: "Finder", windows: [documents]),
                     LayoutItem(app: "Music", windows: [L10n.tr("Music")]),
                     LayoutItem(app: "Finder", windows: [L10n.tr("Downloads")]),
                     LayoutItem(app: "Maps", windows: [L10n.tr("Travel")])]
        let ordered = TaskbarOrder().arranged(grouping ? items : Array(items.prefix(2)), groupByApp: settings.groupItemsByApp)
        let layout = LayoutEngine.layout(ordered, available: available / scale, spacing: metrics.spacing / scale,
            buttonWidth: settings.buttonWidth, groupByApp: settings.groupItemsByApp, mergeMode: settings.mergeMode,
            showMergedAppName: settings.showMergedAppName,
            compactWidths: ["Finder": TaskButton.compactCapsuleWidth(count: grouping ? 2 : 1, style: style)])
        let buttons = Array(zip(layout.items, layout.widths))
        let contentWidth = metrics.horizontalInsets + leading + layout.widths.reduce(0, +) * scale
            + CGFloat(buttons.count - 1) * metrics.spacing + (layout.overflow.isEmpty ? 0 : 36 * scale + metrics.spacing)
        let fit = min(1, width / contentWidth)
        return HStack(alignment: .bottom, spacing: metrics.spacing) {
            if appPanelEnabled {
                BarButtonSample(style: style, button: .shelf,
                                title: label ? L10n.tr("Apps") : "", width: launcher, selected: false)
                    .frame(width: launcher, height: style.launcherHeight)
                    .padding(.bottom, style.isVista ? 0 : metrics.controlY)
            }
            if settings.runningAppsEnabled {
                BarButtonSample(style: style, button: .running(count), title: "", width: runningWidth, selected: false)
                    .padding(.bottom, metrics.controlY)
            }
            if settings.stickiesEnabled {
                BarButtonSample(style: style, button: .stickies, title: "", width: metrics.controlHeight,
                                selected: false)
                    .padding(.bottom, metrics.controlY)
            }
            if model.controller.clipboard.options.button {
                BarButtonSample(style: style, button: .clipboard, title: "", width: metrics.controlHeight, selected:false)
                    .padding(.bottom,metrics.controlY)
            }
            ForEach(buttons, id: \.0.windows.first) { item, logicalWidth in
                let merged = layout.collapsedApps.contains(item.app)
                let compact = layout.collapsedToIcons || (merged && !settings.showMergedAppName)
                let text = merged ? L10n.tr(item.app) : item.windows[0]
                BarButtonSample(style: style, button: .window(item), title: compact ? "" : text,
                                width: logicalWidth * scale, selected: item.windows.contains(documents))
                    .frame(width: logicalWidth * scale, height: metrics.controlHeight)
                    .padding(.bottom, metrics.controlY)
            }
            if !layout.overflow.isEmpty {
                BarButtonSample(style: style, button: .overflow, title: "", width: 36 * scale, selected: false)
                    .padding(.bottom, metrics.controlY)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: layout.items)
        .padding(.horizontal, metrics.leadingInset)
        .frame(width: width / fit, height: metrics.barHeight, alignment: settings.barAlignment == .left ? .bottomLeading : .bottom)
        .background(TaskbarBackdropMaterial(style: style))
        .environment(\.colorScheme, style.dark ? .dark : .light)
        .scaleEffect(fit, anchor: .bottom)
        .frame(width: width).frame(maxHeight: .infinity, alignment: .bottom)
    }
}

struct PanelPreviewAnchor: Equatable {
    let button: NSRect
    let visible: NSRect
}

struct PanelPreviewGeometry: Equatable {
    let destination: NSRect
    let opener: NSRect
    let envelope: NSRect

    @MainActor static func resolve(
        configuration: ShelfConfiguration,
        style: TaskbarStyle,
        alignment: TaskbarAlignment,
        showAppsLabel: Bool,
        liveAnchor: PanelPreviewAnchor?,
        fallbackScreenWidth: CGFloat? = nil
    ) -> Self {
        let panelSize = CGSize(width: configuration.width, height: configuration.height)
        let opener: NSRect
        let visible: NSRect
        if let liveAnchor, !liveAnchor.button.isEmpty, !liveAnchor.visible.isEmpty {
            opener = liveAnchor.button
            visible = liveAnchor.visible
        } else {
            let metrics = style.metrics
            let showsLabel = !style.isVista && showAppsLabel
            let launcherWidth = max(24, style.launcherWidth(showLabel: showsLabel))
            let launcherHeight = max(24, style.launcherHeight)
            let screenWidth = max(panelSize.width + 24, fallbackScreenWidth ?? 1440)
            let screenHeight = max(panelSize.height + metrics.barHeight + 32, 900)
            visible = NSRect(x: 0, y: 0, width: screenWidth, height: screenHeight)
            let x = alignment.origin(
                contentWidth: launcherWidth,
                panelWidth: visible.width,
                leading: metrics.leadingInset,
                trailing: metrics.trailingInset
            )
            let y = style.isVista ? 0 : metrics.controlY
            opener = NSRect(x: x, y: y, width: launcherWidth, height: launcherHeight)
        }
        var destination = ShelfPortal.frame(
            anchor: opener,
            visible: visible,
            configuration: configuration,
            alignment: alignment
        )
        if destination.size != panelSize {
            let above = destination.midY >= opener.midY
            let x = alignment == .center ? destination.midX - panelSize.width / 2 : destination.minX
            let y = above ? opener.maxY + 8 : opener.minY - 8 - panelSize.height
            destination = NSRect(x: x.rounded(), y: y.rounded(), width: panelSize.width, height: panelSize.height)
        }
        let envelope = ShelfReveal.envelope(anchor: opener, destination: destination)
        return Self(destination: destination, opener: opener, envelope: envelope)
    }
}

struct PanelSample: View {
    let configuration: ShelfConfiguration
    let appearance: ShelfAppearance
    let motion: ShelfAnimation
    let style: TaskbarStyle
    var centeredPresentation: Bool = false
    var alignment: TaskbarAlignment = .center
    var showAppsLabel: Bool = true
    var liveAnchor: PanelPreviewAnchor? = nil
    var fallbackScreenWidth: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let scale = 0.27
        Color.clear
            .frame(width: configuration.width * scale, height: configuration.height * scale)
            .overlay {
                PanelRevealSample(configuration: configuration, appearance: appearance,
                                  style: style, motion: motion,
                                  centeredPresentation: centeredPresentation,
                                  alignment: alignment,
                                  showAppsLabel: showAppsLabel, liveAnchor: liveAnchor,
                                  fallbackScreenWidth: fallbackScreenWidth, reduceMotion: reduceMotion)
                    .frame(width: configuration.width, height: configuration.height)
                    .scaleEffect(scale)
            }
            .frame(maxWidth: .infinity).frame(height: 298)
            .background(SampleDesktop()).clipShape(RoundedRectangle(cornerRadius: 10))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PanelRevealSample: NSViewRepresentable {
    let configuration: ShelfConfiguration
    let appearance: ShelfAppearance
    let style: TaskbarStyle
    let motion: ShelfAnimation
    var centeredPresentation: Bool = false
    var alignment: TaskbarAlignment = .center
    var showAppsLabel: Bool = true
    var liveAnchor: PanelPreviewAnchor? = nil
    var fallbackScreenWidth: CGFloat? = nil
    let reduceMotion: Bool

    func makeNSView(context: Context) -> PanelRevealPreviewView {
        PanelRevealPreviewView(configuration: configuration, appearance: appearance,
                               style: style, motion: motion,
                               centeredPresentation: centeredPresentation,
                               alignment: alignment,
                               showAppsLabel: showAppsLabel, liveAnchor: liveAnchor,
                               fallbackScreenWidth: fallbackScreenWidth, reduceMotion: reduceMotion)
    }

    func updateNSView(_ view: PanelRevealPreviewView, context: Context) {
        view.update(configuration: configuration, appearance: appearance,
                    style: style, motion: motion,
                    centeredPresentation: centeredPresentation,
                    alignment: alignment,
                    showAppsLabel: showAppsLabel, liveAnchor: liveAnchor,
                    fallbackScreenWidth: fallbackScreenWidth, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ view: PanelRevealPreviewView, coordinator: ()) {
        view.cancelAnimation()
    }
}

@MainActor final class PanelRevealPreviewView: NSView {
    let canvas: ShelfCanvas
    let revealHost: ShelfRevealHost
    private let layerGenie = GenieLayerEffect()
    private var genieSurface: ShelfGenieSurface?
    private var configuration: ShelfConfiguration
    private var shelfAppearance: ShelfAppearance
    private var style: TaskbarStyle
    private var motion: ShelfAnimation
    private var centeredPresentation: Bool
    private var alignment: TaskbarAlignment
    private var showAppsLabel: Bool
    private var liveAnchor: PanelPreviewAnchor?
    private var fallbackScreenWidth: CGFloat?
    private var reduceMotion: Bool
    private var animationEpoch: UInt64 = 0
    private var pendingUpdate: DispatchWorkItem?

    override var isFlipped: Bool { true }

    init(configuration: ShelfConfiguration, appearance: ShelfAppearance,
         style: TaskbarStyle, motion: ShelfAnimation, centeredPresentation: Bool = false,
         alignment: TaskbarAlignment, showAppsLabel: Bool, liveAnchor: PanelPreviewAnchor?,
         fallbackScreenWidth: CGFloat?, reduceMotion: Bool) {
        self.configuration = configuration
        self.shelfAppearance = appearance
        self.style = style
        self.motion = motion
        self.centeredPresentation = centeredPresentation
        self.alignment = alignment
        self.showAppsLabel = showAppsLabel
        self.liveAnchor = liveAnchor
        self.fallbackScreenWidth = fallbackScreenWidth
        self.reduceMotion = reduceMotion
        let panelSize = CGSize(width: configuration.width, height: configuration.height)
        canvas = ShelfCanvas(frame: CGRect(origin: .zero, size: panelSize))
        revealHost = ShelfRevealHost(canvas: canvas, shadowInset: ShelfReveal.shadowInset)
        super.init(frame: CGRect(origin: .zero, size: panelSize))
        wantsLayer = true
        clipsToBounds = false
        placeRevealHostForRest()
        revealHost.present(CGRect(origin: .zero, size: panelSize))
    }

    override func layout() {
        if canvas.items.isEmpty { applyCanvasContent() }
        super.layout()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { cancelAnimation() }
    }

    func update(configuration: ShelfConfiguration, appearance: ShelfAppearance,
                style: TaskbarStyle, motion: ShelfAnimation, centeredPresentation: Bool = false,
                alignment: TaskbarAlignment, showAppsLabel: Bool, liveAnchor: PanelPreviewAnchor?,
                fallbackScreenWidth: CGFloat?, reduceMotion: Bool) {
        let motionChanged = self.motion != motion
        let sizeChanged = self.configuration.width != configuration.width || self.configuration.height != configuration.height
        let contentChanged = self.configuration != configuration || self.shelfAppearance != appearance || self.style != style || self.centeredPresentation != centeredPresentation || motionChanged
        self.configuration = configuration
        self.shelfAppearance = appearance
        self.style = style
        self.motion = motion
        self.centeredPresentation = centeredPresentation
        self.alignment = alignment
        self.showAppsLabel = showAppsLabel
        self.liveAnchor = liveAnchor
        self.fallbackScreenWidth = fallbackScreenWidth
        self.reduceMotion = reduceMotion

        if sizeChanged {
            cancelAnimation()
            let panelSize = CGSize(width: configuration.width, height: configuration.height)
            revealHost.logicalSize = panelSize
            placeRevealHostForRest()
            revealHost.present(CGRect(origin: .zero, size: panelSize))
        }
        if motionChanged {
            cancelAnimation()
            scheduleSync(playOpening: true)
        } else if contentChanged {
            if genieSurface != nil || revealHost.isRevealing || revealHost.keepsFlatSurface { cancelAnimation() }
            scheduleSync(playOpening: false)
        }
    }

    func cancelAnimation() {
        animationEpoch &+= 1
        pendingUpdate?.cancel()
        pendingUpdate = nil
        layerGenie.cancel()
        revealHost.windowWarpActive = false
        unwrapGenieSurface()
        revealHost.cancelReveal()
        placeRevealHostForRest()
        revealHost.present(CGRect(origin: .zero, size: CGSize(width: configuration.width, height: configuration.height)))
    }

    private func scheduleSync(playOpening: Bool) {
        pendingUpdate?.cancel()
        let epoch = animationEpoch
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.animationEpoch == epoch else { return }
            self.pendingUpdate = nil
            self.applyCanvasContent()
            if playOpening { self.playOpening(epoch: epoch) }
        }
        pendingUpdate = work
        DispatchQueue.main.async(execute: work)
    }

    private func applyCanvasContent() {
        canvas.configuration = configuration
        canvas.style(style, appearance: shelfAppearance, calibratedControls: !centeredPresentation && motion.usesGenie)
        if canvas.items.isEmpty {
            canvas.project(PanelCanvasSample.items, scope: nil, title: "", searching: false, selection: nil)
        }
        canvas.layoutSubtreeIfNeeded()
    }

    private func resolvedGeometry() -> PanelPreviewGeometry {
        PanelPreviewGeometry.resolve(
            configuration: configuration,
            style: style,
            alignment: alignment,
            showAppsLabel: showAppsLabel,
            liveAnchor: liveAnchor,
            fallbackScreenWidth: fallbackScreenWidth ?? window?.screen?.frame.width
        )
    }

    private func placeRevealHostForRest() {
        let inset = ShelfReveal.shadowInset
        if revealHost.superview !== self {
            revealHost.removeFromSuperview()
            addSubview(revealHost)
        }
        revealHost.autoresizingMask = []
        revealHost.frame = NSRect(
            x: -inset,
            y: -inset,
            width: configuration.width + inset * 2,
            height: configuration.height + inset * 2
        )
        revealHost.setBoundsOrigin(NSPoint(x: -inset, y: -inset))
    }

    private func placeRevealHost(for geometry: PanelPreviewGeometry) {
        if revealHost.superview !== self {
            revealHost.removeFromSuperview()
            addSubview(revealHost)
        }
        revealHost.autoresizingMask = []
        revealHost.frame = NSRect(
            x: -(geometry.destination.minX - geometry.envelope.minX),
            y: -(geometry.envelope.maxY - geometry.destination.maxY),
            width: geometry.envelope.width,
            height: geometry.envelope.height
        )
        revealHost.setBoundsOrigin(NSPoint(x: -ShelfReveal.shadowInset, y: -ShelfReveal.shadowInset))
    }

    private func unwrapGenieSurface() {
        guard let surface = genieSurface else { return }
        surface.detach()
        surface.removeFromSuperview()
        genieSurface = nil
        placeRevealHostForRest()
    }

    private func playOpening(epoch: UInt64) {
        let reduced = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if centeredPresentation {
            playCentered(reduced: reduced, epoch: epoch)
            return
        }
        if !reduced && motion.usesGenie && GenieLayerEffect.isAvailable {
            if playGenie(epoch: epoch) { return }
        }
        playRevealHost(reduced: reduced, epoch: epoch)
    }

    private func playCentered(reduced: Bool, epoch: UInt64) {
        unwrapGenieSurface()
        placeRevealHostForRest()
        let centeredMotion = ShelfCenteredRevealMotion(
            closing: false,
            reduced: reduced,
            from: 0,
            speed: motion.speed
        )
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationEpoch == epoch else { return }
                self.revealHost.settleCenteredReveal()
                self.placeRevealHostForRest()
                self.revealHost.present(CGRect(origin: .zero, size: CGSize(width: self.configuration.width, height: self.configuration.height)))
            }
        }
        revealHost.animateCentered(centeredMotion)
        centeredMotion.start = CACurrentMediaTime()
        CATransaction.commit()
    }

    private func playRevealHost(reduced: Bool, epoch: UInt64) {
        unwrapGenieSurface()
        let geometry = resolvedGeometry()
        placeRevealHost(for: geometry)
        let (origin, final) = ShelfPortal.revealCoordinates(geometry.opener, geometry.destination, in: geometry.envelope)
        let revealMotion = ShelfRevealMotion(animation: motion, closing: false, reduced: reduced, from: 0, previous: nil)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationEpoch == epoch else { return }
                self.settleRevealHost(reduced: reduced)
            }
        }
        revealHost.animate(revealMotion, origin: origin, destination: final, softFocus: !reduced && motion.usesSoftFocus)
        revealMotion.start = CACurrentMediaTime()
        CATransaction.commit()
    }

    private func settleRevealHost(reduced: Bool) {
        if !reduced && revealHost.settleFlatReveal() { return }
        placeRevealHostForRest()
        revealHost.present(CGRect(origin: .zero, size: CGSize(width: configuration.width, height: configuration.height)))
    }

    private func playGenie(epoch: UInt64) -> Bool {
        let geometry = resolvedGeometry()
        let destination = geometry.destination
        let opener = geometry.opener
        let backingScale = window?.backingScaleFactor ?? 2
        let source = destination.insetBy(dx: -ShelfReveal.shadowInset, dy: -ShelfReveal.shadowInset)
        let direction = ShelfPortal.genieDirection(anchor: opener, panel: destination)
        let target = ShelfPortal.genieTarget(anchor: opener, direction: direction, backingScale: backingScale)
        let corrected = GenieEffect().computeCorrectedFrame(sourceFrame: source, targetFrame: target, direction: direction) ?? source
        let viewport = source.union(corrected).union(target).insetBy(dx: -2, dy: -2).integral

        let surface = ShelfGenieSurface(frame: CGRect(origin: .zero, size: viewport.size))
        genieSurface = surface
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        addSubview(surface)
        surface.prepare(host: revealHost, source: source, viewport: viewport, scale: backingScale)
        surface.frame = NSRect(
            x: -(destination.minX - viewport.minX),
            y: -(viewport.maxY - destination.maxY),
            width: viewport.width,
            height: viewport.height
        )
        surface.layoutSubtreeIfNeeded()
        revealHost.windowWarpActive = true
        let activeMotion = motion
        layerGenie.failureHandler = { [weak self] in
            guard let self, self.animationEpoch == epoch else { return }
            self.revealHost.windowWarpActive = false
            self.unwrapGenieSurface()
            self.playRevealHost(reduced: false, epoch: epoch)
        }
        let ok = layerGenie.play(
            layer: surface.motionLayer,
            source: source,
            viewport: viewport,
            target: target,
            direction: direction,
            opening: true,
            duration: 0.50 / activeMotion.playbackRate,
            timing: activeMotion == .genieFast ? .gentleFast : .standard,
            backingScale: backingScale,
            backdropMask: surface.usesNativeMaterial ? nil : surface.backdropMask,
            materialInset: ShelfReveal.shadowInset,
            screen: window?.screen,
            liveShadowLayer: surface.nativeShadowLayer,
            liveMaterial: surface.usesNativeMaterial ? { [weak surface] map, visible in
                surface?.presentNativeMaterials(map, visible: visible)
            } : nil,
            completion: { [weak self] in
                guard let self, self.animationEpoch == epoch else { return }
                self.revealHost.windowWarpActive = false
                self.genieSurface?.settled()
            }
        )
        CATransaction.commit()
        if !ok {
            revealHost.windowWarpActive = false
            unwrapGenieSurface()
        }
        return ok
    }
}

struct PanelCanvasSample: NSViewRepresentable {
    let configuration: ShelfConfiguration
    let appearance: ShelfAppearance
    let style: TaskbarStyle
    let motion: ShelfAnimation

    static let items: [ShelfTileContent] = {
        let apps = ["Messages", "Maps", "Photos", "Mail", "Music", "Books", "Notes", "Reminders",
                    "Calculator", "FaceTime", "Podcasts", "TV", "App Store", "Preview", "Shortcuts",
                    "Freeform", "System Settings", "Clock", "Home", "Stocks", "Contacts", "TextEdit",
                    "Dictionary", "Chess", "Stickies", "QuickTime Player", "Font Book", "Photo Booth", "Calendar"]
        var values = apps.compactMap { name -> ShelfTileContent? in
            let url = URL(fileURLWithPath: "/System/Applications/\(name).app")
            guard let image = ArtworkQueue.prepare(url, pixels: 64) else { return nil }
            let label = FileManager.default.displayName(atPath: url.path)
            return ShelfTileContent(id: name, name: (label as NSString).deletingPathExtension, detail: "",
                                    folder: false, available: true, artwork: [image])
        }
        let tools = ["Terminal", "Activity Monitor", "Disk Utility", "Console"].compactMap { name in
            ArtworkQueue.prepare(URL(fileURLWithPath: "/System/Applications/Utilities/\(name).app"), pixels: 32)
        }
        values.append(ShelfTileContent(id: "Utilities", name: L10n.tr("Utilities"), detail: "",
                                       folder: true, available: true, artwork: tools, previewIDs: tools.indices.map { String($0) }))
        return values
    }()

    func makeNSView(context: Context) -> ShelfCanvas {
        ShelfCanvas(frame: CGRect(x: 0, y: 0, width: configuration.width, height: configuration.height))
    }

    func updateNSView(_ canvas: ShelfCanvas, context: Context) {
        // The canvas publishes changes to its own hosted controls and tiles.
        DispatchQueue.main.async { [weak canvas] in
            guard let canvas else { return }
            canvas.configuration = configuration
            canvas.style(style, appearance: appearance, calibratedControls: motion.usesGenie)
            if canvas.items.isEmpty {
                canvas.project(Self.items, scope: nil, title: "", searching: false, selection: nil)
            }
        }
    }
}

struct StickySample: View {
    let size: StickyCardSize
    let height: Double?
    let dark: Bool
    private static let note = StickyNote()
    var body: some View {
        let palette = StickyColorPalette.palette(for: .yellow, dark: dark)
        let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius)
        VStack(spacing: 0) {
            StickyNoteHeaderBar(note: Self.note, derivedTitle: L10n.tr("Weekend trip"), todoProgress: nil,
                                dark: dark, defaultFontSize: size.fontSize, hovered: false, isFloatingWindow: false,
                                onColorChanged: { _ in }, onToggleFloating: {}, onAdjustFontSize: { _ in }, onDelete: nil)
            StickyEditorRepresentable(
                noteID: Self.note.id,
                content: L10n.tr("Weekend trip\n\n09:30  Coffee at the station\n10:15  Train to the coast\n\nPack a jacket and the camera."),
                color: .yellow, dark: dark, fontSize: size.fontSize, isLockedOpen: false, focusToken: nil,
                onContentChanged: { _ in }, onRequestEditFocus: {}, onCreateNew: {}, onDismiss: {},
                onAdjustFontSize: { _ in }, onResetFontSize: {}, onFocusConsumed: { _ in })
                .frame(width: size.cardWidth, height: height ?? size.cardHeight)
        }
        .background(Color(nsColor: palette.background))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75))
        .frame(width: size.cardWidth).padding(.vertical, 8).frame(maxWidth: .infinity)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
