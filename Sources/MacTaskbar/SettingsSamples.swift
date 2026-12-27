import AppKit
import SwiftUI
import TaskbarCore

private enum SampleArt {
    @MainActor static let finder = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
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
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct SwitcherSizeSample: View {
    let height: CGFloat
    let style: TaskbarStyle

    var body: some View {
        let contour = SwitcherLayout.cardContour
        let inset = SwitcherLayout.previewInset
        let radius = SwitcherLayout.selectionContour.effectiveRadius
        let shape = RoundedRectangle(cornerRadius: radius)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: SwitcherLayout.labelGap) {
                Image(nsImage: SampleArt.finder).resizable()
                    .frame(width: SwitcherLayout.iconSize, height: SwitcherLayout.iconSize)
                Text(L10n.tr("Documents")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, contour.padding).frame(height: contour.span)
            FinderSample(height: height)
                .clipShape(RoundedRectangle(cornerRadius: contour.inset(by: inset).effectiveRadius))
                .shadow(color: .black.opacity(style.usesLiquidGlass ? (style.dark ? 0.2 : 0.13) : 0), radius: 3, y: 1)
                .padding([.horizontal, .bottom], inset)
        }
        .background {
            if !style.usesLiquidGlass {
                RoundedRectangle(cornerRadius: contour.effectiveRadius).fill(.white.opacity(style.dark ? 0.11 : 0.42))
            }
        }
        .padding(SwitcherLayout.selectionInset)
        .background {
            if style.usesLiquidGlass, #available(macOS 26, *) {
                let glass = style.dark ? Glass.regular : .clear
                shape.fill(.white.opacity(style.dark ? 0.23 : 0.70))
                    .overlay {
                        Color.clear.glassEffect(glass.tint(.white.opacity(style.dark ? 0.18 : 0.48)), in: shape)
                            .mask(shape.strokeBorder(lineWidth: 2))
                    }
            } else {
                shape.fill(.white.opacity(style.dark ? 0.28 : 0.76))
                    .overlay(shape.strokeBorder(.white.opacity(style.dark ? 0.18 : 0.38), lineWidth: 0.5))
            }
        }
        .padding(SwitcherLayout.margin)
        .background(PreviewPlate(style: style, radius: radius + SwitcherLayout.margin))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 3)
        .environment(\.colorScheme, style.dark ? .dark : .light)
        .padding(.vertical, 14).frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}

