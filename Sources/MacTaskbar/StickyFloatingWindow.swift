import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class StickyFloatingPanel: NSPanel {
    var onCloseFloating: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == [.command], key == "w" {
            onCloseFloating?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        makeFirstResponder(nil)
    }
}

@MainActor final class StickyFloatingNoteModel: ObservableObject {
    @Published var note: StickyNote
    @Published var style: TaskbarStyle
    @Published var cardSize: StickyCardSize
    @Published var focusToken: UUID?

    var onContentChanged: ((String) -> Void)?
    var onColorChanged: ((StickyColor) -> Void)?
    var onAdjustFontSize: ((Double) -> Void)?
    var onResetFontSize: (() -> Void)?
    var onDockBack: (() -> Void)?
    var onResignFocus: (() -> Void)?
    var onDelete: (() -> Void)?
    var onCreateNew: (() -> Void)?
    var onFocusConsumed: ((UUID) -> Void)?

    init(note: StickyNote, style: TaskbarStyle, cardSize: StickyCardSize, focusToken: UUID? = nil) {
        self.note = note
        self.style = style
        self.cardSize = cardSize
        self.focusToken = focusToken
    }
}

/// Transparent AppKit surface behind the floating title bar so dragging moves the borderless window smoothly.
@MainActor private struct StickyFloatingWindowDragHandle: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: DragView, context: Context) {}
}

@MainActor private struct StickyFloatingNoteView: View {
    @ObservedObject var model: StickyFloatingNoteModel
    @State private var titleHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = StickyColorPalette.palette(for: model.note.color, dark: model.style.dark)
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let editorShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let fontSize = model.note.resolvedFontSize(defaultSize: model.cardSize.fontSize)

