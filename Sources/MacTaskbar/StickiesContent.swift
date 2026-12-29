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
    @Published private(set) var outerScrollerVisible = false
    @Published private(set) var interactionResetToken = UUID()

    private(set) var cardModelsByID: [UUID: StickyCardItemModel] = [:]
    private(set) var focusRequestRevision: UInt64 = 0
    private var outerScrollerHideWork: DispatchWorkItem?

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

    func applyLayout(_ layout: StickyStripLayout) {
        if abs(cardBodyHeight - layout.cardBodyHeight) > 0.5 { cardBodyHeight = layout.cardBodyHeight }
        if columns != layout.columns { columns = layout.columns }
        if addButtonOnNewRow != layout.addButtonOnNewRow { addButtonOnNewRow = layout.addButtonOnNewRow }
        if needsVerticalScroll != layout.needsVerticalScroll { needsVerticalScroll = layout.needsVerticalScroll }
    }

    func consumeFocus(noteID: UUID, token: UUID) {
        if cardModelsByID[noteID]?.focusToken == token {
            cardModelsByID[noteID]?.focusToken = nil
        }
    }

    func revealOuterScroller() {
        guard needsVerticalScroll || isFiltering else { return }
        if !outerScrollerVisible {
            outerScrollerVisible = true
        }
        outerScrollerHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.outerScrollerHideWork = nil
            if self?.outerScrollerVisible == true {
                self?.outerScrollerVisible = false
            }
        }
        outerScrollerHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func resetTransientPresentationState() {
        outerScrollerHideWork?.cancel()
        outerScrollerHideWork = nil
        if outerScrollerVisible {
            outerScrollerVisible = false
        }
        interactionResetToken = UUID()
    }
}

struct StickyGridGeometry {
    let columns: Int
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    var stepWidth: CGFloat { cardWidth + StickyStripLayout.cardSpacing }
    var stepHeight: CGFloat { cardHeight + StickyStripLayout.rowSpacing }

    func slotOrigin(index: Int) -> CGPoint {
        CGPoint(x: CGFloat(index % columns) * stepWidth, y: CGFloat(index / columns) * stepHeight)
    }

    func addButtonOrigin(noteCount: Int, newRow: Bool) -> CGPoint {
        guard noteCount > 0 else { return .zero }
        let last = slotOrigin(index: noteCount - 1)
        return newRow ? CGPoint(x: 0, y: last.y + stepHeight) : CGPoint(x: last.x + stepWidth, y: last.y)
    }

    static func visualSlot(for subviewIndex: Int, sourceIndex: Int, targetIndex: Int, isSettling: Bool = false) -> Int {
        if isSettling {
            return subviewIndex == targetIndex ? sourceIndex : subviewIndex
        }
        if subviewIndex == sourceIndex {
            return sourceIndex
        }
        if sourceIndex < targetIndex && subviewIndex > sourceIndex && subviewIndex <= targetIndex {
            return subviewIndex - 1
        }
        if sourceIndex > targetIndex && subviewIndex >= targetIndex && subviewIndex < sourceIndex {
            return subviewIndex + 1
        }
        return subviewIndex
    }

    func updatedTargetIndex(currentTarget: Int, sourceIndex: Int, translation: CGSize, noteCount: Int) -> Int {
        guard noteCount > 1 else { return 0 }
        let hysteresisFraction: CGFloat = 0.56
        let cols = columns
        let maxRow = max(0, (noteCount - 1) / cols)
        let srcOrigin = slotOrigin(index: sourceIndex)
        let dragCenter = CGPoint(
            x: srcOrigin.x + cardWidth * 0.5 + translation.width,
            y: srcOrigin.y + cardHeight * 0.5 + translation.height
        )
        var target = min(max(0, currentTarget), noteCount - 1)

        for _ in 0..<noteCount {
            let row = target / cols
            let col = target % cols
            let targetOrigin = slotOrigin(index: target)
            let dx = dragCenter.x - (targetOrigin.x + cardWidth * 0.5)
            let dy = dragCenter.y - (targetOrigin.y + cardHeight * 0.5)

            var nextRow = row
            if dy > stepHeight * hysteresisFraction && row < maxRow {
                nextRow += 1
            } else if dy < -stepHeight * hysteresisFraction && row > 0 {
                nextRow -= 1
            }

            let colsInNextRow = (nextRow == maxRow && noteCount % cols != 0) ? (noteCount % cols) : cols
            var nextCol = min(max(0, colsInNextRow - 1), col)
            if dx > stepWidth * hysteresisFraction && nextCol < colsInNextRow - 1 {
                nextCol += 1
            } else if dx < -stepWidth * hysteresisFraction && nextCol > 0 {
                nextCol -= 1
            }

            let candidate = min(noteCount - 1, nextRow * cols + nextCol)
            if candidate == target {
                break
            }
            target = candidate
        }
        return target
    }
}

private struct CardReorderSession: Equatable {
    let noteID: UUID
    let sourceIndex: Int
    var targetIndex: Int
    var isSettling: Bool
    let token: UUID
}

private struct CardReorderDropPlan {
    let settleOffset: CGSize
    let token: UUID
    let stillHoveringHeader: Bool
    let immediate: Bool
}

private struct OuterGridScrollMinYKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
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
        let radius = isFloatingWindow ? StickyStripLayout.cardCornerRadius : StickyStripLayout.titleBarHeight / 2
        let titleShape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let currentFontSize = note.resolvedFontSize(defaultSize: defaultFontSize)
        let canShrink = Double(currentFontSize) > StickyNote.fontSizeRange.lowerBound + 0.05
        let canGrow = Double(currentFontSize) < StickyNote.fontSizeRange.upperBound - 0.05
        let isPinned = note.floatingFrame != nil
        let trashRed = dark ? Color(nsColor: .systemRed) : Color(red: 0.82, green: 0.14, blue: 0.16)

        ZStack {
            titleShape
                .fill(Color(nsColor: palette.titleCapsule))
                .overlay {
                    titleShape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.5)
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
                        .help(isPinned ? L10n.tr("Unpin Floating Window") : L10n.tr("Float Above Windows"))
                        .accessibilityLabel(isPinned ? L10n.tr("Unpin Sticky") : L10n.tr("Float Sticky Window"))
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
                    .help(L10n.tr("Smaller Text (Command--)"))
                    .accessibilityLabel(L10n.tr("Smaller Text"))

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
                    .help(L10n.tr("Larger Text (Command-+)"))
                    .accessibilityLabel(L10n.tr("Larger Text"))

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
                        .help(L10n.tr("Unpin (Command-W)"))
                        .accessibilityLabel(L10n.tr("Unpin Sticky"))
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
                        .help(L10n.tr("Delete Sticky"))
                        .accessibilityLabel(L10n.tr("Delete Sticky"))
                        .accessibilityIdentifier("sticky-delete-\(note.id.uuidString)")
                    }
                }
            }
            .padding(.horizontal, 8)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
        }
        .frame(height: StickyStripLayout.titleBarHeight)
        .contentShape(titleShape)
    }
}

