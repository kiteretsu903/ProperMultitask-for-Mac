import AppKit
import QuartzCore
import TaskbarCore

enum PreviewAction: CaseIterable, Hashable {
    var index: Int { Self.allCases.firstIndex(of:self)! }
    case quitApp, closeWindow, minimizeWindow, newWindow
}

@MainActor final class PreviewPanel: NSPanel {
    var prefersActiveGlass = false
}

@MainActor final class PreviewController {
    let fullSize = FullSizePreviewController()
    var fullSizeHover: ((PreviewCard,TrackedWindow,Bool) -> Void)?
    var middleClick: ((TrackedWindow) -> Bool)?
    var contextMenu: ((TrackedWindow) -> AppMenu)?
    var onRequestPermission: (() -> Void)?
    var onActivityChanged: (() -> Void)?
    var onGeometryChanged: (() -> Void)?
    private weak var fullHoverCard: PreviewCard?
    private let settings: Settings
    init(settings: Settings = Settings()) {
        self.settings = settings
        fullSize.onActivityChanged = { [weak self] in self?.onActivityChanged?() }
    }
    func reconcileFullSizeHover() {
        guard NSEvent.pressedMouseButtons == 0, !fullSize.selectionHeld else { return }
        let target = cards.first(where:{ $0.pointerInside })
        guard target !== fullHoverCard else { return }
        if let previous = fullHoverCard { previous.hoverChanged?(false) }
        fullHoverCard = target
        target?.hoverChanged?(true)
    }
    func pointerEvent(_ event: NSEvent.EventType?, at point: NSPoint) {
        let overPanel = panel?.isVisible == true && containsPoint(point)
        for card in cards {
            card.updatePointerHover(at:overPanel ? point : nil)
        }
        if event == .leftMouseDown {
            if let card = cards.first(where:{ $0.identity == fullSize.identity && $0.selectionContains(point) }) {
                if !fullSize.holdForSelection(card.identity) { fullSize.cancel(animated:false) }
            } else {
                if let card = cards.first(where:{ $0.actionButtonContains(screenPoint: point) }) {
                    card.suppressFullSizeAfterActionPress()
                    if fullHoverCard === card { fullHoverCard = nil }
                }
                fullSize.cancel(animated:false)
            }
        } else if event == .rightMouseDown || event == .otherMouseDown {
            fullSize.cancel(animated:false)
        } else if (event == .leftMouseUp || event == .mouseMoved || event == nil), NSEvent.pressedMouseButtons == 0 {
            for card in cards where card.actionPressSuppressed && !card.actionButtonContains(screenPoint: point) {
                card.clearActionPressSuppression()
            }
        }
    }
    static let postActionGraceDuration: TimeInterval = 0.55
    static let optimisticMinimizeDuration: TimeInterval = 1.5
    private struct OptimisticMinimize {
        var deadline: TimeInterval
        var previous: TrackedWindow
    }
    private struct ComputedPreviewLayout {
        let frames: [CGRect]
        let imageHeight: CGFloat?
        let plateFrame: NSRect
        let finalFrame: NSRect
        let documentSize: CGSize
        let initialScrollX: CGFloat
    }
    private(set) var panel: PreviewPanel?
    private(set) var cards: [PreviewCard] = []
    private var activeChrome: PreviewChrome?
    private var retiring: [PreviewPanel] = []
    private var generation = UUID()
    private var motions: [Int:PanelMotion] = [:]
    private var motionDestinations: [Int:NSRect] = [:]
    private(set) var isPresenting = false
    private(set) var isDismissing = false
    private(set) var isSwitching = false
    private(set) var displayID: UInt32?
    private var presentationScreen: NSScreen?
    private var presentationHeight: CGFloat = CGFloat(PreviewLayout.defaultHeight)
    private(set) var postActionGraceUntil: TimeInterval = 0
    private var pendingCloseIdentities: Set<WindowIdentity> = []
    private var pendingQuitPIDs: Set<Int32> = []
    private var optimisticMinimized: [WindowIdentity: OptimisticMinimize] = [:]
    private var optimisticMinimizeTask: Task<Void, Never>?
    private var refreshTasks: [Task<Void,Never>] = []
    private var liveRefreshTasks: [WindowIdentity:Task<Void,Never>] = [:]
    private var liveRefreshTimer: Timer?
    private var latestWindows: [WindowIdentity:TrackedWindow]?
    private var closedIdentities: Set<WindowIdentity> = []
    private var newWindowQueries: [Int32:Task<Bool,Never>] = [:]
    private var preparation: Task<Void,Never>?
    private var preparationID = UUID()
    private var preparationDisplay: UInt32?
    private var anchorRect: NSRect = .zero
    private var preparingAnchorRect: NSRect = .zero
    private var preparingPlateFrame: NSRect = .zero
    private weak var observedSnapshots: SnapshotService?
    private var stopObservingProtection: (() -> Void)?
    private var replayShow: (() -> Void)?
    private var presentationStyle=TaskbarStyle()

    deinit {
        MainActor.assumeIsolated {
            optimisticMinimizeTask?.cancel()
            stopLiveRefresh()
            stopObservingProtection?()
        }
    }

    var isWithinPostActionGrace: Bool {
        ProcessInfo.processInfo.systemUptime < postActionGraceUntil
    }

    func recordInteractiveAction() {
        let now = ProcessInfo.processInfo.systemUptime
        postActionGraceUntil = max(postActionGraceUntil, now + Self.postActionGraceDuration)
    }

    func shouldKeepOpen(for action: PreviewAction, target: TrackedWindow) -> Bool {
        switch action {
        case .closeWindow, .minimizeWindow:
            return cards.count > 1
        case .quitApp:
            return cards.contains { $0.identity.pid != target.identity.pid }
        case .newWindow:
            return false
        }
    }

    @discardableResult
    func triggerAction(_ action: PreviewAction, for id: WindowIdentity) -> Bool {
        guard panel != nil, let card = cards.first(where: { $0.identity == id && $0.active }) else { return false }
        card.performAction(action)
        return true
    }