        VStack(spacing: 6) {
            StickyNoteHeaderBar(
                note: model.note,
                dark: model.style.dark,
                defaultFontSize: model.cardSize.fontSize,
                hovered: titleHovered,
                isFloatingWindow: true,
                onColorChanged: { model.onColorChanged?($0) },
                onToggleFloating: { model.onDockBack?() },
                onAdjustFontSize: { model.onAdjustFontSize?($0) },
                onDelete: { model.onDelete?() }
            )
            .background(StickyFloatingWindowDragHandle())
            .onHover { inside in
                if reduceMotion {
                    titleHovered = inside
                } else {
                    withAnimation(.easeOut(duration: 0.14)) { titleHovered = inside }
                }
            }

            StickyEditorRepresentable(
                noteID: model.note.id,
                content: model.note.content,
                color: model.note.color,
                dark: model.style.dark,
                fontSize: fontSize,
                isLockedOpen: true,
                focusToken: model.focusToken,
                onContentChanged: { model.onContentChanged?($0) },
                onRequestEditFocus: {},
                onCreateNew: { model.onCreateNew?() },
                onDismiss: { model.onResignFocus?() },
                onAdjustFontSize: { model.onAdjustFontSize?($0) },
                onResetFontSize: { model.onResetFontSize?() },
                onCloseFloating: { model.onDockBack?() },
                onFocusConsumed: { model.onFocusConsumed?($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(editorShape.fill(Color(nsColor: palette.background)))
            .clipShape(editorShape)
            .overlay {
                editorShape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75)
            }
        }
        .padding(8)
        .background(cardShape.fill(Color(nsColor: palette.background.withAlphaComponent(model.style.dark ? 0.96 : 0.98))))
        .clipShape(cardShape)
        .overlay {
            cardShape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor final class StickyFloatingWindowController: NSObject, NSWindowDelegate {
    let noteID: UUID
    let model: StickyFloatingNoteModel
    let panel: StickyFloatingPanel
    var onFrameChanged: ((NSRect) -> Void)?

    private var suppressFrameNotifications = false

    init(note: StickyNote, style: TaskbarStyle, cardSize: StickyCardSize, initialFrame: NSRect, focusToken: UUID? = nil) {
        self.noteID = note.id
        self.model = StickyFloatingNoteModel(note: note, style: style, cardSize: cardSize, focusToken: focusToken)

        let clamped = Self.clampedFrame(initialFrame, on: NSScreen.screens)
        let panel = StickyFloatingPanel(
            contentRect: clamped,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = note.derivedTitle
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.appearance = style.appearance
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: StickyWindowFrame.minWidth, height: StickyWindowFrame.minHeight)
        panel.maxSize = NSSize(width: StickyWindowFrame.maxWidth, height: StickyWindowFrame.maxHeight)
        panel.setAccessibilityIdentifier("sticky-floating-\(note.id.uuidString)")
        self.panel = panel

        super.init()
        panel.delegate = self
        panel.onCloseFloating = { [weak self] in self?.model.onDockBack?() }
        model.onResignFocus = { [weak panel] in panel?.makeFirstResponder(nil) }

        let host = NSHostingView(rootView: StickyFloatingNoteView(model: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: clamped.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
    }

    func show(makeKey: Bool) {
        panel.orderFrontRegardless()
        if makeKey {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        }
    }

    func update(note: StickyNote, style: TaskbarStyle, cardSize: StickyCardSize) {
        model.note = note
        model.style = style
        model.cardSize = cardSize
        panel.title = note.derivedTitle
        panel.appearance = style.appearance
    }

    func clampToVisibleScreens() {
        let clamped = Self.clampedFrame(panel.frame, on: NSScreen.screens)
        guard !clamped.equalTo(panel.frame) else { return }
        suppressFrameNotifications = true
        panel.setFrame(clamped, display: true)
        suppressFrameNotifications = false
        onFrameChanged?(clamped)
    }

    func close() {
        panel.delegate = nil
        panel.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard !suppressFrameNotifications else { return }
        onFrameChanged?(panel.frame)
    }

    func windowDidResize(_ notification: Notification) {
        guard !suppressFrameNotifications else { return }
        onFrameChanged?(panel.frame)
    }

    static func clampedFrame(_ rect: NSRect, on screens: [NSScreen]) -> NSRect {
        let minW = StickyWindowFrame.minWidth
        let maxW = StickyWindowFrame.maxWidth
        let minH = StickyWindowFrame.minHeight
        let maxH = StickyWindowFrame.maxHeight

        var width = rect.width.isFinite ? min(maxW, max(minW, rect.width.rounded())) : 264
        var height = rect.height.isFinite ? min(maxH, max(minH, rect.height.rounded())) : 300
        var originX = rect.origin.x.isFinite ? rect.origin.x.rounded() : 100
        var originY = rect.origin.y.isFinite ? rect.origin.y.rounded() : 100

        let targetScreen = screens.max(by: { a, b in
            let ia = a.visibleFrame.intersection(rect)
            let ib = b.visibleFrame.intersection(rect)
            return (ia.width * ia.height) < (ib.width * ib.height)
        }).flatMap { screen -> NSScreen? in
            let area = screen.visibleFrame.intersection(rect)
            return (area.width * area.height) > 0 ? screen : nil
        } ?? NSScreen.main ?? screens.first

        if let visible = targetScreen?.visibleFrame {
            let maxScreenW = max(minW, visible.width - 16)
            let maxScreenH = max(minH, visible.height - 16)
            width = min(width, maxScreenW)
            height = min(height, maxScreenH)
            let minX = visible.minX + 8
            let maxX = max(minX, visible.maxX - width - 8)
            let minY = visible.minY + 8
            let maxY = max(minY, visible.maxY - height - 8)
            originX = min(max(originX, minX), maxX).rounded()
            originY = min(max(originY, minY), maxY).rounded()
        }

        return NSRect(x: originX, y: originY, width: width, height: height)
    }
}

@MainActor private struct StickyFloatingUndoToastView: View {
    let dark: Bool
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Sticky deleted")
                .font(.system(size: 12, weight: .medium))
            Button("Undo", action: onUndo)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("sticky-floating-undo")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Undo")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(dark ? 0.18 : 0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }
}

@MainActor final class StickyFloatingUndoController {
    private let panel: NSPanel

    init(anchorFrame: NSRect, style: TaskbarStyle, onUndo: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        let size = NSSize(width: 214, height: 38)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        var origin = NSPoint(x: anchorFrame.midX - size.width / 2, y: anchorFrame.midY - size.height / 2)
        if let visible = targetScreen?.visibleFrame {
            let minX = visible.minX + 8
            let maxX = max(minX, visible.maxX - size.width - 8)
            let minY = visible.minY + 8
            let maxY = max(minY, visible.maxY - size.height - 8)
            origin.x = min(max(origin.x, minX), maxX).rounded()
            origin.y = min(max(origin.y, minY), maxY).rounded()
        }
        let rect = NSRect(origin: origin, size: size)
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.appearance = style.appearance
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setAccessibilityIdentifier("stickies-floating-undo")
        let host = NSHostingView(rootView: StickyFloatingUndoToastView(dark: style.dark, onUndo: onUndo, onDismiss: onDismiss))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
    }
}