@MainActor private struct StickyCardView: View {
    @ObservedObject var item: StickyCardItemModel
    let style: TaskbarStyle
    let cardSize: StickyCardSize
    let bodyHeight: CGFloat
    let isLockedOpen: Bool
    let canReorder: Bool
    let isAnyCardReordering: Bool
    let isReorderingThisCard: Bool
    // Observe only the individual card. The scene routes actions for its stable ID.
    let scene: StickiesSceneModel
    let onReorderChanged: (CGSize) -> Void
    let onReorderEnded: (CGSize, CGPoint) -> CardReorderDropPlan
    let onReorderSettleCompleted: (UUID) -> Void

    @State private var rawTitleHovered = false
    @State private var displayedTitleHovered = false
    @State private var isLifted = false
    @State private var dragOffset: CGSize = .zero
    @State private var activeSettleToken: UUID?
    @State private var postSettleHoverOverride: Bool?
    @State private var hoverChangedDuringSettle = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = StickyColorPalette.palette(for: item.note.color, dark: style.dark)
        let editorHeight = max(120, bodyHeight)

        VStack(alignment: .leading, spacing: StickyStripLayout.titleSpacing) {
            titleBar
            editorBody(palette: palette, height: editorHeight)
                .allowsHitTesting(!isAnyCardReordering)
        }
        .frame(width: cardSize.cardWidth)
        .shadow(
            color: .black.opacity(isLifted ? (style.dark ? 0.32 : 0.16) : 0),
            radius: 14,
            x: 0,
            y: 6
        )
        .offset(dragOffset)
        .zIndex(isReorderingThisCard ? 10 : 0)
        .onChange(of: isAnyCardReordering) { _, reordering in
            guard !reordering else { return }
            let overrideHover = hoverChangedDuringSettle ? nil : postSettleHoverOverride
            postSettleHoverOverride = nil
            hoverChangedDuringSettle = false
            if let overrideHover {
                rawTitleHovered = overrideHover
                setDisplayedHover(overrideHover)
            } else {
                setDisplayedHover(rawTitleHovered)
            }
        }
        .onChange(of: isReorderingThisCard) { _, active in
            if !active && (dragOffset != .zero || isLifted || activeSettleToken != nil) {
                activeSettleToken = nil
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    dragOffset = .zero
                    isLifted = false
                }
            }
        }
    }

    private func setDisplayedHover(_ next: Bool) {
        guard displayedTitleHovered != next else { return }
        if reduceMotion {
            displayedTitleHovered = next
        } else {
            withAnimation(.easeOut(duration: 0.14)) {
                displayedTitleHovered = next
            }
        }
    }

    private var titleBar: some View {
        StickyNoteHeaderBar(
            note: item.note,
            derivedTitle: item.derivedTitle,
            todoProgress: item.todoProgress,
            dark: style.dark,
            defaultFontSize: cardSize.fontSize,
            hovered: displayedTitleHovered,
            isFloatingWindow: false,
            onColorChanged: { color in
                scene.onRequestEditFocus?()
                scene.onColorChanged?(item.id, color)
            },
            onToggleFloating: {
                if item.note.floatingFrame != nil {
                    scene.onRequestEditFocus?()
                }
                scene.onToggleFloating?(item.id)
            },
            onAdjustFontSize: { delta in
                scene.onRequestEditFocus?()
                scene.onAdjustFontSize?(item.id, delta)
            },
            onDelete: { scene.onDeleteNote?(item.id) }
        )
        .onHover { inside in
            rawTitleHovered = inside
            if isAnyCardReordering {
                hoverChangedDuringSettle = true
                return
            }
            setDisplayedHover(inside)
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("stickies-grid"))
                .onChanged { value in
                    guard canReorder else { return }
                    if activeSettleToken != nil || !isLifted {
                        activeSettleToken = nil
                        postSettleHoverOverride = nil
                        hoverChangedDuringSettle = false
                        scene.onRequestEditFocus?()
                        if reduceMotion {
                            isLifted = true
                        } else {
                            withAnimation(.easeOut(duration: 0.14)) {
                                isLifted = true
                            }
                        }
                    }
                    dragOffset = value.translation
                    onReorderChanged(value.translation)
                }
                .onEnded { value in
                    guard canReorder else { return }
                    let plan = onReorderEnded(value.translation, value.location)
                    if plan.immediate {
                        activeSettleToken = nil
                        postSettleHoverOverride = nil
                        hoverChangedDuringSettle = false
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            dragOffset = .zero
                            isLifted = false
                        }
                        rawTitleHovered = plan.stillHoveringHeader
                        setDisplayedHover(plan.stillHoveringHeader)
                        return
                    }
                    activeSettleToken = plan.token
                    hoverChangedDuringSettle = false
                    postSettleHoverOverride = plan.stillHoveringHeader
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88), completionCriteria: .removed) {
                        dragOffset = plan.settleOffset
                        isLifted = false
                    } completion: {
                        guard activeSettleToken == plan.token else { return }
                        activeSettleToken = nil
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            dragOffset = .zero
                            onReorderSettleCompleted(plan.token)
                        }
                    }
                }
        )
    }

    private func editorBody(palette: StickyColorPalette, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius, style: .continuous)
        let fontSize = item.note.resolvedFontSize(defaultSize: cardSize.fontSize)
        let noteID = item.id
        return StickyEditorRepresentable(
            noteID: item.note.id,
            content: item.note.content,
            color: item.note.color,
            dark: style.dark,
            fontSize: fontSize,
            isLockedOpen: isLockedOpen,
            focusToken: item.focusToken,
            onContentChanged: { scene.onContentChanged?(noteID, $0) },
            onRequestEditFocus: { scene.onRequestEditFocus?() },
            onCreateNew: { scene.onCreateNew?() },
            onDismiss: { scene.onDismiss?() },
            onAdjustFontSize: { scene.onAdjustFontSize?(noteID, $0) },
            onResetFontSize: { scene.onResetFontSize?(noteID) },
            onOpenSearch: { scene.onOpenSearch?() },
            onEditingChanged: { editing in
                if editing { scene.activeSearchEditNoteID = noteID }
                else if scene.activeSearchEditNoteID == noteID { scene.activeSearchEditNoteID = nil }
            },
            onOuterVerticalScroll: { scene.revealOuterScroller() },
            onFocusConsumed: { scene.onFocusConsumed?(noteID, $0) }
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

@MainActor private final class StickySearchPillButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor private final class StickySearchPillControl: NSView, NSTextFieldDelegate {
    private static let collapsedSize: CGFloat = StickyStripLayout.topBarHeight

    private let pillLayer = CALayer()
    private let clipMask = CALayer()
    private let toggleButton = StickySearchPillButton()
    private let contentContainer = NSView()
    private let searchField = StickySearchNSTextField()
    private let countLabel = NSTextField(labelWithString: "")
    private let clearButton = StickySearchPillButton()

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isExpanded = false
    private var style = TaskbarStyle()
    private var reduceTransparency = false
    private var increasedContrast = false
    private var currentExpandedWidth: CGFloat = 236
    private var currentQuery = ""
    private var currentMatchCount = 0
    private var currentTotalCount = 0
    private var currentIsFiltering = false
    private var lastFocusToken: UUID?
    private var lastResetToken: UUID?
    private var hasAppliedInitialState = false
    private var collapseWork: DispatchWorkItem?

    var onOpenSearch: (() -> Void)?
    var onCloseSearch: (() -> Void)?
    var onRequestEditFocus: (() -> Void)?
    var onQueryChanged: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
        setAccessibilityElement(false)

        pillLayer.cornerCurve = .continuous
        pillLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        pillLayer.position = CGPoint(x: 0, y: Self.collapsedSize / 2)
        pillLayer.bounds = CGRect(x: 0, y: 0, width: Self.collapsedSize, height: Self.collapsedSize)
        layer?.addSublayer(pillLayer)

        clipMask.backgroundColor = NSColor.black.cgColor
        clipMask.anchorPoint = CGPoint(x: 0, y: 0.5)
        clipMask.position = CGPoint(x: 0, y: Self.collapsedSize / 2)
        clipMask.bounds = CGRect(x: 0, y: 0, width: 0, height: Self.collapsedSize)

        let searchSymbol = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: L10n.tr("Filter Stickies"))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium))
        toggleButton.image = searchSymbol
        toggleButton.imagePosition = .imageOnly
        toggleButton.isBordered = false
        toggleButton.bezelStyle = .regularSquare
        toggleButton.focusRingType = .none
        toggleButton.target = self
        toggleButton.action = #selector(handleToggleClick)
        toggleButton.toolTip = L10n.tr("Filter Stickies (⌘F)")
        toggleButton.setAccessibilityLabel(L10n.tr("Filter Stickies"))
        toggleButton.setAccessibilityIdentifier("stickies-search-toggle")
        toggleButton.frame = CGRect(x: 0, y: 0, width: Self.collapsedSize, height: Self.collapsedSize)
        addSubview(toggleButton)

        contentContainer.wantsLayer = true
        contentContainer.clipsToBounds = false
        contentContainer.layer?.mask = clipMask

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 12.5)
        searchField.placeholderString = L10n.tr("Filter stickies…")
        searchField.lineBreakMode = .byTruncatingTail
        searchField.delegate = self
        searchField.setAccessibilityIdentifier("stickies-search-input")
        searchField.onRequestEditFocus = { [weak self] in self?.onRequestEditFocus?() }
        contentContainer.addSubview(searchField)

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        countLabel.isBezeled = false
        countLabel.drawsBackground = false
        countLabel.isEditable = false
        countLabel.isSelectable = false
        countLabel.isHidden = true
        contentContainer.addSubview(countLabel)

        let clearSymbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L10n.tr("Close Filter"))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        clearButton.image = clearSymbol
        clearButton.imagePosition = .imageOnly
        clearButton.isBordered = false
        clearButton.bezelStyle = .regularSquare
        clearButton.focusRingType = .none
        clearButton.target = self
        clearButton.action = #selector(handleClearClick)
        clearButton.setAccessibilityIdentifier("stickies-search-clear")
        contentContainer.addSubview(clearButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let activeRect = isExpanded ? bounds : CGRect(x: 0, y: 0, width: Self.collapsedSize, height: Self.collapsedSize)
        guard activeRect.contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let rect = CGRect(x: 0, y: 0, width: Self.collapsedSize, height: Self.collapsedSize)
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isExpanded {
            addCursorRect(toggleButton.frame, cursor: .arrow)
            if !clearButton.isHidden {
                let clearFrame = contentContainer.convert(clearButton.frame, to: self)
                addCursorRect(clearFrame, cursor: .arrow)
            }
        } else {
            addCursorRect(CGRect(x: 0, y: 0, width: Self.collapsedSize, height: Self.collapsedSize), cursor: .arrow)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isExpanded else { return }
        if !isHovered {
            isHovered = true
            applySurfaceColors()
        }
        NSCursor.arrow.set()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if isHovered {
            isHovered = false
            applySurfaceColors()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isHovered {
            isHovered = false
            applySurfaceColors()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySurfaceColors()
    }

    func update(
        expanded: Bool,
        expandedWidth: CGFloat,
        query: String,
        focusToken: UUID,
        resetToken: UUID,
        style: TaskbarStyle,
        reduceTransparency: Bool,
        increasedContrast: Bool,
        isFiltering: Bool,
        matchCount: Int,
        totalCount: Int
    ) {
        let clampedExpandedW = max(Self.collapsedSize + 40, expandedWidth.rounded())
        let resetChanged = lastResetToken != nil && lastResetToken != resetToken
        lastResetToken = resetToken

        let wasExpanded = isExpanded
        let widthChanged = abs(currentExpandedWidth - clampedExpandedW) > 0.5
        isExpanded = expanded
        currentExpandedWidth = clampedExpandedW
        currentQuery = query
        currentIsFiltering = isFiltering
        currentMatchCount = matchCount
        currentTotalCount = totalCount
        self.style = style
        self.reduceTransparency = reduceTransparency
        self.increasedContrast = increasedContrast

        if (searchField.currentEditor() as? NSTextView)?.hasMarkedText() != true && searchField.stringValue != query {
            searchField.stringValue = query
        }
        let clearTitle = query.isEmpty ? L10n.tr("Close Filter") : L10n.tr("Clear Filter")
        clearButton.toolTip = clearTitle
        clearButton.setAccessibilityLabel(clearTitle)

        if isFiltering {
            countLabel.stringValue = "\(matchCount)/\(totalCount)"
            countLabel.isHidden = false
        } else {
            countLabel.isHidden = true
        }

        layoutExpandedContent()
        defer { applySurfaceColors() }

        if !hasAppliedInitialState || resetChanged {
            hasAppliedInitialState = true
            lastFocusToken = focusToken
            applyImmediatePose(expanded: expanded)
            if expanded {
                focusSearchFieldAsync()
            }
            window?.invalidateCursorRects(for: self)
            return
        }

        if expanded != wasExpanded {
            let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if animate {
                animateExpansion(to: expanded)
            } else {
                applyImmediatePose(expanded: expanded)
            }
            window?.invalidateCursorRects(for: self)
        } else if expanded && widthChanged {
            let contentW = max(0, currentExpandedWidth - Self.collapsedSize)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.removeAnimation(forKey: "stickies-search-width")
            clipMask.removeAnimation(forKey: "stickies-search-mask-width")
            pillLayer.bounds = CGRect(x: 0, y: 0, width: currentExpandedWidth, height: Self.collapsedSize)
            clipMask.bounds = CGRect(x: 0, y: 0, width: contentW, height: Self.collapsedSize)
            CATransaction.commit()
            window?.invalidateCursorRects(for: self)
        }

        if expanded && lastFocusToken != focusToken {
            lastFocusToken = focusToken
            focusSearchFieldAsync()
        } else if !expanded {
            lastFocusToken = focusToken
        }
    }

    private func focusSearchFieldAsync() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isExpanded, let window = self.searchField.window else { return }
            self.onRequestEditFocus?()
            window.makeFirstResponder(self.searchField)
        }
    }

    private func layoutExpandedContent() {
        let contentW = max(0, currentExpandedWidth - Self.collapsedSize)
        contentContainer.frame = CGRect(x: Self.collapsedSize, y: 0, width: contentW, height: Self.collapsedSize)

        let clearSize: CGFloat = 20
        let clearX = max(2, contentW - 4 - clearSize)
        clearButton.frame = CGRect(x: clearX, y: (Self.collapsedSize - clearSize) / 2, width: clearSize, height: clearSize)

        var rightEdge = clearX - 4
        if !countLabel.isHidden {
            let labelSize = countLabel.intrinsicContentSize
            let labelW = ceil(labelSize.width)
            let labelH = ceil(labelSize.height)
            let labelX = max(4, rightEdge - labelW)
            countLabel.frame = CGRect(x: labelX, y: (Self.collapsedSize - labelH) / 2, width: labelW, height: labelH)
            rightEdge = labelX - 6
        }
        let fieldX: CGFloat = 2
        let fieldW = max(0, rightEdge - fieldX)
        searchField.frame = CGRect(x: fieldX, y: (Self.collapsedSize - 18) / 2, width: fieldW, height: 18)
    }

    private func applySurfaceColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if style.usesLiquidGlass {
            let dark = style.dark
            pillLayer.isHidden = true
            pillLayer.borderWidth = 0
            pillLayer.backgroundColor = nil
            pillLayer.borderColor = nil
            toggleButton.contentTintColor = isExpanded
                ? .controlAccentColor
                : (dark ? .white : .labelColor)
            searchField.textColor = dark ? .white : .labelColor
        } else {
            let visible = isHovered || contentContainer.superview === self
            let fill = reduceTransparency ? NSColor.textBackgroundColor : NSColor.labelColor.withAlphaComponent(0.075)
            pillLayer.isHidden = false
            pillLayer.cornerRadius = Self.collapsedSize / 2
            pillLayer.borderWidth = visible ? (increasedContrast ? 1 : reduceTransparency ? 0.5 : 0) : 0
            effectiveAppearance.performAsCurrentDrawingAppearance {
                pillLayer.backgroundColor = visible ? fill.cgColor : nil
                pillLayer.borderColor = NSColor.labelColor.withAlphaComponent(increasedContrast ? 0.55 : 0.15).cgColor
            }
            toggleButton.contentTintColor = isExpanded ? .controlAccentColor : .labelColor
            searchField.textColor = .labelColor
        }
        CATransaction.commit()

        clearButton.contentTintColor = NSColor.secondaryLabelColor
        countLabel.textColor = NSColor.secondaryLabelColor
    }

    private func applyImmediatePose(expanded: Bool) {
        collapseWork?.cancel()
        collapseWork = nil
        let targetWidth = expanded ? currentExpandedWidth : Self.collapsedSize

        if expanded {
            isHovered = false
            if contentContainer.superview !== self {
                addSubview(contentContainer)
            }
        } else {
            contentContainer.removeFromSuperview()
        }

        setSearchPose(width: targetWidth, opacity: expanded ? 1 : 0)
    }

    private func setSearchPose(width targetWidth: CGFloat, opacity: Float) {
        let maskWidth = max(0, targetWidth - Self.collapsedSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.removeAnimation(forKey: "stickies-search-width")
        clipMask.removeAnimation(forKey: "stickies-search-mask-width")
        contentContainer.layer?.removeAnimation(forKey: "stickies-search-opacity")
        pillLayer.bounds = CGRect(x: 0, y: 0, width: targetWidth, height: Self.collapsedSize)
        clipMask.bounds = CGRect(x: 0, y: 0, width: maskWidth, height: Self.collapsedSize)
        contentContainer.layer?.opacity = opacity
        CATransaction.commit()
    }

    private func animateExpansion(to expanded: Bool) {
        collapseWork?.cancel()
        collapseWork = nil

        if expanded {
            isHovered = false
            if contentContainer.superview !== self {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                contentContainer.layer?.opacity = 0
                clipMask.bounds = CGRect(x: 0, y: 0, width: 0, height: Self.collapsedSize)
                CATransaction.commit()
                addSubview(contentContainer)
            }
        }

        let fromPillWidth = pillLayer.presentation()?.bounds.width ?? pillLayer.bounds.width
        let toPillWidth = expanded ? currentExpandedWidth : Self.collapsedSize
        let fromMaskWidth = max(0, fromPillWidth - Self.collapsedSize)
        let toMaskWidth = max(0, toPillWidth - Self.collapsedSize)
        let fromOpacity: Float = contentContainer.layer?.presentation()?.opacity ?? (contentContainer.layer?.opacity ?? (expanded ? 0 : 1))
        let toOpacity: Float = expanded ? 1 : 0

        let widthDuration: TimeInterval = expanded ? 0.22 : 0.18
        let widthTiming = expanded
            ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            : CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.4)
        let opacityDuration: TimeInterval = expanded ? 0.16 : 0.10
        let opacityTiming = CAMediaTimingFunction(name: expanded ? .easeOut : .easeIn)

        setSearchPose(width: toPillWidth, opacity: toOpacity)
        func animate(_ layer: CALayer, _ key: String, _ property: String, from: Any, to: Any,
                     duration: TimeInterval, timing: CAMediaTimingFunction) {
            let animation = CABasicAnimation(keyPath: property)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = timing
            animation.fillMode = .both
            ShelfMotionRate.configure(animation)
            layer.add(animation, forKey: key)
        }
        animate(pillLayer, "stickies-search-width", "bounds.size.width", from: fromPillWidth,
                to: toPillWidth, duration: widthDuration, timing: widthTiming)
        animate(clipMask, "stickies-search-mask-width", "bounds.size.width", from: fromMaskWidth,
                to: toMaskWidth, duration: widthDuration, timing: widthTiming)
        if let layer = contentContainer.layer {
            animate(layer, "stickies-search-opacity", "opacity", from: fromOpacity,
                    to: toOpacity, duration: opacityDuration, timing: opacityTiming)
        }

        if !expanded {
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isExpanded else { return }
                self.collapseWork = nil
                self.contentContainer.removeFromSuperview()
                self.applySurfaceColors()
                self.window?.invalidateCursorRects(for: self)
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + widthDuration, execute: work)
        }
    }

    @objc private func handleToggleClick() {
        if isExpanded {
            onRequestEditFocus?()
            searchField.window?.makeFirstResponder(searchField)
        } else {
            onOpenSearch?()
        }
    }

    @objc private func handleClearClick() {
        if currentQuery.isEmpty {
            onCloseSearch?()
        } else {
            onQueryChanged?("")
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        onQueryChanged?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if !control.stringValue.isEmpty {
                control.stringValue = ""
                onQueryChanged?("")
            } else {
                onCloseSearch?()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit?()
            return true
        }
        return false
    }
}

