import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class StickyCardItemModel: ObservableObject, Identifiable {
    let id: UUID
    @Published private(set) var note: StickyNote
    @Published private(set) var derivedTitle: String
    @Published private(set) var todoProgress: StickyTodoProgress?
    @Published var focusToken: UUID?

    init(note: StickyNote) {
        self.id = note.id
        self.note = note
        self.derivedTitle = note.derivedTitle
        self.todoProgress = note.todoProgress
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

@MainActor final class StickiesSceneModel: ObservableObject {
    @Published private(set) var orderedCards: [StickyCardItemModel] = []
    @Published var style: TaskbarStyle
    @Published var cardSize: StickyCardSize
    @Published var cardBodyHeight: CGFloat
    @Published var columns: Int
    @Published var addButtonOnNewRow: Bool
    @Published var needsVerticalScroll: Bool
    @Published var isLockedOpen: Bool
    @Published var loadError: String?
    @Published var saveError: String?
    @Published var undoState: (note: StickyNote, index: Int)?
    @Published var isSearchActive = false
    @Published var searchQuery = ""
    @Published var searchFocusToken = UUID()
    @Published var activeSearchEditNoteID: UUID?

    private(set) var cardModelsByID: [UUID: StickyCardItemModel] = [:]
    private(set) var focusRequestRevision: UInt64 = 0

    var onContentChanged: ((UUID, String) -> Void)?
    var onColorChanged: ((UUID, StickyColor) -> Void)?
    var onDeleteNote: ((UUID) -> Void)?
    var onUndoDelete: (() -> Void)?
    var onReorderNote: ((UUID, Int) -> Void)?
    var onCreateNew: (() -> Void)?
    var onRequestEditFocus: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onFocusConsumed: ((UUID, UUID) -> Void)?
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

    var visibleCards: [StickyCardItemModel] {
        guard isFiltering else { return orderedCards }
        return orderedCards.filter { $0.id == activeSearchEditNoteID || $0.note.matchesSearch(searchQuery) }
    }

    var focusedNoteID: UUID? {
        orderedCards.first(where: { $0.focusToken != nil })?.id
    }

    init(notes: [StickyNote], style: TaskbarStyle, cardSize: StickyCardSize,
         cardBodyHeight: CGFloat, columns: Int, addButtonOnNewRow: Bool,
         needsVerticalScroll: Bool, isLockedOpen: Bool, loadError: String?, saveError: String?) {
        self.style = style
        self.cardSize = cardSize
        self.cardBodyHeight = cardBodyHeight
        self.columns = max(1, columns)
        self.addButtonOnNewRow = addButtonOnNewRow
        self.needsVerticalScroll = needsVerticalScroll
        self.isLockedOpen = isLockedOpen
        self.loadError = loadError
        self.saveError = saveError
        setNotes(notes)
    }

    func setNotes(_ notes: [StickyNote]) {
        var seen = Set<UUID>()
        var nextCards: [StickyCardItemModel] = []
        nextCards.reserveCapacity(notes.count)
        for note in notes {
            seen.insert(note.id)
            if let existing = cardModelsByID[note.id] {
                existing.update(note: note)
                nextCards.append(existing)
            } else {
                let created = StickyCardItemModel(note: note)
                cardModelsByID[note.id] = created
                nextCards.append(created)
            }
        }
        for staleID in Array(cardModelsByID.keys) where !seen.contains(staleID) {
            cardModelsByID.removeValue(forKey: staleID)
        }
        if orderedCards.map(\.id) != nextCards.map(\.id) {
            orderedCards = nextCards
        }
    }

    func updateSingleNote(_ note: StickyNote) {
        guard let card = cardModelsByID[note.id] else { return }
        let wasMatched = isFiltering && (card.id == activeSearchEditNoteID || card.note.matchesSearch(searchQuery))
        card.update(note: note)
        let isMatched = isFiltering && (card.id == activeSearchEditNoteID || note.matchesSearch(searchQuery))
        if wasMatched != isMatched {
            objectWillChange.send()
        }
    }

    func bumpFocusRequestRevision() {
        focusRequestRevision &+= 1
    }

    func requestFocus(noteID: UUID?) {
        for card in orderedCards where card.focusToken != nil && card.id != noteID {
            card.focusToken = nil
        }
        if let noteID {
            focusRequestRevision &+= 1
            cardModelsByID[noteID]?.focusToken = UUID()
        }
    }

    func consumeFocus(noteID: UUID, token: UUID) {
        if cardModelsByID[noteID]?.focusToken == token {
            cardModelsByID[noteID]?.focusToken = nil
        }
    }
}

/// Shared title capsule for both strip cards and torn-off floating sticky windows.
@MainActor struct StickyNoteHeaderBar: View {
    let note: StickyNote
    let derivedTitle: String
    let todoProgress: StickyTodoProgress?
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

            HStack(spacing: 5) {
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: palette.ink).opacity(0.68))
                }

                Text(derivedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: palette.ink))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: isPinned || todoProgress != nil ? .leading : .center)

                if let progress = todoProgress {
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
            .opacity(hovered ? 0 : 1)
            .allowsHitTesting(!hovered)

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
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
        }
        .frame(height: StickyStripLayout.titleBarHeight)
        .contentShape(capsuleShape)
    }
}

