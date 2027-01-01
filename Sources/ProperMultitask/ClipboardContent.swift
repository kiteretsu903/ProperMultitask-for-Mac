import AppKit
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI
import TaskbarCore
import UniformTypeIdentifiers

private extension ClipKind {
    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .image: "photo"
        case .link: "link"
        case .file: "doc"
        case .color: "paintpalette"
        }
    }
}

@MainActor struct ClipboardStrip: View {
    @Bindable var model: ClipboardController
    @State private var initialHeight: CGFloat?
    @Namespace private var sectionSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var style: TaskbarStyle { model.host.settings.style }

    var body: some View {
        VStack(spacing: StickyStripLayout.topBarSpacing) {
            if !model.host.settings.clipboardActivated && !model.options.enabled {
                VStack(spacing: 12) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 34)).accessibilityHidden(true)
                    Text(L10n.tr("Clipboard")).font(.title2.bold())
                    Text(L10n.tr("Clipboard history is encrypted and stored on this Mac.")).foregroundStyle(.secondary)
                    Button(L10n.tr("Enable Clipboard History")) { model.options.enabled = true }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                toolbar.frame(height: StickyStripLayout.topBarHeight)
                if let message = model.message {
                    HStack {
                        Text(message)
                        if model.keyUnavailable {
                            Button(L10n.tr("Retry")) { model.retryAccess() }
                        } else {
                            Button(L10n.tr("Dismiss")) { model.message = nil }
                        }
                    }
                }
                if model.options.enabled && !WindowControlPermission.granted {
                    Button(L10n.tr("Enable direct paste in Accessibility…")) { SettingsWindow.openWindowControlSettings() }
                }
                if !model.options.enabled {
                    HStack {
                        Text(L10n.tr("Clipboard history is encrypted and stored on this Mac."))
                        Button(L10n.tr("Enable Clipboard History")) { model.options.enabled = true }
                    }
                } else if model.options.pausedUntil != nil {
                    Button(L10n.tr("Resume Recording")) { model.options.pausedUntil = nil }
                }
                if model.previewing, let row = model.current {
                    ClipCard(model: model, row: row, mode: .full).id(row.id)
                } else if model.keyUnavailable {
                    Color.clear
                } else if model.rows.isEmpty && model.loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.rows.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: model.favorites ? "star" : "doc.on.clipboard").font(.largeTitle)
                        Text(
                            model.query.isEmpty && model.kind == nil
                                ? (model.favorites
                                    ? L10n.tr("Select a star to keep an item here.")
                                    : L10n.tr("Copy text, images, or files to see them here.")) : L10n.tr("No matching items"))
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    cards
                }
            }
        }
        .padding(StickyStripLayout.chromeInset)
        .background {
            let radius = StickyStripLayout.cardCornerRadius + StickyStripLayout.chromeInset
            PreviewPlate(style: style, shape: RoundedRectangle(cornerRadius: radius), brightenedLightSurface: false)
                .shadow(color: .black.opacity(style.dark ? 0.24 : 0.16), radius: 12, y: 3)
        }
        .overlay(alignment: .top) {
            if !model.previewing {
                Color.clear
                    .frame(height: StickyStripLayout.chromeInset)
                    .contentShape(Rectangle())
                    .help(L10n.tr("Drag vertically to resize card height, double-click to reset"))
                    .onTapGesture(count: 2) { model.options.height = nil }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                            let mouseY = NSEvent.mouseLocation.y
                            if initialHeight == nil {
                                initialHeight = mouseY + drag.translation.height - (model.options.height ?? model.options.width)
                            }
                            model.resize(cardHeight: StickyStripLayout.clampedCardHeight(mouseY - initialHeight!).rounded())
                        }.onEnded { _ in
                            if let initialHeight {
                                model.options.height = StickyStripLayout.clampedCardHeight(NSEvent.mouseLocation.y - initialHeight).rounded()
                            }
                            initialHeight = nil
                        })
                    .onDisappear { initialHeight = nil }
                    .padding(.horizontal, StickyStripLayout.cardCornerRadius + StickyStripLayout.chromeInset)
            }
        }
        .padding(PreviewChrome.shadowInset)
        .onChange(of: model.locked && !model.rows.isEmpty, initial: true) { _, ready in
            guard ready, NSWorkspace.shared.isVoiceOverEnabled, model.selected == nil,
                  let panel = model.panel, panel.firstResponder === panel else { return }
            let hint = model.options.copyOnly || !model.canPaste
                ? L10n.tr("Press Return to copy the first visible item.")
                : L10n.tr("Press Return to paste the first visible item.")
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
                .announcement: hint, .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ])
        }
    }

    private var typeMenu: AppMenu {
        var menu = AppMenu()
        menu.command(L10n.tr("All Types"), checked: model.kind == nil) { model.kind = nil }
        for kind in ClipKind.allCases {
            menu.command(kind.title, symbol: kind.symbol, checked: model.kind == kind) { model.kind = kind }
        }
        return menu
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            PanelSearch(style: style, placeholder: L10n.tr("Search content or app"),
                        identifier: "clipboard-search-input", expanded: model.searching, query: model.query, count: nil,
                        open: model.startSearch, change: { model.query = $0 },
                        cancel: model.closeSearch, submit: nil)
            Spacer(minLength: 0)
            if model.deleted != nil {
                Button { model.undo() } label: { PanelTool(style: style, title: L10n.tr("Undo"), symbol: "arrow.uturn.backward") }
            }
            Menu {
                AppMenuContent(menu: typeMenu)
            } label: {
                PanelTool(style: style, title: model.kind?.title ?? L10n.tr("All Types"),
                         symbol: model.kind?.symbol ?? "line.3.horizontal.decrease", active: model.kind != nil)
            }
            Menu {
                AppMenuContent(menu: model.menu())
            } label: {
                PanelTool(style: style, title: L10n.tr("Clipboard Settings…"), symbol: "ellipsis")
            }
            ViewThatFits(in: .horizontal) {
                sections(labels: true)
                sections(labels: false)
            }
            .layoutPriority(1)
        }
        .buttonStyle(PanelButtonStyle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.deleted != nil)
        .menuStyle(.button)
        .menuIndicator(.hidden)
    }

    private func sections(labels: Bool) -> some View {
        let dark = colorScheme == .dark
        let ink = dark ? Color.white : Color.black
        return HStack(spacing: 2) {
            segment(false, title: L10n.tr("History"), symbol: "clock", labels: labels)
            segment(true, title: L10n.tr("Favorites"), symbol: "star", labels: labels)
        }
        .background {
            Group {
                if style.usesLiquidGlass {
                    let opacity = reduceTransparency ? (dark ? 0.22 : 0.13) : (dark ? 0.15 : 0.085)
                    Capsule().fill(ink.opacity(opacity))
                } else {
                    Capsule()
                        .fill(Color.white.opacity(dark ? 0.17 : 0.9))
                        .shadow(color: dark ? .clear : .black.opacity(0.13), radius: 1, y: 0.5)
                }
            }
            .matchedGeometryEffect(id: labels, in: sectionSelection, isSource: false)
            .allowsHitTesting(false)
        }
        .padding(3)
        .background {
            if style.usesLiquidGlass {
                PreviewPlate(style: style, shape: Capsule(), interactive: true, brightenedLightSurface: false)
            } else {
                Capsule()
                    .fill(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.black.opacity(dark ? 0.20 : 0.055))
                    .overlay {
                        if reduceTransparency || contrast == .increased {
                            Capsule().strokeBorder(contrast == .increased ? Color.primary.opacity(0.6) : Color(nsColor: .separatorColor), lineWidth: 1)
                        } else {
                            Capsule().strokeBorder(ink.opacity(0.14), lineWidth: 0.5)
                        }
                    }
            }
        }
        .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.24), value: model.favorites)
    }

    private func segment(_ favorites: Bool, title: String, symbol: String, labels: Bool) -> some View {
        let selected = model.favorites == favorites
        let dark = colorScheme == .dark
        let foreground: Color = style.usesLiquidGlass
            ? (dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85))
            : (selected ? .primary : .secondary)
        return Button { model.favorites = favorites } label: {
            HStack(spacing: 0) {
                if labels {
                    Text(title).font(.system(size: 12, weight: .medium)).padding(.horizontal, 13)
                } else {
                    Image(systemName: selected ? symbol + ".fill" : symbol).font(.system(size: 14, weight: .medium))
                }
            }
            .foregroundStyle(foreground)
            .frame(minWidth: 44, minHeight: StickyStripLayout.topBarHeight - 6)
        }
        .buttonStyle(PanelButtonStyle(segmentSelected: selected))
        .background {
            if selected {
                Color.clear.matchedGeometryEffect(id: labels, in: sectionSelection)
            }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var cards: some View {
        let stride = model.cardStride
        return ScrollViewReader { proxy in
            PanelScrollView(axis: .horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        let selected = model.selected == row.id
                        ClipCard(model: model, row: row, mode: .strip)
                            .frame(width: model.options.width)
                            .padding(PreviewLayout.selectionInset)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(row.id)
                    }
                }
                .background(alignment: .leading) {
                    if let id = model.selected, let index = model.rows.firstIndex(where: { $0.id == id }) {
                        let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius + PreviewLayout.selectionInset,
                                                     style: .continuous)
                        SwitcherHighlight(shape: shape, style: style)
                            .frame(width: stride)
                            .offset(x: CGFloat(index) * stride)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: id)
                            .allowsHitTesting(false)
                    }
                }
                .background {
                    ClipPageOffset(model: model, ids: model.rows.map(\.id), anchor: model.pageAnchor, stride: stride)
                }
                .onGeometryChange(for: Range<Int>.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView) else { return 0..<0 }
                    // Count cards whose centers are visible, excluding the sliver of the next card.
                    let start = max(0, Int((viewport.minX / stride).rounded()))
                    let end = max(start, Int((viewport.maxX / stride).rounded()))
                    return start..<end
                } action: { indices in
                    model.updateVisibleCards(indices)
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(model.fromEnd ? .trailing : .leading)
            .onChange(of: model.selectionToReveal, initial: true) { old, id in
                // A page replacement can move selection to the anchor itself.
                if let id, old == id || id != model.pageAnchor { proxy.scrollTo(id) }
            }
        }
    }
}

