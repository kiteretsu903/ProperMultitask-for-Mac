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
    var onActivityChanged: (() -> Void)?
    private weak var fullHoverCard: PreviewCard?
    init() {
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
            card.setTrafficLightCapsuleHovered(overPanel && card.trafficLightCapsuleContains(screenPoint: point))
        }
        if event == .leftMouseDown {
            if let card = cards.first(where:{ $0.identity == fullSize.identity && $0.selectionContains(point) }) {
                fullSize.holdForSelection(card.identity)
            } else {
                if let card = cards.first(where:{ $0.actionButtonContains(screenPoint: point) }) {
                    card.suppressFullSizeAfterActionPress()
                    if fullHoverCard === card { fullHoverCard = nil }
                }
                fullSize.cancel(animated:false)
            }
        } else if event == .rightMouseDown {
            fullSize.cancel(animated:false)
        } else if (event == .leftMouseUp || event == .mouseMoved || event == nil), NSEvent.pressedMouseButtons == 0 {
            for card in cards where card.actionPressSuppressed && !card.actionButtonContains(screenPoint: point) {
                card.clearActionPressSuppression()
            }
        }
    }
    private(set) var panel: PreviewPanel?
    private(set) var cards: [PreviewCard] = []
    private var retiring: [PreviewPanel] = []
    private var generation = UUID()
    private var motions: [Int:PanelMotion] = [:]
    private var motionDestinations: [Int:NSRect] = [:]
    private(set) var isPresenting = false
    private(set) var isDismissing = false
    private(set) var isSwitching = false
    private var displayID: UInt32?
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
            stopLiveRefresh()
            stopObservingProtection?()
        }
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
        let bottom = max(0,layout.size.height-min(layout.size.height,screen.visibleFrame.height-80)-16)
        return zip(windows,layout.frames).filter { $0.1.maxY > bottom }.map { $0.0 }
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
        var closed: Set<WindowIdentity> = []
        for card in cards {
            if let live = byID[card.identity] {
                card.updateWindowState(live)
                if live.minimized || live.appHidden {
                    liveRefreshTasks.removeValue(forKey: card.identity)?.cancel()
                }
            } else {
                closed.insert(card.identity)
                liveRefreshTasks.removeValue(forKey: card.identity)?.cancel()
            }
        }
        closedIdentities = closed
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
        panel = nil; anchorRect = .zero; cards.forEach { $0.retire() }; cards = []; cancelMotion(old)
        onActivityChanged?()
        old.ignoresMouseEvents = true
        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { old.orderOut(nil); return }
        retiring.append(old); isDismissing = true
        animate(old,to: old.frame.offsetBy(dx: 0,dy: -8),alpha: 0,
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
        cancelPreparation()
        cancelRefreshTasks()
        generation = UUID(); isPresenting = false; isSwitching = false
        displayID = nil
        for old in retiring {
            _ = interruptMotion(old)
            old.orderOut(nil)
        }
        retiring.removeAll(); isDismissing = false
        guard let old = panel else { return }
        closedIdentities.removeAll()
        panel = nil; anchorRect = .zero; cards.forEach { $0.retire() }; cards = []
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
        displayID == display && panel?.isVisible == true && visibleFrame?.insetBy(dx: -8,dy: -12).contains(point) == true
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
    private var visibleFrame: NSRect? {
        guard let panel else { return nil }
        let number = panel.windowNumber
        if let motion = motions[number], let dest = motionDestinations[number] {
            return HoverPopoverPose.livePlateFrame(
                visualWindowFrame: motion.visibleFrame,
                restingWindowFrame: dest,
                shadowInset: PreviewChrome.shadowInset
            )
        }
        return panel.frame.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset)
    }
    func visiblePlatePose(on displayID: UInt32) -> HoverPopoverPose? {
        if let panel, self.displayID == displayID, panel.isVisible, let plate = visibleFrame {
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
                    visualWindowFrame: motion.visibleFrame,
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
              consumeHandoff: (() -> HoverPopoverPose?)? = nil,
              isStillValid: @escaping () -> Bool = { true },
              canCreateWindow: @escaping (TrackedWindow) async -> Bool,
              choose: @escaping (TrackedWindow) -> Void,
              perform: @escaping (TrackedWindow,PreviewAction) -> Void) {
        fullSize.reset(); fullHoverCard = nil
        cancelPreparation()
        guard !windows.isEmpty else { hide(); return }
        observeProtection(snapshots)
        // This explicit show owns the replacement; only external policy changes
        // need to replay the last request.
        replayShow=nil
        if !sessionAlreadyStarted { snapshots.beginPreviewSession() }
        presentationStyle=style
        replayShow = { [weak self,weak snapshots] in
            guard let self, let snapshots else { return }
            self.show(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,
                      style:self.presentationStyle,previewHeight:previewHeight,sessionAlreadyStarted:true,isStillValid:isStillValid,
                      canCreateWindow:canCreateWindow,choose:choose,perform:perform)
        }
        let missing = Self.firstViewport(windows,screen:screen,snapshots:snapshots,height:previewHeight).filter {
            snapshots.cached($0.identity) == nil
        }
        guard snapshots.permitted && !missing.isEmpty else {
            guard isStillValid() else { return }
            present(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,style:style,
                    previewHeight:previewHeight,consumeHandoff:consumeHandoff,
                    canCreateWindow:canCreateWindow,choose:choose,perform:perform)
            return
        }
        let requestID = preparationID
        preparationDisplay = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let pendingLayout = PreviewLayout(
            windowSizes: windows.map { snapshots.cached($0.identity)?.size ?? $0.frame.size },
            height: previewHeight,
            availableWidth: screen.visibleFrame.width - 16,
            availableHeight: screen.visibleFrame.height - 80
        )
        let pendingWidth = pendingLayout.size.width
        let pendingHeight = min(pendingLayout.size.height, screen.visibleFrame.height - 80)
        preparingAnchorRect = anchor
        preparingPlateFrame = NSRect(
            x: min(max(anchor.midX - pendingWidth / 2, screen.frame.minX + 8), screen.frame.maxX - pendingWidth - 8).rounded(),
            y: min(anchor.maxY + HoverPopoverMotion.anchorGap, screen.frame.maxY - pendingHeight - 8).rounded(),
            width: pendingWidth,
            height: pendingHeight
        )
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
                         previewHeight:previewHeight,initialImages:images,prepared:Set(missing.map(\.identity)),
                         consumeHandoff:consumeHandoff,
                         canCreateWindow:canCreateWindow,choose:choose,perform:perform)
        }
    }
    private func present(windows: [TrackedWindow], anchor: NSRect, screen: NSScreen, snapshots: SnapshotService,
              style: TaskbarStyle, previewHeight: CGFloat,
              initialImages: [WindowIdentity:NSImage] = [:], prepared: Set<WindowIdentity> = [],
              consumeHandoff: (() -> HoverPopoverPose?)? = nil,
              canCreateWindow: @escaping (TrackedWindow) async -> Bool,
              choose: @escaping (TrackedWindow) -> Void,
              perform: @escaping (TrackedWindow,PreviewAction) -> Void) {
        let handoffFrom = consumeHandoff?()
        let destinationID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let currentWindows = latestWindows.map { latest in windows.map { latest[$0.identity] ?? $0 } } ?? windows
        let initialClosed = latestWindows.map { latest in Set(windows.map(\.identity).filter { latest[$0] == nil }) } ?? []
        if panel != nil && displayID == destinationID && cards.map(\.identity) == currentWindows.map(\.identity) {
            anchorRect = anchor
            snapshots.displayedThumbnails = Set(currentWindows.map(\.identity))
            closedIdentities = initialClosed
            if style != presentationStyle { applyStyle(style) }
            cancelRefreshTasks()
            for (window,card) in zip(currentWindows,cards) {
                card.updateWindowState(window)
                if let image=initialImages[window.identity] ?? snapshots.cached(window.identity) { card.thumbnail=image }
                card.placeholder=snapshots.placeholder(window.identity)
                refresh(card:card,window:window,snapshots:snapshots,prepared:prepared,canCreateWindow:canCreateWindow)
            }
            startLiveRefresh(snapshots:snapshots)
            return
        }
        fullSize.reset()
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
        snapshots.displayedThumbnails = Set(currentWindows.map(\.identity))
        closedIdentities = initialClosed
        let token = generation
        let layout = PreviewLayout(windowSizes: currentWindows.map { snapshots.cached($0.identity)?.size ?? $0.frame.size },
                                   height: previewHeight,availableWidth: screen.visibleFrame.width-16,
                                   availableHeight: screen.visibleFrame.height-80)
        let width = layout.size.width
        let height = min(layout.size.height,screen.visibleFrame.height-80)
        // PanelMotion integralizes the destination. Align the origin first so
        // odd preview widths cannot gain an extra point of right-hand padding.
        let plateFrame = NSRect(x: min(max(anchor.midX-width/2,screen.frame.minX+8),screen.frame.maxX-width-8).rounded(),
                                y: min(anchor.maxY+HoverPopoverMotion.anchorGap,screen.frame.maxY-height-8).rounded(),width: width,height: height)
        let finalFrame = plateFrame.insetBy(dx:-PreviewChrome.shadowInset,dy:-PreviewChrome.shadowInset)
        _ = TaskbarGlassAppearance.isPreviewInstalled
        let p = existing ?? PreviewPanel(contentRect: finalFrame,styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.title = L10n.tr("Window previews"); p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear
        p.prefersActiveGlass = style.usesLiquidGlass
        p.appearance = style.appearance; p.animationBehavior = .none
        p.hasShadow = false; p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle]
        for (i,window) in currentWindows.enumerated() {
            let card = PreviewCard(window: window,status: snapshots.placeholder(window.identity),style: style,size: layout.frames[i].size,imageHeight: layout.imageHeight)
            card.frame.origin = layout.frames[i].origin
            card.hoverChanged = { [weak self,weak card] entered in
                guard let self, let card else { return }
                if entered {
                    guard card.active, !card.actionPressSuppressed else {
                        if self.fullHoverCard === card { self.fullHoverCard = nil }
                        self.fullSizeHover?(card,window,false)
                        return
                    }
                    self.fullHoverCard = card
                } else if self.fullHoverCard === card {
                    self.fullHoverCard = nil
                }
                self.fullSizeHover?(card,window,entered)
            }
            card.pressBegan = { [weak self] in self?.fullSize.holdForSelection(window.identity) }
            card.pressCancelled = { [weak self] in self?.fullSize.cancel(for:window.identity) }
            card.choose = { [weak self] in
                choose(window)
                self?.hide(preservingActivation:window.identity)
            }
            card.middleClick = { [weak self] in
                guard let self, let middleClick = self.middleClick, middleClick(window) else { return }
                self.hide(animated:false)
            }
            card.contextMenu = { [weak self] in
                self?.contextMenu?(window) ?? AppMenu()
            }
            card.perform = { [weak self] action in
                guard let self else { return }
                self.hide(animated: false)
                perform(window,action)
            }
            cards.append(card)
            card.thumbnail = initialImages[window.identity] ?? snapshots.cached(window.identity)
            refresh(card:card,window:window,snapshots:snapshots,prepared:prepared,canCreateWindow:canCreateWindow)
        }
        let documentSize = CGSize(width:width-2*CGFloat(PreviewLayout.chromeInset),height:layout.size.height-2*CGFloat(PreviewLayout.chromeInset))
        let chrome: PreviewChrome
        let needsReplacementChrome: Bool
        if let existingChrome = existing?.contentView as? PreviewChrome {
            existingChrome.update(frame:NSRect(origin:.zero,size:finalFrame.size),style:style,cards:cards,documentSize:documentSize)
            chrome = existingChrome
            needsReplacementChrome = false
        } else {
            chrome = PreviewChrome(frame:NSRect(origin:.zero,size:finalFrame.size),style:style,cards:cards,documentSize:documentSize)
            chrome.identifier = NSUserInterfaceItemIdentifier("preview-content")
            needsReplacementChrome = true
        }
        chrome.onScrollReconcile = { [weak self] in self?.reconcileFullSizeHover() }
        let wasNil = panel == nil
        panel = p; displayID = destinationID; anchorRect = anchor
        if wasNil { onActivityChanged?() }
        startLiveRefresh(snapshots:snapshots)
        p.ignoresMouseEvents = !plateFrame.contains(NSEvent.mouseLocation)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            chrome.clearCrossHandoffContentFade()
            if needsReplacementChrome { p.contentView = chrome }
            p.setFrame(finalFrame,display: true); p.alphaValue = 1
            chrome.needsLayout = true; chrome.layoutSubtreeIfNeeded(); p.orderFrontRegardless(); return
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
            }
            chrome.animateCrossHandoffContentFadeIn()
            p.orderFrontRegardless()
            return
        }
        chrome.clearCrossHandoffContentFade()
        p.contentView = chrome
        chrome.needsLayout = true; chrome.layoutSubtreeIfNeeded()
        p.alphaValue = 0; p.setFrame(finalFrame.offsetBy(dx: 0,dy: -10),display: false)
        p.orderFrontRegardless(); isPresenting = true
        animate(p,to: finalFrame,alpha: 1,
                curve: HoverPopoverMotion.openCurve) { [weak self] in
            guard let self, self.generation == token else { return }
            self.isPresenting = false
            self.updateMousePassthrough(at: NSEvent.mouseLocation)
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