@MainActor private struct StickySearchPillRepresentable: NSViewRepresentable {
    let isExpanded: Bool
    let expandedWidth: CGFloat
    let query: String
    let focusToken: UUID
    let resetToken: UUID
    let style: TaskbarStyle
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let isFiltering: Bool
    let matchCount: Int
    let totalCount: Int
    let onOpenSearch: () -> Void
    let onCloseSearch: () -> Void
    let onRequestEditFocus: () -> Void
    let onQueryChanged: (String) -> Void
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> StickySearchPillControl {
        let view = StickySearchPillControl(frame: CGRect(x: 0, y: 0, width: expandedWidth, height: StickyStripLayout.topBarHeight))
        configure(view)
        return view
    }

    func updateNSView(_ nsView: StickySearchPillControl, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: StickySearchPillControl) {
        view.onOpenSearch = onOpenSearch
        view.onCloseSearch = onCloseSearch
        view.onRequestEditFocus = onRequestEditFocus
        view.onQueryChanged = onQueryChanged
        view.onSubmit = onSubmit
        view.update(
            expanded: isExpanded,
            expandedWidth: expandedWidth,
            query: query,
            focusToken: focusToken,
            resetToken: resetToken,
            style: style,
            reduceTransparency: reduceTransparency,
            increasedContrast: contrast == .increased,
            isFiltering: isFiltering,
            matchCount: matchCount,
            totalCount: totalCount
        )
    }
}