// Shift the clip by the number of inserted or discarded cards. Targeting a card
// with scrollTo snaps partial cards to the edge and can override the next wheel event.
private struct ClipPageOffset: NSViewRepresentable {
    let model: ClipboardController
    let ids: [String]
    let anchor: String?
    let stride: CGFloat

    final class Marker: NSView {
        var ids: [String] = []
        var destination: CGFloat?

        // Wait for the document to adopt the new page width before scrolling.
        override func layout() {
            super.layout()
            guard let destination, let scroll = enclosingScrollView else { return }
            self.destination = nil
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.x = destination
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        model.cardStrip = marker
        return marker
    }

    func updateNSView(_ view: Marker, context: Context) {
        defer { view.ids = ids }
        guard let anchor, let old = view.ids.firstIndex(of: anchor), let new = ids.firstIndex(of: anchor),
            old != new, let scroll = view.enclosingScrollView else { return }
        view.destination = scroll.contentView.bounds.minX + CGFloat(new - old) * stride
        view.needsLayout = true
    }
}

@MainActor private struct ClipShortcut: View {
    let model: ClipboardController
    let id: String

    var body: some View {
        let visible = model.visibleRows
        if let index = visible.prefix(9).firstIndex(where: { $0.id == id }) {
            Text("⌘\(index - visible.startIndex + 1)")
        }
    }
}

@MainActor struct ClipboardSample: View {
    let model: ClipboardController
    var highlightLink = false

