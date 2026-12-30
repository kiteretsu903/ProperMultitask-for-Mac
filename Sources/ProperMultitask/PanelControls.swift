import AppKit
import SwiftUI
import TaskbarCore

@MainActor enum PanelResizeCursor {
    static func update(_ panel: NSPanel, at point: NSPoint, in plate: NSRect,
                       height: CGFloat, radius: CGFloat, sideWidth: CGFloat = 0) {
        let wasIgnoring = panel.ignoresMouseEvents
        let ignores = !plate.contains(point)
        if wasIgnoring != ignores { panel.ignoresMouseEvents = ignores }
        guard !ignores else { return clear() }
        let dx = min(point.x - plate.minX, plate.maxX - point.x)
        if dx >= radius, point.y >= plate.maxY - height {
            PrivateWindowAPI.shared.setPanelCursor(.resizeUpDown)
        } else if dx < sideWidth {
            PrivateWindowAPI.shared.setPanelCursor(.resizeLeftRight)
        } else {
            clear()
        }

        // The first move through a click-through shadow also reaches the app underneath.
        // Its late cursor change sends us no event. Use the current edge, since the first
        // move can land in a corner before reaching the resize strip.
        guard wasIgnoring else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak panel] in
            guard let panel, panel.isVisible, !panel.ignoresMouseEvents, NSEvent.pressedMouseButtons == 0,
                  let cursor = currentResizeCursor,
                  NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == panel.windowNumber
            else { return }
            PrivateWindowAPI.shared.setPanelCursor(cursor)
        }
    }

    private static var currentResizeCursor: NSCursor? {
        let cursor = NSCursor.current
        return cursor === NSCursor.resizeUpDown || cursor === NSCursor.resizeLeftRight ? cursor : nil
    }

    static func clear() {
        if currentResizeCursor != nil {
            PrivateWindowAPI.shared.setPanelCursor(.arrow)
        }
    }
}

@MainActor private final class PanelTextField: NSTextField, NSTextFieldDelegate {
    var control: PanelSearch

    init(control: PanelSearch) {
        self.control = control
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var trackingArea: NSTrackingArea?
    private var cursorTrackingArea: NSTrackingArea?
    private var pointerInside = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        let cursorArea = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea)
        addTrackingArea(cursorArea)
        trackingArea = pointerArea
        cursorTrackingArea = cursorArea
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if bounds.width > 0 && bounds.height > 0 {
            addCursorRect(bounds, cursor: .iBeam)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        pointerInside = bounds.contains(convert(event.locationInWindow, from: nil))
        if pointerInside {
            NSCursor.iBeam.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerInside = true
        NSCursor.iBeam.set()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerInside = bounds.contains(convert(event.locationInWindow, from: nil))
        if pointerInside {
            NSCursor.iBeam.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerInside = false
        NSCursor.arrow.set()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        (newWindow as? StickiesPanel)?.searchField = self
        if newWindow == nil && pointerInside {
            pointerInside = false
            NSCursor.arrow.set()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        control.open()
        super.mouseDown(with: event)
        NSCursor.iBeam.set()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        control.change(stringValue)
    }

    func control(_ field: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if stringValue.isEmpty { control.cancel() }
            else { stringValue = ""; control.change("") }
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)), let submit = control.submit {
            submit()
            return true
        }
        return false
    }
}

private struct PanelSearchInput: NSViewRepresentable {
    let control: PanelSearch

    func makeNSView(context: Context) -> PanelTextField {
        let field = PanelTextField(control: control)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 13)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier(control.identifier)
        field.delegate = field
        return field
    }

    func updateNSView(_ field: PanelTextField, context: Context) {
        field.control = control
        field.placeholderString = control.placeholder
        field.setAccessibilityLabel(control.placeholder)
        if field.stringValue != control.query && (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = control.query
        }
    }
}