@MainActor private struct StickySearchPill: View {
    let isExpanded: Bool
    let expandedWidth: CGFloat
    let query: String
    let focusToken: UUID
    let resetToken: UUID
    let style: TaskbarStyle
    let isFiltering: Bool
    let matchCount: Int
    let totalCount: Int
    let onOpenSearch: () -> Void
    let onCloseSearch: () -> Void
    let onRequestEditFocus: () -> Void
    let onQueryChanged: (String) -> Void
    let onSubmit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clampedExpandedWidth: CGFloat {
        max(StickyStripLayout.topBarHeight + 40, expandedWidth.rounded())
    }

    private var glassAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isExpanded
            ? .timingCurve(0.2, 0.9, 0.25, 1.0, duration: 0.22)
            : .timingCurve(0.4, 0.0, 0.8, 0.4, duration: 0.18)
    }

    var body: some View {
        let collapsedSize = StickyStripLayout.topBarHeight
        let targetWidth = isExpanded ? clampedExpandedWidth : collapsedSize

        ZStack(alignment: .leading) {
            if style.usesLiquidGlass, #available(macOS 26.0, *) {
                ZStack {
                    ShelfExteriorShadow(
                        shape: Capsule(),
                        opacity: style.dark ? 0.25 : 0.14,
                        radius: 8,
                        y: 3
                    )
                    .allowsHitTesting(false)

                    Color.clear
                        .glassEffect(.regular.interactive(), in: Capsule())
                        .environment(\.appearsActive, true)
                }
                .accessibilityHidden(true)
                .frame(width: targetWidth, height: collapsedSize)
                .animation(glassAnimation, value: isExpanded)
                .id(resetToken)
            }

            StickySearchPillRepresentable(
                isExpanded: isExpanded,
                expandedWidth: clampedExpandedWidth,
                query: query,
                focusToken: focusToken,
                resetToken: resetToken,
                style: style,
                isFiltering: isFiltering,
                matchCount: matchCount,
                totalCount: totalCount,
                onOpenSearch: onOpenSearch,
                onCloseSearch: onCloseSearch,
                onRequestEditFocus: onRequestEditFocus,
                onQueryChanged: onQueryChanged,
                onSubmit: onSubmit
            )
            .frame(width: clampedExpandedWidth, height: collapsedSize, alignment: .leading)
        }
        .frame(width: clampedExpandedWidth, height: collapsedSize, alignment: .leading)
    }
}

