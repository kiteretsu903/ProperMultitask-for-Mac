import AppKit
import QuartzCore
import SwiftUI
import TaskbarCore

@MainActor final class StickyFloatingPanel: NSPanel {
    var onCloseFloating: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onCloseFloating, LocalKeyEquivalentMenu.command(for: event) == "w" {
            onCloseFloating()
            return true
        }
        if super.performKeyEquivalent(with: event) { return true }
        if let editor = firstResponder as? NSTextView, !editor.hasMarkedText() {
            return LocalKeyEquivalentMenu.performStandardEdit(with: event, on: editor)
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) {
        makeFirstResponder(nil)
    }
}

@MainActor final class StickyFloatingNoteModel: ObservableObject {
    @Published private(set) var note: StickyNote
    @Published private(set) var derivedTitle: String
    @Published private(set) var todoProgress: StickyTodoProgress?
    @Published var style: TaskbarStyle
    @Published var cardSize: StickyCardSize
    @Published var focusToken: UUID?

    var onContentChanged: ((String) -> Void)?
    var onColorChanged: ((StickyColor) -> Void)?
    var onAdjustFontSize: ((Double) -> Void)?
    var onResetFontSize: (() -> Void)?
    var onDockBack: (() -> Void)?
    var onResignFocus: (() -> Void)?
    var onCreateNew: (() -> Void)?
    var onFocusConsumed: ((UUID) -> Void)?

    init(note: StickyNote, style: TaskbarStyle, cardSize: StickyCardSize, focusToken: UUID? = nil) {
        self.note = note
        self.derivedTitle = note.derivedTitle
        self.todoProgress = note.todoProgress
        self.style = style
        self.cardSize = cardSize
        self.focusToken = focusToken
    }

    func update(note next: StickyNote) {
        guard note != next else { return }
        if note.content != next.content {
            derivedTitle = next.derivedTitle
            todoProgress = next.todoProgress
        }
        note = next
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
        let inset: CGFloat = 8
        let cardShape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius + inset, style: .continuous)
        let editorShape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius, style: .continuous)
        let fontSize = model.note.resolvedFontSize(defaultSize: model.cardSize.fontSize)

        VStack(spacing: 6) {
            StickyNoteHeaderBar(
                note: model.note,
                derivedTitle: model.derivedTitle,
                todoProgress: model.todoProgress,
                dark: model.style.dark,
                defaultFontSize: model.cardSize.fontSize,
                hovered: titleHovered,
                isFloatingWindow: true,
                onColorChanged: { model.onColorChanged?($0) },
                onToggleFloating: { model.onDockBack?() },
                onAdjustFontSize: { model.onAdjustFontSize?($0) },
                onDelete: nil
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
        .padding(inset)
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

    private let motionContainer: NSView
    private let host: NSHostingView<StickyFloatingNoteView>
    private var suppressFrameNotifications = false
    private var frameReportWork: DispatchWorkItem?
    private var motionCompletionWork: DispatchWorkItem?
    private var isClosing = false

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
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.appearance = style.appearance
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: StickyWindowFrame.minWidth, height: StickyWindowFrame.minHeight)
        panel.maxSize = NSSize(width: StickyWindowFrame.maxWidth, height: StickyWindowFrame.maxHeight)
        panel.setAccessibilityIdentifier("sticky-floating-\(note.id.uuidString)")
        self.panel = panel

        let container = NSView(frame: NSRect(origin: .zero, size: clamped.size))
        container.wantsLayer = true
        container.clipsToBounds = false
        container.autoresizingMask = [.width, .height]
        self.motionContainer = container

        let host = NSHostingView(rootView: StickyFloatingNoteView(model: model))
        host.sizingOptions = []
        host.wantsLayer = true
        host.clipsToBounds = false
        host.frame = NSRect(origin: .zero, size: clamped.size)
        host.autoresizingMask = [.width, .height]
        self.host = host
        container.addSubview(host)

        super.init()
        panel.delegate = self
        panel.onCloseFloating = { [weak self] in self?.model.onDockBack?() }
        model.onResignFocus = { [weak panel] in panel?.makeFirstResponder(nil) }
        panel.contentView = container
    }

    private func setHostPose(opacity: Float = 1, transform: CATransform3D = CATransform3DIdentity) {
        guard let layer = host.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "floating-opacity")
        layer.removeAnimation(forKey: "floating-transform")
        layer.opacity = opacity
        layer.transform = transform
        CATransaction.commit()
    }

    func show(makeKey: Bool, animated: Bool = true) {
        motionCompletionWork?.cancel()
        motionCompletionWork = nil
        isClosing = false
        panel.ignoresMouseEvents = false

        let animate = animated && !panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let startScale = ScaleFadeMotion.centeredScaleTransform(0.94, in: host.bounds.size)
        if animate { setHostPose(opacity: 0, transform: startScale) }
        else { setHostPose() }

        panel.orderFrontRegardless()
        if makeKey {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        }

        guard animate, let layer = host.layer else { return }
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()

        ScaleFadeMotion.animate(layer, key: "floating", duration: 0.18, timing: timing,
                                fromOpacity: 0, fromTransform: startScale)
    }

    func update(note: StickyNote, style: TaskbarStyle, cardSize: StickyCardSize) {
        model.update(note: note)
        if model.style != style { model.style = style }
        if model.cardSize != cardSize { model.cardSize = cardSize }
        if panel.title != model.derivedTitle {
            panel.title = model.derivedTitle
        }
        panel.appearance = style.appearance
    }

    func clampToVisibleScreens() {
        let clamped = Self.clampedFrame(panel.frame, on: NSScreen.screens)
        guard !clamped.equalTo(panel.frame) else { return }
        suppressFrameNotifications = true
        panel.setFrame(clamped, display: true)
        suppressFrameNotifications = false
        frameReportWork?.cancel()
        frameReportWork = nil
        onFrameChanged?(clamped)
    }

    func flushPendingFrameReport() {
        guard frameReportWork != nil else { return }
        frameReportWork?.cancel()
        frameReportWork = nil
        onFrameChanged?(panel.frame)
    }

    func close(animated: Bool = false, completion: (() -> Void)? = nil) {
        flushPendingFrameReport()
        motionCompletionWork?.cancel()
        motionCompletionWork = nil
        isClosing = true
        panel.delegate = nil

        if !animated || !panel.isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setHostPose()
            panel.orderOut(nil)
            completion?()
            return
        }

        panel.ignoresMouseEvents = true
        if panel.firstResponder != nil {
            panel.makeFirstResponder(nil)
        }

        let targetTransform = ScaleFadeMotion.centeredScaleTransform(0.94, in: host.bounds.size)
        if let layer = host.layer {
            let presentation = layer.presentation() ?? layer
            let fromOpacity = presentation.opacity
            let fromTransform = presentation.transform
            let timing = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.4)

            setHostPose(opacity: 0, transform: targetTransform)

            ScaleFadeMotion.animate(layer, key: "floating", duration: 0.14, timing: timing,
                                    fromOpacity: fromOpacity, fromTransform: fromTransform)
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.motionCompletionWork = nil
            self.panel.orderOut(nil)
            self.setHostPose()
            completion?()
        }
        motionCompletionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isClosing else { return }
        scheduleFrameReport()
    }

    func windowDidResize(_ notification: Notification) {
        guard !isClosing else { return }
        scheduleFrameReport()
    }


    private func scheduleFrameReport() {
        guard !suppressFrameNotifications else { return }
        frameReportWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.frameReportWork = nil
            self.onFrameChanged?(self.panel.frame)
        }
        frameReportWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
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