    var body: some View {
        let options = model.options
        let style = model.host.settings.style
        PanelScrollView(axis: .horizontal) {
            HStack(spacing: 0) {
                sample(1, "com.apple.Notes", L10n.tr("Weekend trip\n\n09:30  Coffee at the station\n10:15  Train to the coast\n\nPack a jacket and the camera."))
                sample(2, "com.apple.Safari", "https://www.apple.com/mac/")
                    .background {
                        if highlightLink {
                            let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius + PreviewLayout.selectionInset,
                                                         style: .continuous)
                            SwitcherHighlight(shape: shape, style: style)
                        }
                    }
                sample(3, "com.apple.TextEdit", "#526EB9")
            }
            .allowsHitTesting(false)
        }
        .scrollIndicators(.hidden)
        .frame(height: (options.height ?? options.width) + 2 * PreviewLayout.selectionInset)
        .padding(StickyStripLayout.chromeInset)
        .background {
            let radius = StickyStripLayout.cardCornerRadius + StickyStripLayout.chromeInset
            PreviewPlate(style: style, shape: RoundedRectangle(cornerRadius: radius), brightenedLightSurface: false)
        }
        .environment(\.colorScheme, style.dark ? .dark : .light)
        .accessibilityHidden(true)
    }

    private func sample(_ number: Int, _ bundle: String, _ text: String) -> some View {
        let payload = ClipPayload(items: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]])
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            .map { FileManager.default.displayName(atPath: $0.path) } ?? ""
        let row = payload.record(id: bundle, app: app, bundle: bundle, time: .now.addingTimeInterval(-60 * Double(number)))
        return ClipCard(model: model, row: row, mode: .sample(number, payload))
            .frame(width: model.options.width)
            .padding(PreviewLayout.selectionInset)
    }
}

