import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class StickiesSceneModel: ObservableObject {
    @Published var notes: [StickyNote]
    @Published var style: TaskbarStyle
    @Published var cardSize: StickyCardSize
    @Published var cardBodyHeight: CGFloat
    @Published var isLockedOpen: Bool
    @Published var loadError: String?
    @Published var saveError: String?
    @Published var pendingFocusRequest: (id: UUID, token: UUID)?
    @Published var undoState: (note: StickyNote, index: Int)?

    var onContentChanged: ((UUID, String) -> Void)?
    var onColorChanged: ((UUID, StickyColor) -> Void)?
    var onDeleteNote: ((UUID) -> Void)?
    var onUndoDelete: (() -> Void)?
    var onReorderNote: ((UUID, Int) -> Void)?
    var onCreateNew: (() -> Void)?
    var onRequestEditFocus: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onFocusConsumed: ((UUID) -> Void)?

    init(notes: [StickyNote], style: TaskbarStyle, cardSize: StickyCardSize,
         cardBodyHeight: CGFloat, isLockedOpen: Bool, loadError: String?, saveError: String?) {
        self.notes = notes
        self.style = style
        self.cardSize = cardSize
        self.cardBodyHeight = cardBodyHeight
        self.isLockedOpen = isLockedOpen
        self.loadError = loadError
        self.saveError = saveError
    }
}

@MainActor private struct StickyCardView: View {
    let note: StickyNote
    let index: Int
    let noteCount: Int
    let style: TaskbarStyle
    let cardSize: StickyCardSize
    let bodyHeight: CGFloat
    let isLockedOpen: Bool
    let focusToken: UUID?
    let isDragged: Bool
    let dragOffset: CGFloat
    let onContentChanged: (String) -> Void
    let onColorChanged: (StickyColor) -> Void
    let onDelete: () -> Void
    let onRequestEditFocus: () -> Void
    let onCreateNew: () -> Void
    let onDismiss: () -> Void
    let onFocusConsumed: (UUID) -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @State private var titleHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = StickyColorPalette.palette(for: note.color, dark: style.dark)
        let editorHeight = max(120, bodyHeight)

        VStack(alignment: .leading, spacing: StickyStripLayout.titleSpacing) {
            titleBar(palette: palette)
            editorBody(palette: palette, height: editorHeight)
        }
        .frame(width: cardSize.cardWidth)
        .offset(x: isDragged ? dragOffset : 0)
        .zIndex(isDragged ? 10 : 0)
        .scaleEffect(isDragged ? 1.015 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.85), value: isDragged)
    }

    private func titleBar(palette: StickyColorPalette) -> some View {
        let capsuleShape = Capsule(style: .continuous)
        return ZStack {
            capsuleShape
                .fill(Color(nsColor: palette.titleCapsule))
                .overlay {
                    capsuleShape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.5)
                }

            if titleHovered {
                HStack(spacing: 6) {
                    ForEach(StickyColor.allCases, id: \.self) { color in
                        let swatch = StickyColorPalette.palette(for: color, dark: style.dark).dot
                        Button {
                            onRequestEditFocus()
                            onColorChanged(color)
                        } label: {
                            Circle()
                                .fill(Color(nsColor: swatch))
                                .frame(width: 13, height: 13)
                                .overlay {
                                    if color == note.color {
                                        Circle()
                                            .strokeBorder(Color(nsColor: palette.ink).opacity(0.85), lineWidth: 1.5)
                                            .padding(-1.5)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.displayName)
                        .accessibilityIdentifier("sticky-color-\(color.rawValue)")
                    }

                    Spacer(minLength: 4)

                    Button {
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(nsColor: palette.ink).opacity(0.82))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.primary.opacity(style.dark ? 0.14 : 0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Delete Sticky")
                    .accessibilityLabel("Delete Sticky")
                    .accessibilityIdentifier("sticky-delete-\(note.id.uuidString)")
                }
                .padding(.horizontal, 9)
                .transition(.opacity)
            } else {
                Text(note.derivedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: palette.ink))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .transition(.opacity)
            }
        }
        .frame(height: StickyStripLayout.titleBarHeight)
        .contentShape(capsuleShape)
        .onHover { inside in
            if reduceMotion {
                titleHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.14)) { titleHovered = inside }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("stickies-strip"))
                .onChanged { value in
                    guard noteCount > 1 else { return }
                    onRequestEditFocus()
                    onDragChanged(value.translation.width)
                }
                .onEnded { _ in
                    onDragEnded()
                }
        )
    }

    private func editorBody(palette: StickyColorPalette, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return StickyEditorRepresentable(
            noteID: note.id,
            content: note.content,
            color: note.color,
            dark: style.dark,
            fontSize: cardSize.fontSize,
            isLockedOpen: isLockedOpen,
            focusToken: focusToken,
            onContentChanged: onContentChanged,
            onRequestEditFocus: onRequestEditFocus,
            onCreateNew: onCreateNew,
            onDismiss: onDismiss,
            onFocusConsumed: onFocusConsumed
        )
        .frame(width: cardSize.cardWidth, height: height)
        .background(shape.fill(Color(nsColor: palette.background)))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75)
        }
    }
}