    func handleExternalQuit(for window: TrackedWindow) {
        guard panel != nil, cards.contains(where: { $0.identity.pid == window.identity.pid }) else { return }
        if shouldKeepOpen(for: .quitApp, target: window) {
            beginKeepOpenAction(.quitApp, card: nil, window: window)
        } else {
            hide(animated: false)
        }
    }

    func clearPendingClose(for id: WindowIdentity) {
        pendingCloseIdentities.remove(id)
    }

    func clearPendingQuit(for pid: Int32) {
        pendingQuitPIDs.remove(pid)
    }

    func revertOptimisticMinimize(for id: WindowIdentity) {
        guard let entry = optimisticMinimized.removeValue(forKey: id) else { return }
        if let card = cards.first(where: { $0.identity == id && $0.active }) {
            card.updateWindowState(latestWindows?[id] ?? entry.previous)
        }
        scheduleOptimisticMinimizeExpiry()
    }

    private func beginKeepOpenAction(_ action: PreviewAction, card: PreviewCard?, window: TrackedWindow) {
        fullSize.cancel(animated: false)
        fullHoverCard = nil
        if let card, card.actionButtonContains(screenPoint: NSEvent.mouseLocation) {
            card.suppressFullSizeAfterActionPress()
        }
        recordInteractiveAction()
        switch action {
        case .closeWindow:
            pendingCloseIdentities.insert(window.identity)
        case .minimizeWindow:
            if let card { applyOptimisticMinimize(to: card) }
        case .quitApp:
            pendingQuitPIDs.insert(window.identity.pid)
        case .newWindow:
            break
        }
    }

    private func applyOptimisticMinimize(to card: PreviewCard) {
        guard !card.windowState.minimized else { return }
        let id = card.identity
        let deadline = ProcessInfo.processInfo.systemUptime + Self.optimisticMinimizeDuration
        let previous = optimisticMinimized[id]?.previous ?? card.windowState
        optimisticMinimized[id] = OptimisticMinimize(deadline: deadline, previous: previous)
        var optimistic = card.windowState
        optimistic.minimized = true
        optimistic.focused = false
        card.updateWindowState(optimistic)
        liveRefreshTasks.removeValue(forKey: id)?.cancel()
        scheduleOptimisticMinimizeExpiry()
    }

    private func clearInteractiveActionState() {
        postActionGraceUntil = 0
        pendingCloseIdentities.removeAll()
        pendingQuitPIDs.removeAll()
        optimisticMinimized.removeAll()
        optimisticMinimizeTask?.cancel()
        optimisticMinimizeTask = nil
    }

