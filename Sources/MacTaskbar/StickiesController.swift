import AppKit
import QuartzCore
import TaskbarCore

@MainActor final class StickiesPanel: NSPanel {
    var prefersActiveGlass = false
    var allowKeyFocus = false
    var onPanelKey: ((NSEvent) -> Bool)?
    var onEscape: (() -> Void)?
    var onOpenSearch: (() -> Void)?
    var onCreateNew: (() -> Void)?

    private var restingCollectionBehavior: NSWindow.CollectionBehavior?
    private var spaceMoveToken: UInt64 = 0

    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if !allowKeyFocus && (event.type == .keyDown || event.type == .keyUp) {
            return
        }
        if event.type == .keyDown, onPanelKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard allowKeyFocus else { return false }
        let command = LocalKeyEquivalentMenu.command(for: event)
        if let onOpenSearch, command == "f" {
            onOpenSearch()
            return true
        }
        if let onCreateNew, command == "n" {
            onCreateNew()
            return true
        }
        if super.performKeyEquivalent(with: event) { return true }
        if let editor = firstResponder as? NSTextView, !editor.hasMarkedText() {
            return LocalKeyEquivalentMenu.performStandardEdit(with: event, on: editor)
        }
        return false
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
    private(set) var floatingWindows: [UUID: StickyFloatingWindowController] = [:]
    private var retiringFloatingWindows: [UUID: StickyFloatingWindowController] = [:]
    private var enabled = true
    private var generation = UUID()
    private var presentationGeneration: UInt64 = 0
    private var presentationCompletionWork: DispatchWorkItem?
    private var idleReleaseWork: DispatchWorkItem?
    private var isAnimatingOut = false
    private var targetPanelFrame: NSRect?
    private var lastVisibleDisplayID: UInt32?
    private var handoffMotion: PanelMotion?
    private var handoffMotionDestination: NSRect?
    private var currentStyle = TaskbarStyle()
    private var currentCardSize: StickyCardSize = .standard
    private var currentCustomCardHeight: CGFloat?
    private var anchorRect = NSRect.zero
    private var currentScreen: NSScreen?
    private var lastUsedColor: StickyColor = .yellow