@MainActor struct StickiesStripView: View {
    @ObservedObject var model: StickiesSceneModel
    @State private var draggedNoteID: UUID?
    @State private var dragBaseOffset: CGFloat = 0
    @State private var currentDragTranslation: CGFloat = 0
    @State private var emptyHovered = false
    @State private var addHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = PreviewChrome.shadowInset
        ZStack {
            PreviewPlate(style: model.style, radius: CGFloat(PreviewLayout.plateCornerRadius))
                .shadow(color: .black.opacity(model.style.dark ? 0.24 : 0.16), radius: 12, y: 3)
                .padding(inset)

            VStack(spacing: 6) {
                if let bannerError = model.loadError ?? model.saveError {
                    corruptBanner(message: bannerError)
                }

                if model.notes.isEmpty {
                    emptyState
                } else {
                    notesStrip
                }
            }
            .padding(inset + StickyStripLayout.chromeInset)

            if model.undoState != nil {
                undoToast
                    .padding(.bottom, inset + StickyStripLayout.chromeInset + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let dark = model.style.dark
        return Group {
            if model.loadError != nil {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.orange)
                    Text("Stickies Unavailable")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Button("Open Settings…") {
                        model.onOpenSettings?()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("stickies-open-settings")
                }
                .frame(width: StickyStripLayout.emptyCardWidth, height: StickyStripLayout.emptyCardHeight)
                .background(shape.fill(Color.primary.opacity(dark ? 0.06 : 0.04)))
                .overlay(shape.strokeBorder(Color.primary.opacity(dark ? 0.14 : 0.10), lineWidth: 0.75))
            } else {
                Button {
                    model.onCreateNew?()
                } label: {
                    VStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(emptyHovered ? (dark ? 0.16 : 0.11) : (dark ? 0.10 : 0.07)))
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(emptyHovered ? Color.primary : Color.secondary)
                        }
                        .frame(width: 32, height: 32)
                        Text("New Sticky")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(emptyHovered ? Color.primary : Color.secondary)
                    }
                    .frame(width: StickyStripLayout.emptyCardWidth, height: StickyStripLayout.emptyCardHeight)
                    .background(shape.fill(Color.primary.opacity(emptyHovered ? (dark ? 0.10 : 0.07) : (dark ? 0.05 : 0.03))))
                    .overlay(
                        shape.strokeBorder(
                            Color.primary.opacity(emptyHovered ? (dark ? 0.24 : 0.20) : (dark ? 0.14 : 0.12)),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                    )
                    .contentShape(shape)
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if reduceMotion {
                        emptyHovered = inside
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) { emptyHovered = inside }
                    }
                }
                .help("New Sticky")
                .accessibilityLabel("New Sticky")
                .accessibilityIdentifier("stickies-empty-new")
            }
        }
    }

    private var notesStrip: some View {
        let stepWidth = model.cardSize.cardWidth + StickyStripLayout.cardSpacing
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: StickyStripLayout.cardSpacing) {
                    ForEach(Array(model.notes.enumerated()), id: \.element.id) { index, note in
                        let isDragged = draggedNoteID == note.id
                        let focusToken = model.pendingFocusRequest?.id == note.id ? model.pendingFocusRequest?.token : nil
                        StickyCardView(
                            note: note,
                            index: index,
                            noteCount: model.notes.count,
                            style: model.style,
                            cardSize: model.cardSize,
                            bodyHeight: model.cardBodyHeight,
                            isLockedOpen: model.isLockedOpen,
                            focusToken: focusToken,
                            isDragged: isDragged,
                            dragOffset: isDragged ? (currentDragTranslation - dragBaseOffset) : 0,
                            onContentChanged: { text in model.onContentChanged?(note.id, text) },
                            onColorChanged: { color in model.onColorChanged?(note.id, color) },
                            onDelete: { model.onDeleteNote?(note.id) },
                            onRequestEditFocus: { model.onRequestEditFocus?() },
                            onCreateNew: { model.onCreateNew?() },
                            onDismiss: { model.onDismiss?() },
                            onFocusConsumed: { token in model.onFocusConsumed?(token) },
                            onDragChanged: { translation in
                                handleDragChanged(noteID: note.id, translation: translation, stepWidth: stepWidth)
                            },
                            onDragEnded: {
                                draggedNoteID = nil
                                dragBaseOffset = 0
                                currentDragTranslation = 0
                            }
                        )
                        .id(note.id)
                    }

                    addStickyButton
                        .id("stickies-add-trailing")
                }
                .coordinateSpace(name: "stickies-strip")
            }
            .scrollIndicators(.automatic)
            .onChange(of: model.pendingFocusRequest?.token) {
                guard let targetID = model.pendingFocusRequest?.id else { return }
                if reduceMotion {
                    proxy.scrollTo(targetID, anchor: .trailing)
                } else {
                    withAnimation(.easeOut(duration: 0.20)) {
                        proxy.scrollTo(targetID, anchor: .trailing)
                    }
                }
            }
        }
    }

    private var addStickyButton: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let dark = model.style.dark
        return Button {
            model.onCreateNew?()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(addHovered ? Color.primary : Color.secondary)
            .frame(width: StickyStripLayout.addButtonWidth, height: max(120, model.cardBodyHeight))
            .background(shape.fill(Color.primary.opacity(addHovered ? (dark ? 0.13 : 0.09) : (dark ? 0.07 : 0.04))))
            .overlay(
                shape.strokeBorder(
                    Color.primary.opacity(addHovered ? (dark ? 0.24 : 0.20) : (dark ? 0.14 : 0.12)),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if reduceMotion {
                addHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.14)) { addHovered = inside }
            }
        }
        .disabled(model.loadError != nil)
        .opacity(model.loadError != nil ? 0.45 : 1)
        .padding(.top, StickyStripLayout.titleBarHeight + StickyStripLayout.titleSpacing)
        .help("New Sticky (Command-N)")
        .accessibilityLabel("New Sticky")
        .accessibilityIdentifier("stickies-add-button")
    }

    private var undoToast: some View {
        HStack(spacing: 10) {
            Text("Sticky deleted")
                .font(.system(size: 12, weight: .medium))
            Button("Undo") {
                model.onUndoDelete?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("stickies-undo-delete")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }

    private func corruptBanner(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("Settings…") {
                model.onOpenSettings?()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func handleDragChanged(noteID: UUID, translation: CGFloat, stepWidth: CGFloat) {
        if draggedNoteID != noteID {
            draggedNoteID = noteID
            dragBaseOffset = 0
        }
        currentDragTranslation = translation
        let delta = translation - dragBaseOffset
        guard let currentIndex = model.notes.firstIndex(where: { $0.id == noteID }) else { return }

        let threshold = stepWidth * 0.52
        if delta > threshold && currentIndex + 1 < model.notes.count {
            let nextIndex = currentIndex + 1
            dragBaseOffset += stepWidth
            if reduceMotion {
                model.onReorderNote?(noteID, nextIndex)
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    model.onReorderNote?(noteID, nextIndex)
                }
            }
        } else if delta < -threshold && currentIndex > 0 {
            let prevIndex = currentIndex - 1
            dragBaseOffset -= stepWidth
            if reduceMotion {
                model.onReorderNote?(noteID, prevIndex)
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    model.onReorderNote?(noteID, prevIndex)
                }
            }
        }
    }
}

/// Host SwiftUI strip inside an AppKit container for PanelMotion and WindowServer hit testing.
@MainActor final class StickiesChrome: NSView {
    let model: StickiesSceneModel
    private let host: NSHostingView<StickiesStripView>

    var viewportScreenRect: CGRect? {
        guard let window, window.isVisible else { return nil }
        let inset = PreviewChrome.shadowInset
        return window.convertToScreen(convert(bounds.insetBy(dx: inset, dy: inset), to: nil))
    }

    init(frame: CGRect, model: StickiesSceneModel) {
        self.model = model
        host = NSHostingView(rootView: StickiesStripView(model: model))
        host.sizingOptions = []
        super.init(frame: frame)
        setAccessibilityElement(false)
        clipsToBounds = false
        host.clipsToBounds = false
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyStyle(_ style: TaskbarStyle, cardSize: StickyCardSize, cardBodyHeight: CGFloat) {
        if model.style != style { model.style = style }
        if model.cardSize != cardSize { model.cardSize = cardSize }
        if abs(model.cardBodyHeight - cardBodyHeight) > 0.5 { model.cardBodyHeight = cardBodyHeight }
    }
}