@MainActor private struct ClipCard: View {
    enum Mode {
        case strip, full, sample(Int, ClipPayload)
    }

    let model: ClipboardController
    let row: ClipRecord
    let mode: Mode
    private var full: Bool {
        if case .full = mode { return true }
        return false
    }
    @State private var hovered = false
    @State private var matches: (source: Text?, content: Text?) = (nil, nil)
    @State private var files: [URL] = []
    @State private var payload: ClipPayload?
    @State private var source: (icon: NSImage, tint: Color)?
    @State private var image: NSImage?
    @State private var zoom = 1.0
    @State private var unavailable = false
    @State private var fileSize = ""
    @State private var formatted: AttributedString?
    private var textual: Bool { row.kind != .image && row.kind != .file }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius, style: .continuous) }

    @State private var pressed = false
    private var cardBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if model.options.source {
                    if let source { Image(nsImage: source.icon).resizable().frame(width: 18, height: 18) }
                    (matches.source ?? Text(row.app))
                        .lineLimit(1)
                } else {
                    Text(row.kind.title)
                }
                Spacer()
                Button {
                    model.favorite(row)
                } label: {
                    Label(
                        row.favorite > 0 ? L10n.tr("Remove from Favorites") : L10n.tr("Add to Favorites"),
                        systemImage: row.favorite > 0 ? "star.fill" : "star"
                    )
                    .labelStyle(.iconOnly).frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).opacity(full || hovered || row.favorite > 0 ? 1 : 0)
                if full {
                    Button {
                        model.previewing = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain)
                }
            }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).frame(height: StickyStripLayout.titleBarHeight)
                .background(model.options.colors && model.options.source ? source?.tint.opacity(0.14) : nil)
                .task(id: model.options.source ? row.bundle : nil) {
                    guard model.options.source else { return }
                    let value = await Self.artwork(row.bundle)
                    if !Task.isCancelled { source = value }
                }
            content.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                .overlay {
                    if !full, let payload {
                        ClipDrag(model: model, row: row, payload: payload, available: !unavailable, pressed: $pressed)
                    }
                }
            HStack(spacing: 5) {
                if row.kind == .image { matches.content ?? Text(row.text) }
                else { Text(row.kind.title) }
                if model.options.time {
                    Text(row.time.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))).lineLimit(1)
                }
                Spacer(minLength: 0)
                switch mode {
                case .strip: ClipShortcut(model: model, id: row.id)
                case .sample(let number, _): Text("⌘\(number)")
                case .full:
                    Button(L10n.tr("Copy")) { model.perform(row, copy: true) }.disabled(unavailable)
                    Button(L10n.tr("Paste")) { model.perform(row, copy: false) }.disabled(unavailable || !model.canPaste)
                }
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 30)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5).allowsHitTesting(false))
        .overlay {
            if pressed { shape.fill(Color.black.opacity(0.10)).allowsHitTesting(false) }
        }
    }

    var body: some View {
        if case .sample = mode {
            cardBody
        } else {
            interactiveCard
        }
    }

    private var interactiveCard: some View {
        cardBody
        .accessibilityElement(children: .contain)
        .accessibilityLabel((model.options.source ? row.app + ", " : "") + row.kind.title)
        .accessibilityAction { model.perform(row, copy: model.options.copyOnly) }
        .contextMenu { actions }
        .onHover { hovered = $0 }
        .onTapGesture {
            if !full {
                model.perform(
                    row, copy: model.options.copyOnly || NSEvent.modifierFlags.contains(.command),
                    plain: textual && NSEvent.modifierFlags.contains(.shift))
            }
        }
        .task(id: [model.query, row.app, row.bundle]) { [query = model.query] in
            if matches.source != nil || matches.content != nil { matches = (nil, nil) }
            guard !query.isEmpty else { return }
            let result = await Self.highlights(row, query: query)
            if !Task.isCancelled { matches = result }
        }
        .task(id: row.id) { await load() }
    }

    nonisolated private static func artwork(_ bundle: String) async -> (icon: NSImage, tint: Color)? {
        guard !Task.isCancelled, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        var tint = Color.clear
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            icon.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            NSGraphicsContext.restoreGraphicsState()
            if let color = rep.colorAt(x: 0, y: 0) { tint = Color(nsColor: color.withAlphaComponent(1)) }
        }
        return (icon, tint)
    }

    private func load() async {
        do {
            let bytes = try await model.store.payload(row.id)
            guard !Task.isCancelled else { return }
            if row.kind == .file {
                let info = await Self.fileInfo(bytes)
                guard !Task.isCancelled else { return }
                files = info.urls
                unavailable = info.unavailable
            }
            payload = bytes
            if row.kind == .image, let data = bytes.imageData {
                if full {
                    image = NSImage(data: data)
                } else if let cg = await Task.detached(
                    priority: .userInitiated,
                    operation: { () -> CGImage? in
                        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                        return CGImageSourceCreateThumbnailAtIndex(
                            source, 0,
                            [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 640,
                            ] as CFDictionary)
                    }
                ).value, !Task.isCancelled {
                    image = NSImage(cgImage: cg, size: .zero)
                }
            } else if let url = files.first {
                image = NSWorkspace.shared.icon(forFile: url.path)
                if !unavailable && !full {
                    let request = QLThumbnailGenerator.Request(
                        fileAt: url, size: CGSize(width: 150, height: 100), scale: 2, representationTypes: .thumbnail)
                    let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                    guard !Task.isCancelled else { return }
                    if let thumbnail {
                        image = thumbnail.nsImage
                    }
                }
                if !unavailable, files.count == 1, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    fileSize = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
                }
            } else if row.kind == .text || full, let rich = await Self.richText(bytes, full: full), !Task.isCancelled {
                formatted = rich
            }
        } catch { model.report(error) }
    }

    nonisolated private static func fileInfo(_ bytes: ClipPayload) async -> (urls: [URL], unavailable: Bool) {
        let urls = bytes.fileURLs
        return (urls, urls.contains { Task.isCancelled || !FileManager.default.fileExists(atPath: $0.path) })
    }

    nonisolated private static func richText(_ bytes: ClipPayload, full: Bool) async -> AttributedString? {
        guard !Task.isCancelled, let rich = bytes.richText, !Task.isCancelled else { return nil }
        if full { return AttributedString(rich) }
        let length = rich.string.prefix(500).utf16.count
        return AttributedString(rich.attributedSubstring(from: NSRange(location: 0, length: length)))
    }

    nonisolated private static func highlights(_ row: ClipRecord, query: String) async -> (source: Text?, content: Text?) {
        let needle = query.clipboardFolded
        func highlight(_ value: String) -> Text? {
            guard !Task.isCancelled else { return nil }
            let range: Range<String.Index>
            if let match = value.range(of: needle, options: .caseInsensitive) {
                range = match
            } else {
                // A byte match can start or end inside a case-fold expansion, e.g. one s in ß.
                guard !Task.isCancelled else { return nil }
                let folded = value.clipboardFolded
                guard let match = folded.range(of: needle, options: .literal) else { return nil }
                let start = folded.utf8.distance(from: folded.startIndex, to: match.lowerBound)
                let end = start + needle.utf8.count
                var lower = value.startIndex
                var upper = lower
                var offset = 0
                while upper < value.endIndex && offset < end {
                    if Task.isCancelled { return nil }
                    offset += String(value[upper]).clipboardFolded.utf8.count
                    upper = value.index(after: upper)
                    if offset <= start { lower = upper }
                }
                range = lower..<upper
            }
            return Text(String(value[..<range.lowerBound].suffix(45))) + Text(String(value[range])).bold().underline()
                + Text(String(value[range.upperBound...].prefix(300)))
        }
        return (highlight(row.app) ?? highlight(row.bundle), highlight(row.text))
    }

    private var snippet: Text {
        if !full, let match = matches.content { return match }
        if let formatted { return Text(formatted) }
        return Text(full ? row.text : String(row.text.prefix(500)))
    }
    private var contentPayload: ClipPayload? {
        if case .sample(_, let sample) = mode { return sample }
        return payload
    }

    @ViewBuilder private var content: some View {
        if row.kind == .color, let color = NSColor.clipColor(row.text) {
            Color(nsColor: color).overlay {
                (matches.content ?? Text(color.clipHex)).monospaced().bold().padding(6).background(.regularMaterial, in: Capsule())
            }
        } else if row.kind == .image, let image {
            if full {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image).resizable().frame(width: image.size.width * zoom, height: image.size.height * zoom)
                }.overlay(alignment: .topTrailing) { Slider(value: $zoom, in: 0.05...3).frame(width: 120).padding() }
            } else {
                Image(nsImage: image).resizable().scaledToFit().background {
                    Canvas { context, size in
                        for y in stride(from: 0, to: size.height, by: 8) {
                            for x in stride(from: 0, to: size.width, by: 8) where Int(x + y) % 16 == 0 {
                                context.fill(Path(CGRect(x: x, y: y, width: 8, height: 8)), with: .color(.secondary.opacity(0.12)))
                            }
                        }
                    }
                }
            }
        } else if row.kind == .file, let url = files.first {
            if full && !unavailable {
                HStack {
                    ClipFilePreview(url: url)
                    if files.count > 1 {
                        ScrollView {
                            ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                                Text(file.lastPathComponent).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }
                        }.frame(maxWidth: 200)
                    }
                }
            } else {
                VStack {
                    if let image { Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 60) }
                    (matches.content ?? Text(url.lastPathComponent)).lineLimit(2).truncationMode(.middle)
                    Text(unavailable ? L10n.tr("File unavailable") : files.count > 1 ? L10n.fmt("%lld items", files.count) : fileSize)
                        .foregroundStyle(.secondary)
                }.padding(8)
            }
        } else if full {
            ScrollView { snippet.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
        } else if row.kind == .link, let link = contentPayload?.link {
            VStack(alignment: .leading, spacing: 8) {
                Text(link.host ?? "").font(.headline)
                (matches.content ?? Text(contentPayload?.string(ClipPayload.titleType) ?? link.absoluteString)).lineLimit(4)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        } else {
            snippet.font(.system(size: row.text.prefix(32).count < 32 ? 17 : 14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
        }
    }
    @ViewBuilder private var actions: some View {
        Button(L10n.tr("Paste")) { model.perform(row, copy: false) }.disabled(unavailable || !model.canPaste)
        if textual {
            Button(L10n.tr("Paste as Plain Text")) { model.perform(row, copy: false, plain: true) }.disabled(!model.canPaste)
        }
        Button(L10n.tr("Copy")) { model.perform(row, copy: true) }.disabled(unavailable)
        Divider()
        Button(L10n.tr("Quick Look")) {
            model.selected = row.id
            model.previewing = true
        }
        Button(row.favorite > 0 ? L10n.tr("Remove from Favorites") : L10n.tr("Add to Favorites")) { model.favorite(row) }
        if row.kind != .text && row.kind != .color, let link = payload?.link {
            Button(L10n.tr("Open Link")) {
                model.hide()
                NSWorkspace.shared.open(link)
            }
            Button(L10n.tr("Copy as Markdown")) {
                model.perform(
                    row, copy: true,
                    replacement: "[\(payload?.string(ClipPayload.titleType) ?? link.host ?? "")](\(link.absoluteString))")
            }
        }
        if row.kind == .color, let color = NSColor.clipColor(row.text) {
            Button(L10n.tr("Copy as HEX")) { model.perform(row, copy: true, replacement: color.clipHex) }
            Button(L10n.tr("Copy as RGB")) { model.perform(row, copy: true, replacement: color.clipRGB) }
        }
        if row.kind == .file, !files.isEmpty {
            Button(L10n.tr("Copy Path")) { model.perform(row, copy: true, replacement: row.text) }
            Button(L10n.tr("Show in Finder")) {
                model.hide()
                NSWorkspace.shared.activateFileViewerSelecting(files)
            }.disabled(unavailable)
        }
        if row.kind == .image, let data = payload?.imageData {
            Button(L10n.tr("Save Image As…")) {
                let save = NSSavePanel()
                guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
                    let contentType = UTType(type as String)
                else { return }
                save.allowedContentTypes = [contentType]
                if save.runModal() == .OK, let url = save.url {
                    do { try data.write(to: url, options: .atomic) } catch { NSApp.presentError(error) }
                }
            }
        }
        if textual && model.host.settings.stickiesEnabled {
            Button(L10n.tr("Create Sticky")) {
                model.hide()
                model.host.stickies.createNewNote(content: payload?.string(.string) ?? row.text)
            }.disabled(model.host.stickies.loadError != nil)
        }
        Divider()
        Button(L10n.tr("Delete")) { model.delete(row) }
    }
}

private struct ClipFilePreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView { QLPreviewView(frame: .zero, style: .normal) }
    func updateNSView(_ view: QLPreviewView, context: Context) { view.previewItem = url as NSURL }
}

private struct ClipDrag: NSViewRepresentable {
    let model: ClipboardController
    let row: ClipRecord
    let payload: ClipPayload
    let available: Bool
    @Binding var pressed: Bool
    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.registerForDraggedTypes(Array(ClipPayload.supported))
        return view
    }
    func updateNSView(_ view: Surface, context: Context) { view.card = self }
    final class Surface: NSView, NSDraggingSource {
        var card: ClipDrag!
        var origin = NSPoint.zero
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            origin = event.locationInWindow
            card.pressed = true
        }
        override func mouseUp(with event: NSEvent) {
            card.pressed = false
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            let plain = event.modifierFlags.contains(.shift) && card.row.kind != .file && card.row.kind != .image
            card.model.perform(card.row, copy: event.modifierFlags.contains(.command) || card.model.options.copyOnly, plain: plain)
        }
        override func mouseDragged(with event: NSEvent) {
            guard card.available, hypot(origin.x - event.locationInWindow.x, origin.y - event.locationInWindow.y) > 4 else {
                return
            }
            let items = card.payload.pasteboardItems().map { bytes in
                let item = NSDraggingItem(pasteboardWriter: bytes)
                item.setDraggingFrame(
                    CGRect(origin: convert(event.locationInWindow, from: nil), size: NSSize(width: 36, height: 36)),
                    contents: NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil))
                return item
            }
            card.pressed = false
            beginDraggingSession(with: items, event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication && card.model.favorites ? [.move, .copy] : .copy
        }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            card.model.favorites && sender.draggingSource is Surface ? .move : []
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let source = sender.draggingSource as? Surface, source !== self else { return false }
            card.model.favorite(source.card.row, onto: card.row.id)
            return true
        }
        override func scrollWheel(with event: NSEvent) {
            if !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0, let scroll = enclosingScrollView {
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: clip.bounds.minX - event.scrollingDeltaY * 36, y: 0))
                scroll.reflectScrolledClipView(clip)
            } else {
                super.scrollWheel(with: event)
            }
        }
    }
}
