import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class StickyCardItemModel: ObservableObject, Identifiable {
    let id: UUID
    @Published private(set) var note: StickyNote
    private(set) var derivedTitle: String
    private(set) var todoProgress: StickyTodoProgress?
    @Published var focusToken: UUID?

    init(note: StickyNote) {
        self.id = note.id
        self.note = note
        self.derivedTitle = note.derivedTitle
        self.todoProgress = note.todoProgress
    }

    func matchesSearch(_ query: String) -> Bool {
        note.content.localizedCaseInsensitiveContains(query) || derivedTitle.localizedCaseInsensitiveContains(query)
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
    @Published private(set) var layout: StickyStripLayout
    @Published fileprivate var reorderSession: CardReorderSession?
    @Published var isLockedOpen: Bool
    @Published var loadError: String?
    @Published var saveError: String?
    @Published var undoState: (note: StickyNote, index: Int)?
    @Published var isSearchActive = false
    @Published var searchQuery = ""
    @Published var activeSearchEditNoteID: UUID?
    @Published private(set) var outerScrollerVisible = false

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

    private var filter: String {
        isSearchActive ? searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    var isFiltering: Bool { !filter.isEmpty }

    var visibleCards: [StickyCardItemModel] {
        let query = filter
        guard !query.isEmpty else { return orderedCards }
        return orderedCards.filter { $0.id == activeSearchEditNoteID || $0.matchesSearch(query) }
    }

    var focusedNoteID: UUID? {
        orderedCards.first(where: { $0.focusToken != nil })?.id
    }

    init(notes: [StickyNote], style: TaskbarStyle, cardSize: StickyCardSize,
         layout: StickyStripLayout, isLockedOpen: Bool, loadError: String?, saveError: String?) {
        self.style = style
        self.cardSize = cardSize
        self.layout = layout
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
        if !orderedCards.elementsEqual(nextCards, by: { $0 === $1 }) {
            resetReorderSessionImmediately()
            orderedCards = nextCards
        }
    }

    func moveCard(from source: Int, to target: Int) {
        // Publish the committed order without interrupting the dragged card's settling animation.
        var cards = orderedCards
        let moved = cards.remove(at: source)
        cards.insert(moved, at: target)
        orderedCards = cards
    }

    func updateSingleNote(_ note: StickyNote) {
        guard let card = cardModelsByID[note.id] else { return }
        let query = filter
        let checkMatch = !query.isEmpty && card.id != activeSearchEditNoteID && card.note.content != note.content
        let wasMatched = checkMatch && card.matchesSearch(query)
        card.update(note: note)
        if checkMatch && wasMatched != card.matchesSearch(query) {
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
        if self.layout != layout { self.layout = layout }
    }

    func consumeFocus(noteID: UUID, token: UUID) {
        if cardModelsByID[noteID]?.focusToken == token {
            cardModelsByID[noteID]?.focusToken = nil
        }
    }

    func revealOuterScroller() {
        guard layout.needsVerticalScroll || isFiltering else { return }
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
        resetReorderSessionImmediately()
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

private struct CardDragOffset: ViewModifier {
    @Binding var offset: CGSize

    func body(content: Content) -> some View {
        content.offset(offset)
    }
}

/// Shared header for both strip cards and torn-off floating sticky windows.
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

    private enum Tool: Hashable {
        case color(StickyColor), pin, smaller, larger, delete
    }
    @FocusState private var focused: Tool?
    @AccessibilityFocusState private var accessibilityFocused: Tool?

    var body: some View {
        let palette = StickyColorPalette.palette(for: note.color, dark: dark)
        let titleShape = RoundedRectangle(cornerRadius: isFloatingWindow ? StickyStripLayout.cardCornerRadius : 0, style: .continuous)
        let isPinned = note.floatingFrame != nil
        let showingTools = hovered || focused != nil || accessibilityFocused != nil

        ZStack {
            titleShape.fill(Color(nsColor: palette.titleCapsule))

            HStack(spacing: 5) {
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: palette.ink).opacity(0.68))
                }

                Text(derivedTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(nsColor: palette.ink))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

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
            .padding(.horizontal, 14)
            .opacity(showingTools ? 0 : 1)
            .allowsHitTesting(!showingTools)

            // Mask only the drawing. Zero opacity removes the buttons from keyboard navigation.
            controls(palette: palette, isPinned: isPinned)
                .mask { Color.white.opacity(showingTools ? 1 : 0) }
                .allowsHitTesting(showingTools)
        }
        .frame(height: StickyStripLayout.titleBarHeight)
        .contentShape(titleShape)
    }

    @ViewBuilder private func controls(palette: StickyColorPalette, isPinned: Bool) -> some View {
        let currentFontSize = note.resolvedFontSize(defaultSize: defaultFontSize)
        let canShrink = Double(currentFontSize) > StickyNote.fontSizeRange.lowerBound + 0.05
        let canGrow = Double(currentFontSize) < StickyNote.fontSizeRange.upperBound - 0.05
        let trashRed = dark ? Color(nsColor: .systemRed) : Color(red: 0.82, green: 0.14, blue: 0.16)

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
                .focused($focused, equals: .color(color))
                .accessibilityFocused($accessibilityFocused, equals: .color(color))
                .accessibilityLabel(color.displayName)
                .accessibilityAddTraits(color == note.color ? .isSelected : [])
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
                    .focused($focused, equals: .pin)
                    .accessibilityFocused($accessibilityFocused, equals: .pin)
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
                .focused($focused, equals: .smaller)
                .accessibilityFocused($accessibilityFocused, equals: .smaller)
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
                .focused($focused, equals: .larger)
                .accessibilityFocused($accessibilityFocused, equals: .larger)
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
                    .focused($focused, equals: .pin)
                    .accessibilityFocused($accessibilityFocused, equals: .pin)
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
                    .focused($focused, equals: .delete)
                    .accessibilityFocused($accessibilityFocused, equals: .delete)
                    .accessibilityLabel(L10n.tr("Delete Sticky"))
                    .accessibilityIdentifier("sticky-delete-\(note.id.uuidString)")
                }
            }
        }
        .padding(.horizontal, 8)
    }
}