@MainActor private struct StickyCardView: View {
    @ObservedObject var item: StickyCardItemModel
    let style: TaskbarStyle
    let cardSize: StickyCardSize
    let bodyHeight: CGFloat
    let isLockedOpen: Bool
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
    let onReorderStep: (CGSize, inout CGSize) -> Void

    @State private var titleHovered = false
    @State private var isDragging = false
    @State private var dragOffset: CGSize = .zero
    @State private var dragBaseOffset: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = StickyColorPalette.palette(for: item.note.color, dark: style.dark)
        let editorHeight = max(120, bodyHeight)

        VStack(alignment: .leading, spacing: StickyStripLayout.titleSpacing) {
            titleBar
            editorBody(palette: palette, height: editorHeight)
        }
        .frame(width: cardSize.cardWidth)
        .offset(isDragging ? dragOffset : .zero)
        .zIndex(isDragging ? 10 : 0)
        .scaleEffect(isDragging ? 1.015 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.85), value: isDragging)
    }

    private var titleBar: some View {
        StickyNoteHeaderBar(
            note: item.note,
            derivedTitle: item.derivedTitle,
            todoProgress: item.todoProgress,
            dark: style.dark,
            defaultFontSize: cardSize.fontSize,
            hovered: titleHovered,
            isFloatingWindow: false,
            onColorChanged: { color in
                onRequestEditFocus()
                onColorChanged(color)
            },
            onToggleFloating: {
                if item.note.floatingFrame != nil {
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
                    if !isDragging {
                        isDragging = true
                        dragBaseOffset = .zero
                        onRequestEditFocus()
                    }
                    var base = dragBaseOffset
                    onReorderStep(value.translation, &base)
                    dragBaseOffset = base
                    dragOffset = CGSize(
                        width: value.translation.width - base.width,
                        height: value.translation.height - base.height
                    )
                }
                .onEnded { _ in
                    isDragging = false
                    dragOffset = .zero
                    dragBaseOffset = .zero
                }
        )
    }

    private func editorBody(palette: StickyColorPalette, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fontSize = item.note.resolvedFontSize(defaultSize: cardSize.fontSize)
        return StickyEditorRepresentable(
            noteID: item.note.id,
            content: item.note.content,
            color: item.note.color,
            dark: style.dark,
            fontSize: fontSize,
            isLockedOpen: isLockedOpen,
            focusToken: item.focusToken,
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
        if newWindow == nil && pointerInside {
            pointerInside = false
            NSCursor.arrow.set()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        onRequestEditFocus?()
        super.mouseDown(with: event)
        NSCursor.iBeam.set()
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
    @State private var emptyHovered = false
    @State private var addHovered = false
    @State private var resizeHovered = false
    @State private var resizeStartMouseY: CGFloat?
    @State private var resizeStartHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = PreviewChrome.shadowInset
        let cardsEmpty = model.orderedCards.isEmpty
        ZStack {
            PreviewPlate(style: model.style, radius: CGFloat(PreviewLayout.plateCornerRadius), brightenedLightSurface: false)
                .shadow(color: .black.opacity(model.style.dark ? 0.24 : 0.16), radius: 12, y: 3)
                .padding(inset)

            VStack(spacing: 0) {
                if !cardsEmpty {
                    topBar
                }

                if model.isSearchActive && !cardsEmpty {
                    searchBar
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                }

                if let bannerError = model.loadError ?? model.saveError {
                    corruptBanner(message: bannerError)
                        .padding(.bottom, 6)
                }

                if cardsEmpty {
                    emptyState
                } else if model.isFiltering && model.visibleCards.isEmpty {
                    noMatchesState
                } else {
                    notesGrid
                }
            }
            .padding(.horizontal, inset + StickyStripLayout.chromeInset)
            .padding(.bottom, inset + StickyStripLayout.chromeInset)
            .padding(.top, inset + (cardsEmpty ? StickyStripLayout.chromeInset : 6))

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
        let visibleCards = model.visibleCards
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
                Text("\(visibleCards.count)/\(model.orderedCards.count)")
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
            if inside {
                NSCursor.resizeUpDown.set()
            } else if resizeStartMouseY == nil {
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            if resizeHovered {
                resizeHovered = false
                NSCursor.arrow.set()
            }
        }
        .onTapGesture(count: 2) {
            model.onRequestEditFocus?()
            model.onResetCardHeight?()
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouseY = NSEvent.mouseLocation.y
                    if resizeStartMouseY == nil {
                        model.onRequestEditFocus?()
                        resizeStartMouseY = mouseY
                        resizeStartHeight = model.cardBodyHeight
                    }
                    guard let startY = resizeStartMouseY, let startHeight = resizeStartHeight else { return }
                    let proposed = ((startHeight + (mouseY - startY)) / 2).rounded() * 2
                    model.onResizeHeightChanged?(proposed)
                }
                .onEnded { _ in
                    let mouseY = NSEvent.mouseLocation.y
                    if let startY = resizeStartMouseY, let startHeight = resizeStartHeight {
                        model.onResizeHeightEnded?(startHeight + (mouseY - startY))
                    }
                    resizeStartMouseY = nil
                    resizeStartHeight = nil
                    if !resizeHovered {
                        NSCursor.arrow.set()
                    }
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
        let visibleCards = model.visibleCards
        let showAddButton = !model.isFiltering
        let cols = max(1, model.columns)
        let stepWidth = model.cardSize.cardWidth + StickyStripLayout.cardSpacing
        let stepHeight = StickyStripLayout.titleBarHeight + StickyStripLayout.titleSpacing + max(120, model.cardBodyHeight) + StickyStripLayout.rowSpacing

        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                StickyGridLayout(
                    columns: cols,
                    cardWidth: model.cardSize.cardWidth,
                    cardBodyHeight: model.cardBodyHeight,
                    cardSpacing: StickyStripLayout.cardSpacing,
                    rowSpacing: StickyStripLayout.rowSpacing,
                    addButtonOnNewRow: model.addButtonOnNewRow,
                    hasTrailingAddButton: showAddButton
                ) {
                    ForEach(visibleCards) { item in
                        let noteID = item.id
                        StickyCardView(
                            item: item,
                            style: model.style,
                            cardSize: model.cardSize,
                            bodyHeight: model.cardBodyHeight,
                            isLockedOpen: model.isLockedOpen,
                            canReorder: !model.isFiltering && model.orderedCards.count > 1,
                            onContentChanged: { text in model.onContentChanged?(noteID, text) },
                            onColorChanged: { color in model.onColorChanged?(noteID, color) },
                            onDelete: { model.onDeleteNote?(noteID) },
                            onAdjustFontSize: { delta in model.onAdjustFontSize?(noteID, delta) },
                            onResetFontSize: { model.onResetFontSize?(noteID) },
                            onToggleFloating: { model.onToggleFloating?(noteID) },
                            onRequestEditFocus: { model.onRequestEditFocus?() },
                            onCreateNew: { model.onCreateNew?() },
                            onOpenSearch: { model.onOpenSearch?() },
                            onEditingChanged: { editing in
                                if editing {
                                    model.activeSearchEditNoteID = noteID
                                } else if model.activeSearchEditNoteID == noteID {
                                    model.activeSearchEditNoteID = nil
                                }
                            },
                            onDismiss: { model.onDismiss?() },
                            onFocusConsumed: { token in model.onFocusConsumed?(noteID, token) },
                            onReorderStep: { translation, dragBase in
                                handleDragStep(noteID: noteID, translation: translation, dragBase: &dragBase,
                                               cols: cols, stepWidth: stepWidth, stepHeight: stepHeight)
                            }
                        )
                        .id(noteID)
                    }

                    if showAddButton {
                        addStickyButton
                            .id("stickies-add-trailing")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(name: "stickies-grid")
            }
            .scrollDisabled(!model.needsVerticalScroll && !model.isFiltering)
            .scrollIndicators(.automatic)
            .onChange(of: model.focusedNoteID) { _, targetID in
                guard let targetID else { return }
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

    private func handleDragStep(noteID: UUID, translation: CGSize, dragBase: inout CGSize,
                                cols: Int, stepWidth: CGFloat, stepHeight: CGFloat) {
        let deltaX = translation.width - dragBase.width
        let deltaY = translation.height - dragBase.height
        guard let currentIndex = model.orderedCards.firstIndex(where: { $0.id == noteID }) else { return }

        let currentRow = currentIndex / cols
        let currentCol = currentIndex % cols
        let colStep = deltaX > stepWidth * 0.52 ? 1 : (deltaX < -stepWidth * 0.52 ? -1 : 0)
        let rowStep = deltaY > stepHeight * 0.52 ? 1 : (deltaY < -stepHeight * 0.52 ? -1 : 0)
        guard colStep != 0 || rowStep != 0 else { return }

        let count = model.orderedCards.count
        let maxRow = max(0, (count - 1) / cols)
        let nextRow = min(maxRow, max(0, currentRow + rowStep))
        let colsInNextRow = (nextRow == maxRow && count % cols != 0) ? (count % cols) : cols
        let nextCol = min(max(0, colsInNextRow - 1), max(0, currentCol + colStep))
        let targetIndex = nextRow * cols + nextCol
        guard targetIndex != currentIndex else { return }

        dragBase.width += CGFloat(nextCol - currentCol) * stepWidth
        dragBase.height += CGFloat(nextRow - currentRow) * stepHeight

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
    let cardBodyHeight: CGFloat
    let cardSpacing: CGFloat
    let rowSpacing: CGFloat
    let addButtonOnNewRow: Bool
    let hasTrailingAddButton: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let positions = computePositions(count: subviews.count)
        let maxX = positions.map(\.maxX).max() ?? 0
        let maxY = positions.map(\.maxY).max() ?? 0
        return CGSize(width: max(proposal.width ?? 0, maxX), height: maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = computePositions(count: subviews.count)
        for (subview, rect) in zip(subviews, positions) {
            subview.place(
                at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                proposal: ProposedViewSize(rect.size)
            )
        }
    }

    private func computePositions(count subviewCount: Int) -> [CGRect] {
        guard subviewCount > 0 else { return [] }
        let noteCount = hasTrailingAddButton ? max(0, subviewCount - 1) : subviewCount
        let cols = max(1, columns)
        let cardHeight = StickyStripLayout.titleBarHeight + StickyStripLayout.titleSpacing + max(120, cardBodyHeight)

        var rects: [CGRect] = []
        rects.reserveCapacity(subviewCount)

        for idx in 0..<noteCount {
            let row = idx / cols
            let col = idx % cols
            let x = CGFloat(col) * (cardWidth + cardSpacing)
            let y = CGFloat(row) * (cardHeight + rowSpacing)
            rects.append(CGRect(x: x, y: y, width: cardWidth, height: cardHeight))
        }

        if hasTrailingAddButton && subviewCount > noteCount {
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
            let y = CGFloat(addRow) * (cardHeight + rowSpacing)
            rects.append(CGRect(x: x, y: y, width: StickyStripLayout.addButtonWidth, height: cardHeight))
        }
        return rects
    }
}

/// Host SwiftUI strip inside an AppKit container for WindowServer hit testing.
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
                    cardBodyHeight: CGFloat, columns: Int,
                    addButtonOnNewRow: Bool, needsVerticalScroll: Bool) {
        if model.style != style { model.style = style }
        if model.cardSize != cardSize { model.cardSize = cardSize }
        if abs(model.cardBodyHeight - cardBodyHeight) > 0.5 { model.cardBodyHeight = cardBodyHeight }
        if model.columns != columns { model.columns = columns }
        if model.addButtonOnNewRow != addButtonOnNewRow { model.addButtonOnNewRow = addButtonOnNewRow }
        if model.needsVerticalScroll != needsVerticalScroll { model.needsVerticalScroll = needsVerticalScroll }
    }
}