    private func scheduleOptimisticMinimizeExpiry() {
        optimisticMinimizeTask?.cancel()
        optimisticMinimizeTask = nil
        guard let nextDeadline = optimisticMinimized.values.map(\.deadline).min() else { return }
        let delay = max(0, nextDeadline - ProcessInfo.processInfo.systemUptime)
        let token = generation
        optimisticMinimizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((delay * 1000).rounded(.up))))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.reconcileExpiredOptimisticMinimized()
        }
    }

    private func reconcileExpiredOptimisticMinimized() {
        let now = ProcessInfo.processInfo.systemUptime
        let expired = optimisticMinimized.filter { now >= $0.value.deadline }
        for (id, entry) in expired {
            optimisticMinimized.removeValue(forKey: id)
            if let card = cards.first(where: { $0.identity == id && $0.active }) {
                card.updateWindowState(latestWindows?[id] ?? entry.previous)
            }
        }
        scheduleOptimisticMinimizeExpiry()
    }

    private func resolvedWindowState(for live: TrackedWindow, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TrackedWindow {
        guard var entry = optimisticMinimized[live.identity] else { return live }
        if live.minimized || now >= entry.deadline {
            optimisticMinimized.removeValue(forKey: live.identity)
            scheduleOptimisticMinimizeExpiry()
            return live
        }
        entry.previous = live
        optimisticMinimized[live.identity] = entry
        var effective = live
        effective.minimized = true
        effective.focused = false
        return effective
    }

    private func resolvedScreen(for targetDisplayID: UInt32?) -> NSScreen? {
        if let targetDisplayID,
           let matched = NSScreen.screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == targetDisplayID
           }) {
            return matched
        }
        return presentationScreen ?? panel?.screen ?? NSScreen.main
    }

    private func positionedPlateFrame(size: CGSize, anchor: NSRect, screen: NSScreen) -> NSRect {
        // PanelMotion integralizes the destination. Align the origin first so
        // odd preview widths cannot gain an extra point of right-hand padding.
        NSRect(
            x: min(max(anchor.midX - size.width / 2, screen.frame.minX + 8), screen.frame.maxX - size.width - 8).rounded(),
            y: min(anchor.maxY + HoverPopoverMotion.anchorGap, screen.frame.maxY - size.height - 8).rounded(),
            width: size.width,
            height: size.height
        )
    }

    private func computeLayout(windowSizes: [CGSize], list: PreviewWindowList?, anchor: NSRect, screen: NSScreen,
                               height: CGFloat, focusedIndex: Int?) -> ComputedPreviewLayout {
        let frames: [CGRect], imageHeight: CGFloat?, size: CGSize, documentSize: CGSize, initialScrollX: CGFloat
        if let list {
            let rowHeight: CGFloat = 36
            let inset = PreviewLayout.chromeInset
            frames = windowSizes.indices.map {
                CGRect(x:0,y:CGFloat(windowSizes.count-1-$0)*rowHeight,width:list.width-2*inset,height:rowHeight)
            }
            imageHeight = nil
            size = CGSize(width:list.width,height:CGFloat(windowSizes.count)*rowHeight+2*inset)
            documentSize = CGSize(
                width: size.width - 2 * CGFloat(PreviewLayout.chromeInset),
                height: size.height - 2 * CGFloat(PreviewLayout.chromeInset)
            )
            initialScrollX = 0
        } else {
            let layout = PreviewLayout(windowSizes:windowSizes,height:height,
                                       availableWidth:screen.visibleFrame.width-16,availableHeight:screen.visibleFrame.height-80)
            frames = layout.frames
            imageHeight = layout.imageHeight
            size = layout.size
            documentSize = layout.documentSize
            initialScrollX = layout.initialScrollX(focusedIndex: focusedIndex)
        }
        let width = size.width
        let clampedHeight = min(size.height + (list?.footerHeight ?? 0), screen.visibleFrame.height - 80)
        let plateFrame = positionedPlateFrame(size: CGSize(width: width, height: clampedHeight), anchor: anchor, screen: screen)
        let finalFrame = plateFrame.insetBy(dx: -PreviewChrome.shadowInset, dy: -PreviewChrome.shadowInset)
        return ComputedPreviewLayout(frames: frames, imageHeight: imageHeight, plateFrame: plateFrame, finalFrame: finalFrame,
                                     documentSize: documentSize, initialScrollX: initialScrollX)
    }

    private func reconcileHoverAfterReflow() {
        activeChrome?.reconcileHover()
        onGeometryChanged?()
    }

    private func animateReflow(panel p: PreviewPanel, computed: ComputedPreviewLayout, updateCards: Bool) {
        guard let chrome = activeChrome ?? (p.contentView as? PreviewChrome) ?? (p.contentView?.subviews.first as? PreviewChrome) else {
            return
        }
        activeChrome = chrome
        if updateCards {
            for (card, frame) in zip(cards, computed.frames) {
                card.updateGeometry(frame: frame, imageHeight: computed.imageHeight)
            }
        }
        let targetFrame = computed.finalFrame.integral
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            _ = interruptMotion(p)
            chrome.clearCrossHandoffContentFade()
            if p.contentView !== chrome {
                chrome.removeFromSuperview()
                if let layer = chrome.layer {
                    layer.transform = CATransform3DIdentity
                    layer.opacity = 1
                    layer.anchorPoint = .zero
                    layer.position = .zero
                }
            }
            if updateCards || !chrome.frame.size.equalTo(computed.finalFrame.size) {
                chrome.update(frame: NSRect(origin: .zero, size: computed.finalFrame.size),
                              style: presentationStyle, cards: cards,
                              documentSize: computed.documentSize, resetScroll: false)
            }
            if p.contentView !== chrome { p.contentView = chrome }
            p.setFrame(computed.finalFrame, display: true)
            p.alphaValue = 1
            chrome.needsLayout = true
            chrome.layoutSubtreeIfNeeded()
            isPresenting = false
            isSwitching = false
            updateMousePassthrough(at: NSEvent.mouseLocation)
            reconcileHoverAfterReflow()
            return
        }

        let livePlate = visibleFrame
        let isAnimating = motions[p.windowNumber] != nil
        if !isAnimating && p.contentView === chrome && p.frame.integral.equalTo(targetFrame) && p.alphaValue >= 0.999 {
            if updateCards {
                chrome.update(frame: NSRect(origin: .zero, size: computed.finalFrame.size),
                              style: presentationStyle, cards: cards,
                              documentSize: computed.documentSize, resetScroll: false)
                chrome.needsLayout = true
                chrome.layoutSubtreeIfNeeded()
            }
            updateMousePassthrough(at: NSEvent.mouseLocation)
            reconcileHoverAfterReflow()
            return
        }

        let interrupted = interruptMotion(p) ?? (p.frame, p.alphaValue)
        let existingPlatePose = livePlate.map { HoverPopoverPose(plateFrame: $0, alpha: interrupted.alpha) }
        chrome.clearCrossHandoffContentFade()
        let needsReplacementContent = p.contentView !== chrome
        if needsReplacementContent {
            chrome.removeFromSuperview()
        }
        if updateCards || !chrome.frame.size.equalTo(computed.finalFrame.size) {
            chrome.update(frame: NSRect(origin: .zero, size: computed.finalFrame.size),
                          style: presentationStyle, cards: cards,
                          documentSize: computed.documentSize, resetScroll: false)
        }
        let fromPose = existingPlatePose.map {
            (frame: $0.motionSourceWindowFrame(forTargetWindowFrame: targetFrame, shadowInset: PreviewChrome.shadowInset),
             alpha: $0.alpha)
        }
        let token = generation
        isPresenting = false
        isSwitching = true
        animate(p, to: computed.finalFrame, alpha: 1,
                curve: HoverPopoverMotion.handoffCurve(from: existingPlatePose?.plateFrame ?? computed.plateFrame, to: computed.plateFrame),
                from: fromPose, content: needsReplacementContent ? chrome : nil) { [weak self] in
            guard let self, self.generation == token else { return }
            self.isSwitching = false
            self.updateMousePassthrough(at: NSEvent.mouseLocation)
            self.reconcileHoverAfterReflow()
        }
        p.orderFrontRegardless()
    }

    func updateAnchor(_ anchor: NSRect, on display: UInt32) {
        guard displayID == display, let p = panel, !cards.isEmpty, !anchor.isEmpty else { return }
        let previousAnchor = anchorRect
        anchorRect = anchor
        guard !previousAnchor.equalTo(anchor), let screen = resolvedScreen(for: display) else { return }
        let currentTarget = motionDestinations[p.windowNumber] ?? p.frame.integral
        let plateSize = currentTarget.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset).size
        let plateFrame = positionedPlateFrame(size: plateSize, anchor: anchor, screen: screen)
        let finalFrame = plateFrame.insetBy(dx: -PreviewChrome.shadowInset, dy: -PreviewChrome.shadowInset)
        guard !currentTarget.equalTo(finalFrame.integral) else { return }
        let computed = ComputedPreviewLayout(
            frames: [],
            imageHeight: nil,
            plateFrame: plateFrame,
            finalFrame: finalFrame,
            documentSize: activeChrome?.scrollView.documentView?.frame.size ?? plateSize,
            initialScrollX: 0
        )
        animateReflow(panel: p, computed: computed, updateCards: false)
    }

    private func observeProtection(_ snapshots: SnapshotService) {
        guard observedSnapshots !== snapshots else { return }
        stopObservingProtection?(); observedSnapshots=snapshots
        stopObservingProtection=snapshots.observeProtectionChanges { [weak self,weak snapshots] in
            guard let self, let snapshots else { return }
            self.cancelRefreshTasks()
            self.fullSize.reset(animated:false); self.fullHoverCard=nil
            // Visible cards own pixels independently of the cache. Explicitly
            // replace those pixels and hints before replaying a pending show.
            for card in self.cards {
                card.thumbnail=snapshots.cached(card.identity)
                card.placeholder=snapshots.placeholder(card.identity)
            }
            self.replayShow?()
        }
    }
    private(set) var isPreparing = false

    func applyStyle(_ style: TaskbarStyle) {
        presentationStyle=style
        fullSize.reset()
        // Cancel a pending request carrying the previous mode. Visible cards and
        // retiring windows keep their identity/geometry while their material changes.
        cancelPreparation()
        func update(_ view: NSView) {
            if let chrome = view as? PreviewChrome { chrome.applyStyle(style); return }
            view.subviews.forEach(update)
        }
        for window in ([panel].compactMap { $0 } + retiring) {
            window.prefersActiveGlass = style.usesLiquidGlass
            window.appearance = style.appearance
            if let content = window.contentView { update(content) }
        }
    }

    func cancelPreparation() {
        let wasPreparing = isPreparing
        preparationID = UUID(); preparation?.cancel(); preparation = nil
        preparationDisplay = nil; isPreparing = false
        preparingAnchorRect = .zero; preparingPlateFrame = .zero
        if wasPreparing { onActivityChanged?() }
    }
    static func firstViewport(_ windows: [TrackedWindow], screen: NSScreen,
                              snapshots: SnapshotService, height: CGFloat) -> [TrackedWindow] {
        let layout = PreviewLayout(windowSizes:windows.map { snapshots.cached($0.identity)?.size ?? $0.frame.size },
                                   height:height,availableWidth:screen.visibleFrame.width-16,
                                   availableHeight:screen.visibleFrame.height-80)
        let viewportWidth = layout.size.width - 2 * CGFloat(PreviewLayout.chromeInset)
        let viewportHeight = layout.size.height - 2 * CGFloat(PreviewLayout.chromeInset)
        let initialX = layout.initialScrollX(focusedIndex: windows.firstIndex(where: \.focused))
        let visibleRect = CGRect(
            x: initialX,
            y: max(0, layout.documentSize.height - viewportHeight),
            width: viewportWidth,
            height: viewportHeight
        )
        return zip(windows,layout.frames).filter { $0.1.intersects(visibleRect) }.map { $0.0 }
    }
    static func prefetch(_ windows: [TrackedWindow], screen: NSScreen, snapshots: SnapshotService,
                         height: CGFloat) async {
        // With caching off, speculative captures would be discarded before show().
        guard snapshots.maximumCacheBytes > 0 else { return }
        await withTaskGroup(of:Void.self) { group in
            for window in firstViewport(windows,screen:screen,snapshots:snapshots,height:height) {
                group.addTask { _ = await snapshots.capture(window.identity) }
            }
        }
    }

    private func cancelMotion(_ panel: NSPanel) {
        motionDestinations.removeValue(forKey: panel.windowNumber)
        motions.removeValue(forKey: panel.windowNumber)?.cancel()
    }
    private func interruptMotion(_ panel: NSPanel) -> (frame: NSRect, alpha: CGFloat)? {
        motionDestinations.removeValue(forKey: panel.windowNumber)
        return motions.removeValue(forKey: panel.windowNumber)?.interrupt()
    }
    func syncWindows(_ liveWindows: [TrackedWindow]) {
        let byID = Dictionary(uniqueKeysWithValues: liveWindows.map { ($0.identity, $0) })
        latestWindows = byID
        fullSize.syncWindows(byID)
        guard !cards.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var remaining: [PreviewCard] = []
        var removed: [PreviewCard] = []
        for card in cards {
            if let live = byID[card.identity] {
                let effective = resolvedWindowState(for: live, now: now)
                card.updateWindowState(effective)
                if effective.minimized || effective.appHidden {
                    liveRefreshTasks.removeValue(forKey: card.identity)?.cancel()
                }
                remaining.append(card)
            } else {
                removed.append(card)
                liveRefreshTasks.removeValue(forKey: card.identity)?.cancel()
            }
        }
        closedIdentities.removeAll()
        guard !removed.isEmpty else { return }
        var triggeredByPreviewAction = false
        for card in removed {
            if fullHoverCard === card { fullHoverCard = nil }
            if fullSize.identity == card.identity { fullSize.cancel(animated: false) }
            if pendingCloseIdentities.remove(card.identity) != nil { triggeredByPreviewAction = true }
            if pendingQuitPIDs.contains(card.identity.pid) { triggeredByPreviewAction = true }
            optimisticMinimized.removeValue(forKey: card.identity)
            card.retire()
        }
        let remainingPIDs = Set(remaining.map(\.identity.pid))
        pendingQuitPIDs.formIntersection(remainingPIDs)
        scheduleOptimisticMinimizeExpiry()
        cards = remaining
        observedSnapshots?.displayedThumbnails = remaining.first?.list == nil ? Set(remaining.map(\.identity)) : []
        if remaining.isEmpty {
            hide(animated: true)
            return
        }
        if triggeredByPreviewAction {
            recordInteractiveAction()
        }
        reflowCards()
    }
    private func reflowCards() {
        guard let p = panel, let screen = resolvedScreen(for: displayID) else { return }
        let isList = cards.first?.list != nil
        let computed = computeLayout(
            windowSizes: cards.map { isList ? $0.windowState.frame.size : ($0.thumbnail?.size ?? $0.windowState.frame.size) },
            list: cards.first?.list,
            anchor: anchorRect,
            screen: screen,
            height: presentationHeight,
            focusedIndex: nil
        )
        animateReflow(panel: p, computed: computed, updateCards: true)
    }
    private func stopLiveRefresh() {
        liveRefreshTimer?.invalidate(); liveRefreshTimer = nil
        liveRefreshTasks.values.forEach { $0.cancel() }; liveRefreshTasks.removeAll()
    }
    private func startLiveRefresh(snapshots: SnapshotService) {
        stopLiveRefresh()
        let interval = SnapshotService.freshnessInterval
        let token = generation
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self, weak snapshots] _ in
            MainActor.assumeIsolated {
                guard let self, let snapshots, self.generation == token else { return }
                self.refreshVisibleThumbnails(snapshots: snapshots, token: token)
            }
        }
        timer.tolerance = min(0.25, interval * 0.1)
        liveRefreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func refreshVisibleThumbnails(snapshots: SnapshotService, token: UUID) {
        guard let panel, panel.isVisible, snapshots.permitted, !isPresenting, !isSwitching else { return }
        let policyRevision = snapshots.protectionRevision
        for card in cards where card.active && card.isVisibleInViewport && !closedIdentities.contains(card.identity) && !card.windowState.minimized && !card.windowState.appHidden {
            let id = card.identity
            guard liveRefreshTasks[id] == nil else { continue }
            liveRefreshTasks[id] = Task { [weak self, weak card] in
                defer {
                    if let self, self.generation == token { self.liveRefreshTasks[id] = nil }
                }
                let image = await snapshots.capture(id, fresh: true, allowStale: false)
                guard !Task.isCancelled, let self, self.generation == token,
                      snapshots.protectionRevision == policyRevision, let card, card.active,
                      !self.closedIdentities.contains(id), !card.windowState.minimized, !card.windowState.appHidden else { return }
                if let image { card.thumbnail = image }
                card.placeholder = snapshots.placeholder(id)
            }
        }
    }
    private func cancelRefreshTasks() {
        stopLiveRefresh()
        refreshTasks.forEach { $0.cancel() }; refreshTasks.removeAll()
        newWindowQueries.values.forEach { $0.cancel() }; newWindowQueries.removeAll()
    }
    private func animate(_ panel: NSPanel, to frame: NSRect, alpha: CGFloat, curve: PanelMotionCurve,
                         from: (frame: NSRect, alpha: CGFloat)? = nil, content: NSView? = nil,
                         completion: @escaping () -> Void) {
        cancelMotion(panel)
        let number = panel.windowNumber
        motionDestinations[number] = frame.integral
        motions[number] = PanelMotion(panel:panel,to:frame,alpha:alpha,curve:curve,from:from,content:content) { [weak self] in
            self?.motions[number] = nil
            self?.motionDestinations[number] = nil
            completion()
        }
    }

    private func teardownPanels(animated: Bool, preservingActivation id: WindowIdentity? = nil) {
        if !(id.map { fullSize.isActivating($0) } ?? false) { fullSize.reset(animated:animated) }
        fullHoverCard = nil
        clearInteractiveActionState()
        cancelPreparation()
        cancelRefreshTasks()
        generation = UUID(); isPresenting = false; isSwitching = false
        if !animated {
            retiring.forEach { cancelMotion($0); $0.orderOut(nil) }
            retiring.removeAll(); isDismissing = false
        }
        guard let old = panel else { return }
        observedSnapshots?.displayedThumbnails = []
        closedIdentities.removeAll()
        panel = nil; activeChrome = nil; presentationScreen = nil; anchorRect = .zero; cards.forEach { $0.retire() }; cards = []; cancelMotion(old)
        onActivityChanged?()
        old.ignoresMouseEvents = true
        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { old.orderOut(nil); return }
        retiring.append(old); isDismissing = true
        animate(old,to: old.frame.offsetBy(dx: 0,dy: -HoverPopoverMotion.travel),alpha: 0,
                curve: HoverPopoverMotion.closeCurve) { [weak self] in
            old.orderOut(nil)
            self?.retiring.removeAll { $0 === old }
            self?.isDismissing = !(self?.retiring.isEmpty ?? true)
        }
    }

    func hide(animated: Bool = true, preservingActivation id: WindowIdentity? = nil) {
        observedSnapshots?.displayedThumbnails = []
        replayShow = nil; stopObservingProtection?(); stopObservingProtection = nil; observedSnapshots = nil
        teardownPanels(animated: animated, preservingActivation: id)
    }
    func dismissForHandoff() {
        observedSnapshots?.displayedThumbnails = []
        replayShow = nil; stopObservingProtection?(); stopObservingProtection = nil; observedSnapshots = nil
        fullSize.reset(animated: false)
        fullHoverCard = nil
        clearInteractiveActionState()
        cancelPreparation()
        cancelRefreshTasks()
        generation = UUID(); isPresenting = false; isSwitching = false
        displayID = nil; presentationScreen = nil
        for old in retiring {
            _ = interruptMotion(old)
            old.orderOut(nil)
        }
        retiring.removeAll(); isDismissing = false
        guard let old = panel else { return }
        closedIdentities.removeAll()
        panel = nil; activeChrome = nil; anchorRect = .zero; cards.forEach { $0.retire() }; cards = []
        _ = interruptMotion(old)
        old.ignoresMouseEvents = true
        old.orderOut(nil)
        onActivityChanged?()
    }
    func hide(on display: UInt32) {
        if preparationDisplay == display { cancelPreparation() }
        if displayID == display { hide(animated: false) }
        // A previous display's popup can still be finishing its closing animation.
        for old in retiring where (old.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display {
            cancelMotion(old); old.orderOut(nil)
        }
        retiring.removeAll { !$0.isVisible }
        isDismissing = !retiring.isEmpty
    }
    func containsInteraction(at point: NSPoint, on display: UInt32) -> Bool {
        displayID == display && panel?.isVisible == true &&
            (isWithinPostActionGrace || visibleFrame?.insetBy(dx: -8,dy: -12).contains(point) == true)
    }
    // Composited geometry, including shadow padding, while the native host stays still.
    var presentationFrame: NSRect? {
        guard let panel else { return nil }
        return motions[panel.windowNumber]?.visibleFrame ?? panel.frame
    }
    var presentationAlpha: CGFloat {
        guard let panel else { return 0 }
        return motions[panel.windowNumber]?.visibleAlpha ?? panel.alphaValue
    }
    private var visibleFrame: NSRect? { plateFrame(forHandoff: false) }
    private func plateFrame(forHandoff: Bool) -> NSRect? {
        guard let panel else { return nil }
        let number = panel.windowNumber
        if let motion = motions[number], let dest = motionDestinations[number] {
            return HoverPopoverPose.livePlateFrame(
                visualWindowFrame: forHandoff ? motion.handoffFrame : motion.visibleFrame,
                restingWindowFrame: dest,
                shadowInset: PreviewChrome.shadowInset
            )
        }
        return panel.frame.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset)
    }
    func visiblePlatePose(on displayID: UInt32) -> HoverPopoverPose? {
        if let panel, self.displayID == displayID, panel.isVisible, let plate = plateFrame(forHandoff: true) {
            let alpha = presentationAlpha
            guard !plate.isEmpty, alpha > 0.001 else { return nil }
            return HoverPopoverPose(plateFrame: plate, alpha: alpha)
        }
        if let old = retiring.last(where: {
            $0.isVisible &&
            ($0.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) {
            let number = old.windowNumber
            let plate: NSRect
            let alpha: CGFloat
            if let motion = motions[number], let dest = motionDestinations[number] {
                plate = HoverPopoverPose.livePlateFrame(
                    visualWindowFrame: motion.handoffFrame,
                    restingWindowFrame: dest,
                    shadowInset: PreviewChrome.shadowInset
                )
                alpha = motion.visibleAlpha
            } else {
                plate = old.frame.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset)
                alpha = old.alphaValue
            }
            guard !plate.isEmpty, alpha > 0.001 else { return nil }
            return HoverPopoverPose(plateFrame: plate, alpha: alpha)
        }
        return nil
    }
    func containsPoint(_ point: NSPoint) -> Bool { visibleFrame?.contains(point) ?? false }
    func containsPreparingBridgePoint(_ point: NSPoint) -> Bool {
        isPreparing && HoverPopoverMotion.hoverBridgeRect(
            plateFrame: preparingPlateFrame,
            anchorRect: preparingAnchorRect
        ).contains(point)
    }
    func containsHoverPoint(_ point: NSPoint) -> Bool {
        // Click-opened groups keep their anchor even when no hover is pending.
        if preparingAnchorRect.contains(point) || anchorRect.contains(point) { return true }
        if let frame = visibleFrame, panel?.isVisible == true,
           HoverPopoverMotion.containsHoverPoint(point, plateFrame: frame, anchorRect: anchorRect) {
            return true
        }
        return containsPreparingBridgePoint(point)
    }
    var containsMouse: Bool { containsPoint(NSEvent.mouseLocation) }
    func updateMousePassthrough(at point: NSPoint) {
        guard let panel, panel.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
        // The window includes transparent shadow padding. It must not steal
        // hover or clicks from the taskbar controls underneath that padding.
        panel.ignoresMouseEvents = !(visibleFrame?.contains(point) ?? false)
    }
    func show(windows: [TrackedWindow], anchor: NSRect, screen: NSScreen, snapshots: SnapshotService,
              style: TaskbarStyle, previewHeight: CGFloat,
              sessionAlreadyStarted: Bool = false,
              appIcons: [TaskbarAppIdentity:NSImage] = [:],
              consumeHandoff: (() -> HoverPopoverPose?)? = nil,
              isStillValid: @escaping () -> Bool = { true },
              canCreateWindow: @escaping (TrackedWindow) async -> Bool,
              choose: @escaping (TrackedWindow) -> Void,
              perform: @escaping (TrackedWindow,PreviewAction) -> Void) {
        fullSize.reset(); fullHoverCard = nil
        cancelPreparation()
        guard !windows.isEmpty else { hide(); return }
        observeProtection(snapshots)
        // This explicit show replaces the request replayed on policy changes.
        replayShow=nil
        if !sessionAlreadyStarted { snapshots.beginPreviewSession() }
        presentationStyle=style
        replayShow = { [weak self,weak snapshots] in
            guard let self, let snapshots else { return }
            let replayWindows: [TrackedWindow]
            if !self.cards.isEmpty {
                replayWindows = self.cards.map(\.windowState)
            } else if let latest = self.latestWindows {
                replayWindows = windows.compactMap { latest[$0.identity] }
            } else {
                replayWindows = windows
            }
            guard !replayWindows.isEmpty else { self.hide(animated:false); return }
            let replayAnchor = self.anchorRect.isEmpty ? anchor : self.anchorRect
            self.show(windows:replayWindows,anchor:replayAnchor,screen:screen,snapshots:snapshots,
                      style:self.presentationStyle,previewHeight:previewHeight,sessionAlreadyStarted:true,
                      appIcons:appIcons,isStillValid:isStillValid,
                      canCreateWindow:canCreateWindow,choose:choose,perform:perform)
        }
        let missing = snapshots.permitted ? Self.firstViewport(windows,screen:screen,snapshots:snapshots,height:previewHeight).filter {
            snapshots.cachedThumbnail($0.identity) == nil
        } : []
        guard !missing.isEmpty else {
            guard isStillValid() else { return }
            present(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,style:style,
                    previewHeight:previewHeight,appIcons:appIcons,consumeHandoff:consumeHandoff,
                    canCreateWindow:canCreateWindow,choose:choose,perform:perform)
            return
        }
        let requestID = preparationID
        preparationDisplay = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let pendingComputed = computeLayout(
            windowSizes: windows.map { snapshots.cached($0.identity)?.size ?? $0.frame.size }, list: nil,
            anchor: anchor,
            screen: screen,
            height: previewHeight,
            focusedIndex: windows.firstIndex(where: \.focused)
        )
        preparingAnchorRect = anchor
        preparingPlateFrame = pendingComputed.plateFrame
        isPreparing = true
        onActivityChanged?()
        preparation = Task { [weak self] in
            let images = await withTaskGroup(of:(WindowIdentity,NSImage?).self,returning:[WindowIdentity:NSImage].self) { group in
                for window in missing { group.addTask { (window.identity,await snapshots.capture(window.identity)) } }
                var result: [WindowIdentity:NSImage] = [:]
                for await (id,image) in group { if let image { result[id] = image } }
                return result
            }
            guard !Task.isCancelled, let self, self.preparationID == requestID else { return }
            let stillValid = isStillValid()
            self.preparation = nil; self.isPreparing = false; self.preparationDisplay = nil
            self.preparingAnchorRect = .zero; self.preparingPlateFrame = .zero
            self.onActivityChanged?()
            guard stillValid else { return }
            self.present(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,style:style,
                         previewHeight:previewHeight,appIcons:appIcons,initialImages:images,prepared:Set(missing.map(\.identity)),
                         consumeHandoff:consumeHandoff,
                         canCreateWindow:canCreateWindow,choose:choose,perform:perform)
        }
    }
    private func present(windows: [TrackedWindow], anchor: NSRect, screen: NSScreen, snapshots: SnapshotService,
              style: TaskbarStyle, previewHeight: CGFloat,
              appIcons: [TaskbarAppIdentity:NSImage],
              initialImages: [WindowIdentity:NSImage] = [:], prepared: Set<WindowIdentity> = [],
              consumeHandoff: (() -> HoverPopoverPose?)? = nil,
              canCreateWindow: @escaping (TrackedWindow) async -> Bool,
              choose: @escaping (TrackedWindow) -> Void,
              perform: @escaping (TrackedWindow,PreviewAction) -> Void) {
        let handoffFrom = consumeHandoff?()
        let destinationID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let currentWindows = latestWindows.map { latest in windows.map { latest[$0.identity] ?? $0 } } ?? windows
        let initialClosed = latestWindows.map { latest in Set(windows.map(\.identity).filter { latest[$0] == nil }) } ?? []
        let list: PreviewWindowList?
        if snapshots.permitted {
            list = nil
        } else {
            let titles = currentWindows.map { $0.title.isEmpty ? $0.appName : $0.title }
            let longest = titles.map { ($0 as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:13)]).width }.max() ?? 0
            var hint: PreviewPermissionHint?
            if !settings.dismissedPreviewPermissionHint {
                hint = PreviewPermissionHint(openSettings: { [weak self] in
                    self?.hide()
                    self?.onRequestPermission?()
                }, dismiss: { [weak self, settings] in
                    settings.dismissedPreviewPermissionHint = true
                    self?.cards.first?.list?.hint = nil
                    self?.reflowCards()
                })
            }
            let width = min(screen.visibleFrame.width-16, min(360,max(hint == nil ? 240 : 310,ceil(longest)+88)))
            list = PreviewWindowList(width:width,hint:hint)
        }
        if panel != nil && displayID == destinationID &&
            presentationHeight == previewHeight &&
            cards.first?.list?.footerHeight == list?.footerHeight && cards.first?.list?.width == list?.width &&
            cards.map(\.identity) == currentWindows.map(\.identity) {
            anchorRect = anchor
            presentationScreen = screen
            presentationHeight = previewHeight
            snapshots.displayedThumbnails = list == nil ? Set(currentWindows.map(\.identity)) : []
            closedIdentities = initialClosed
            if style != presentationStyle { applyStyle(style) }
            cancelRefreshTasks()
            for (window,card) in zip(currentWindows,cards) {
                card.updateWindowState(resolvedWindowState(for: window))
                if list != nil { continue }
                if let image=initialImages[window.identity] ?? snapshots.cachedThumbnail(window.identity) { card.thumbnail=image }
                card.placeholder=snapshots.placeholder(window.identity)
                refresh(card:card,window:window,snapshots:snapshots,prepared:prepared,canCreateWindow:canCreateWindow)
            }
            if list == nil { startLiveRefresh(snapshots:snapshots) }
            return
        }
        fullSize.reset()
        clearInteractiveActionState()
        let existing = displayID == destinationID ? panel : nil
        let existingPlatePose: HoverPopoverPose?
        if let existing {
            cancelRefreshTasks()
            let livePlate = visibleFrame
            let interrupted = interruptMotion(existing) ?? (existing.frame, existing.alphaValue)
            existingPlatePose = livePlate.map { HoverPopoverPose(plateFrame: $0, alpha: interrupted.alpha) }
            generation = UUID(); cards.forEach { $0.retire() }; cards = []
            isPresenting = false; isSwitching = false
        } else {
            // Separate monitors may have different scales or a gap between them.
            // Start on the destination display instead of flying across desktops.
            teardownPanels(animated: false)
            existingPlatePose = nil
        }
        snapshots.displayedThumbnails = list == nil ? Set(currentWindows.map(\.identity)) : []
        closedIdentities = initialClosed
        let token = generation
        let computed = computeLayout(
            windowSizes: currentWindows.map { list == nil ? snapshots.cached($0.identity)?.size ?? $0.frame.size : $0.frame.size }, list: list,
            anchor: anchor,
            screen: screen,
            height: previewHeight,
            focusedIndex: list == nil ? currentWindows.firstIndex(where: \.focused) : nil
        )
        let plateFrame = computed.plateFrame
        let finalFrame = computed.finalFrame
        let documentSize = computed.documentSize
        _ = TaskbarGlassAppearance.isPreviewInstalled
        let p = existing ?? PreviewPanel(contentRect: finalFrame,styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.title = L10n.tr("Window previews"); p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear
        p.acceptsMouseMovedEvents = true
        p.prefersActiveGlass = style.usesLiquidGlass
        p.appearance = style.appearance; p.animationBehavior = .none
        p.hasShadow = false; p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle]
        for (i,window) in currentWindows.enumerated() {
            let card = PreviewCard(window:window,status:list == nil ? snapshots.placeholder(window.identity) : "",
                                   style:style,size:computed.frames[i].size,imageHeight:computed.imageHeight,
                                   list:list,icon:appIcons[TaskbarAppIdentity(window.identity)])
            card.frame.origin = computed.frames[i].origin
            card.hoverChanged = { [weak self,weak card] entered in
                guard let self, let card, card.list == nil else { return }
                let current = card.windowState
                if entered {
                    guard card.active, !card.actionPressSuppressed else {
                        if self.fullHoverCard === card { self.fullHoverCard = nil }
                        self.fullSizeHover?(card,current,false)
                        return
                    }
                    self.fullHoverCard = card
                } else if self.fullHoverCard === card {
                    self.fullHoverCard = nil
                }
                self.fullSizeHover?(card,current,entered)
            }
            card.pressBegan = { [weak self] in self?.fullSize.holdForSelection(window.identity) }
            card.pressCancelled = { [weak self] in self?.fullSize.cancel(for:window.identity) }
            card.choose = { [weak self, weak card] in
                guard let self, let card else { return }
                let current = card.windowState
                choose(current)
                self.hide(preservingActivation: current.identity)
            }
            card.middleClick = { [weak self, weak card] in
                guard let self, let card, let middleClick = self.middleClick else { return }
                let current = card.windowState
                let keepOpen = self.shouldKeepOpen(for: .closeWindow, target: current)
                guard middleClick(current) else { return }
                if keepOpen {
                    self.beginKeepOpenAction(.closeWindow, card: card, window: current)
                } else {
                    self.hide(animated: false)
                }
            }
            card.contextMenu = { [weak self, weak card] in
                guard let self, let card else { return AppMenu() }
                return self.contextMenu?(card.windowState) ?? AppMenu()
            }
            card.perform = { [weak self, weak card] action in
                guard let self, let card else { return }
                let current = card.windowState
                if self.shouldKeepOpen(for: action, target: current) {
                    self.beginKeepOpenAction(action, card: card, window: current)
                    perform(current, action)
                } else {
                    self.hide(animated: false)
                    perform(current, action)
                }
            }
            cards.append(card)
            if list != nil { continue }
            card.thumbnail = initialImages[window.identity] ?? snapshots.cachedThumbnail(window.identity)
            refresh(card:card,window:window,snapshots:snapshots,prepared:prepared,canCreateWindow:canCreateWindow)
        }
        let chrome: PreviewChrome
        let needsReplacementChrome: Bool
        if let existingChrome = existing?.contentView as? PreviewChrome {
            existingChrome.update(frame:NSRect(origin:.zero,size:finalFrame.size),style:style,cards:cards,
                                  documentSize:documentSize,initialScrollX:computed.initialScrollX)
            chrome = existingChrome
            needsReplacementChrome = false
        } else {
            chrome = PreviewChrome(frame:NSRect(origin:.zero,size:finalFrame.size),style:style,cards:cards,
                                   documentSize:documentSize,initialScrollX:computed.initialScrollX)
            chrome.identifier = NSUserInterfaceItemIdentifier("preview-content")
            needsReplacementChrome = true
        }
        chrome.onScrollReconcile = { [weak self] in self?.reconcileFullSizeHover() }
        let wasNil = panel == nil
        panel = p; activeChrome = chrome; displayID = destinationID; presentationScreen = screen
        presentationHeight = previewHeight; anchorRect = anchor
        if wasNil { onActivityChanged?() }
        if list == nil { startLiveRefresh(snapshots:snapshots) }
        p.ignoresMouseEvents = !plateFrame.contains(NSEvent.mouseLocation)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            chrome.clearCrossHandoffContentFade()
            if needsReplacementChrome { p.contentView = chrome }
            p.setFrame(finalFrame,display: true); p.alphaValue = 1
            chrome.needsLayout = true; chrome.layoutSubtreeIfNeeded(); p.orderFrontRegardless()
            onGeometryChanged?(); return
        }
        if existing != nil {
            chrome.clearCrossHandoffContentFade()
            let fromPose = existingPlatePose.map {
                (frame: $0.motionSourceWindowFrame(forTargetWindowFrame: finalFrame.integral, shadowInset: PreviewChrome.shadowInset),
                 alpha: $0.alpha)
            }
            isSwitching = true
            animate(p,to: finalFrame,alpha: 1,
                    curve: HoverPopoverMotion.handoffCurve(from: existingPlatePose?.plateFrame ?? plateFrame, to: plateFrame),
                    from: fromPose,content: needsReplacementChrome ? chrome : nil) { [weak self] in
                guard let self, self.generation == token else { return }
                self.isSwitching = false
                self.updateMousePassthrough(at: NSEvent.mouseLocation)
                self.onGeometryChanged?()
            }
            p.orderFrontRegardless()
            return
        }
        if let handoffFrom {
            let sourceFrame = handoffFrom.motionSourceWindowFrame(
                forTargetWindowFrame: finalFrame.integral,
                shadowInset: PreviewChrome.shadowInset
            )
            isSwitching = true
            animate(p, to: finalFrame, alpha: 1,
                    curve: HoverPopoverMotion.handoffCurve(from: handoffFrom.plateFrame, to: plateFrame),
                    from: (frame: sourceFrame, alpha: handoffFrom.alpha),
                    content: chrome) { [weak self] in
                guard let self, self.generation == token else { return }
                self.isSwitching = false
                self.updateMousePassthrough(at: NSEvent.mouseLocation)
                self.onGeometryChanged?()
            }
            chrome.animateCrossHandoffContentFadeIn()
            p.orderFrontRegardless()
            return
        }
        chrome.clearCrossHandoffContentFade()
        p.contentView = chrome
        chrome.needsLayout = true; chrome.layoutSubtreeIfNeeded()
        p.alphaValue = 0; p.setFrame(finalFrame.offsetBy(dx: 0,dy: -HoverPopoverMotion.travel),display: false)
        p.orderFrontRegardless(); isPresenting = true
        animate(p,to: finalFrame,alpha: 1,
                curve: HoverPopoverMotion.openCurve) { [weak self] in
            guard let self, self.generation == token else { return }
            self.isPresenting = false
            self.updateMousePassthrough(at: NSEvent.mouseLocation)
            self.onGeometryChanged?()
        }
    }
    private func refresh(card:PreviewCard,window:TrackedWindow,snapshots:SnapshotService,
                         prepared:Set<WindowIdentity>,canCreateWindow:@escaping (TrackedWindow) async -> Bool) {
        let token=generation, policyRevision=snapshots.protectionRevision
        if !prepared.contains(window.identity) {
            refreshTasks.append(Task { [weak self,weak card] in
                // Minimized and hidden windows can be captured in place.
                let image = await snapshots.capture(window.identity)
                guard !Task.isCancelled, self?.generation == token, snapshots.protectionRevision == policyRevision, let card else { return }
                if let image { card.thumbnail = image }
                card.placeholder = snapshots.placeholder(window.identity)
            })
        }
        let query = newWindowQueries[window.identity.pid] ?? Task {
            await canCreateWindow(window)
        }
        newWindowQueries[window.identity.pid] = query
        refreshTasks.append(Task { [weak self,weak card] in
            let available = await query.value
            guard !Task.isCancelled, self?.generation == token, snapshots.protectionRevision == policyRevision, let card else { return }
            card.newWindowAvailable = available
        })
    }

}
