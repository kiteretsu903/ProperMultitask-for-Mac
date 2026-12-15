import AppKit
import QuartzCore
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
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let editorShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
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

    func show(makeKey: Bool, animated: Bool = true) {
        motionCompletionWork?.cancel()
        motionCompletionWork = nil
        isClosing = false
        panel.ignoresMouseEvents = false

        let freshlyAppearing = !panel.isVisible
        if !animated || !freshlyAppearing || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if let layer = host.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.removeAnimation(forKey: "floating-opacity")
                layer.removeAnimation(forKey: "floating-transform")
                layer.opacity = 1
                layer.transform = CATransform3DIdentity
                CATransaction.commit()
            }
            panel.orderFrontRegardless()
            if makeKey {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKey()
            }
            return
        }

        let startScale = Self.centeredScaleTransform(0.94, in: host.bounds.size)
        if let layer = host.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "floating-opacity")
            layer.removeAnimation(forKey: "floating-transform")
            layer.opacity = 0
            layer.transform = startScale
            CATransaction.commit()
        }

        panel.orderFrontRegardless()
        if makeKey {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        }

        guard let layer = host.layer else { return }
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = Float(0)
        opacityAnim.toValue = Float(1)
        opacityAnim.duration = 0.18
        opacityAnim.timingFunction = timing
        opacityAnim.fillMode = .both
        opacityAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(opacityAnim)
        layer.add(opacityAnim, forKey: "floating-opacity")

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: startScale)
        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        scaleAnim.duration = 0.18
        scaleAnim.timingFunction = timing
        scaleAnim.fillMode = .both
        scaleAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(scaleAnim)
        layer.add(scaleAnim, forKey: "floating-transform")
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
            if let layer = host.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.removeAnimation(forKey: "floating-opacity")
                layer.removeAnimation(forKey: "floating-transform")
                layer.opacity = 1
                layer.transform = CATransform3DIdentity
                CATransaction.commit()
            }
            panel.orderOut(nil)
            completion?()
            return
        }

        panel.ignoresMouseEvents = true
        if panel.firstResponder != nil {
            panel.makeFirstResponder(nil)
        }

        let targetTransform = Self.centeredScaleTransform(0.94, in: host.bounds.size)
        if let layer = host.layer {
            let presentation = layer.presentation() ?? layer
            let fromOpacity = presentation.opacity
            let fromTransform = presentation.transform
            let timing = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.4)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "floating-opacity")
            layer.removeAnimation(forKey: "floating-transform")
            layer.opacity = 0
            layer.transform = targetTransform
            CATransaction.commit()

            let opacityAnim = CABasicAnimation(keyPath: "opacity")
            opacityAnim.fromValue = fromOpacity
            opacityAnim.toValue = Float(0)
            opacityAnim.duration = 0.14
            opacityAnim.timingFunction = timing
            opacityAnim.fillMode = .both
            opacityAnim.isRemovedOnCompletion = true
            ShelfMotionRate.configure(opacityAnim)
            layer.add(opacityAnim, forKey: "floating-opacity")

            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = NSValue(caTransform3D: fromTransform)
            scaleAnim.toValue = NSValue(caTransform3D: targetTransform)
            scaleAnim.duration = 0.14
            scaleAnim.timingFunction = timing
            scaleAnim.fillMode = .both
            scaleAnim.isRemovedOnCompletion = true
            ShelfMotionRate.configure(scaleAnim)
            layer.add(scaleAnim, forKey: "floating-transform")
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.motionCompletionWork = nil
            self.panel.orderOut(nil)
            if let layer = self.host.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.removeAnimation(forKey: "floating-opacity")
                layer.removeAnimation(forKey: "floating-transform")
                layer.opacity = 1
                layer.transform = CATransform3DIdentity
                CATransaction.commit()
            }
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

    private static func centeredScaleTransform(_ scale: CGFloat, in size: CGSize) -> CATransform3D {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let toCenter = CATransform3DMakeTranslation(-cx, -cy, 0)
        let scaled = CATransform3DMakeScale(scale, scale, 1)
        let back = CATransform3DMakeTranslation(cx, cy, 0)
        return CATransform3DConcat(CATransform3DConcat(toCenter, scaled), back)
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