    private var hoverSchedule: DispatchWorkItem?
    private var hoverTargetDisplayID: UInt32?
    private var hoverRevision = 0
    private var hoverDismissWork: DispatchWorkItem?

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
            _ = handoffMotion?.interrupt()
            handoffMotion = nil
            handoffMotionDestination = nil
            hoverSchedule?.cancel()
            hoverDismissWork?.cancel()
            presentationCompletionWork?.cancel()
            idleReleaseWork?.cancel()
            focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
            workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
            floatingWindows.values.forEach { $0.close(animated: false) }
            floatingWindows.removeAll()
            retiringFloatingWindows.values.forEach { $0.close(animated: false) }
            retiringFloatingWindows.removeAll()
            panel?.orderOut(nil)
            panel = nil
            chrome = nil
            sceneModel = nil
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
        sceneModel?.setNotes(document.notes)
        sceneModel?.loadError = loadError
        sceneModel?.saveError = saveError
        syncFloatingWindows(animated: false)
        if isVisible {
            repositionPanel()
        }
        onDataChanged?()
    }

    func setEnabled(_ isEnabled: Bool, style: TaskbarStyle, cardSize: StickyCardSize, customCardHeight: CGFloat? = nil) {
        enabled = isEnabled
        if !isEnabled {
            flushPendingFloatingFrames()
            flushDebouncedSaveAsync()
            hide(animated: false)
            retiringFloatingWindows.values.forEach { $0.close(animated: false) }
            retiringFloatingWindows.removeAll()
            releasePanel()
        }
        applyStyle(style, cardSize: cardSize, customCardHeight: customCardHeight)
    }

    private func releasePanel() {
        panel?.orderOut(nil)
        _ = handoffMotion?.interrupt()
        handoffMotion = nil
        handoffMotionDestination = nil
        idleReleaseWork?.cancel()
        idleReleaseWork = nil
        generation = UUID()
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        isAnimatingOut = false
        pendingKeyFocusToken = nil
        targetPanelFrame = nil
        lastVisibleDisplayID = nil
        panel = nil
        chrome = nil
        sceneModel = nil
    }

    private func stopHandoffMotion(restoreContent: Bool) {
        let hadMotion = handoffMotion != nil || handoffMotionDestination != nil
        let restoredFrame = handoffMotionDestination ?? targetPanelFrame
        if let motion = handoffMotion {
            _ = motion.interrupt()
            handoffMotion = nil
        }
        handoffMotionDestination = nil
        guard hadMotion, restoreContent, let panel, let chrome else { return }
        if panel.isVisible {
            panel.disableScreenUpdatesUntilFlush()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = chrome.layer {
            layer.removeAnimation(forKey: "stickies-handoff-close-position")
            layer.removeAnimation(forKey: "stickies-handoff-close-opacity")
            layer.transform = CATransform3DIdentity
            layer.opacity = 1
            layer.anchorPoint = .zero
            layer.position = .zero
        }
        if let restoredFrame, !panel.frame.equalTo(restoredFrame) {
            panel.setFrame(restoredFrame, display: false)
        }
        if panel.contentView !== chrome {
            chrome.removeFromSuperview()
            panel.contentView = chrome
        }
        chrome.frame = NSRect(origin: .zero, size: panel.frame.size)
        chrome.clearCrossHandoffContentFade()
        CATransaction.commit()
    }

    private func settleHandoffMotion() {
        guard handoffMotion != nil || handoffMotionDestination != nil else { return }
        let destination = handoffMotionDestination ?? targetPanelFrame
        stopHandoffMotion(restoreContent: true)
        guard let panel, let chrome else { return }
        panel.disableScreenUpdatesUntilFlush()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let destination {
            panel.setFrame(destination, display: false)
        }
        chrome.frame = NSRect(origin: .zero, size: panel.frame.size)
        chrome.needsLayout = true
        chrome.layoutSubtreeIfNeeded()
        panel.alphaValue = 1
        let plateRect = Self.plateRect(forWindowFrame: panel.frame)
        panel.ignoresMouseEvents = !plateRect.contains(NSEvent.mouseLocation)
        CATransaction.commit()
    }

    // MARK: - Presentation

    func scheduleHover(anchor: NSRect, screen: NSScreen, style: TaskbarStyle,
                       cardSize: StickyCardSize, customCardHeight: CGFloat? = nil, showDelay: TimeInterval,
                       handoffFrom: HoverPopoverPose? = nil) {
        let targetDisplayID = Self.screenDisplayID(screen)
        if mode == .locked && displayID == targetDisplayID { return }
        if mode == .hover && displayID == targetDisplayID {
            anchorRect = anchor
            currentScreen = screen
            stopHoverDismiss()
            return
        }
        if hoverSchedule != nil && hoverTargetDisplayID == targetDisplayID && handoffFrom == nil {
            anchorRect = anchor
            currentScreen = screen
            return
        }
        cancelHoverSchedule()
        hoverRevision &+= 1
        hoverTargetDisplayID = targetDisplayID
        let revision = hoverRevision
        if let handoffFrom {
            hoverTargetDisplayID = nil
            guard mode != .locked, NSEvent.pressedMouseButtons == 0 else { return }
            open(at: anchor, on: screen, style: style, cardSize: cardSize,
                 customCardHeight: customCardHeight, mode: .hover, handoffFrom: handoffFrom)
            return
        }
        let delay = isVisible ? 0 : max(0, showDelay)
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
                      mode targetMode: PresentationMode, createAfterLoad: Bool = false,
                      handoffFrom: HoverPopoverPose? = nil) {
        presentationGeneration &+= 1
        let openGen = presentationGeneration
        onWillPresent?()
        if !initialLoadDone {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureLoaded()
                guard self.presentationGeneration == openGen else { return }
                if targetMode == .hover {
                    guard NSEvent.pressedMouseButtons == 0 else { return }
                    if handoffFrom == nil {
                        guard anchor.contains(NSEvent.mouseLocation) else { return }
                    }
                }
                self.presentNow(at: anchor, on: screen, style: style, cardSize: cardSize,
                                customCardHeight: customCardHeight, mode: targetMode, createNew: createAfterLoad,
                                handoffFrom: handoffFrom)
            }
            return
        }
        presentNow(at: anchor, on: screen, style: style, cardSize: cardSize,
                   customCardHeight: customCardHeight, mode: targetMode, createNew: createAfterLoad,
                   handoffFrom: handoffFrom)
    }

    private func presentNow(at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle,
                            cardSize: StickyCardSize, customCardHeight: CGFloat?,
                            mode targetMode: PresentationMode, createNew: Bool,
                            handoffFrom: HoverPopoverPose? = nil) {
        let destinationID = Self.screenDisplayID(screen)
        let previousDisplayID = displayID
        let wasVisible = isVisible
        let wasAnimatingOut = isAnimatingOut
        let interruptedPose = wasAnimatingOut ? chrome?.presentationMotionState : nil
        stopHandoffMotion(restoreContent: true)
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        idleReleaseWork?.cancel()
        idleReleaseWork = nil
        isAnimatingOut = false
        anchorRect = anchor
        currentScreen = screen
        currentStyle = style
        currentCardSize = cardSize
        currentCustomCardHeight = customCardHeight
        stopHoverDismiss()

        if wasAnimatingOut {
            clearUndoState()
            sceneModel?.requestFocus(noteID: nil)
            sceneModel?.isSearchActive = false
            sceneModel?.searchQuery = ""
            sceneModel?.activeSearchEditNoteID = nil
            chrome?.resetTransientPresentationState()
            if let panel, panel.firstResponder != nil {
                panel.makeFirstResponder(nil)
            }
        }

        if createNew && loadError == nil {
            appendNewNoteInMemory()
        }

        let computed = computePanelLayout(anchor: anchor, screen: screen, cardSize: cardSize, customCardHeight: customCardHeight)
        let targetFrame = computed.frame
        targetPanelFrame = targetFrame

        let p: StickiesPanel
        if let existing = panel {
            p = existing
        } else {
            _ = TaskbarGlassAppearance.isStickiesInstalled
            p = StickiesPanel(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = L10n.tr("Stickies")
            p.level = .popUpMenu
            p.isOpaque = false
            p.backgroundColor = .clear
            p.prefersActiveGlass = style.usesLiquidGlass
            p.appearance = style.appearance
            p.animationBehavior = .none
            p.hasShadow = false
            p.isReleasedWhenClosed = false
            p.acceptsMouseMovedEvents = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            p.onEscape = { [weak self] in self?.handleEscape() }
            p.onOpenSearch = { [weak self] in self?.openSearch() }
            p.onCreateNew = { [weak self] in self?.createNewNote() }
        }

        let model = sceneModel ?? makeSceneModel(style: style, cardSize: cardSize, layout: computed.layout, locked: targetMode == .locked)
        model.setNotes(document.notes)
        if model.style != style { model.style = style }
        if model.cardSize != cardSize { model.cardSize = cardSize }
        model.applyLayout(computed.layout)
        if model.isLockedOpen != (targetMode == .locked) { model.isLockedOpen = (targetMode == .locked) }
        if model.loadError != loadError { model.loadError = loadError }
        if model.saveError != saveError { model.saveError = saveError }
        if model.undoState?.note != undoState?.note { model.undoState = undoState }
        if createNew && loadError == nil, let created = document.notes.last {
            model.requestFocus(noteID: created.id)
        }
        sceneModel = model

        let contentChrome: StickiesChrome
        if let existingChrome = chrome {
            contentChrome = existingChrome
        } else {
            let createdChrome = StickiesChrome(frame: NSRect(origin: .zero, size: targetFrame.size), model: model)
            createdChrome.identifier = NSUserInterfaceItemIdentifier("stickies-content")
            chrome = createdChrome
            contentChrome = createdChrome
        }

        if p.contentView !== contentChrome {
            p.contentView = contentChrome
        }

        panel = p
        displayID = destinationID
        lastVisibleDisplayID = destinationID
        mode = targetMode
        p.allowKeyFocus = (targetMode == .locked)
        p.prefersActiveGlass = style.usesLiquidGlass
        p.appearance = style.appearance
        p.alphaValue = 1
        let plateRect = Self.plateRect(forWindowFrame: targetFrame)
        p.ignoresMouseEvents = !plateRect.contains(NSEvent.mouseLocation)

        let token = UUID()
        generation = token
        let openingFocusID = model.focusedNoteID
        let openingFocusRevision = model.focusRequestRevision
        let alreadyOnDisplay = wasVisible && previousDisplayID == destinationID && p.isVisible

        if let handoffFrom, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !alreadyOnDisplay {
            contentChrome.setPresentationPose(opacity: 1, translationY: 0)
            let sourceFrame = handoffFrom.motionSourceWindowFrame(
                forTargetWindowFrame: targetFrame.integral,
                plateInsets: Self.plateInsets
            )
            let replacement = (p.contentView === contentChrome) ? nil : contentChrome
            if replacement != nil {
                contentChrome.removeFromSuperview()
            }
            handoffMotionDestination = targetFrame.integral
            handoffMotion = PanelMotion(
                panel: p,
                to: targetFrame,
                alpha: 1,
                curve: HoverPopoverMotion.handoffCurve(from: handoffFrom.plateFrame, to: plateRect),
                from: (frame: sourceFrame, alpha: handoffFrom.alpha),
                content: replacement
            ) { [weak self] in
                guard let self else { return }
                self.handoffMotion = nil
                self.handoffMotionDestination = nil
                guard self.generation == token, let panel = self.panel else { return }
                self.updateMousePassthrough(at: NSEvent.mouseLocation)
                self.finishLockedPresentationFocus(
                    in: panel,
                    token: token,
                    fallbackNoteID: openingFocusID,
                    openingFocusRevision: openingFocusRevision
                )
            }
            contentChrome.animateCrossHandoffContentFadeIn()
            if targetMode == .locked {
                NSApp.activate(ignoringOtherApps: true)
                p.orderFrontRegardless()
                p.makeKey()
                pendingKeyFocusToken = p.isKeyWindow ? nil : token
            } else {
                pendingKeyFocusToken = nil
                p.orderFrontRegardless()
            }
            onPresentationChanged?()
            return
        }

        contentChrome.clearCrossHandoffContentFade()

        if !alreadyOnDisplay || !p.frame.equalTo(targetFrame) {
            p.setFrame(targetFrame, display: alreadyOnDisplay)
            contentChrome.frame = NSRect(origin: .zero, size: targetFrame.size)
            contentChrome.needsLayout = true
            contentChrome.layoutSubtreeIfNeeded()
        }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || alreadyOnDisplay {
            contentChrome.setPresentationPose(opacity: 1, translationY: 0)
            if targetMode == .locked {
                NSApp.activate(ignoringOtherApps: true)
                p.orderFrontRegardless()
                p.makeKey()
                restorePendingFocusIfNeeded(in: p, fallbackNoteID: openingFocusID)
            } else {
                p.orderFrontRegardless()
            }
            onPresentationChanged?()
            return
        }

        let startOpacity: Float = interruptedPose?.opacity ?? 0
        let startY: CGFloat = interruptedPose?.translationY ?? -10
        contentChrome.setPresentationPose(opacity: startOpacity, translationY: startY)
        if targetMode == .locked {
            NSApp.activate(ignoringOtherApps: true)
            p.orderFrontRegardless()
            p.makeKey()
            pendingKeyFocusToken = p.isKeyWindow ? nil : token
        } else {
            pendingKeyFocusToken = nil
            p.orderFrontRegardless()
        }

        let openDuration: TimeInterval = 0.20
        contentChrome.animatePresentation(
            fromOpacity: startOpacity,
            toOpacity: 1,
            fromY: startY,
            toY: 0,
            duration: openDuration,
            timing: CAMediaTimingFunction(controlPoints: 1.0 / 3, 1, 2.0 / 3, 1)
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, let panel = self.panel else { return }
            self.presentationCompletionWork = nil
            self.finishLockedPresentationFocus(in: panel, token: token,
                                               fallbackNoteID: openingFocusID,
                                               openingFocusRevision: openingFocusRevision)
        }
        presentationCompletionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + openDuration, execute: work)
        onPresentationChanged?()
    }

    private func finishLockedPresentationFocus(in panel: StickiesPanel, token: UUID,
                                               fallbackNoteID: UUID?, openingFocusRevision: UInt64) {
        let canRetry = pendingKeyFocusToken == token
        pendingKeyFocusToken = nil
        guard mode == .locked else { return }
        if !panel.isKeyWindow, canRetry, NSApp.isActive {
            panel.makeKey()
        }
        if panel.isKeyWindow {
            let unconsumed = sceneModel?.focusRequestRevision == openingFocusRevision &&
                !isSearchResponder(in: panel) &&
                !(panel.firstResponder is StickyMarkdownTextView)
            restorePendingFocusIfNeeded(in: panel, fallbackNoteID: unconsumed ? fallbackNoteID : nil)
        } else {
            sceneModel?.requestFocus(noteID: nil)
        }
    }

    func promoteToLockedOpen() {
        guard mode == .hover, let panel else { return }
        settleHandoffMotion()
        mode = .locked
        pendingKeyFocusToken = nil
        stopHoverDismiss()
        panel.allowKeyFocus = true
        sceneModel?.isLockedOpen = true
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        onPresentationChanged?()
    }

    func dismissForHandoff() {
        cancelHoverSchedule()
        stopHoverDismiss()
        let hadVisibleState = isVisible || isAnimatingOut || panel?.isVisible == true
        flushDebouncedSaveAsync()
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        mode = .hidden
        displayID = nil
        pendingKeyFocusToken = nil
        targetPanelFrame = nil
        generation = UUID()
        finalizeHiddenState(orderOut: true)
        if hadVisibleState {
            onPresentationChanged?()
        }
    }

    func hide(animated: Bool = true) {
        cancelHoverSchedule()
        stopHoverDismiss()
        guard isVisible || isAnimatingOut || panel?.isVisible == true else { return }
        if isAnimatingOut && animated && panel?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return
        }
        let activeHandoffDestination = handoffMotionDestination ?? targetPanelFrame
        flushDebouncedSaveAsync()
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        mode = .hidden
        displayID = nil
        pendingKeyFocusToken = nil
        targetPanelFrame = nil

        let hideToken = UUID()
        generation = hideToken
        guard let panel else {
            finalizeHiddenState(orderOut: false)
            onPresentationChanged?()
            return
        }

        panel.allowKeyFocus = false
        panel.ignoresMouseEvents = true

        if !animated || !panel.isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finalizeHiddenState(orderOut: true)
            onPresentationChanged?()
            return
        }

        let closeDuration: TimeInterval = 0.16
        let closeTiming = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1.0 / 3)
        if let motion = handoffMotion {
            let liveFrame = motion.visibleFrame
            let liveAlpha = motion.visibleAlpha
            let dest = activeHandoffDestination ?? panel.frame
            _ = motion.interrupt()
            handoffMotion = nil
            handoffMotionDestination = dest
            isAnimatingOut = true
            if let layer = chrome?.layer {
                let sx = liveFrame.width / max(1, dest.width)
                let sy = liveFrame.height / max(1, dest.height)
                let startPos = NSPoint(x: liveFrame.minX - panel.frame.minX, y: liveFrame.minY - panel.frame.minY)
                let endPos = NSPoint(x: startPos.x, y: startPos.y - 8)
                let frozenScale = CATransform3DMakeScale(sx, sy, 1)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.anchorPoint = .zero
                layer.transform = frozenScale
                layer.position = endPos
                layer.opacity = 0
                CATransaction.commit()

                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = startPos
                move.toValue = endPos
                move.duration = closeDuration
                move.timingFunction = closeTiming
                move.fillMode = .forwards
                move.isRemovedOnCompletion = false
                ShelfMotionRate.configure(move)

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = liveAlpha
                fade.toValue = 0
                fade.duration = closeDuration
                fade.timingFunction = closeTiming
                fade.fillMode = .forwards
                fade.isRemovedOnCompletion = false
                ShelfMotionRate.configure(fade)

                layer.add(move, forKey: "stickies-handoff-close-position")
                layer.add(fade, forKey: "stickies-handoff-close-opacity")
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.mode == .hidden, self.generation == hideToken else { return }
                self.finalizeHiddenState(orderOut: true)
            }
            presentationCompletionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + closeDuration, execute: work)
            onPresentationChanged?()
            return
        }

        let startPose = chrome?.presentationMotionState ?? (opacity: Float(1), translationY: CGFloat(0))
        isAnimatingOut = true
        chrome?.animatePresentation(
            fromOpacity: startPose.opacity,
            toOpacity: 0,
            fromY: startPose.translationY,
            toY: -8,
            duration: closeDuration,
            timing: closeTiming
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .hidden, self.generation == hideToken else { return }
            self.finalizeHiddenState(orderOut: true)
        }
        presentationCompletionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + closeDuration, execute: work)
        onPresentationChanged?()
    }

    private func finalizeHiddenState(orderOut: Bool) {
        if let panel {
            panel.allowKeyFocus = false
            panel.ignoresMouseEvents = true
            if panel.firstResponder != nil {
                panel.makeFirstResponder(nil)
            }
            if orderOut {
                panel.orderOut(nil)
            }
        }
        stopHandoffMotion(restoreContent: true)
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        idleReleaseWork?.cancel()
        idleReleaseWork = nil
        isAnimatingOut = false
        if orderOut {
            lastVisibleDisplayID = nil
        }
        clearUndoState()
        sceneModel?.isLockedOpen = false
        sceneModel?.requestFocus(noteID: nil)
        sceneModel?.isSearchActive = false
        sceneModel?.searchQuery = ""
        sceneModel?.activeSearchEditNoteID = nil
        chrome?.resetTransientPresentationState()
        chrome?.setPresentationPose(opacity: 1, translationY: 0)
        if orderOut, mode == .hidden, !isAnimatingOut, enabled {
            idleReleaseWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.idleReleaseWork = nil
                    guard self.mode == .hidden, !self.isAnimatingOut,
                          self.panel?.isVisible == false else { return }
                    self.releasePanel()
                }
            }
            idleReleaseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
        }
    }

    func hide(on display: UInt32) {
        if displayID == display {
            hide(animated: false)
        } else if let panel, Self.screenDisplayID(panel.screen) == display {
            generation = UUID()
            finalizeHiddenState(orderOut: true)
        }
    }

    func updateAnchor(_ anchor: NSRect, on display: UInt32) {
        guard displayID == display, isVisible else { return }
        anchorRect = anchor
        if let screen = currentScreen ?? NSScreen.screens.first(where: { Self.screenDisplayID($0) == display }) {
            currentScreen = screen
            repositionPanel()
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
                               addButtonOnNewRow: computed.layout.addButtonOnNewRow,
                               needsVerticalScroll: computed.layout.needsVerticalScroll)
        } else {
            let fallbackHeight = StickyStripLayout.clampedCardHeight(customCardHeight ?? cardSize.cardHeight)
            chrome?.applyStyle(style, cardSize: cardSize, cardBodyHeight: fallbackHeight,
                               columns: 1, addButtonOnNewRow: false, needsVerticalScroll: false)
        }
        if let panel {
            panel.prefersActiveGlass = style.usesLiquidGlass
            panel.appearance = style.appearance
        }
        syncFloatingWindows()
        if sizeChanged && isVisible {
            repositionPanel()
        }
    }

    func reclampFloatingWindows() {
        floatingWindows.values.forEach { $0.clampToVisibleScreens() }
    }

    private static let plateInsets = NSEdgeInsets(
        top: PreviewChrome.shadowInset,
        left: PreviewChrome.shadowInset,
        bottom: PreviewChrome.shadowInset + StickiesChrome.motionBottomSlack,
        right: PreviewChrome.shadowInset
    )

    var presentationFrame: NSRect? {
        handoffMotion?.visibleFrame ?? panel?.frame
    }

    private var visibleFrame: NSRect? {
        if let handoffMotion, let dest = handoffMotionDestination {
            return HoverPopoverPose.livePlateFrame(
                visualWindowFrame: handoffMotion.visibleFrame,
                restingWindowFrame: dest,
                plateInsets: Self.plateInsets
            )
        }
        return panel.map { Self.plateRect(forWindowFrame: $0.frame) }
    }

    func visiblePlatePose(on displayID: UInt32) -> HoverPopoverPose? {
        guard let panel, panel.isVisible else { return nil }
        if let motion = handoffMotion, let dest = handoffMotionDestination {
            guard isVisible && self.displayID == displayID else { return nil }
            let plate = HoverPopoverPose.livePlateFrame(
                visualWindowFrame: motion.visibleFrame,
                restingWindowFrame: dest,
                plateInsets: Self.plateInsets
            )
            let alpha = motion.visibleAlpha
            guard !plate.isEmpty, alpha > 0.001 else { return nil }
            return HoverPopoverPose(plateFrame: plate, alpha: alpha)
        }
        let matchesDisplay = (isVisible && self.displayID == displayID) ||
            (isAnimatingOut && lastVisibleDisplayID == displayID)
        guard matchesDisplay else { return nil }
        if isAnimatingOut, let dest = handoffMotionDestination, let chrome, panel.contentView !== chrome, let layer = chrome.layer {
            let source = layer.presentation() ?? layer
            let visualFrame = NSRect(
                x: panel.frame.minX + source.position.x,
                y: panel.frame.minY + source.position.y,
                width: dest.width * source.transform.m11,
                height: dest.height * source.transform.m22
            )
            let livePlate = HoverPopoverPose.livePlateFrame(
                visualWindowFrame: visualFrame,
                restingWindowFrame: dest,
                plateInsets: Self.plateInsets
            )
            let liveAlpha = CGFloat(source.opacity) * panel.alphaValue
            guard !livePlate.isEmpty, liveAlpha > 0.001 else { return nil }
            return HoverPopoverPose(plateFrame: livePlate, alpha: liveAlpha)
        }
        let basePlate = Self.plateRect(forWindowFrame: panel.frame)
        let motionState = chrome?.presentationMotionState ?? (opacity: Float(panel.alphaValue), translationY: 0)
        let livePlate = basePlate.offsetBy(dx: 0, dy: motionState.translationY)
        let liveAlpha = CGFloat(motionState.opacity) * panel.alphaValue
        guard !livePlate.isEmpty, liveAlpha > 0.001 else { return nil }
        return HoverPopoverPose(plateFrame: livePlate, alpha: liveAlpha)
    }

    private static func plateRect(forWindowFrame frame: NSRect) -> NSRect {
        HoverPopoverPose.livePlateFrame(
            visualWindowFrame: frame,
            restingWindowFrame: frame,
            plateInsets: plateInsets
        )
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        visibleFrame?.contains(point) ?? false
    }

    func containsHoverPoint(_ point: NSPoint) -> Bool {
        guard let frame = visibleFrame else { return false }
        return HoverPopoverMotion.containsHoverPoint(point, plateFrame: frame, anchorRect: anchorRect)
    }

    func containsInteraction(at point: NSPoint, on display: UInt32) -> Bool {
        isVisible && displayID == display && panel?.isVisible == true &&
            visibleFrame?.insetBy(dx: -8, dy: -12).contains(point) == true
    }

    func updateMousePassthrough(at point: NSPoint) {
        guard isVisible, let panel, panel.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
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

        if overButton || containsHoverPoint(point) || trackingMenu {
            stopHoverDismiss()
        } else {
            scheduleHoverDismiss(hideDelay: hideDelay)
        }
    }

    private func scheduleHoverDismiss(hideDelay: TimeInterval) {
        guard hoverDismissWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hoverDismissWork = nil
            guard self.mode == .hover else { return }
            let point = NSEvent.mouseLocation
            if self.containsHoverPoint(point) || self.anchorRect.contains(point) {
                return
            }
            self.hide(animated: true)
        }
        hoverDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, hideDelay), execute: work)
    }

    private func stopHoverDismiss() {
        hoverDismissWork?.cancel()
        hoverDismissWork = nil
    }

    // MARK: - Note Mutations

    private func finishNoteCountChange() {
        if isVisible {
            repositionPanel()
        }
        scheduleDebouncedSave()
        onDataChanged?()
    }

    func createNewNote(content: String = "") {
        if !initialLoadDone {
            Task { @MainActor [weak self] in
                await self?.ensureLoaded()
                self?.createNewNote(content:content)
            }
            return
        }
        guard loadError == nil else { return }
        if mode == .hover { promoteToLockedOpen() }
        appendNewNoteInMemory(content:content)
        if let created = document.notes.last {
            sceneModel?.setNotes(document.notes)
            sceneModel?.requestFocus(noteID: created.id)
            finishNoteCountChange()
        }
    }

    func createNewFloatingNote(near sourceNoteID: UUID? = nil) {
        if !initialLoadDone {
            Task { @MainActor [weak self] in
                await self?.ensureLoaded()
                self?.createNewFloatingNote(near: sourceNoteID)
            }
            return
        }
        guard loadError == nil, enabled else { return }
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
        sceneModel?.setNotes(document.notes)
        syncFloatingWindows(focusNoteID: createdID)
        finishNoteCountChange()
    }

    func openSearch() {
        guard !document.notes.isEmpty else { return }
        if mode == .hover { promoteToLockedOpen() }
        guard let sceneModel else { return }
        let wasActive = sceneModel.isSearchActive
        sceneModel.requestFocus(noteID: nil)
        sceneModel.bumpFocusRequestRevision()
        sceneModel.isSearchActive = true
        sceneModel.searchFocusToken = UUID()
        if isVisible && !wasActive {
            repositionPanel(focusSearch: true)
        }
    }

    func closeSearch(reposition: Bool = true) {
        guard let sceneModel else { return }
        let wasActive = sceneModel.isSearchActive
        sceneModel.isSearchActive = false
        sceneModel.searchQuery = ""
        sceneModel.activeSearchEditNoteID = nil
        if wasActive, let panel, isSearchResponder(in: panel) {
            panel.makeFirstResponder(nil)
        }
        if reposition && isVisible && wasActive {
            repositionPanel()
        }
    }

    func updateSearchQuery(_ query: String) {
        sceneModel?.activeSearchEditNoteID = nil
        sceneModel?.searchQuery = query
    }

    func focusFirstMatchingNote() {
        guard let first = sceneModel?.visibleCards.first else { return }
        if mode == .hover { promoteToLockedOpen() }
        sceneModel?.requestFocus(noteID: first.id)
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
        sceneModel?.updateSingleNote(document.notes[idx])
        syncFloatingWindows(focusNoteID: noteID)
        if isVisible {
            hide(animated: true)
        }
        scheduleDebouncedSave()
    }

    func dockNote(noteID: UUID) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].floatingFrame != nil else { return }
        document.notes[idx].floatingFrame = nil
        document.notes[idx].updatedAt = Date()
        sceneModel?.updateSingleNote(document.notes[idx])
        syncFloatingWindows()
        scheduleDebouncedSave()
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

    private func closeFloatingController(_ controller: StickyFloatingWindowController, animated: Bool) {
        guard animated else {
            controller.close(animated: false)
            return
        }
        let token = UUID()
        retiringFloatingWindows[token] = controller
        controller.close(animated: true) { [weak self] in
            self?.retiringFloatingWindows.removeValue(forKey: token)
        }
    }

    private func syncFloatingWindows(focusNoteID: UUID? = nil, animated: Bool = true) {
        let targetNotes = enabled ? document.notes.filter { $0.floatingFrame != nil } : []
        let targetIDs = Set(targetNotes.map(\.id))

        for id in Array(floatingWindows.keys) where !targetIDs.contains(id) {
            if let removed = floatingWindows.removeValue(forKey: id) {
                closeFloatingController(removed, animated: animated && enabled)
            }
        }

        for note in targetNotes {
            guard let storedRect = note.floatingFrame?.cgRect else { continue }
            if let existing = floatingWindows[note.id] {
                existing.update(note: note, style: currentStyle, cardSize: currentCardSize)
                if focusNoteID == note.id {
                    existing.model.focusToken = UUID()
                    existing.show(makeKey: true, animated: animated)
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
                controller.model.onCreateNew = { [weak self] in
                    self?.createNewFloatingNote(near: noteID)
                }
                controller.model.onFocusConsumed = { [weak controller] token in
                    if controller?.model.focusToken == token {
                        controller?.model.focusToken = nil
                    }
                }
                floatingWindows[noteID] = controller
                controller.show(makeKey: focusNoteID == noteID, animated: animated)
            }
        }
    }

    private func syncFloatingWindow(for note: StickyNote) {
        guard enabled, note.floatingFrame != nil else {
            if let removed = floatingWindows.removeValue(forKey: note.id) {
                closeFloatingController(removed, animated: enabled)
            }
            return
        }
        if let existing = floatingWindows[note.id] {
            existing.update(note: note, style: currentStyle, cardSize: currentCardSize)
        } else {
            syncFloatingWindows()
        }
    }

    private func appendNewNoteInMemory(content: String = "") {
        let now = Date()
        let note = StickyNote(id: UUID(), content: content, color: lastUsedColor, createdAt: now, updatedAt: now)
        document.notes.append(note)
        sceneModel?.isSearchActive = false
        sceneModel?.searchQuery = ""
        sceneModel?.activeSearchEditNoteID = nil
        chrome?.resetTransientPresentationState()
        clearUndoState()
    }

    private func didUpdateNote(at idx: Int) {
        document.notes[idx].updatedAt = Date()
        sceneModel?.updateSingleNote(document.notes[idx])
        syncFloatingWindow(for: document.notes[idx])
        scheduleDebouncedSave()
    }

    func updateContent(noteID: UUID, content: String) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].content != content else { return }
        document.notes[idx].content = content
        didUpdateNote(at: idx)
    }

    func updateColor(noteID: UUID, color: StickyColor) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].color != color else { return }
        lastUsedColor = color
        document.notes[idx].color = color
        didUpdateNote(at: idx)
    }

    func adjustFontSize(noteID: UUID, delta: Double) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }) else { return }
        let current = Double(document.notes[idx].resolvedFontSize(defaultSize: currentCardSize.fontSize))
        let next = min(StickyNote.fontSizeRange.upperBound, max(StickyNote.fontSizeRange.lowerBound, (current + delta).rounded()))
        guard document.notes[idx].fontSize != next else { return }
        document.notes[idx].fontSize = next
        didUpdateNote(at: idx)
    }

    func resetFontSize(noteID: UUID) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }),
              document.notes[idx].fontSize != nil else { return }
        document.notes[idx].fontSize = nil
        didUpdateNote(at: idx)
    }

    func previewCardHeight(_ proposedHeight: CGFloat) {
        let clamped = StickyStripLayout.clampedCardHeight(proposedHeight)
        guard currentCustomCardHeight != clamped else { return }
        currentCustomCardHeight = clamped
        settleHandoffMotion()
        guard let panel, let screen = currentScreen else { return }
        let computed = computePanelLayout(anchor: anchorRect, screen: screen, cardSize: currentCardSize, customCardHeight: clamped)
        sceneModel?.cardBodyHeight = computed.layout.cardBodyHeight
        sceneModel?.columns = computed.layout.columns
        sceneModel?.addButtonOnNewRow = computed.layout.addButtonOnNewRow
        sceneModel?.needsVerticalScroll = computed.layout.needsVerticalScroll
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
            repositionPanel()
        }
    }

    func deleteNote(noteID: UUID) {
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }) else { return }
        let removed = document.notes.remove(at: idx)
        if !removed.isEmpty {
            if mode == .hover { promoteToLockedOpen() }
            setUndoState(note: removed, index: idx)
        } else {
            clearUndoState()
        }
        if document.notes.count < 2 && sceneModel?.isSearchActive == true {
            closeSearch(reposition: false)
        }
        sceneModel?.setNotes(document.notes)
        syncFloatingWindows()
        finishNoteCountChange()
    }

    func undoDelete() {
        guard let state = undoState else { return }
        clearUndoState()
        let clamped = min(max(0, state.index), document.notes.count)
        document.notes.insert(state.note, at: clamped)
        sceneModel?.setNotes(document.notes)
        syncFloatingWindows()
        sceneModel?.requestFocus(noteID: state.note.id)
        finishNoteCountChange()
    }

    func reorderNote(noteID: UUID, toIndex: Int) {
        guard let from = document.notes.firstIndex(where: { $0.id == noteID }),
              toIndex >= 0, toIndex < document.notes.count, from != toIndex else { return }
        let moved = document.notes.remove(at: from)
        document.notes.insert(moved, at: toIndex)
        sceneModel?.setNotes(document.notes)
        scheduleDebouncedSave()
    }

    private func setUndoState(note: StickyNote, index: Int) {
        undoExpiryWork?.cancel()
        let state = (note: note, index: index)
        undoState = state
        sceneModel?.undoState = state
        let work = DispatchWorkItem { [weak self] in
            self?.clearUndoState()
        }
        undoExpiryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    private func clearUndoState() {
        undoExpiryWork?.cancel()
        undoExpiryWork = nil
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

    private func flushPendingFloatingFrames() {
        floatingWindows.values.forEach { $0.flushPendingFrameReport() }
    }

    private func flushDebouncedSaveAsync() {
        flushPendingFloatingFrames()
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
        flushPendingFloatingFrames()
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
                saveError = L10n.fmt("Could not save stickies: %@", error.localizedDescription)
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
                self.statusMessage = L10n.tr("Export blocked: the stickies file could not be read.")
                self.onDataChanged?()
                self.presentErrorAlert(title: L10n.tr("Cannot Export Stickies"),
                                       message: self.loadError ?? L10n.tr("The stickies file could not be read."),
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
            savePanel.title = L10n.tr("Export Stickies")

            let response = await self.runModalPanel(savePanel, on: parentWindow)
            guard response == .OK, let url = savePanel.url else { return }
            do {
                let data = try self.document.encode()
                try data.write(to: url, options: .atomic)
                let count = self.document.notes.count
                self.statusMessage = count == 1
                    ? L10n.tr("Exported 1 sticky.")
                    : L10n.fmt("Exported %lld stickies.", count)
                self.onDataChanged?()
            } catch {
                self.statusMessage = L10n.fmt("Export failed: %@", error.localizedDescription)
                self.onDataChanged?()
                self.presentErrorAlert(title: L10n.tr("Export Failed"), message: error.localizedDescription, on: parentWindow)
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
            openPanel.title = L10n.tr("Import Stickies")

            let response = await self.runModalPanel(openPanel, on: parentWindow)
            guard response == .OK, let url = openPanel.url else { return }

            let incoming: StickyNotesDocument
            do {
                let data = try Data(contentsOf: url)
                incoming = try StickyNotesDocument.decode(data)
            } catch {
                self.statusMessage = L10n.fmt("Import failed: %@", error.localizedDescription)
                self.onDataChanged?()
                self.presentErrorAlert(title: L10n.tr("Could Not Import Stickies"),
                                       message: L10n.fmt("The selected file is not a valid ProperMultitask stickies export. %@", error.localizedDescription),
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
                    self.statusMessage = result.addedCount == 1
                        ? L10n.fmt("Merged 1 sticky (%lld skipped).", result.skippedDuplicates)
                        : L10n.fmt("Merged %1$lld stickies (%2$lld skipped).", result.addedCount, result.skippedDuplicates)
                case .replace:
                    self.statusMessage = result.addedCount == 1
                        ? L10n.tr("Replaced stickies with 1 imported sticky.")
                        : L10n.fmt("Replaced stickies with %lld imported stickies.", result.addedCount)
                }
                self.onDataChanged?()
            } catch {
                self.statusMessage = L10n.fmt("Import failed: %@", error.localizedDescription)
                self.onDataChanged?()
                self.presentErrorAlert(title: L10n.tr("Import Failed"), message: error.localizedDescription, on: parentWindow)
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
        alert.messageText = count == 1 ? L10n.tr("Import 1 sticky?") : L10n.fmt("Import %lld stickies?", count)
        if allowMerge {
            alert.informativeText = L10n.tr("Merge keeps your existing stickies and adds new ones. Replace All replaces your current stickies with the imported file.")
            alert.addButton(withTitle: L10n.tr("Merge"))
            alert.addButton(withTitle: L10n.tr("Replace All"))
            alert.addButton(withTitle: L10n.tr("Cancel"))
        } else {
            alert.informativeText = L10n.tr("Your existing stickies file could not be read, so Merge is unavailable. Replace All overwrites that file with the imported stickies.")
            alert.addButton(withTitle: L10n.tr("Replace All"))
            alert.addButton(withTitle: L10n.tr("Cancel"))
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
        alert.addButton(withTitle: L10n.tr("OK"))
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
        return "ProperMultitask-Stickies-\(formatter.string(from: Date())).json"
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
            needsVerticalScroll: layout.needsVerticalScroll,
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
        model.onFocusConsumed = { [weak self] noteID, token in
            self?.sceneModel?.consumeFocus(noteID: noteID, token: token)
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
        let baseMaxY = max(screen.frame.minY + StickyStripLayout.screenMargin,
                           screen.frame.maxY - plateFrame.size.height - StickyStripLayout.screenMargin)
        plateFrame.origin.y = min(anchor.maxY + HoverPopoverMotion.anchorGap, baseMaxY).rounded()
        var extraHeight: CGFloat = 0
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
        let inset = PreviewChrome.shadowInset
        let slack = StickiesChrome.motionBottomSlack
        let windowFrame = NSRect(
            x: plateFrame.minX - inset,
            y: plateFrame.minY - inset - slack,
            width: plateFrame.width + inset * 2,
            height: plateFrame.height + inset * 2 + slack
        )
        return (windowFrame, computed.layout)
    }

    private func repositionPanel(focusSearch: Bool = false) {
        guard let panel, let screen = currentScreen else { return }
        let computed = computePanelLayout(anchor: anchorRect, screen: screen,
                                          cardSize: currentCardSize, customCardHeight: currentCustomCardHeight)
        sceneModel?.applyLayout(computed.layout)
        let targetFrame = computed.frame
        let currentTarget = targetPanelFrame ?? panel.frame
        guard !targetFrame.equalTo(currentTarget) else {
            if focusSearch, mode == .locked {
                settleHandoffMotion()
                if let searchField = findSearchField(in: panel.contentView) {
                    panel.makeFirstResponder(searchField)
                }
            }
            return
        }
        settleHandoffMotion()
        targetPanelFrame = targetFrame

        let searchFocused = focusSearch || isSearchResponder(in: panel)
        let focusedEditor = searchFocused ? nil : (panel.firstResponder as? StickyMarkdownTextView)
        let focusedRange = focusedEditor?.selectedRange()
        let pendingFocusID = sceneModel?.focusedNoteID
        let shouldRestoreFocus = (mode == .locked)

        panel.setFrame(targetFrame, display: true)
        chrome?.frame = NSRect(origin: .zero, size: targetFrame.size)
        chrome?.needsLayout = true
        chrome?.layoutSubtreeIfNeeded()
        if shouldRestoreFocus {
            restoreEditorOrPendingFocus(in: panel, pendingID: pendingFocusID, searchFocused: searchFocused,
                                        editor: focusedEditor, range: focusedRange)
        }
    }

    private func restorePendingFocusIfNeeded(in panel: StickiesPanel, fallbackNoteID: UUID? = nil) {
        guard let targetID = sceneModel?.focusedNoteID ?? fallbackNoteID,
              let tv = findEditor(for: targetID, in: panel.contentView) else { return }
        if panel.firstResponder !== tv {
            panel.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
        }
        if sceneModel?.focusedNoteID == targetID {
            sceneModel?.requestFocus(noteID: nil)
        }
    }

    private func restoreEditorOrPendingFocus(in panel: StickiesPanel, pendingID: UUID?, searchFocused: Bool,
                                             editor: StickyMarkdownTextView?, range: NSRange?) {
        let targetPendingID = sceneModel?.focusedNoteID ?? pendingID
        if let targetPendingID,
           let tv = findEditor(for: targetPendingID, in: panel.contentView) {
            panel.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            sceneModel?.requestFocus(noteID: nil)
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

    private static func screenDisplayID(_ screen: NSScreen?) -> UInt32? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