struct PanelSearch: View {
    let style: TaskbarStyle
    let placeholder: String
    let identifier: String
    let expanded: Bool
    let query: String
    let count: String?
    let open: () -> Void
    let change: (String) -> Void
    let cancel: () -> Void
    let submit: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = StickyStripLayout.topBarHeight
        let icon = Image(systemName: "magnifyingglass")
            .font(.system(size: 14, weight: .medium))
            .frame(width: side, height: side)
        HStack(spacing: 0) {
            if expanded {
                icon.contentShape(Circle()).onTapGesture(perform: open).accessibilityHidden(true)
                    .transition(.identity)
                HStack(spacing: 8) {
                    PanelSearchInput(control: self)
                    if let count {
                        Text(count).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button {
                        if query.isEmpty { cancel() } else { change("") }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 22, height: 22)
                    }
                    .accessibilityLabel(query.isEmpty ? L10n.tr("Cancel") : L10n.tr("Clear search"))
                }
                .padding(.trailing, 5)
                .transition(.opacity)
            } else {
                Button(action: open) { icon }
                    .accessibilityLabel(L10n.tr("Search"))
                    .help(L10n.tr("Search"))
                    .transition(.identity)
            }
        }
        .buttonStyle(PanelButtonStyle())
        .frame(maxWidth: expanded ? 320 : side, alignment: .leading)
        .frame(height: side)
        .clipShape(Capsule())
        .background(PreviewPlate(style: style, shape: Capsule(), interactive: true, brightenedLightSurface: false))
        .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.24), value: expanded)
    }
}

struct PanelButtonStyle: ButtonStyle {
    var segmentSelected: Bool?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let hover = segmentSelected == nil ? (dark ? 0.11 : 0.065) : (dark ? 0.08 : 0.05)
        let press = segmentSelected == nil ? (dark ? 0.18 : 0.11) : (dark ? 0.16 : 0.10)
        let highlighted = hovered && segmentSelected != true
        let opacity = configuration.isPressed ? press : highlighted ? hover : 0
        let duration = highlighted ? ShelfHeaderHover.enterDuration : ShelfHeaderHover.exitDuration
        configuration.label
            .opacity(enabled ? 1 : 0.35)
            .overlay {
                Capsule().fill(.primary)
                    .opacity(enabled ? opacity : 0)
                    .animation(reduceMotion || configuration.isPressed ? nil : .easeOut(duration: duration), value: opacity)
                    .allowsHitTesting(false)
            }
            .contentShape([.interaction, .focusEffect], Capsule())
            .onHover { hovered = $0 }
    }
}

struct PanelTool: View {
    let style: TaskbarStyle
    let title: String
    let symbol: String
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: symbol)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: symbol)
            .font(.system(size: 14, weight: .medium))
            .frame(width: StickyStripLayout.topBarHeight, height: StickyStripLayout.topBarHeight)
            .background(Color.primary.opacity(active ? 0.16 : 0), in: Circle())
            .background(PreviewPlate(style: style, shape: Circle(), interactive: true, brightenedLightSurface: false))
            .accessibilityLabel(title)
            .help(title)
    }
}

struct PanelScrollView<Content: View>: View {
    let axis: Axis
    var plateInset: CGFloat = StickyStripLayout.chromeInset
    var headerGap: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var fades: Edge.Set = []

    var body: some View {
        let horizontal = axis == .horizontal
        ScrollView(horizontal ? .horizontal : .vertical) {
            content.onGeometryChange(for: Edge.Set.self) { geometry in
                guard let viewport = geometry.bounds(of: .scrollView) else { return [] }
                var edges: Edge.Set = []
                if horizontal {
                    if viewport.minX > 1 { edges.insert(.leading) }
                    if viewport.maxX < geometry.size.width - 1 { edges.insert(.trailing) }
                } else {
                    if viewport.minY > 1 { edges.insert(.top) }
                    if viewport.maxY < geometry.size.height - 1 { edges.insert(.bottom) }
                }
                return edges
            } action: { fades = $0 }
        }
        // Let the fade reach the plate without changing scroll targets or paging coordinates.
        .scrollClipDisabled()
        .mask {
            let radius = plateInset > 0 ? StickyStripLayout.cardCornerRadius + plateInset : 0
            GeometryReader { proxy in
                let length = horizontal ? proxy.size.width : proxy.size.height
                let fade = min(0.5, (horizontal ? 22 : 14) / max(1, length))
                let gradient = LinearGradient(stops: [
                    .init(color: fades.contains(horizontal ? .leading : .top) ? .clear : .black, location: 0),
                    .init(color: .black, location: fade),
                    .init(color: .black, location: 1 - fade),
                    .init(color: fades.contains(horizontal ? .trailing : .bottom) ? .clear : .black, location: 1)
                ], startPoint: horizontal ? .leading : .top, endPoint: horizontal ? .trailing : .bottom)
                UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
                    .fill(gradient)
            }
            .padding(.horizontal, -plateInset)
            .padding(.bottom, -plateInset)
            .padding(.top, fades.contains(.top) ? -headerGap : 0)
        }
    }
}