struct HoverSample: View {
    let height: CGFloat
    let style: TaskbarStyle
    let showDelay: Double
    let hideDelay: Double
    @State private var hovering: Bool?
    @State private var visible = true

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: PreviewLayout.cardInset) {
                Text(L10n.tr("Documents")).font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .background {
                        if style.usesLiquidGlass { PreviewPlate(style: style, radius: 16) }
                    }
                FinderSample(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: PreviewLayout.imageCornerRadius))
            }
            .fixedSize().padding(PreviewLayout.imageInset)
            .background(PreviewPlate(style: style, radius: PreviewLayout.plateCornerRadius))
            .shadow(color: .black.opacity(0.14), radius: 7, y: 2)
            .environment(\.colorScheme, style.dark ? .dark : .light)
            .opacity(visible ? 1 : 0)
            .overlay {
                if !visible {
                    Text(L10n.tr("Hover to try the show and hide delays."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            Image(nsImage: SampleArt.finder).resizable().frame(width: 32, height: 32)
                .padding(4).contentShape(Rectangle())
                .onHover { inside in
                    if inside || hovering == true { hovering = inside }
                }
                .help(L10n.tr("Hover to try the show and hide delays."))
        }
        .padding(.top, 8).frame(maxWidth: .infinity)
        .onChange(of: height) { visible = true; hovering = nil }
        .task(id: hovering) {
            guard let hovering else { return }
            do {
                try await Task.sleep(for: .milliseconds(hovering ? showDelay : hideDelay))
                visible = hovering
            } catch { return }
        }
    }
}

private struct BarButtonSample: View {
    let style: TaskbarStyle
    let button: Button
    let title: String
    let width: CGFloat
    let selected: Bool
    enum Button {
        case shelf, running(Int), stickies, overflow, window(LayoutItem)
    }

    @Environment(\.displayScale) private var displayScale

    private static let icons = [
        "Finder": SampleArt.finder,
        "Music": NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app"),
        "Maps": NSWorkspace.shared.icon(forFile: "/System/Applications/Maps.app")
    ].compactMapValues { TaskbarIconCache.prepare($0) }

    var body: some View {
        let (identifier, symbol, count, launcher): (String, String?, Int, Bool) = switch button {
        case .shelf: ("taskbar-app-shelf", "square.grid.3x3.fill", 0, true)
        case .running(let badge): ("taskbar-running-apps", "square.stack", badge, true)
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
            showsRunningIndicator: false, pressed: false, hovered: false)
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
        let launcher = style.launcherWidth(showLabel: label)
        let count = settings.runningAppsShowCountBadge ? model.controller.cachedRunningAppsSnapshot.badgeCount : 0
        let runningWidth = TaskButton.utilityCapsuleWidth(count: count, showsCount: settings.runningAppsShowCountBadge, style: style)
        let leading = launcher + metrics.spacing
            + (settings.runningAppsEnabled ? runningWidth + metrics.spacing : 0)
            + (settings.stickiesEnabled ? metrics.controlHeight + metrics.spacing : 0)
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
            BarButtonSample(style: style, button: .shelf,
                            title: label ? L10n.tr("Apps") : "", width: launcher, selected: false)
                .frame(width: launcher, height: style.launcherHeight)
                .padding(.bottom, style.isVista ? 0 : metrics.controlY)
            if settings.runningAppsEnabled {
                BarButtonSample(style: style, button: .running(count), title: "", width: runningWidth, selected: false)
                    .padding(.bottom, metrics.controlY)
            }
            if settings.stickiesEnabled {
                BarButtonSample(style: style, button: .stickies, title: "", width: metrics.controlHeight,
                                selected: false)
                    .padding(.bottom, metrics.controlY)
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

struct PanelSample: View {
    let configuration: ShelfConfiguration
    let appearance: ShelfAppearance
    let motion: ShelfAnimation
    let style: TaskbarStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let scale = 0.27
        Color.clear
            .frame(width: configuration.width * scale, height: configuration.height * scale)
            .overlay {
                PanelCanvasSample(configuration: configuration, appearance: appearance, style: style, motion: motion)
                    .frame(width: configuration.width, height: configuration.height)
                    .scaleEffect(scale)
            }
        .keyframeAnimator(initialValue: 1.0, trigger: motion) { content, progress in
            content.scaleEffect(x: motion.usesGenie ? progress * progress : progress, y: progress, anchor: .bottom)
                .blur(radius: motion.usesSoftFocus ? 8 * (1 - progress) : 0)
                .opacity(progress)
        } keyframes: { _ in
            MoveKeyframe(reduceMotion ? 1.0 : (motion.usesSoftFocus ? 0.72 : 0.13))
            CubicKeyframe(1.0, duration: 0.38 / motion.playbackRate)
        }
        .frame(maxWidth: .infinity).frame(height: 298)
        .background(SampleDesktop()).clipShape(RoundedRectangle(cornerRadius: 10))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PanelCanvasSample: NSViewRepresentable {
    let configuration: ShelfConfiguration
    let appearance: ShelfAppearance
    let style: TaskbarStyle
    let motion: ShelfAnimation

    private static let items: [ShelfTileContent] = {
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
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(spacing: StickyStripLayout.titleSpacing) {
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
                .clipShape(shape)
                .background(shape.fill(Color(nsColor: palette.background)))
                .overlay(shape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75))
        }
        .frame(width: size.cardWidth).padding(.vertical, 8).frame(maxWidth: .infinity)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