@MainActor private struct StickiesPlateView: View {
    @ObservedObject var model: StickiesSceneModel

    var body: some View {
        let inset = PreviewChrome.shadowInset
        PreviewPlate(style: model.style, shape: RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius + StickyStripLayout.chromeInset), brightenedLightSurface: false)
            .shadow(color: .black.opacity(model.style.dark ? 0.24 : 0.16), radius: 12, y: 3)
            .padding(inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor struct StickiesStripView: View {
    @ObservedObject var model: StickiesSceneModel
    @State private var emptyHovered = false
    @State private var addHovered = false
    @State private var resizeHovered = false
    @State private var resizeStartMouseY: CGFloat?
    @State private var resizeStartHeight: CGFloat?
    @State private var reorderSession: CardReorderSession?
    @State private var expectedCommitOrder: [UUID]?
    @State private var lastOuterScrollMinY: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    private var increasedContrast: Bool { !model.style.usesLiquidGlass && contrast == .increased }

    var body: some View {
        let inset = PreviewChrome.shadowInset
        let cardsEmpty = model.orderedCards.isEmpty
        let orderedIDs = model.orderedCards.map(\.id)
        ZStack {
            VStack(spacing: 0) {
                if !cardsEmpty {
                    topBar
                        .padding(.bottom, StickyStripLayout.topBarSpacing)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cardsEmpty ? .center : .top)
            .padding(.horizontal, inset + StickyStripLayout.chromeInset)
            .padding(.bottom, inset + StickyStripLayout.chromeInset)
            .padding(.top, inset + StickyStripLayout.chromeInset)

            if model.undoState != nil {
                undoToast
                    .padding(.bottom, inset + StickyStripLayout.chromeInset + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.interactionResetToken) { _, _ in
            resetReorderSessionImmediately()
        }
        .onChange(of: model.isFiltering) { _, filtering in
            if filtering {
                resetReorderSessionImmediately()
            }
        }
        .onChange(of: orderedIDs) { _, nextIDs in
            if expectedCommitOrder == nextIDs {
                expectedCommitOrder = nil
                return
            }
            expectedCommitOrder = nil
            if reorderSession != nil {
                resetReorderSessionImmediately()
            }
        }
    }

    private var topBar: some View {
        let visibleCards = model.visibleCards
        let showSearch = model.orderedCards.count >= 2 || model.isSearchActive
        return GeometryReader { proxy in
            let availableWidth = proxy.size.width
            let expandedWidth = min(availableWidth, availableWidth >= 680 ? 268 : 236)
            let grabberHalfPill: CGFloat = 19
            let leftReserve: CGFloat = showSearch ? (model.isSearchActive ? expandedWidth + 10 : 34) : 0
            let gapToCenter = availableWidth / 2 - leftReserve
            let grabberOverlapsSearch = model.isSearchActive && gapToCenter < grabberHalfPill + 4
            let grabberHitWidth: CGFloat = grabberOverlapsSearch ? 0 : min(140, max(38, floor(gapToCenter * 2)))

            ZStack {
                resizeGrabber(hitWidth: grabberHitWidth)
                    .opacity(grabberOverlapsSearch ? 0 : 1)
                    .allowsHitTesting(!grabberOverlapsSearch)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: grabberOverlapsSearch)

                if showSearch {
                    HStack(spacing: 0) {
                        StickySearchPill(
                            isExpanded: model.isSearchActive,
                            expandedWidth: expandedWidth,
                            query: model.searchQuery,
                            focusToken: model.searchFocusToken,
                            resetToken: model.interactionResetToken,
                            style: model.style,
                            isFiltering: model.isFiltering,
                            matchCount: visibleCards.count,
                            totalCount: model.orderedCards.count,
                            onOpenSearch: { model.onOpenSearch?() },
                            onCloseSearch: { model.onCloseSearch?() },
                            onRequestEditFocus: { model.onRequestEditFocus?() },
                            onQueryChanged: { model.onSearchQueryChanged?($0) },
                            onSubmit: { model.onSearchSubmit?() }
                        )
                        .frame(width: expandedWidth, height: StickyStripLayout.topBarHeight, alignment: .leading)

                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(width: availableWidth, height: StickyStripLayout.topBarHeight)
        }
        .frame(height: StickyStripLayout.topBarHeight)
    }

    private var noMatchesState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.tr("No matching stickies"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Button(L10n.tr("Clear Filter")) {
                model.onCloseSearch?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("stickies-clear-filter")
        }
        .frame(width: StickyStripLayout.emptyCardWidth, height: StickyStripLayout.emptyCardHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resizeGrabber(hitWidth: CGFloat) -> some View {
        let active = resizeHovered || resizeStartMouseY != nil
        let opacity = increasedContrast ? (active ? 0.78 : 0.52) : (active ? 0.34 : 0.16)
        return ZStack {
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(opacity))
                .frame(width: 38, height: 4)
        }
        .frame(width: hitWidth, height: StickyStripLayout.topBarHeight)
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
        .help(L10n.tr("Drag vertically to resize card height, double-click to reset"))
        .accessibilityLabel(L10n.tr("Resize Sticky Cards"))
    }

    private var emptyState: some View {
        let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius, style: .continuous)
        let dark = model.style.dark
        return Group {
            if model.loadError != nil {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.orange)
                    Text(L10n.tr("Stickies Unavailable"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Button(L10n.tr("Open Settings…")) {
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
                        Text(L10n.tr("New Sticky"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(emptyHovered ? Color.primary : Color.secondary)
                    }
                    .frame(width: StickyStripLayout.emptyCardWidth, height: StickyStripLayout.emptyCardHeight)
                    .background(shape.fill(Color.primary.opacity(emptyHovered ? (dark ? 0.10 : 0.07) : (dark ? 0.05 : 0.03))))
                    .overlay(
                        shape.strokeBorder(
                            addButtonBorder(hovered: emptyHovered),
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
                .help(L10n.tr("New Sticky"))
                .accessibilityLabel(L10n.tr("New Sticky"))
                .accessibilityIdentifier("stickies-empty-new")
            }
        }
    }

    private var notesGrid: some View {
        let visibleCards = model.visibleCards
        let showAddButton = !model.isFiltering
        let grid = StickyGridGeometry(columns: max(1, model.columns), cardWidth: model.cardSize.cardWidth,
            cardHeight: StickyStripLayout.titleBarHeight + StickyStripLayout.titleSpacing + max(120, model.cardBodyHeight))

        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                StickyGridLayout(
                    grid: grid,
                    addButtonOnNewRow: model.addButtonOnNewRow,
                    hasTrailingAddButton: showAddButton,
                    reorderSourceIndex: reorderSession?.sourceIndex,
                    reorderTargetIndex: reorderSession?.targetIndex,
                    reorderIsSettling: reorderSession?.isSettling == true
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
                            isAnyCardReordering: reorderSession != nil,
                            isReorderingThisCard: reorderSession?.noteID == noteID,
                            scene: model,
                            onReorderChanged: { translation in
                                handleReorderChanged(noteID: noteID, translation: translation, grid: grid)
                            },
                            onReorderEnded: { translation, endLocation in
                                handleReorderEnded(noteID: noteID, translation: translation, endLocation: endLocation, grid: grid)
                            },
                            onReorderSettleCompleted: { token in
                                guard reorderSession?.token == token else { return }
                                resetReorderSessionImmediately()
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
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: OuterGridScrollMinYKey.self,
                            value: geo.frame(in: .named("stickies-outer-scroll")).minY
                        )
                    }
                )
            }
            .coordinateSpace(name: "stickies-outer-scroll")
            .onPreferenceChange(OuterGridScrollMinYKey.self) { minY in
                if abs(minY - lastOuterScrollMinY) > 0.5 {
                    lastOuterScrollMinY = minY
                    if abs(minY) > 0.5 {
                        model.revealOuterScroller()
                    }
                }
            }
            .scrollDisabled(!model.needsVerticalScroll && !model.isFiltering)
            .scrollIndicators(model.outerScrollerVisible && (model.needsVerticalScroll || model.isFiltering) ? .visible : .hidden)
            .onDisappear {
                if reorderSession != nil {
                    resetReorderSessionImmediately()
                }
            }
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

    private func addButtonBorder(hovered: Bool) -> Color {
        if increasedContrast { return .primary.opacity(hovered ? 0.78 : 0.52) }
        let dark = model.style.dark
        return .primary.opacity(hovered ? (dark ? 0.24 : 0.20) : (dark ? 0.14 : 0.12))
    }

    private var addStickyButton: some View {
        let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius, style: .continuous)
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
                    addButtonBorder(hovered: addHovered),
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
        .help(L10n.tr("New Sticky (Command-N)"))
        .accessibilityLabel(L10n.tr("New Sticky"))
        .accessibilityIdentifier("stickies-add-button")
    }

    private var undoToast: some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 10) {
            Text(L10n.tr("Sticky deleted"))
                .font(.system(size: 12, weight: .medium))
            Button(L10n.tr("Undo")) {
                model.onUndoDelete?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("stickies-undo-delete")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            if model.style.usesLiquidGlass {
                PreviewPlate(style: model.style, shape: shape, brightenedLightSurface: false)
            } else {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            }
        }
        .overlay {
            if !model.style.usesLiquidGlass {
                shape.strokeBorder(Color.primary.opacity(increasedContrast ? 0.55 : 0.14), lineWidth: increasedContrast ? 1 : 0.5)
            }
        }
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
            Button(L10n.tr("Settings…")) {
                model.onOpenSettings?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func resetReorderSessionImmediately() {
        expectedCommitOrder = nil
        guard reorderSession != nil else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            reorderSession = nil
        }
    }

    private func handleReorderChanged(noteID: UUID, translation: CGSize, grid: StickyGridGeometry) {
        if reorderSession == nil || reorderSession?.noteID != noteID || reorderSession?.isSettling == true {
            if reorderSession?.isSettling == true {
                resetReorderSessionImmediately()
            }
            guard let sourceIndex = model.orderedCards.firstIndex(where: { $0.id == noteID }) else { return }
            reorderSession = CardReorderSession(
                noteID: noteID,
                sourceIndex: sourceIndex,
                targetIndex: sourceIndex,
                isSettling: false,
                token: UUID()
            )
        }
        guard let session = reorderSession else { return }
        let nextTarget = grid.updatedTargetIndex(currentTarget: session.targetIndex, sourceIndex: session.sourceIndex,
            translation: translation, noteCount: model.orderedCards.count)
        guard nextTarget != session.targetIndex else { return }
        if reduceMotion {
            reorderSession?.targetIndex = nextTarget
        } else {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                reorderSession?.targetIndex = nextTarget
            }
        }
    }

    private func handleReorderEnded(noteID: UUID, translation: CGSize, endLocation: CGPoint,
                                    grid: StickyGridGeometry) -> CardReorderDropPlan {
        guard var session = reorderSession, session.noteID == noteID else {
            return CardReorderDropPlan(settleOffset: .zero, token: UUID(), stillHoveringHeader: false, immediate: true)
        }
        session.targetIndex = grid.updatedTargetIndex(currentTarget: session.targetIndex, sourceIndex: session.sourceIndex,
            translation: translation, noteCount: model.orderedCards.count)
        let sourceOrigin = grid.slotOrigin(index: session.sourceIndex)
        let targetOrigin = grid.slotOrigin(index: session.targetIndex)
        let settleOffset = CGSize(width: targetOrigin.x - sourceOrigin.x, height: targetOrigin.y - sourceOrigin.y)
        let settledHeaderRect = CGRect(
            x: targetOrigin.x, y: targetOrigin.y, width: model.cardSize.cardWidth, height: StickyStripLayout.titleBarHeight
        )
        let stillHovering = settledHeaderRect.contains(endLocation)

        var tx = Transaction()
        tx.disablesAnimations = true

        if reduceMotion || (session.sourceIndex == session.targetIndex &&
            abs(translation.width) < 0.5 && abs(translation.height) < 0.5) {
            withTransaction(tx) {
                reorderSession = nil
                expectedCommitOrder = nil
                if session.targetIndex != session.sourceIndex {
                    model.onReorderNote?(noteID, session.targetIndex)
                }
            }
            return CardReorderDropPlan(
                settleOffset: .zero, token: session.token, stillHoveringHeader: stillHovering, immediate: true
            )
        }

        session.isSettling = true
        withTransaction(tx) {
            if session.targetIndex != session.sourceIndex {
                var reorderedIDs = model.orderedCards.map(\.id)
                let moved = reorderedIDs.remove(at: session.sourceIndex)
                reorderedIDs.insert(moved, at: session.targetIndex)
                expectedCommitOrder = reorderedIDs
                model.onReorderNote?(noteID, session.targetIndex)
            }
            reorderSession = session
        }
        return CardReorderDropPlan(
            settleOffset: settleOffset, token: session.token, stillHoveringHeader: stillHovering, immediate: false
        )
    }
}

/// Place note cards and the trailing '+' button in one flat identity scope so cross-row reorders preserve editor state.
private struct StickyGridLayout: Layout {
    let grid: StickyGridGeometry
    let addButtonOnNewRow: Bool
    let hasTrailingAddButton: Bool
    let reorderSourceIndex: Int?
    let reorderTargetIndex: Int?
    let reorderIsSettling: Bool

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
        var rects: [CGRect] = []
        rects.reserveCapacity(subviewCount)

        let activeReorder: (Int, Int, Bool)?
        if let src = reorderSourceIndex, let dst = reorderTargetIndex,
           src >= 0, src < noteCount, dst >= 0, dst < noteCount {
            activeReorder = (src, dst, reorderIsSettling)
        } else {
            activeReorder = nil
        }

        for idx in 0..<noteCount {
            let slot = activeReorder.map {
                StickyGridGeometry.visualSlot(for: idx, sourceIndex: $0.0, targetIndex: $0.1, isSettling: $0.2)
            } ?? idx
            rects.append(CGRect(origin: grid.slotOrigin(index: slot), size: CGSize(width: grid.cardWidth, height: grid.cardHeight)))
        }

        if hasTrailingAddButton && subviewCount > noteCount {
            let origin = grid.addButtonOrigin(noteCount: noteCount, newRow: addButtonOnNewRow)
            rects.append(CGRect(origin: origin, size: CGSize(width: StickyStripLayout.addButtonWidth, height: grid.cardHeight)))
        }
        return rects
    }
}

/// Host SwiftUI strip inside an AppKit container for WindowServer hit testing.
@MainActor final class StickiesChrome: NSView {
    static let motionBottomSlack: CGFloat = 10

    let model: StickiesSceneModel
    private let presentationContainer = NSView()
    private let plateHost: NSHostingView<StickiesPlateView>
    private let contentHost: NSHostingView<StickiesStripView>

    var viewportScreenRect: CGRect? {
        guard let window, window.isVisible else { return nil }
        let inset = PreviewChrome.shadowInset
        let rect = NSRect(
            x: inset,
            y: inset + Self.motionBottomSlack,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - inset * 2 - Self.motionBottomSlack)
        )
        return window.convertToScreen(convert(rect, to: nil))
    }

    init(frame: CGRect, model: StickiesSceneModel) {
        self.model = model
        plateHost = NSHostingView(rootView: StickiesPlateView(model: model))
        plateHost.sizingOptions = []
        contentHost = NSHostingView(rootView: StickiesStripView(model: model))
        contentHost.sizingOptions = []
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        clipsToBounds = false
        presentationContainer.setAccessibilityElement(false)
        presentationContainer.wantsLayer = true
        presentationContainer.clipsToBounds = false
        presentationContainer.autoresizingMask = []
        plateHost.wantsLayer = true
        plateHost.clipsToBounds = false
        plateHost.autoresizingMask = []
        contentHost.wantsLayer = true
        contentHost.clipsToBounds = false
        contentHost.autoresizingMask = []
        presentationContainer.addSubview(plateHost)
        presentationContainer.addSubview(contentHost)
        layoutHost()
        addSubview(presentationContainer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layoutHost()
    }

    private func layoutHost() {
        let targetFrame = NSRect(
            x: 0,
            y: Self.motionBottomSlack,
            width: bounds.width,
            height: max(0, bounds.height - Self.motionBottomSlack)
        )
        if presentationContainer.frame != targetFrame {
            presentationContainer.frame = targetFrame
        }
        let innerBounds = NSRect(origin: .zero, size: targetFrame.size)
        if plateHost.frame != innerBounds {
            plateHost.frame = innerBounds
        }
        if contentHost.frame != innerBounds {
            contentHost.frame = innerBounds
        }
    }

    var presentationMotionState: (opacity: Float, translationY: CGFloat) {
        guard let layer = presentationContainer.layer else { return (1, 0) }
        let source = layer.presentation() ?? layer
        return (source.opacity, source.transform.m42)
    }

    func setPresentationPose(opacity: Float, translationY: CGFloat) {
        guard let layer = presentationContainer.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "stickies-opacity")
        layer.removeAnimation(forKey: "stickies-translation-y")
        layer.opacity = opacity
        layer.transform = CATransform3DMakeTranslation(0, translationY, 0)
        CATransaction.commit()
    }

    func animatePresentation(fromOpacity: Float, toOpacity: Float, fromY: CGFloat, toY: CGFloat,
                             duration: TimeInterval, timing: CAMediaTimingFunction) {
        guard let layer = presentationContainer.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "stickies-opacity")
        layer.removeAnimation(forKey: "stickies-translation-y")
        layer.opacity = toOpacity
        layer.transform = CATransform3DMakeTranslation(0, toY, 0)
        CATransaction.commit()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = fromOpacity
        opacityAnim.toValue = toOpacity
        opacityAnim.duration = duration
        opacityAnim.timingFunction = timing
        opacityAnim.fillMode = .both
        opacityAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(opacityAnim)
        layer.add(opacityAnim, forKey: "stickies-opacity")

        if abs(fromY - toY) > 0.01 {
            let moveAnim = CABasicAnimation(keyPath: "transform.translation.y")
            moveAnim.fromValue = fromY
            moveAnim.toValue = toY
            moveAnim.duration = duration
            moveAnim.timingFunction = timing
            moveAnim.fillMode = .both
            moveAnim.isRemovedOnCompletion = true
            ShelfMotionRate.configure(moveAnim)
            layer.add(moveAnim, forKey: "stickies-translation-y")
        }
    }

    func animateCrossHandoffContentFadeIn() {
        HoverPopoverMotion.animateContentHandoffFadeIn(on: contentHost.layer)
    }

    func clearCrossHandoffContentFade() {
        HoverPopoverMotion.clearContentHandoffFade(on: contentHost.layer)
    }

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

    func resetTransientPresentationState() {
        clearCrossHandoffContentFade()
        model.resetTransientPresentationState()
        resetVerticalScrollers(in: self)
    }

    private func resetVerticalScrollers(in view: NSView) {
        if let scrollView = view as? StickyEditorScrollView {
            scrollView.resetVerticalScroller()
            return
        }
        for subview in view.subviews {
            resetVerticalScrollers(in: subview)
        }
    }
}
