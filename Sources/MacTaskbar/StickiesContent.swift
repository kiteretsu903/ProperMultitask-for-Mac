import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class StickiesSceneModel: ObservableObject {
    @Published var notes: [StickyNote]
    @Published var style: TaskbarStyle
    @Published var cardSize: StickyCardSize
    @Published var cardBodyHeight: CGFloat
    @Published var columns: Int
    @Published var addButtonOnNewRow: Bool
    @Published var isLockedOpen: Bool
    @Published var loadError: String?
    @Published var saveError: String?
    @Published var pendingFocusRequest: (id: UUID, token: UUID)?
    @Published var undoState: (note: StickyNote, index: Int)?
    @Published var isSearchActive = false
    @Published var searchQuery = ""
    @Published var searchFocusToken = UUID()
    @Published var activeSearchEditNoteID: UUID?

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
    var onAdjustFontSize: ((UUID, Double) -> Void)?
    var onResetFontSize: ((UUID) -> Void)?
    var onResizeHeightChanged: ((CGFloat) -> Void)?
    var onResizeHeightEnded: ((CGFloat) -> Void)?
    var onResetCardHeight: (() -> Void)?
    var onToggleFloating: ((UUID) -> Void)?
    var onOpenSearch: (() -> Void)?
    var onCloseSearch: (() -> Void)?
    var onSearchQueryChanged: ((String) -> Void)?
    var onSearchSubmit: (() -> Void)?

    var isFiltering: Bool {
        isSearchActive && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var filteredNotes: [StickyNote] {
        guard isFiltering else { return notes }
        return notes.filter { $0.id == activeSearchEditNoteID || $0.matchesSearch(searchQuery) }
    }

    init(notes: [StickyNote], style: TaskbarStyle, cardSize: StickyCardSize,
         cardBodyHeight: CGFloat, columns: Int, addButtonOnNewRow: Bool,
         isLockedOpen: Bool, loadError: String?, saveError: String?) {
        self.notes = notes
        self.style = style
        self.cardSize = cardSize
        self.cardBodyHeight = cardBodyHeight
        self.columns = max(1, columns)
        self.addButtonOnNewRow = addButtonOnNewRow
        self.isLockedOpen = isLockedOpen
        self.loadError = loadError
        self.saveError = saveError
    }
}

/// Shared title capsule for both strip cards and torn-off floating sticky windows.
@MainActor struct StickyNoteHeaderBar: View {
    let note: StickyNote
    let dark: Bool
    let defaultFontSize: CGFloat
    let hovered: Bool
    let isFloatingWindow: Bool
    let onColorChanged: (StickyColor) -> Void
    let onToggleFloating: () -> Void
    let onAdjustFontSize: (Double) -> Void
    let onDelete: (() -> Void)?

    var body: some View {
        let palette = StickyColorPalette.palette(for: note.color, dark: dark)
        let capsuleShape = Capsule(style: .continuous)
        let currentFontSize = note.resolvedFontSize(defaultSize: defaultFontSize)
        let canShrink = Double(currentFontSize) > StickyNote.fontSizeRange.lowerBound + 0.05
        let canGrow = Double(currentFontSize) < StickyNote.fontSizeRange.upperBound - 0.05
        let isPinned = note.floatingFrame != nil
        let trashRed = dark ? Color(nsColor: .systemRed) : Color(red: 0.82, green: 0.14, blue: 0.16)

        ZStack {
            capsuleShape
                .fill(Color(nsColor: palette.titleCapsule))
                .overlay {
                    capsuleShape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.5)
                }

            if hovered {
                HStack(spacing: 3) {
                    ForEach(StickyColor.allCases, id: \.self) { color in
                        let swatch = StickyColorPalette.palette(for: color, dark: dark).dot
                        Button {
                            onColorChanged(color)
                        } label: {
                            Circle()
                                .fill(Color(nsColor: swatch))
                                .frame(width: 12, height: 12)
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

                    HStack(spacing: 3) {
                        if !isFloatingWindow {
                            Button {
                                onToggleFloating()
                            } label: {
                                Image(systemName: isPinned ? "pin.fill" : "pin")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color(nsColor: palette.ink).opacity(isPinned ? 0.95 : 0.82))
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Color.primary.opacity(dark ? 0.14 : 0.08)))
                            }
                            .buttonStyle(.plain)
                            .help(isPinned ? "Unpin Floating Window" : "Float Above Windows")
                            .accessibilityLabel(isPinned ? "Unpin Sticky" : "Float Sticky Window")
                            .accessibilityIdentifier("sticky-float-\(note.id.uuidString)")
                        }

                        Button {
                            onAdjustFontSize(-1)
                        } label: {
                            Text("A-")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(nsColor: palette.ink).opacity(canShrink ? 0.82 : 0.32))
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Color.primary.opacity(dark ? 0.14 : 0.08)))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canShrink)
                        .help("Smaller Text (Command--)")
                        .accessibilityLabel("Smaller Text")

                        Button {
                            onAdjustFontSize(1)
                        } label: {
                            Text("A+")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(nsColor: palette.ink).opacity(canGrow ? 0.82 : 0.32))
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Color.primary.opacity(dark ? 0.14 : 0.08)))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canGrow)
                        .help("Larger Text (Command-+)")
                        .accessibilityLabel("Larger Text")

                        if isFloatingWindow {
                            Button {
                                onToggleFloating()
                            } label: {
                                Image(systemName: "pin.slash")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color(nsColor: palette.ink).opacity(0.86))
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Color.primary.opacity(dark ? 0.14 : 0.08)))
                            }
                            .buttonStyle(.plain)
                            .help("Unpin (Command-W)")
                            .accessibilityLabel("Unpin Sticky")
                            .accessibilityIdentifier("sticky-unpin-\(note.id.uuidString)")
                        } else if let onDelete {
                            Button {
                                onDelete()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(trashRed)
                                    .frame(width: 20, height: 20)
                                    .background(Circle().fill(Color.red.opacity(dark ? 0.22 : 0.14)))
                            }
                            .buttonStyle(.plain)
                            .help("Delete Sticky")
                            .accessibilityLabel("Delete Sticky")
                            .accessibilityIdentifier("sticky-delete-\(note.id.uuidString)")
                        }
                    }
                }
                .padding(.horizontal, 8)
                .transition(.opacity)
            } else {
                HStack(spacing: 5) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color(nsColor: palette.ink).opacity(0.68))
                    }

                    Text(note.derivedTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(nsColor: palette.ink))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: isPinned || note.todoProgress != nil ? .leading : .center)

                    if let progress = note.todoProgress {
                        HStack(spacing: 2.5) {
                            if progress.isComplete {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            Text(progress.badgeText)
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(progress.isComplete
                                         ? Color(nsColor: palette.checkboxAccent)
                                         : Color(nsColor: palette.ink).opacity(0.75))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(progress.isComplete
                                      ? Color(nsColor: palette.checkboxAccent).opacity(dark ? 0.18 : 0.14)
                                      : Color(nsColor: palette.ink).opacity(dark ? 0.11 : 0.08))
                        )
                        .accessibilityIdentifier("sticky-todo-\(note.id.uuidString)")
                    }
                }
                .padding(.horizontal, 10)
                .transition(.opacity)
            }
        }
        .frame(height: StickyStripLayout.titleBarHeight)
        .contentShape(capsuleShape)
    }
}