@MainActor private struct StickyCardView: View {
    @ObservedObject var item: StickyCardItemModel
    let style: TaskbarStyle
    let cardSize: StickyCardSize
    let isLockedOpen: Bool
    let canReorder: Bool
    let isAnyCardReordering: Bool
    let isReorderingThisCard: Bool
    // Observe only the individual card. The scene routes actions for its stable ID.
    let scene: StickiesSceneModel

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

        let shape = RoundedRectangle(cornerRadius: StickyStripLayout.cardCornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            titleBar
            editorBody
                .allowsHitTesting(!isAnyCardReordering)
        }
        .frame(width: cardSize.cardWidth)
        .background(Color(nsColor: palette.background))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(nsColor: palette.border), lineWidth: 0.75).allowsHitTesting(false))
        .shadow(
            color: .black.opacity(isLifted ? (style.dark ? 0.32 : 0.16) : 0),
            radius: 14,
            x: 0,
            y: 6
        )
        .modifier(CardDragOffset(offset: $dragOffset))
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
                    scene.handleReorderChanged(noteID: item.id, translation: value.translation, reduceMotion: reduceMotion)
                }
                .onEnded { value in
                    guard canReorder else { return }
                    let plan = scene.handleReorderEnded(noteID: item.id, translation: value.translation,
                                                        endLocation: value.location, reduceMotion: reduceMotion)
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
                            if scene.reorderSession?.token == plan.token {
                                scene.resetReorderSessionImmediately()
                            }
                        }
                    }
                }
        )
    }

    private var editorBody: some View {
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
        .frame(maxHeight: .infinity)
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
    @State private var resizeStart: (mouseY: CGFloat, layout: StickyStripLayout)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    private var increasedContrast: Bool { !model.style.usesLiquidGlass && contrast == .increased }

    var body: some View {
        let inset = PreviewChrome.shadowInset
        let visibleCards = model.visibleCards
        let cardsEmpty = model.orderedCards.isEmpty
        ZStack {
            VStack(spacing: 0) {
                if !cardsEmpty {
                    topBar(matchCount: visibleCards.count)
                        .padding(.bottom, StickyStripLayout.topBarSpacing)
                }

                let bannerError = model.loadError ?? model.saveError
                let bannerSpacing: CGFloat = 6
                if let bannerError {
                    corruptBanner(message: bannerError)
                        .padding(.bottom, bannerSpacing)
                }

                if cardsEmpty {
                    emptyState
                } else if visibleCards.isEmpty {
                    noMatchesState
                } else {
                    notesGrid(visibleCards, headerGap: bannerError == nil ? StickyStripLayout.topBarSpacing : bannerSpacing)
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
        .overlay(alignment: .top) {
            if !cardsEmpty {
                resizeEdge
                    .padding(.horizontal, inset + StickyStripLayout.cardCornerRadius + StickyStripLayout.chromeInset)
                    .padding(.top, inset)
            }
        }
        .onChange(of: model.isFiltering) { _, filtering in
            if filtering {
                model.resetReorderSessionImmediately()
            }
        }
    }

    private func topBar(matchCount: Int) -> some View {
        HStack(spacing: 10) {
            PanelSearch(style: model.style, placeholder: L10n.tr("Filter stickies…"),
                        identifier: "stickies-search-input", expanded: model.isSearchActive, query: model.searchQuery,
                        count: model.isFiltering ? "\(matchCount)/\(model.orderedCards.count)" : nil,
                        open: { model.onOpenSearch?() }, change: { model.onSearchQueryChanged?($0) },
                        cancel: { model.onCloseSearch?() }, submit: { model.onSearchSubmit?() })
            Spacer(minLength: 0)
            Button { model.onCreateNew?() } label: {
                PanelTool(style: model.style, title: L10n.tr("New Sticky"), symbol: "plus")
            }
            .buttonStyle(PanelButtonStyle())
            .disabled(model.loadError != nil)
            .help(L10n.tr("New Sticky (Command-N)"))
            .accessibilityIdentifier("stickies-add-button")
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

    private var resizeEdge: some View {
        Color.clear
            .frame(height: StickyStripLayout.chromeInset)
            .contentShape(Rectangle())
            .onDisappear { resizeStart = nil }
            .onTapGesture(count: 2) {
                model.onRequestEditFocus?()
                model.onResetCardHeight?()
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let mouseY = NSEvent.mouseLocation.y
                        if resizeStart == nil {
                            model.onRequestEditFocus?()
                            // Include motion before recognition. SwiftUI's local Y runs opposite to screen Y.
                            resizeStart = (mouseY + value.translation.height, model.layout)
                        }
                        if let resizeStart {
                            model.onResizeHeightChanged?(resizeStart.layout.cardHeight(afterDraggingBy: mouseY - resizeStart.mouseY))
                        }
                    }
                    .onEnded { _ in
                        if let resizeStart {
                            model.onResizeHeightEnded?(resizeStart.layout.cardHeight(afterDraggingBy: NSEvent.mouseLocation.y - resizeStart.mouseY))
                        }
                        resizeStart = nil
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

    private func notesGrid(_ visibleCards: [StickyCardItemModel], headerGap: CGFloat) -> some View {
        let grid = model.grid
        let canReorder = !model.isFiltering && visibleCards.count > 1

        return ScrollViewReader { proxy in
            PanelScrollView(axis: .vertical, headerGap: headerGap) {
                StickyGridLayout(
                    grid: grid,
                    reorderSourceIndex: model.reorderSession?.sourceIndex,
                    reorderTargetIndex: model.reorderSession?.targetIndex,
                    reorderIsSettling: model.reorderSession?.isSettling == true
                ) {
                    ForEach(visibleCards) { item in
                        let noteID = item.id
                        StickyCardView(
                            item: item,
                            style: model.style,
                            cardSize: model.cardSize,
                            isLockedOpen: model.isLockedOpen,
                            canReorder: canReorder,
                            isAnyCardReordering: model.reorderSession != nil,
                            isReorderingThisCard: model.reorderSession?.noteID == noteID,
                            scene: model
                        )
                        .id(noteID)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(name: "stickies-grid")
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.frame(in: .scrollView).minY.rounded()
                } action: { y in
                    if y != 0 { model.revealOuterScroller() }
                }
            }
            .scrollDisabled(!model.layout.needsVerticalScroll && !model.isFiltering)
            .scrollIndicators(model.outerScrollerVisible && (model.layout.needsVerticalScroll || model.isFiltering) ? .visible : .hidden)
            .onDisappear {
                if model.reorderSession != nil {
                    model.resetReorderSessionImmediately()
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
}

private extension StickiesSceneModel {
    var grid: StickyGridGeometry {
        StickyGridGeometry(columns: layout.columns, cardWidth: cardSize.cardWidth, cardHeight: layout.rowHeight)
    }

    func resetReorderSessionImmediately() {
        guard reorderSession != nil else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            reorderSession = nil
        }
    }

    func handleReorderChanged(noteID: UUID, translation: CGSize, reduceMotion: Bool) {
        if reorderSession == nil || reorderSession?.noteID != noteID || reorderSession?.isSettling == true {
            if reorderSession?.isSettling == true {
                resetReorderSessionImmediately()
            }
            guard let sourceIndex = orderedCards.firstIndex(where: { $0.id == noteID }) else { return }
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
            translation: translation, noteCount: orderedCards.count)
        guard nextTarget != session.targetIndex else { return }
        if reduceMotion {
            reorderSession?.targetIndex = nextTarget
        } else {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                reorderSession?.targetIndex = nextTarget
            }
        }
    }

    func handleReorderEnded(noteID: UUID, translation: CGSize, endLocation: CGPoint,
                            reduceMotion: Bool) -> CardReorderDropPlan {
        guard var session = reorderSession, session.noteID == noteID else {
            return CardReorderDropPlan(settleOffset: .zero, token: UUID(), stillHoveringHeader: false, immediate: true)
        }
        let grid = self.grid
        session.targetIndex = grid.updatedTargetIndex(currentTarget: session.targetIndex, sourceIndex: session.sourceIndex,
            translation: translation, noteCount: orderedCards.count)
        let sourceOrigin = grid.slotOrigin(index: session.sourceIndex)
        let targetOrigin = grid.slotOrigin(index: session.targetIndex)
        let settleOffset = CGSize(width: targetOrigin.x - sourceOrigin.x, height: targetOrigin.y - sourceOrigin.y)
        let settledHeaderRect = CGRect(
            x: targetOrigin.x, y: targetOrigin.y, width: cardSize.cardWidth, height: StickyStripLayout.titleBarHeight
        )
        let stillHovering = settledHeaderRect.contains(endLocation)

        var tx = Transaction()
        tx.disablesAnimations = true

        if reduceMotion || (session.sourceIndex == session.targetIndex &&
            abs(translation.width) < 0.5 && abs(translation.height) < 0.5) {
            withTransaction(tx) {
                reorderSession = nil
                if session.targetIndex != session.sourceIndex {
                    onReorderNote?(noteID, session.targetIndex)
                }
            }
            return CardReorderDropPlan(
                settleOffset: .zero, token: session.token, stillHoveringHeader: stillHovering, immediate: true
            )
        }

        session.isSettling = true
        withTransaction(tx) {
            if session.targetIndex != session.sourceIndex {
                onReorderNote?(noteID, session.targetIndex)
            }
            reorderSession = session
        }
        return CardReorderDropPlan(
            settleOffset: settleOffset, token: session.token, stillHoveringHeader: stillHovering, immediate: false
        )
    }
}

/// Place note cards in one flat identity scope so cross-row reorders preserve editor state.
private struct StickyGridLayout: Layout {
    let grid: StickyGridGeometry
    let reorderSourceIndex: Int?
    let reorderTargetIndex: Int?
    let reorderIsSettling: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let count = subviews.count
        let lastColumn = min(count, grid.columns) - 1
        let width = grid.slotOrigin(index: lastColumn).x + grid.cardWidth
        let height = grid.slotOrigin(index: count - 1).y + grid.cardHeight
        return CGSize(width: max(proposal.width ?? 0, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let count = subviews.count
        let size = ProposedViewSize(width: grid.cardWidth, height: grid.cardHeight)
        for index in 0..<count {
            let slot: Int
            if let source = reorderSourceIndex, let target = reorderTargetIndex {
                slot = StickyGridGeometry.visualSlot(for: index, sourceIndex: source, targetIndex: target, isSettling: reorderIsSettling)
            } else {
                slot = index
            }
            let origin = grid.slotOrigin(index: slot)
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: size)
        }
    }
}

/// Host SwiftUI strip inside an AppKit container for WindowServer hit testing.
@MainActor final class StickiesChrome: NSView {
    static let motionBottomSlack: CGFloat = 10

    let model: StickiesSceneModel
    let presentationContainer = NSView()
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

    func animateCrossHandoffContentFadeIn() {
        HoverPopoverMotion.animateContentHandoffFadeIn(on: contentHost.layer)
    }

    func clearCrossHandoffContentFade() {
        HoverPopoverMotion.clearContentHandoffFade(on: contentHost.layer)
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
