import AppKit
import QuartzCore
import TaskbarCore

@MainActor final class StickiesPanel: NSPanel {
    var prefersActiveGlass = false
    var allowKeyFocus = false
    var onEscape: (() -> Void)?
    var onOpenSearch: (() -> Void)?
    var onCreateNew: (() -> Void)?

    private var restingCollectionBehavior: NSWindow.CollectionBehavior?
    private var spaceMoveToken: UInt64 = 0

    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == [.command] {
            if key == "f", let onOpenSearch {
                onOpenSearch()
                return true
            }
            if key == "n", let onCreateNew {
                onCreateNew()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func orderFrontRegardless() {
        let needsSpaceMove = !isVisible || !isOnActiveSpace
        if needsSpaceMove {
            if restingCollectionBehavior == nil {
                restingCollectionBehavior = collectionBehavior.subtracting(.canJoinAllSpaces)
            }
            collectionBehavior = restingCollectionBehavior!.union(.moveToActiveSpace)
            spaceMoveToken &+= 1
            let token = spaceMoveToken
            DispatchQueue.main.async { [weak self] in
                guard let self, self.spaceMoveToken == token, let resting = self.restingCollectionBehavior else { return }
                self.restingCollectionBehavior = nil
                self.collectionBehavior = resting
            }
        }
        super.orderFrontRegardless()
    }
}

@MainActor final class StickiesController {
    enum PresentationMode {
        case hidden, hover, locked
    }

    private let store: StickyNotesStore
    private(set) var document = StickyNotesDocument()
    private(set) var loadError: String?
    private(set) var saveError: String?
    private(set) var statusMessage = ""
    private(set) var mode: PresentationMode = .hidden
    private(set) var displayID: UInt32?
    private(set) var panel: StickiesPanel?

    var isVisible: Bool { mode != .hidden }
    var isLockedOpen: Bool { mode == .locked }
    var noteCount: Int { document.notes.count }

    var onWillPresent: (() -> Void)?
    var onPresentationChanged: (() -> Void)?
    var onDataChanged: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onCardHeightChanged: ((Double?) -> Void)?

    private var chrome: StickiesChrome?
    private var sceneModel: StickiesSceneModel?
    private var retiring: [StickiesPanel] = []
    private var motions: [Int: PanelMotion] = [:]
    private(set) var floatingWindows: [UUID: StickyFloatingWindowController] = [:]
    private var floatingUndoController: StickyFloatingUndoController?
    private var enabled = true
    private var generation = UUID()
    private var presentationGeneration: UInt64 = 0
    private var targetPanelFrame: NSRect?
    private var currentStyle = TaskbarStyle()
    private var currentCardSize: StickyCardSize = .standard
    private var currentCustomCardHeight: CGFloat?
    private var anchorRect = NSRect.zero
    private var currentScreen: NSScreen?
    private var lastUsedColor: StickyColor = .yellow

    private var hoverSchedule: DispatchWorkItem?
    private var hoverTargetDisplayID: UInt32?
    private var hoverRevision = 0
    private var hoverDismissTimer: Timer?
    private var hoverOutsideSince: TimeInterval?

    private var saveDebounce: DispatchWorkItem?
    private var inFlightSave: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var initialLoadDone = false

    private var undoState: (note: StickyNote, index: Int)?
    private var undoExpiryWork: DispatchWorkItem?
    private var presentingModal = false
    private var pendingKeyFocusToken: UUID?
    private var focusObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    init(url: URL) {
        self.store = StickyNotesStore(url: url)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        focusObservers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pendingKeyFocusToken = nil }
            }
        )
        focusObservers.append(
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, note.object as AnyObject? === self.panel else { return }
                    self.pendingKeyFocusToken = nil
                }
            }
        )
        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if app?.processIdentifier != ownPID {
                        self?.pendingKeyFocusToken = nil
                    }
                }
            }
        )
    }

    deinit {
        MainActor.assumeIsolated {
            focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
            workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
            floatingWindows.values.forEach { $0.close() }
            floatingWindows.removeAll()
            floatingUndoController?.close()
            floatingUndoController = nil
        }
    }

    func start() {
        guard loadTask == nil else { return }
        loadTask = Task { [weak self] in
            await self?.loadNow()
        }
    }

    func loadNow() async {
        let snapshot = await store.load()
        applyLoadedSnapshot(snapshot)
        initialLoadDone = true
    }

    func retryLoad() async {
        guard loadError != nil else {
            await retrySave()
            return
        }
        let snapshot = await store.load(retry: true)
        applyLoadedSnapshot(snapshot)
        initialLoadDone = true
    }

    func retrySave() async {
        await flush()
        onDataChanged?()
    }

    private func ensureLoaded() async {
        if initialLoadDone { return }
        if let loadTask {
            await loadTask.value
        } else {
            await loadNow()
        }
    }

    private func applyLoadedSnapshot(_ snapshot: StickyNotesSnapshot) {
        document = snapshot.document
        loadError = snapshot.loadError
        if snapshot.loadError == nil { saveError = nil }
        if let lastColor = document.notes.last?.color {
            lastUsedColor = lastColor
        }
        sceneModel?.notes = document.notes
        sceneModel?.loadError = loadError
        sceneModel?.saveError = saveError
        syncFloatingWindows()
        if isVisible {
            repositionPanel(animated: false)
        }
        onDataChanged?()
    }

    func setEnabled(_ isEnabled: Bool, style: TaskbarStyle, cardSize: StickyCardSize, customCardHeight: CGFloat? = nil) {
        enabled = isEnabled
        if !isEnabled {
            hide(animated: false)
        }
        applyStyle(style, cardSize: cardSize, customCardHeight: customCardHeight)
    }

    // MARK: - Presentation

    func scheduleHover(anchor: NSRect, screen: NSScreen, style: TaskbarStyle,
                       cardSize: StickyCardSize, customCardHeight: CGFloat? = nil, showDelay: TimeInterval) {
        let targetDisplayID = Self.screenDisplayID(screen)
        if mode == .locked && displayID == targetDisplayID { return }
        if mode == .hover && displayID == targetDisplayID {
            anchorRect = anchor
            currentScreen = screen
            stopHoverDismissTimer()
            return
        }
        if hoverSchedule != nil && hoverTargetDisplayID == targetDisplayID {
            anchorRect = anchor
            currentScreen = screen
            return
        }
        cancelHoverSchedule()
        hoverRevision &+= 1
        hoverTargetDisplayID = targetDisplayID
        let revision = hoverRevision
        let delay = panel == nil ? max(0, showDelay) : 0
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hoverRevision == revision else { return }
            self.hoverSchedule = nil
            self.hoverTargetDisplayID = nil
            guard self.mode != .locked else { return }
            let point = NSEvent.mouseLocation
            guard anchor.contains(point), NSEvent.pressedMouseButtons == 0 else { return }
            self.open(at: anchor, on: screen, style: style, cardSize: cardSize,
                      customCardHeight: customCardHeight, mode: .hover)
        }
        hoverSchedule = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelHoverSchedule() {
        hoverRevision &+= 1
        hoverTargetDisplayID = nil
        hoverSchedule?.cancel()
        hoverSchedule = nil
        presentationGeneration &+= 1
    }

    func toggle(at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle,
                cardSize: StickyCardSize, customCardHeight: CGFloat? = nil) {
        cancelHoverSchedule()
        let targetDisplayID = Self.screenDisplayID(screen)
        if mode == .locked && displayID == targetDisplayID {
            hide(animated: true)
            return
        }
        if mode == .hover && displayID == targetDisplayID {
            anchorRect = anchor
            currentScreen = screen
            promoteToLockedOpen()
            return
        }
        open(at: anchor, on: screen, style: style, cardSize: cardSize,
             customCardHeight: customCardHeight, mode: .locked)
    }

    func openLockedAndCreate(at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle,
                             cardSize: StickyCardSize, customCardHeight: CGFloat? = nil) {
        cancelHoverSchedule()
        let targetDisplayID = Self.screenDisplayID(screen)
        if isVisible && displayID == targetDisplayID {
            if mode == .hover { promoteToLockedOpen() }
            createNewNote()
            return
        }
        open(at: anchor, on: screen, style: style, cardSize: cardSize,
             customCardHeight: customCardHeight, mode: .locked, createAfterLoad: true)
    }

    private func open(at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle,
                      cardSize: StickyCardSize, customCardHeight: CGFloat?,
                      mode targetMode: PresentationMode, createAfterLoad: Bool = false) {
        presentationGeneration &+= 1
        let openGen = presentationGeneration
        onWillPresent?()
        if !initialLoadDone {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureLoaded()
                guard self.presentationGeneration == openGen else { return }
                if targetMode == .hover {
                    let point = NSEvent.mouseLocation
                    guard anchor.contains(point), NSEvent.pressedMouseButtons == 0 else { return }
                }
                self.presentNow(at: anchor, on: screen, style: style, cardSize: cardSize,
                                customCardHeight: customCardHeight, mode: targetMode, createNew: createAfterLoad)
            }
            return
        }
        presentNow(at: anchor, on: screen, style: style, cardSize: cardSize,
                   customCardHeight: customCardHeight, mode: targetMode, createNew: createAfterLoad)
    }

    private func presentNow(at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle,
                            cardSize: StickyCardSize, customCardHeight: CGFloat?,
                            mode targetMode: PresentationMode, createNew: Bool) {
        let destinationID = Self.screenDisplayID(screen)
        anchorRect = anchor
        currentScreen = screen
        currentStyle = style
        currentCardSize = cardSize
        currentCustomCardHeight = customCardHeight
        floatingUndoController?.close()
        floatingUndoController = nil
        stopHoverDismissTimer()

        if createNew && loadError == nil {
            appendNewNoteInMemory()
        }

        let existing = (displayID == destinationID) ? panel : nil
        let interruptedPose: (frame: NSRect, alpha: CGFloat)?
        if let existing {
            interruptedPose = interruptMotion(existing) ?? (existing.frame, existing.alphaValue)
        } else {
            teardownPanels(animated: false)
            interruptedPose = nil
        }

        let computed = computePanelLayout(anchor: anchor, screen: screen, cardSize: cardSize, customCardHeight: customCardHeight)
        let targetFrame = computed.frame
        targetPanelFrame = targetFrame
        let p: StickiesPanel
        if let existing {
            p = existing
        } else {
            _ = TaskbarGlassAppearance.isStickiesInstalled
            p = StickiesPanel(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = "Stickies"
            p.level = .popUpMenu
            p.isOpaque = false
            p.backgroundColor = .clear
            p.prefersActiveGlass = style.usesLiquidGlass
            p.appearance = style.appearance
            p.animationBehavior = .none
            p.hasShadow = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            p.onEscape = { [weak self] in self?.handleEscape() }
            p.onOpenSearch = { [weak self] in self?.openSearch() }
            p.onCreateNew = { [weak self] in self?.createNewNote() }
        }

        let model = sceneModel ?? makeSceneModel(style: style, cardSize: cardSize, layout: computed.layout, locked: targetMode == .locked)
        model.notes = document.notes
        model.style = style
        model.cardSize = cardSize
        model.cardBodyHeight = computed.layout.cardBodyHeight
        model.columns = computed.layout.columns
        model.addButtonOnNewRow = computed.layout.addButtonOnNewRow
        model.isLockedOpen = (targetMode == .locked)
        model.loadError = loadError
        model.saveError = saveError
        model.undoState = undoState
        if createNew && loadError == nil, let created = document.notes.last {
            model.pendingFocusRequest = (created.id, UUID())
        }
        sceneModel = model

        let contentChrome: StickiesChrome
        if let existingChrome = chrome, existing != nil {
            contentChrome = existingChrome
        } else {
            let createdChrome = StickiesChrome(frame: NSRect(origin: .zero, size: targetFrame.size), model: model)
            createdChrome.identifier = NSUserInterfaceItemIdentifier("stickies-content")
            chrome = createdChrome
            contentChrome = createdChrome
        }

        panel = p
        displayID = destinationID
        mode = targetMode
        p.allowKeyFocus = (targetMode == .locked)
        p.prefersActiveGlass = style.usesLiquidGlass
        p.appearance = style.appearance
        let plateRect = targetFrame.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset)
        p.ignoresMouseEvents = !plateRect.contains(NSEvent.mouseLocation)

        let token = UUID()
        generation = token

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if p.contentView !== contentChrome { p.contentView = contentChrome }
            p.setFrame(targetFrame, display: true)
            p.alphaValue = 1
            contentChrome.needsLayout = true
            contentChrome.layoutSubtreeIfNeeded()
            if targetMode == .locked {
                NSApp.activate(ignoringOtherApps: true)
                p.orderFrontRegardless()
                p.makeKey()
                restorePendingFocusIfNeeded(in: p)
            } else {
                p.orderFrontRegardless()
            }
            onPresentationChanged?()
            return
        }

        let openingFocusID = model.pendingFocusRequest?.id
        if existing != nil {
            if targetMode == .locked {
                NSApp.activate(ignoringOtherApps: true)
                p.orderFrontRegardless()
                p.makeKey()
                pendingKeyFocusToken = p.isKeyWindow ? nil : token
            } else {
                pendingKeyFocusToken = nil
                p.orderFrontRegardless()
            }
            animate(p, to: targetFrame, alpha: 1,
                    curve: .spring(perceptualDuration: 0.19, bounce: 0.04, fadeDuration: 0.18),
                    from: interruptedPose, content: contentChrome) { [weak self] in
                guard let self, self.generation == token, let panel = self.panel else { return }
                self.finishLockedPresentationFocus(in: panel, token: token, fallbackNoteID: openingFocusID)
            }
            onPresentationChanged?()
            return
        }

        p.contentView = contentChrome
        contentChrome.needsLayout = true
        contentChrome.layoutSubtreeIfNeeded()
        p.alphaValue = 0
        p.setFrame(targetFrame.offsetBy(dx: 0, dy: -10), display: false)
        if targetMode == .locked {
            NSApp.activate(ignoringOtherApps: true)
            p.orderFrontRegardless()
            p.makeKey()
            pendingKeyFocusToken = p.isKeyWindow ? nil : token
        } else {
            pendingKeyFocusToken = nil
            p.orderFrontRegardless()
        }
        animate(p, to: targetFrame, alpha: 1,
                curve: .timing(duration: 0.22, function: CAMediaTimingFunction(controlPoints: 1.0/3, 1, 2.0/3, 1))) { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
            self.finishLockedPresentationFocus(in: panel, token: token, fallbackNoteID: openingFocusID)
        }
        onPresentationChanged?()
    }

    private func finishLockedPresentationFocus(in panel: StickiesPanel, token: UUID, fallbackNoteID: UUID?) {
        let canRetry = pendingKeyFocusToken == token
        pendingKeyFocusToken = nil
        guard mode == .locked else { return }
        if !panel.isKeyWindow, canRetry, NSApp.isActive {
            panel.makeKey()
        }
        if panel.isKeyWindow {
            restorePendingFocusIfNeeded(in: panel, fallbackNoteID: fallbackNoteID)
        } else {
            sceneModel?.pendingFocusRequest = nil
        }
    }

    func promoteToLockedOpen() {
        guard mode == .hover, let panel else { return }
        mode = .locked
        pendingKeyFocusToken = nil
        stopHoverDismissTimer()
        panel.allowKeyFocus = true
        sceneModel?.isLockedOpen = true
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        onPresentationChanged?()
    }

    func hide(animated: Bool = true) {
        cancelHoverSchedule()
        stopHoverDismissTimer()
        guard isVisible || panel != nil || !retiring.isEmpty else { return }
        flushDebouncedSaveAsync()
        clearUndoState()
        mode = .hidden
        displayID = nil
        sceneModel?.isLockedOpen = false
        sceneModel?.pendingFocusRequest = nil
        sceneModel?.isSearchActive = false
        sceneModel?.searchQuery = ""
        sceneModel?.activeSearchEditNoteID = nil
        teardownPanels(animated: animated)
        onPresentationChanged?()
    }

    func hide(on display: UInt32) {
        if displayID == display {
            hide(animated: false)
        }
        for old in retiring where Self.screenDisplayID(old.screen) == display {
            cancelMotion(old)
            old.orderOut(nil)
        }
        retiring.removeAll { !$0.isVisible }
    }

    func updateAnchor(_ anchor: NSRect, on display: UInt32) {
        guard displayID == display else { return }
        anchorRect = anchor
        if let screen = currentScreen ?? NSScreen.screens.first(where: { Self.screenDisplayID($0) == display }) {
            currentScreen = screen
            repositionPanel(animated: false)
        }
    }

    func applyStyle(_ style: TaskbarStyle, cardSize: StickyCardSize, customCardHeight: CGFloat? = nil) {
        let sizeChanged = currentCardSize != cardSize || currentCustomCardHeight != customCardHeight
        currentStyle = style
        currentCardSize = cardSize
        currentCustomCardHeight = customCardHeight
        if let screen = currentScreen {
            let computed = computePanelLayout(anchor: anchorRect, screen: screen, cardSize: cardSize, customCardHeight: customCardHeight)
            chrome?.applyStyle(style, cardSize: cardSize,
                               cardBodyHeight: computed.layout.cardBodyHeight,
                               columns: computed.layout.columns,
                               addButtonOnNewRow: computed.layout.addButtonOnNewRow)
        } else {
            let fallbackHeight = StickyStripLayout.clampedCardHeight(customCardHeight ?? cardSize.cardHeight)
            chrome?.applyStyle(style, cardSize: cardSize, cardBodyHeight: fallbackHeight,
                               columns: 1, addButtonOnNewRow: false)
        }
        for window in ([panel].compactMap { $0 } + retiring) {
            window.prefersActiveGlass = style.usesLiquidGlass
            window.appearance = style.appearance
        }
        syncFloatingWindows()
        if sizeChanged && isVisible {
            repositionPanel(animated: true)
        }
    }

    func reclampFloatingWindows() {
        floatingWindows.values.forEach { $0.clampToVisibleScreens() }
    }

    var presentationFrame: NSRect? {
        guard let panel else { return nil }
        return motions[panel.windowNumber]?.visibleFrame ?? panel.frame
    }

    private var visibleFrame: NSRect? {
        presentationFrame?.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset)
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        visibleFrame?.contains(point) ?? false
    }

    func containsInteraction(at point: NSPoint, on display: UInt32) -> Bool {
        displayID == display && panel?.isVisible == true &&
            visibleFrame?.insetBy(dx: -8, dy: -12).contains(point) == true
    }

    func updateMousePassthrough(at point: NSPoint) {
        guard let panel, panel.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
        panel.ignoresMouseEvents = !(visibleFrame?.contains(point) ?? false)
    }

    func pointerEvent(_ event: NSEvent.EventType?, at point: NSPoint,
                      overButton: Bool, trackingMenu: Bool, hideDelay: TimeInterval) {
        guard isVisible else { return }
        if mode == .locked {
            if (event == .leftMouseDown || event == .rightMouseDown),
               !overButton, !trackingMenu, !presentingModal, !containsPoint(point) {
                hide(animated: true)
            }
            return
        }

        if overButton || containsPoint(point) || trackingMenu {
            hoverOutsideSince = nil
            stopHoverDismissTimer()
        } else {
            startHoverDismissTimer(hideDelay: hideDelay)
        }
    }

    private func startHoverDismissTimer(hideDelay: TimeInterval) {
        guard hoverDismissTimer == nil else { return }
        hoverOutsideSince = nil
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.mode == .hover else {
                    timer.invalidate()
                    self?.hoverDismissTimer = nil
                    self?.hoverOutsideSince = nil
                    return
                }
                let point = NSEvent.mouseLocation
                if self.containsPoint(point) || self.anchorRect.contains(point) {
                    self.hoverOutsideSince = nil
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                if self.hoverOutsideSince == nil { self.hoverOutsideSince = now }
                if now - (self.hoverOutsideSince ?? now) >= hideDelay {
                    timer.invalidate()
                    self.hoverDismissTimer = nil
                    self.hoverOutsideSince = nil
                    self.hide(animated: true)
                }
            }
        }
        hoverDismissTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopHoverDismissTimer() {
        hoverDismissTimer?.invalidate()
        hoverDismissTimer = nil
        hoverOutsideSince = nil
    }

    // MARK: - Note Mutations

    func createNewNote() {
        if !initialLoadDone {
            Task { @MainActor [weak self] in
                await self?.ensureLoaded()
                self?.createNewNote()
            }
            return
        }
        guard loadError == nil else { return }
        if mode == .hover { promoteToLockedOpen() }
        appendNewNoteInMemory()
        if let created = document.notes.last {
            sceneModel?.notes = document.notes
            sceneModel?.pendingFocusRequest = (created.id, UUID())
            if isVisible {
                repositionPanel(animated: true)
            }
            scheduleDebouncedSave()
            onDataChanged?()
        }
    }

    func createNewFloatingNote(near sourceNoteID: UUID? = nil) {
        guard initialLoadDone, loadError == nil, enabled else { return }
        appendNewNoteInMemory()
        guard let lastIdx = document.notes.indices.last else { return }
        let baseRect: NSRect
        if let sourceNoteID, let sourcePanel = floatingWindows[sourceNoteID]?.panel {
            baseRect = sourcePanel.frame.offsetBy(dx: 24, dy: -24)
        } else {
            baseRect = defaultFloatingFrame(forIndex: floatingWindows.count)
        }
        let clamped = StickyFloatingWindowController.clampedFrame(baseRect, on: NSScreen.screens)
        document.notes[lastIdx].floatingFrame = StickyWindowFrame(clamped)
        let createdID = document.notes[lastIdx].id
        sceneModel?.notes = document.notes
        syncFloatingWindows(focusNoteID: createdID)
        if isVisible {
            repositionPanel(animated: true)
        }
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func openSearch() {
        guard !document.notes.isEmpty else { return }
        if mode == .hover { promoteToLockedOpen() }
        guard let sceneModel else { return }
        let wasActive = sceneModel.isSearchActive
        sceneModel.isSearchActive = true
        sceneModel.searchFocusToken = UUID()
        if isVisible && !wasActive {
            repositionPanel(animated: true, focusSearch: true)
        }
    }

    func closeSearch(reposition: Bool = true) {
        guard let sceneModel else { return }
        let wasActive = sceneModel.isSearchActive
        sceneModel.isSearchActive = false
        sceneModel.searchQuery = ""
        sceneModel.activeSearchEditNoteID = nil
        if reposition && isVisible && wasActive {
            repositionPanel(animated: true)
        }
    }

    func updateSearchQuery(_ query: String) {
        sceneModel?.activeSearchEditNoteID = nil
        sceneModel?.searchQuery = query
    }

    func focusFirstMatchingNote() {
        guard let first = sceneModel?.filteredNotes.first else { return }
        if mode == .hover { promoteToLockedOpen() }
        sceneModel?.pendingFocusRequest = (first.id, UUID())
        if let panel {
            restorePendingFocusIfNeeded(in: panel, fallbackNoteID: first.id)
        }
    }

    private func handleEscape() {
        if sceneModel?.isSearchActive == true {
            closeSearch()
        } else {
            hide(animated: true)
        }
    }

    func toggleFloating(noteID: UUID) {
        guard let note = document.notes.first(where: { $0.id == noteID }) else { return }
        if note.floatingFrame != nil {
            dockNote(noteID: noteID)
        } else {
            floatNote(noteID: noteID)
        }
    }

    func floatNote(noteID: UUID) {
        guard loadError == nil,
              let idx = document.notes.firstIndex(where: { $0.id == noteID }) else { return }
        let frame = document.notes[idx].floatingFrame?.cgRect ?? defaultFloatingFrame(forIndex: floatingWindows.count)
        let clamped = StickyFloatingWindowController.clampedFrame(frame, on: NSScreen.screens)
        document.notes[idx].floatingFrame = StickyWindowFrame(clamped)
        document.notes[idx].updatedAt = Date()
        sceneModel?.notes = document.notes
        syncFloatingWindows(focusNoteID: noteID)
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func dockNote(noteID: UUID) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].floatingFrame != nil else { return }
        document.notes[idx].floatingFrame = nil
        document.notes[idx].updatedAt = Date()
        sceneModel?.notes = document.notes
        syncFloatingWindows()
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func updateFloatingFrame(noteID: UUID, frame: NSRect) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].floatingFrame != nil else { return }
        let clamped = StickyFloatingWindowController.clampedFrame(frame, on: NSScreen.screens)
        let wrapped = StickyWindowFrame(clamped)
        guard document.notes[idx].floatingFrame != wrapped else { return }
        document.notes[idx].floatingFrame = wrapped
        scheduleDebouncedSave()
    }

    private func defaultFloatingFrame(forIndex offsetIndex: Int) -> NSRect {
        let visible = (currentScreen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let width = max(StickyWindowFrame.minWidth, currentCardSize.cardWidth + 16)
        let height = StickyStripLayout.clampedCardHeight(currentCustomCardHeight ?? currentCardSize.cardHeight) + 52
        let cascade = CGFloat(offsetIndex % 6) * 26
        let origin = NSPoint(x: visible.maxX - width - 24 - cascade, y: visible.maxY - height - 24 - cascade)
        return StickyFloatingWindowController.clampedFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)),
                                                           on: NSScreen.screens)
    }

    private func syncFloatingWindows(focusNoteID: UUID? = nil) {
        let targetNotes = enabled ? document.notes.filter { $0.floatingFrame != nil } : []
        let targetIDs = Set(targetNotes.map(\.id))

        for id in Array(floatingWindows.keys) where !targetIDs.contains(id) {
            floatingWindows.removeValue(forKey: id)?.close()
        }

        for note in targetNotes {
            guard let storedRect = note.floatingFrame?.cgRect else { continue }
            if let existing = floatingWindows[note.id] {
                existing.update(note: note, style: currentStyle, cardSize: currentCardSize)
                if focusNoteID == note.id {
                    existing.model.focusToken = UUID()
                    existing.show(makeKey: true)
                }
            } else {
                let focusToken = (focusNoteID == note.id) ? UUID() : nil
                let controller = StickyFloatingWindowController(
                    note: note,
                    style: currentStyle,
                    cardSize: currentCardSize,
                    initialFrame: storedRect,
                    focusToken: focusToken
                )
                let noteID = note.id
                controller.onFrameChanged = { [weak self] frame in
                    self?.updateFloatingFrame(noteID: noteID, frame: frame)
                }
                controller.model.onContentChanged = { [weak self] text in
                    self?.updateContent(noteID: noteID, content: text)
                }
                controller.model.onColorChanged = { [weak self] color in
                    self?.updateColor(noteID: noteID, color: color)
                }
                controller.model.onAdjustFontSize = { [weak self] delta in
                    self?.adjustFontSize(noteID: noteID, delta: delta)
                }
                controller.model.onResetFontSize = { [weak self] in
                    self?.resetFontSize(noteID: noteID)
                }
                controller.model.onDockBack = { [weak self] in
                    self?.dockNote(noteID: noteID)
                }
                controller.model.onDelete = { [weak self] in
                    self?.deleteNote(noteID: noteID)
                }
                controller.model.onCreateNew = { [weak self] in
                    self?.createNewFloatingNote(near: noteID)
                }
                controller.model.onFocusConsumed = { [weak controller] token in
                    if controller?.model.focusToken == token {
                        controller?.model.focusToken = nil
                    }
                }
                floatingWindows[noteID] = controller
                controller.show(makeKey: focusNoteID == noteID)
            }
        }
    }

    private func syncFloatingWindow(for note: StickyNote) {
        guard enabled, note.floatingFrame != nil else {
            floatingWindows.removeValue(forKey: note.id)?.close()
            return
        }
        if let existing = floatingWindows[note.id] {
            existing.update(note: note, style: currentStyle, cardSize: currentCardSize)
        } else {
            syncFloatingWindows()
        }
    }

    private func appendNewNoteInMemory() {
        let now = Date()
        let note = StickyNote(id: UUID(), content: "", color: lastUsedColor, createdAt: now, updatedAt: now)
        document.notes.append(note)
        sceneModel?.isSearchActive = false
        sceneModel?.searchQuery = ""
        sceneModel?.activeSearchEditNoteID = nil
        clearUndoState()
    }

    func updateContent(noteID: UUID, content: String) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].content != content else { return }
        document.notes[idx].content = content
        document.notes[idx].updatedAt = Date()
        sceneModel?.notes = document.notes
        syncFloatingWindow(for: document.notes[idx])
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func updateColor(noteID: UUID, color: StickyColor) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].color != color else { return }
        lastUsedColor = color
        document.notes[idx].color = color
        document.notes[idx].updatedAt = Date()
        sceneModel?.notes = document.notes
        syncFloatingWindow(for: document.notes[idx])
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func adjustFontSize(noteID: UUID, delta: Double) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }) else { return }
        let current = Double(document.notes[idx].resolvedFontSize(defaultSize: currentCardSize.fontSize))
        let next = min(StickyNote.fontSizeRange.upperBound, max(StickyNote.fontSizeRange.lowerBound, (current + delta).rounded()))
        guard document.notes[idx].fontSize != next else { return }
        document.notes[idx].fontSize = next
        document.notes[idx].updatedAt = Date()
        sceneModel?.notes = document.notes
        syncFloatingWindow(for: document.notes[idx])
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func resetFontSize(noteID: UUID) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].fontSize != nil else { return }
        document.notes[idx].fontSize = nil
        document.notes[idx].updatedAt = Date()
        sceneModel?.notes = document.notes
        syncFloatingWindow(for: document.notes[idx])
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func previewCardHeight(_ proposedHeight: CGFloat) {
        let clamped = StickyStripLayout.clampedCardHeight(proposedHeight)
        guard currentCustomCardHeight != clamped else { return }
        currentCustomCardHeight = clamped
        guard let panel, let screen = currentScreen else { return }
        let computed = computePanelLayout(anchor: anchorRect, screen: screen, cardSize: currentCardSize, customCardHeight: clamped)
        sceneModel?.cardBodyHeight = computed.layout.cardBodyHeight
        sceneModel?.columns = computed.layout.columns
        sceneModel?.addButtonOnNewRow = computed.layout.addButtonOnNewRow
        cancelMotion(panel)
        targetPanelFrame = computed.frame
        panel.setFrame(computed.frame, display: true)
        chrome?.frame = NSRect(origin: .zero, size: computed.frame.size)
        chrome?.needsLayout = true
    }

    func commitCardHeight(_ proposedHeight: CGFloat?) {
        if let proposedHeight {
            let clamped = StickyStripLayout.clampedCardHeight(proposedHeight)
            previewCardHeight(clamped)
            onCardHeightChanged?(Double(clamped))
        } else {
            currentCustomCardHeight = nil
            onCardHeightChanged?(nil)
            repositionPanel(animated: true)
        }
    }

    func deleteNote(noteID: UUID) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }) else { return }
        let deletedFloatingFrame = floatingWindows[noteID]?.panel.frame
        let removed = document.notes.remove(at: idx)
        if !removed.isEmpty {
            if mode == .hover { promoteToLockedOpen() }
            setUndoState(note: removed, index: idx, floatingAnchorFrame: deletedFloatingFrame)
        } else {
            clearUndoState()
        }
        sceneModel?.notes = document.notes
        syncFloatingWindows()
        if isVisible {
            repositionPanel(animated: true)
        }
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func undoDelete() {
        guard let state = undoState else { return }
        clearUndoState()
        let clamped = min(max(0, state.index), document.notes.count)
        document.notes.insert(state.note, at: clamped)
        sceneModel?.notes = document.notes
        syncFloatingWindows()
        sceneModel?.pendingFocusRequest = (state.note.id, UUID())
        if isVisible {
            repositionPanel(animated: true)
        }
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func reorderNote(noteID: UUID, toIndex: Int) {
        guard let from = document.notes.firstIndex(where: { $0.id == noteID }),
              toIndex >= 0, toIndex < document.notes.count, from != toIndex else { return }
        let moved = document.notes.remove(at: from)
        document.notes.insert(moved, at: toIndex)
        sceneModel?.notes = document.notes
        scheduleDebouncedSave()
        onDataChanged?()
    }

    private func setUndoState(note: StickyNote, index: Int, floatingAnchorFrame: NSRect? = nil) {
        undoExpiryWork?.cancel()
        floatingUndoController?.close()
        floatingUndoController = nil
        let state = (note: note, index: index)
        undoState = state
        sceneModel?.undoState = state
        if let floatingAnchorFrame, !isVisible {
            floatingUndoController = StickyFloatingUndoController(
                anchorFrame: floatingAnchorFrame,
                style: currentStyle,
                onUndo: { [weak self] in self?.undoDelete() },
                onDismiss: { [weak self] in self?.clearUndoState() }
            )
        }
        let work = DispatchWorkItem { [weak self] in
            self?.clearUndoState()
        }
        undoExpiryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    private func clearUndoState() {
        undoExpiryWork?.cancel()
        undoExpiryWork = nil
        floatingUndoController?.close()
        floatingUndoController = nil
        undoState = nil
        sceneModel?.undoState = nil
    }

    // MARK: - Persistence

    private func scheduleDebouncedSave() {
        saveDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveDebounce = nil
            self?.flushDebouncedSaveAsync()
        }
        saveDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    private func flushDebouncedSaveAsync() {
        saveDebounce?.cancel()
        saveDebounce = nil
        guard initialLoadDone, loadError == nil else { return }
        let doc = document
        let previous = inFlightSave
        inFlightSave = Task { [weak self] in
            _ = await previous?.value
            await self?.persist(document: doc)
        }
    }

    func flush() async {
        await ensureLoaded()
        saveDebounce?.cancel()
        saveDebounce = nil
        _ = await inFlightSave?.value
        guard loadError == nil else { return }
        await persist(document: document)
    }

    func flushForTermination() async -> String? {
        await flush()
        return saveError
    }

    private func persist(document doc: StickyNotesDocument) async {
        do {
            let snapshot = try await store.save(doc)
            loadError = snapshot.loadError
            saveError = nil
            sceneModel?.loadError = snapshot.loadError
            sceneModel?.saveError = nil
        } catch {
            if loadError == nil {
                saveError = "Could not save stickies: \(error.localizedDescription)"
                sceneModel?.saveError = saveError
            }
            onDataChanged?()
        }
    }

    // MARK: - Import / Export

    func exportStickies(from parentWindow: NSWindow? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.ensureLoaded()
            guard self.loadError == nil else {
                self.statusMessage = "Export blocked: the stickies file could not be read."
                self.onDataChanged?()
                self.presentErrorAlert(title: "Cannot Export Stickies",
                                       message: self.loadError ?? "The stickies file could not be read.",
                                       on: parentWindow)
                return
            }
            await self.flush()
            self.hide(animated: false)
            self.presentingModal = true
            defer { self.presentingModal = false }

            let savePanel = NSSavePanel()
            savePanel.allowedContentTypes = [.json]
            savePanel.canCreateDirectories = true
            savePanel.nameFieldStringValue = Self.defaultExportFilename()
            savePanel.title = "Export Stickies"

            let response = await self.runModalPanel(savePanel, on: parentWindow)
            guard response == .OK, let url = savePanel.url else { return }
            do {
                let data = try self.document.encode()
                try data.write(to: url, options: .atomic)
                let count = self.document.notes.count
                self.statusMessage = "Exported \(count) \(count == 1 ? "sticky" : "stickies")."
                self.onDataChanged?()
            } catch {
                self.statusMessage = "Export failed: \(error.localizedDescription)"
                self.onDataChanged?()
                self.presentErrorAlert(title: "Export Failed", message: error.localizedDescription, on: parentWindow)
            }
        }
    }

    func importStickies(from parentWindow: NSWindow? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.ensureLoaded()
            await self.flush()
            self.hide(animated: false)
            self.presentingModal = true
            defer { self.presentingModal = false }

            let openPanel = NSOpenPanel()
            openPanel.allowedContentTypes = [.json]
            openPanel.allowsMultipleSelection = false
            openPanel.canChooseDirectories = false
            openPanel.title = "Import Stickies"

            let response = await self.runModalPanel(openPanel, on: parentWindow)
            guard response == .OK, let url = openPanel.url else { return }

            let incoming: StickyNotesDocument
            do {
                let data = try Data(contentsOf: url)
                incoming = try StickyNotesDocument.decode(data)
            } catch {
                self.statusMessage = "Import failed: \(error.localizedDescription)"
                self.onDataChanged?()
                self.presentErrorAlert(title: "Could Not Import Stickies",
                                       message: "The selected file is not a valid Mac Taskbar stickies export. \(error.localizedDescription)",
                                       on: parentWindow)
                return
            }

            let choice = await self.promptImportMode(count: incoming.notes.count,
                                                     allowMerge: self.loadError == nil,
                                                     on: parentWindow)
            guard let mode = choice else { return }
            let result = self.document.importing(incoming, mode: mode)
            do {
                let snapshot = try await self.store.replaceFromImport(result.document)
                self.applyLoadedSnapshot(snapshot)
                self.clearUndoState()
                switch mode {
                case .merge:
                    self.statusMessage = "Merged \(result.addedCount) \(result.addedCount == 1 ? "sticky" : "stickies") (\(result.skippedDuplicates) skipped)."
                case .replace:
                    self.statusMessage = "Replaced stickies with \(result.addedCount) imported \(result.addedCount == 1 ? "sticky" : "stickies")."
                }
                self.onDataChanged?()
            } catch {
                self.statusMessage = "Import failed: \(error.localizedDescription)"
                self.onDataChanged?()
                self.presentErrorAlert(title: "Import Failed", message: error.localizedDescription, on: parentWindow)
            }
        }
    }

    private func runModalPanel(_ modalPanel: NSSavePanel, on parentWindow: NSWindow?) async -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        if let parentWindow, parentWindow.isVisible {
            return await modalPanel.beginSheetModal(for: parentWindow)
        }
        return modalPanel.runModal()
    }

    private func promptImportMode(count: Int, allowMerge: Bool, on parentWindow: NSWindow?) async -> StickyNotesDocument.ImportMode? {
        let alert = NSAlert()
        alert.alertStyle = allowMerge ? .informational : .warning
        alert.messageText = "Import \(count) \(count == 1 ? "sticky" : "stickies")?"
        if allowMerge {
            alert.informativeText = "Merge keeps your existing stickies and adds new ones. Replace All replaces your current stickies with the imported file."
            alert.addButton(withTitle: "Merge")
            alert.addButton(withTitle: "Replace All")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.informativeText = "Your existing stickies file could not be read, so Merge is unavailable. Replace All overwrites that file with the imported stickies."
            alert.addButton(withTitle: "Replace All")
            alert.addButton(withTitle: "Cancel")
        }

        NSApp.activate(ignoringOtherApps: true)
        let response: NSApplication.ModalResponse
        if let parentWindow, parentWindow.isVisible {
            response = await alert.beginSheetModal(for: parentWindow)
        } else {
            response = alert.runModal()
        }
        if allowMerge {
            switch response {
            case .alertFirstButtonReturn: return .merge
            case .alertSecondButtonReturn: return .replace
            default: return nil
            }
        } else {
            return response == .alertFirstButtonReturn ? .replace : nil
        }
    }

    private func presentErrorAlert(title: String, message: String, on parentWindow: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        if let parentWindow, parentWindow.isVisible {
            alert.beginSheetModal(for: parentWindow)
        } else {
            alert.runModal()
        }
    }

    private static func defaultExportFilename() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "MacTaskbar-Stickies-\(formatter.string(from: Date())).json"
    }

    // MARK: - Helpers & Motion

    private func makeSceneModel(style: TaskbarStyle, cardSize: StickyCardSize,
                                layout: StickyStripLayout, locked: Bool) -> StickiesSceneModel {
        let model = StickiesSceneModel(
            notes: document.notes,
            style: style,
            cardSize: cardSize,
            cardBodyHeight: layout.cardBodyHeight,
            columns: layout.columns,
            addButtonOnNewRow: layout.addButtonOnNewRow,
            isLockedOpen: locked,
            loadError: loadError,
            saveError: saveError
        )
        model.onContentChanged = { [weak self] id, text in self?.updateContent(noteID: id, content: text) }
        model.onColorChanged = { [weak self] id, color in self?.updateColor(noteID: id, color: color) }
        model.onDeleteNote = { [weak self] id in self?.deleteNote(noteID: id) }
        model.onUndoDelete = { [weak self] in self?.undoDelete() }
        model.onReorderNote = { [weak self] id, index in self?.reorderNote(noteID: id, toIndex: index) }
        model.onCreateNew = { [weak self] in self?.createNewNote() }
        model.onRequestEditFocus = { [weak self] in self?.promoteToLockedOpen() }
        model.onDismiss = { [weak self] in self?.handleEscape() }
        model.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        model.onAdjustFontSize = { [weak self] id, delta in self?.adjustFontSize(noteID: id, delta: delta) }
        model.onResetFontSize = { [weak self] id in self?.resetFontSize(noteID: id) }
        model.onResizeHeightChanged = { [weak self] height in self?.previewCardHeight(height) }
        model.onResizeHeightEnded = { [weak self] height in self?.commitCardHeight(height) }
        model.onResetCardHeight = { [weak self] in self?.commitCardHeight(nil) }
        model.onToggleFloating = { [weak self] id in self?.toggleFloating(noteID: id) }
        model.onOpenSearch = { [weak self] in self?.openSearch() }
        model.onCloseSearch = { [weak self] in self?.closeSearch() }
        model.onSearchQueryChanged = { [weak self] query in self?.updateSearchQuery(query) }
        model.onSearchSubmit = { [weak self] in self?.focusFirstMatchingNote() }
        model.onFocusConsumed = { [weak self] token in
            guard let self else { return }
            if let panel = self.panel, self.motions[panel.windowNumber] != nil { return }
            if self.sceneModel?.pendingFocusRequest?.token == token {
                self.sceneModel?.pendingFocusRequest = nil
            }
        }
        return model
    }

    private func computePanelLayout(anchor: NSRect, screen: NSScreen,
                                    cardSize: StickyCardSize, customCardHeight: CGFloat? = nil) -> (frame: NSRect, layout: StickyStripLayout) {
        let computed = StickyStripLayout.plateFrame(
            noteCount: document.notes.count,
            cardSize: cardSize,
            customCardHeight: customCardHeight,
            anchor: anchor,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame
        )
        var plateFrame = computed.frame
        var extraHeight: CGFloat = 0
        if sceneModel?.isSearchActive == true && !document.notes.isEmpty {
            extraHeight += 38
        }
        if loadError != nil || saveError != nil {
            extraHeight += 40
        }
        if extraHeight > 0 {
            let maxPlateH = max(220, screen.visibleFrame.height - StickyStripLayout.screenMargin * 2)
            plateFrame.size.height = min(maxPlateH, plateFrame.size.height + extraHeight)
            let maxY = max(screen.visibleFrame.minY + StickyStripLayout.screenMargin,
                           screen.visibleFrame.maxY - plateFrame.size.height - StickyStripLayout.screenMargin)
            plateFrame.origin.y = min(plateFrame.origin.y, maxY).rounded()
        }
        let windowFrame = plateFrame.insetBy(dx: -PreviewChrome.shadowInset, dy: -PreviewChrome.shadowInset)
        return (windowFrame, computed.layout)
    }

    private func repositionPanel(animated: Bool, focusSearch: Bool = false) {
        guard let panel, let screen = currentScreen else { return }
        let computed = computePanelLayout(anchor: anchorRect, screen: screen,
                                          cardSize: currentCardSize, customCardHeight: currentCustomCardHeight)
        sceneModel?.cardBodyHeight = computed.layout.cardBodyHeight
        sceneModel?.columns = computed.layout.columns
        sceneModel?.addButtonOnNewRow = computed.layout.addButtonOnNewRow
        let targetFrame = computed.frame
        let currentTarget = targetPanelFrame ?? panel.frame
        guard !targetFrame.equalTo(currentTarget) else { return }
        targetPanelFrame = targetFrame

        let searchFocused = focusSearch || isSearchResponder(in: panel)
        let focusedEditor = searchFocused ? nil : (panel.firstResponder as? StickyMarkdownTextView)
        let focusedRange = focusedEditor?.selectedRange()
        let pendingFocusID = sceneModel?.pendingFocusRequest?.id
        let shouldRestoreFocus = (mode == .locked)

        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            cancelMotion(panel)
            panel.setFrame(targetFrame, display: true)
            chrome?.frame = NSRect(origin: .zero, size: targetFrame.size)
            chrome?.needsLayout = true
            chrome?.layoutSubtreeIfNeeded()
            if shouldRestoreFocus {
                restoreEditorOrPendingFocus(in: panel, pendingID: pendingFocusID, searchFocused: searchFocused,
                                            editor: focusedEditor, range: focusedRange)
            }
            return
        }

        let interrupted = interruptMotion(panel) ?? (panel.frame, panel.alphaValue)
        let token = UUID()
        generation = token
        animate(panel, to: targetFrame, alpha: 1,
                curve: .spring(perceptualDuration: 0.19, bounce: 0.04, fadeDuration: 0.18),
                from: interrupted, content: chrome) { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
            if shouldRestoreFocus {
                self.restoreEditorOrPendingFocus(in: panel, pendingID: pendingFocusID, searchFocused: searchFocused,
                                                 editor: focusedEditor, range: focusedRange)
            }
        }
        if shouldRestoreFocus {
            restoreEditorOrPendingFocus(in: panel, pendingID: pendingFocusID, searchFocused: searchFocused,
                                        editor: focusedEditor, range: focusedRange)
        }
    }

    private func restorePendingFocusIfNeeded(in panel: StickiesPanel, fallbackNoteID: UUID? = nil) {
        guard let targetID = sceneModel?.pendingFocusRequest?.id ?? fallbackNoteID,
              let tv = findEditor(for: targetID, in: panel.contentView) else { return }
        if panel.firstResponder !== tv {
            panel.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
        }
        if sceneModel?.pendingFocusRequest?.id == targetID {
            sceneModel?.pendingFocusRequest = nil
        }
    }

    private func restoreEditorOrPendingFocus(in panel: StickiesPanel, pendingID: UUID?, searchFocused: Bool,
                                             editor: StickyMarkdownTextView?, range: NSRange?) {
        let targetPendingID = sceneModel?.pendingFocusRequest?.id ?? pendingID
        if let targetPendingID,
           let tv = findEditor(for: targetPendingID, in: panel.contentView) {
            panel.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            if motions[panel.windowNumber] == nil, sceneModel?.pendingFocusRequest?.id == targetPendingID {
                sceneModel?.pendingFocusRequest = nil
            }
            return
        }
        if searchFocused, sceneModel?.isSearchActive == true,
           let searchField = findSearchField(in: panel.contentView) {
            panel.makeFirstResponder(searchField)
            return
        }
        if let editor, editor.window === panel {
            panel.makeFirstResponder(editor)
            if let range {
                let len = (editor.string as NSString).length
                let loc = min(range.location, len)
                editor.setSelectedRange(NSRange(location: loc, length: min(range.length, len - loc)))
            }
        }
    }

    private func isSearchResponder(in panel: StickiesPanel) -> Bool {
        guard let searchField = findSearchField(in: panel.contentView) else { return false }
        if panel.firstResponder === searchField { return true }
        if let text = panel.firstResponder as? NSText {
            return searchField.currentEditor() === text
        }
        return false
    }

    private func findSearchField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.accessibilityIdentifier() == "stickies-search-input" {
            return field
        }
        for subview in view.subviews {
            if let found = findSearchField(in: subview) { return found }
        }
        return nil
    }

    private func findEditor(for noteID: UUID, in view: NSView?) -> StickyMarkdownTextView? {
        guard let view else { return nil }
        let targetIdentifier = "sticky-editor-\(noteID.uuidString)"
        if let tv = view as? StickyMarkdownTextView, tv.accessibilityIdentifier() == targetIdentifier {
            return tv
        }
        for subview in view.subviews {
            if let found = findEditor(for: noteID, in: subview) { return found }
        }
        return nil
    }

    private func cancelMotion(_ panel: StickiesPanel) {
        motions.removeValue(forKey: panel.windowNumber)?.cancel()
    }

    private func interruptMotion(_ panel: StickiesPanel) -> (frame: NSRect, alpha: CGFloat)? {
        motions.removeValue(forKey: panel.windowNumber)?.interrupt()
    }

    private func animate(_ panel: StickiesPanel, to frame: NSRect, alpha: CGFloat, curve: PanelMotionCurve,
                         from: (frame: NSRect, alpha: CGFloat)? = nil, content: NSView? = nil,
                         completion: @escaping () -> Void) {
        cancelMotion(panel)
        let number = panel.windowNumber
        motions[number] = PanelMotion(panel: panel, to: frame, alpha: alpha, curve: curve,
                                      from: from, content: content) { [weak self] in
            self?.motions[number] = nil
            completion()
        }
    }

    private func teardownPanels(animated: Bool) {
        generation = UUID()
        pendingKeyFocusToken = nil
        targetPanelFrame = nil
        if !animated {
            retiring.forEach { cancelMotion($0); $0.orderOut(nil) }
            retiring.removeAll()
        }
        guard let old = panel else { return }
        panel = nil
        chrome = nil
        cancelMotion(old)
        old.allowKeyFocus = false
        old.ignoresMouseEvents = true
        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            old.orderOut(nil)
            return
        }
        retiring.append(old)
        animate(old, to: old.frame.offsetBy(dx: 0, dy: -8), alpha: 0,
                curve: .timing(duration: 0.16, function: CAMediaTimingFunction(controlPoints: 1.0/3, 0, 2.0/3, 1.0/3))) { [weak self] in
            old.orderOut(nil)
            self?.retiring.removeAll { $0 === old }
        }
    }

    private static func screenDisplayID(_ screen: NSScreen?) -> UInt32? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