@MainActor private struct StickyCardView: View {
    let note: StickyNote
    let style: TaskbarStyle
    let cardSize: StickyCardSize
    let bodyHeight: CGFloat
    let isLockedOpen: Bool
    let focusToken: UUID?
    let isDragged: Bool
    let dragOffset: CGSize
    let canReorder: Bool
    let onContentChanged: (String) -> Void
    let onColorChanged: (StickyColor) -> Void
    let onDelete: () -> Void
    let onAdjustFontSize: (Double) -> Void
    let onResetFontSize: () -> Void
    let onToggleFloating: () -> Void
    let onRequestEditFocus: () -> Void
    let onCreateNew: () -> Void
    let onOpenSearch: () -> Void
    let onEditingChanged: (Bool) -> Void
    let onDismiss: () -> Void
    let onFocusConsumed: (UUID) -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void

    @State private var titleHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = StickyColorPalette.palette(for: note.color, dark: style.dark)
        let editorHeight = max(120, bodyHeight)

        VStack(alignment: .leading, spacing: StickyStripLayout.titleSpacing) {
            titleBar
            editorBody(palette: palette, height: editorHeight)
        }
        .frame(width: cardSize.cardWidth)
        .offset(isDragged ? dragOffset : .zero)
        .zIndex(isDragged ? 10 : 0)
        .scaleEffect(isDragged ? 1.015 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.85), value: isDragged)
    }

    private var titleBar: some View {
        StickyNoteHeaderBar(
            note: note,
            dark: style.dark,
            defaultFontSize: cardSize.fontSize,
            hovered: titleHovered,
            isFloatingWindow: false,
            onColorChanged: { color in
                onRequestEditFocus()
                onColorChanged(color)
            },
            onToggleFloating: {
                if note.floatingFrame != nil {
                    onRequestEditFocus()
                }
                onToggleFloating()
            },
            onAdjustFontSize: { delta in
                onRequestEditFocus()
                onAdjustFontSize(delta)
            },
            onDelete: onDelete
        )
        .onHover { inside in
            if reduceMotion {
                titleHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.14)) { titleHovered = inside }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("stickies-grid"))
                .onChanged { value in
                    guard canReorder else { return }
                    onRequestEditFocus()
                    onDragChanged(value.translation)
                }
                .onEnded { _ in
                    onDragEnded()
                }
        )
    }

    private func editorBody(palette: StickyColorPalette, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fontSize = note.resolvedFontSize(defaultSize: cardSize.fontSize)
        return StickyEditorRepresentable(
            noteID: note.id,
            content: note.content,
            color: note.color,
            dark: style.dark,
            fontSize: fontSize,
            isLockedOpen: isLockedOpen,
            focusToken: focusToken,
            onContentChanged: onContentChanged,
            onRequestEditFocus: onRequestEditFocus,
            onCreateNew: onCreateNew,
            onDismiss: onDismiss,
            onAdjustFontSize: onAdjustFontSize,
            onResetFontSize: onResetFontSize,
            onOpenSearch: onOpenSearch,
            onEditingChanged: onEditingChanged,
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

@MainActor private final class StickySearchNSTextField: NSTextField {
    var onRequestEditFocus: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onRequestEditFocus?()
        super.mouseDown(with: event)
    }
}

@MainActor private struct StickySearchField: NSViewRepresentable {
    let query: String
    let focusToken: UUID
    let dark: Bool
    let onRequestEditFocus: () -> Void
    let onQueryChanged: (String) -> Void
    let onSubmit: () -> Void
    let onClose: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var lastFocusToken: UUID?
        var onQueryChanged: (String) -> Void
        var onSubmit: () -> Void
        var onClose: () -> Void

        init(onQueryChanged: @escaping (String) -> Void, onSubmit: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onQueryChanged = onQueryChanged
            self.onSubmit = onSubmit
            self.onClose = onClose
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
            onQueryChanged(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if !control.stringValue.isEmpty {
                    control.stringValue = ""
                    onQueryChanged("")
                } else {
                    onClose()
                }
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                onSubmit()
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onQueryChanged: onQueryChanged, onSubmit: onSubmit, onClose: onClose)
    }

    func makeNSView(context: Context) -> StickySearchNSTextField {
        let field = StickySearchNSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12.5)
        field.placeholderString = "Filter stickies…"
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("stickies-search-input")
        configure(field, context: context)
        return field
    }

    func updateNSView(_ nsView: StickySearchNSTextField, context: Context) {
        context.coordinator.onQueryChanged = onQueryChanged
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onClose = onClose
        configure(nsView, context: context)
    }

    private func configure(_ field: StickySearchNSTextField, context: Context) {
        field.onRequestEditFocus = onRequestEditFocus
        field.textColor = dark ? .white : .labelColor
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true && field.stringValue != query {
            field.stringValue = query
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                onRequestEditFocus()
                window.makeFirstResponder(field)
            }
        }
    }
}

@MainActor struct StickiesStripView: View {
    @ObservedObject var model: StickiesSceneModel
    @State private var draggedNoteID: UUID?
    @State private var dragBaseOffset: CGSize = .zero
    @State private var currentDragTranslation: CGSize = .zero
    @State private var emptyHovered = false
    @State private var addHovered = false
    @State private var resizeHovered = false
    @State private var resizeStartMouseY: CGFloat?
    @State private var resizeStartHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = PreviewChrome.shadowInset
        ZStack {
            PreviewPlate(style: model.style, radius: CGFloat(PreviewLayout.plateCornerRadius), brightenedLightSurface: false)
                .shadow(color: .black.opacity(model.style.dark ? 0.24 : 0.16), radius: 12, y: 3)
                .padding(inset)

            VStack(spacing: 0) {
                if !model.notes.isEmpty {
                    topBar
                }

                if model.isSearchActive && !model.notes.isEmpty {
                    searchBar
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                }

                if let bannerError = model.loadError ?? model.saveError {
                    corruptBanner(message: bannerError)
                        .padding(.bottom, 6)
                }

                if model.notes.isEmpty {
                    emptyState
                } else if model.isFiltering && model.filteredNotes.isEmpty {
                    noMatchesState
                } else {
                    notesGrid
                }
            }
            .padding(.horizontal, inset + StickyStripLayout.chromeInset)
            .padding(.bottom, inset + StickyStripLayout.chromeInset)
            .padding(.top, inset + (model.notes.isEmpty ? StickyStripLayout.chromeInset : 6))

            if model.undoState != nil {
                undoToast
                    .padding(.bottom, inset + StickyStripLayout.chromeInset + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topBar: some View {
        ZStack {
            resizeGrabber

            HStack {
                Spacer()
                Button {
                    if model.isSearchActive {
                        model.onCloseSearch?()
                    } else {
                        model.onOpenSearch?()
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(model.isSearchActive ? Color.accentColor : Color.primary.opacity(0.55))
                        .frame(width: 22, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Filter Stickies (Command-F)")
                .accessibilityLabel("Filter Stickies")
                .accessibilityIdentifier("stickies-search-toggle")
            }
        }
        .frame(height: StickyStripLayout.resizeHandleHeight)
    }

    private var searchBar: some View {
        let dark = model.style.dark
        let visibleNotes = model.filteredNotes
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            StickySearchField(
                query: model.searchQuery,
                focusToken: model.searchFocusToken,
                dark: dark,
                onRequestEditFocus: { model.onRequestEditFocus?() },
                onQueryChanged: { model.onSearchQueryChanged?($0) },
                onSubmit: { model.onSearchSubmit?() },
                onClose: { model.onCloseSearch?() }
            )
            .frame(height: 18)

            if model.isFiltering {
                Text("\(visibleNotes.count)/\(model.notes.count)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button {
                if model.searchQuery.isEmpty {
                    model.onCloseSearch?()
                } else {
                    model.onSearchQueryChanged?("")
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(model.searchQuery.isEmpty ? "Close Filter" : "Clear Filter")
            .accessibilityLabel(model.searchQuery.isEmpty ? "Close Filter" : "Clear Filter")
            .accessibilityIdentifier("stickies-search-clear")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(dark ? 0.11 : 0.06))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(dark ? 0.16 : 0.12), lineWidth: 0.5)
        )
    }

    private var noMatchesState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
            Text("No matching stickies")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Button("Clear Filter") {
                model.onCloseSearch?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("stickies-clear-filter")
        }
        .frame(width: StickyStripLayout.emptyCardWidth, height: StickyStripLayout.emptyCardHeight)
    }

    private var resizeGrabber: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(resizeHovered || resizeStartMouseY != nil ? 0.34 : 0.16))
                .frame(width: 38, height: 4)
        }
        .frame(height: StickyStripLayout.resizeHandleHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside != resizeHovered else { return }
            resizeHovered = inside
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if resizeHovered {
                resizeHovered = false
                NSCursor.pop()
            }
        }
        .onTapGesture(count: 2) {
            model.onRequestEditFocus?()
            model.onResetCardHeight?()
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    model.onRequestEditFocus?()
                    let mouseY = NSEvent.mouseLocation.y
                    if resizeStartMouseY == nil {
                        resizeStartMouseY = mouseY
                        resizeStartHeight = model.cardBodyHeight
                    }
                    guard let startY = resizeStartMouseY, let startHeight = resizeStartHeight else { return }
                    let proposed = startHeight + (mouseY - startY)
                    model.onResizeHeightChanged?(proposed)
                }
                .onEnded { _ in
                    let mouseY = NSEvent.mouseLocation.y
                    if let startY = resizeStartMouseY, let startHeight = resizeStartHeight {
                        model.onResizeHeightEnded?(startHeight + (mouseY - startY))
                    }
                    resizeStartMouseY = nil
                    resizeStartHeight = nil
                }
        )
        .help("Drag vertically to resize card height, double-click to reset")
        .accessibilityLabel("Resize Sticky Cards")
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

    private var notesGrid: some View {
        let visibleNotes = model.filteredNotes
        let showAddButton = !model.isFiltering
        let cols = max(1, model.columns)
        let stepWidth = model.cardSize.cardWidth + StickyStripLayout.cardSpacing
        let stepHeight = StickyStripLayout.titleBarHeight + StickyStripLayout.titleSpacing + model.cardBodyHeight + StickyStripLayout.rowSpacing

        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                StickyGridLayout(
                    columns: cols,
                    cardWidth: model.cardSize.cardWidth,
                    cardSpacing: StickyStripLayout.cardSpacing,
                    rowSpacing: StickyStripLayout.rowSpacing,
                    addButtonOnNewRow: model.addButtonOnNewRow,
                    hasTrailingAddButton: showAddButton
                ) {
                    ForEach(visibleNotes) { note in
                        let isDragged = draggedNoteID == note.id
                        let focusToken = model.pendingFocusRequest?.id == note.id ? model.pendingFocusRequest?.token : nil
                        StickyCardView(
                            note: note,
                            style: model.style,
                            cardSize: model.cardSize,
                            bodyHeight: model.cardBodyHeight,
                            isLockedOpen: model.isLockedOpen,
                            focusToken: focusToken,
                            isDragged: isDragged,
                            dragOffset: isDragged
                                ? CGSize(width: currentDragTranslation.width - dragBaseOffset.width,
                                         height: currentDragTranslation.height - dragBaseOffset.height)
                                : .zero,
                            canReorder: !model.isFiltering && model.notes.count > 1,
                            onContentChanged: { text in model.onContentChanged?(note.id, text) },
                            onColorChanged: { color in model.onColorChanged?(note.id, color) },
                            onDelete: { model.onDeleteNote?(note.id) },
                            onAdjustFontSize: { delta in model.onAdjustFontSize?(note.id, delta) },
                            onResetFontSize: { model.onResetFontSize?(note.id) },
                            onToggleFloating: { model.onToggleFloating?(note.id) },
                            onRequestEditFocus: { model.onRequestEditFocus?() },
                            onCreateNew: { model.onCreateNew?() },
                            onOpenSearch: { model.onOpenSearch?() },
                            onEditingChanged: { editing in
                                if editing {
                                    model.activeSearchEditNoteID = note.id
                                } else if model.activeSearchEditNoteID == note.id {
                                    model.activeSearchEditNoteID = nil
                                }
                            },
                            onDismiss: { model.onDismiss?() },
                            onFocusConsumed: { token in model.onFocusConsumed?(token) },
                            onDragChanged: { translation in
                                handleDragChanged(noteID: note.id, translation: translation,
                                                  cols: cols, stepWidth: stepWidth, stepHeight: stepHeight)
                            },
                            onDragEnded: {
                                draggedNoteID = nil
                                dragBaseOffset = .zero
                                currentDragTranslation = .zero
                            }
                        )
                        .id(note.id)
                    }

                    if showAddButton {
                        addStickyButton
                            .id("stickies-add-trailing")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(name: "stickies-grid")
            }
            .scrollIndicators(.automatic)
            .onChange(of: model.pendingFocusRequest?.token) {
                guard let targetID = model.pendingFocusRequest?.id else { return }
                if reduceMotion {
                    proxy.scrollTo(targetID, anchor: .bottom)
                } else {
                    withAnimation(.easeOut(duration: 0.20)) {
                        proxy.scrollTo(targetID, anchor: .bottom)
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
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func handleDragChanged(noteID: UUID, translation: CGSize, cols: Int,
                                   stepWidth: CGFloat, stepHeight: CGFloat) {
        if draggedNoteID != noteID {
            draggedNoteID = noteID
            dragBaseOffset = .zero
        }
        currentDragTranslation = translation
        let deltaX = translation.width - dragBaseOffset.width
        let deltaY = translation.height - dragBaseOffset.height
        guard let currentIndex = model.notes.firstIndex(where: { $0.id == noteID }) else { return }

        let currentRow = currentIndex / cols
        let currentCol = currentIndex % cols
        let colStep = deltaX > stepWidth * 0.52 ? 1 : (deltaX < -stepWidth * 0.52 ? -1 : 0)
        let rowStep = deltaY > stepHeight * 0.52 ? 1 : (deltaY < -stepHeight * 0.52 ? -1 : 0)
        guard colStep != 0 || rowStep != 0 else { return }

        let count = model.notes.count
        let maxRow = max(0, (count - 1) / cols)
        let nextRow = min(maxRow, max(0, currentRow + rowStep))
        let colsInNextRow = (nextRow == maxRow && count % cols != 0) ? (count % cols) : cols
        let nextCol = min(max(0, colsInNextRow - 1), max(0, currentCol + colStep))
        let targetIndex = nextRow * cols + nextCol
        guard targetIndex != currentIndex else { return }

        dragBaseOffset.width += CGFloat(nextCol - currentCol) * stepWidth
        dragBaseOffset.height += CGFloat(nextRow - currentRow) * stepHeight

        if reduceMotion {
            model.onReorderNote?(noteID, targetIndex)
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                model.onReorderNote?(noteID, targetIndex)
            }
        }
    }
}

/// Place note cards and the trailing '+' button in one flat identity scope so cross-row reorders preserve editor state.
private struct StickyGridLayout: Layout {
    let columns: Int
    let cardWidth: CGFloat
    let cardSpacing: CGFloat
    let rowSpacing: CGFloat
    let addButtonOnNewRow: Bool
    let hasTrailingAddButton: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let positions = computePositions(subviews: subviews)
        let maxX = positions.map(\.maxX).max() ?? 0
        let maxY = positions.map(\.maxY).max() ?? 0
        return CGSize(width: max(proposal.width ?? 0, maxX), height: maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = computePositions(subviews: subviews)
        for (subview, rect) in zip(subviews, positions) {
            subview.place(
                at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                proposal: ProposedViewSize(rect.size)
            )
        }
    }

    private func computePositions(subviews: Subviews) -> [CGRect] {
        guard !subviews.isEmpty else { return [] }
        let noteCount = hasTrailingAddButton ? max(0, subviews.count - 1) : subviews.count
        let cols = max(1, columns)
        let measured = subviews.map { $0.sizeThatFits(.unspecified) }
        let noteHeight = measured.prefix(noteCount).map(\.height).max() ?? 0

        var rects: [CGRect] = []
        rects.reserveCapacity(subviews.count)

        for idx in 0..<noteCount {
            let row = idx / cols
            let col = idx % cols
            let x = CGFloat(col) * (cardWidth + cardSpacing)
            let y = CGFloat(row) * (noteHeight + rowSpacing)
            rects.append(CGRect(x: x, y: y, width: cardWidth, height: noteHeight))
        }

        if hasTrailingAddButton, let addSize = measured.last, subviews.count > noteCount {
            let addRow: Int
            let addCol: Int
            if addButtonOnNewRow {
                addRow = (noteCount + cols - 1) / cols
                addCol = 0
            } else {
                addRow = max(0, (noteCount - 1) / cols)
                addCol = noteCount % cols
            }
            let x = CGFloat(addCol) * (cardWidth + cardSpacing)
            let y = CGFloat(addRow) * (noteHeight + rowSpacing)
            rects.append(CGRect(x: x, y: y, width: addSize.width, height: addSize.height))
        }
        return rects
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

    func applyStyle(_ style: TaskbarStyle, cardSize: StickyCardSize,
                    cardBodyHeight: CGFloat, columns: Int, addButtonOnNewRow: Bool) {
        if model.style != style { model.style = style }
        if model.cardSize != cardSize { model.cardSize = cardSize }
        if abs(model.cardBodyHeight - cardBodyHeight) > 0.5 { model.cardBodyHeight = cardBodyHeight }
        if model.columns != columns { model.columns = columns }
        if model.addButtonOnNewRow != addButtonOnNewRow { model.addButtonOnNewRow = addButtonOnNewRow }
    }
}
