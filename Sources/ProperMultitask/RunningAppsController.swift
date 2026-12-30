import AppKit
import QuartzCore
import TaskbarCore

@MainActor final class RunningAppsPanel: NSPanel {
    var prefersActiveGlass = false
    var allowKeyFocus = false
    var onEscape: (() -> Void)?

    private var restingCollectionBehavior: NSWindow.CollectionBehavior?
    private var spaceMoveToken: UInt64 = 0

    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }

    func makeKeyForOpening() {
        makeKey()
        makeFirstResponder(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if !allowKeyFocus && (event.type == .keyDown || event.type == .keyUp) {
            return
        }
        if event.type == .keyDown, event.keyCode == 48, firstResponder === self,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           let chrome = contentView as? RunningAppsChrome, chrome.model.beginNavigation(backwards: event.modifierFlags.contains(.shift)) {
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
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

@MainActor final class RunningAppsController {
    enum PresentationMode {
        case hidden, hover, locked
    }

    static let postActionGraceDuration: TimeInterval = 0.55

    private(set) var mode: PresentationMode = .hidden
    private(set) var displayID: UInt32?
    private(set) var panel: RunningAppsPanel?

    var isVisible: Bool { mode != .hidden }
    var isLockedOpen: Bool { mode == .locked }

    var onWillPresent: ((UInt32, PresentationMode) -> HoverPopoverPose?)?
    var onPresentationChanged: (() -> Void)?
    var snapshotProvider: (() -> RunningAppsSnapshot)?
    var iconProvider: ((RunningAppEntry) -> NSImage)?
    var contextMenuProvider: ((RunningAppEntry) -> AppMenu)?
    var onRefreshBackgroundApps: (() -> Void)?
    var onOpenApp: ((RunningAppEntry) -> Void)?
    var onQuitApp: ((RunningAppEntry, Bool) -> Void)?
    var onStopBackgroundApp: ((RunningAppEntry, Bool) -> Void)?
    var onQuitAllWindowless: (([RunningAppEntry]) -> Void)?
    var onOpenBackgroundActivitySettings: (() -> Void)?

    private let settings: Settings
    private var resize: (start: NSRect, width: CGFloat?, height: CGFloat?)?

    init(settings: Settings) {
        self.settings = settings
    }

    private var chrome: RunningAppsChrome?
    private(set) var sceneModel: RunningAppsSceneModel?
    private var enabled = true
    private var generation = UUID()
    private var presentationCompletionWork: DispatchWorkItem?
    private var idleReleaseWork: DispatchWorkItem?
    private var noticeDismissWork: DispatchWorkItem?
    private var isAnimatingOut = false
    private var lastVisibleDisplayID: UInt32?
    private var handoffMotion: PanelMotion?
    private var handoffMotionDestination: NSRect?
    private var currentStyle = TaskbarStyle()
    private var currentSnapshot = RunningAppsSnapshot.empty
    private var anchorRect = NSRect.zero
    private var currentScreen: NSScreen?

    private var hoverDismissWork: DispatchWorkItem?
    private var postActionGraceUntil: TimeInterval = 0
    private var lastHideDelay: TimeInterval = 0.1
    private var lastTrackingMenu = false

    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localEscapeMonitor: Any?

    deinit {
        MainActor.assumeIsolated {
            _ = handoffMotion?.interrupt()
            handoffMotion = nil
            handoffMotionDestination = nil
            hoverDismissWork?.cancel()
            presentationCompletionWork?.cancel()
            idleReleaseWork?.cancel()
            noticeDismissWork?.cancel()
            removeModifierMonitors()
            panel?.orderOut(nil)
            panel = nil
            chrome = nil
            sceneModel = nil
        }
    }

    func setEnabled(_ isEnabled: Bool, style: TaskbarStyle) {
        enabled = isEnabled
        if !isEnabled {
            hide(animated: false)
            releasePanel()
        }
        applyStyle(style)
    }

    private func releasePanel() {
        panel?.orderOut(nil)
        _ = handoffMotion?.interrupt()
        handoffMotion = nil
        handoffMotionDestination = nil
        idleReleaseWork?.cancel()
        idleReleaseWork = nil
        noticeDismissWork?.cancel()
        noticeDismissWork = nil
        generation = UUID()
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        isAnimatingOut = false
        lastVisibleDisplayID = nil
        removeModifierMonitors()
        panel = nil
        chrome = nil
        sceneModel = nil
    }

    private func stopHandoffMotion() {
        guard let restoredFrame = handoffMotionDestination else { return }
        if let motion = handoffMotion {
            _ = motion.interrupt()
            handoffMotion = nil
        }
        handoffMotionDestination = nil
        guard let panel, let chrome else { return }
        if panel.isVisible {
            panel.disableScreenUpdatesUntilFlush()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = chrome.layer {
            layer.removeAnimation(forKey: "running-apps-handoff-close-position")
            layer.removeAnimation(forKey: "running-apps-handoff-close-opacity")
            layer.transform = CATransform3DIdentity
            layer.opacity = 1
            layer.anchorPoint = .zero
            layer.position = .zero
        }
        if !panel.frame.equalTo(restoredFrame) {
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

    private func installModifierMonitors() {
        if localFlagsMonitor == nil {
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.updateOptionKeyState(event.modifierFlags.contains(.option))
                }
                return event
            }
        }
        if globalFlagsMonitor == nil {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.updateOptionKeyState(event.modifierFlags.contains(.option))
                }
            }
        }
        if localEscapeMonitor == nil {
            localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard let self, self.isVisible else { return false }
                        self.hide(animated: true)
                        return true
                    }
                    if handled { return nil }
                }
                return event
            }
        }
    }

    private func removeModifierMonitors() {
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localEscapeMonitor {
            NSEvent.removeMonitor(localEscapeMonitor)
            self.localEscapeMonitor = nil
        }
    }

    private func updateOptionKeyState(_ pressed: Bool) {
        if let sceneModel, sceneModel.optionKeyPressed != pressed {
            sceneModel.optionKeyPressed = pressed
        }
    }

    func recordInteractiveAction(keepRowPositions: Bool = false) {
        // Keep the next Quit button under the pointer even if the taskbar recenters or a helper appears.
        if !keepRowPositions {
            sceneModel?.heldPlate = nil
        } else if let sceneModel, sceneModel.heldPlate?.frozen == nil, let frame = visibleFrame {
            sceneModel.heldPlate = (sceneModel.heldPlate?.anchorX ?? anchorRect.midX, (frame, sceneModel.needsVerticalScroll))
        }
        postActionGraceUntil = ProcessInfo.processInfo.systemUptime + Self.postActionGraceDuration
        stopHoverDismiss()
    }

    // MARK: - Presentation

    func toggle(at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle) {
        guard enabled else { return }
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
        open(at: anchor, on: screen, style: style, mode: .locked)
    }

    func open(
        at anchor: NSRect,
        on screen: NSScreen,
        style: TaskbarStyle,
        mode targetMode: PresentationMode
    ) {
        guard enabled else { return }
        let destinationID = Self.screenDisplayID(screen)
        let previousDisplayID = displayID
        let wasVisible = isVisible
        let wasAnimatingOut = isAnimatingOut
        let interruptedHandoff = wasAnimatingOut && handoffMotionDestination != nil
            ? visiblePlatePose(on: destinationID) : nil
        let interruptedPose = wasAnimatingOut && handoffMotionDestination == nil ? chrome?.presentationMotionState : nil
        stopHandoffMotion()
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        idleReleaseWork?.cancel()
        idleReleaseWork = nil
        noticeDismissWork?.cancel()
        noticeDismissWork = nil
        isAnimatingOut = false
        postActionGraceUntil = 0
        sceneModel?.heldPlate = nil
        resize = nil
        anchorRect = anchor
        currentScreen = screen
        currentStyle = style
        stopHoverDismiss()

        if wasAnimatingOut {
            chrome?.resetTransientPresentationState()
        }

        onRefreshBackgroundApps?()
        let snapshot = snapshotProvider?() ?? currentSnapshot
        currentSnapshot = snapshot

        let computed = computePanelLayout(anchor: anchor, screen: screen, snapshot: snapshot)
        let targetFrame = computed.frame

        let p: RunningAppsPanel
        if let existing = panel {
            p = existing
        } else {
            _ = TaskbarGlassAppearance.isRunningAppsInstalled
            p = RunningAppsPanel(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = L10n.tr("Running Apps")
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
            p.onEscape = { [weak self] in self?.hide(animated: true) }
        }

        let model = sceneModel ?? makeSceneModel(
            snapshot: snapshot,
            style: style,
            columns: computed.layout.columns,
            needsVerticalScroll: computed.layout.needsVerticalScroll
        )
        model.updateSnapshot(
            snapshot,
            columns: computed.layout.columns,
            needsVerticalScroll: computed.layout.needsVerticalScroll
        )
        if model.style != style { model.style = style }
        sceneModel = model
        updateOptionKeyState(NSEvent.modifierFlags.contains(.option))

        let contentChrome: RunningAppsChrome
        if let existingChrome = chrome {
            contentChrome = existingChrome
        } else {
            let created = RunningAppsChrome(frame: NSRect(origin: .zero, size: targetFrame.size), model: model)
            created.identifier = NSUserInterfaceItemIdentifier("running-apps-content")
            chrome = created
            contentChrome = created
        }

        if p.contentView !== contentChrome {
            p.contentView = contentChrome
        }

        let handoffFrom = onWillPresent?(destinationID, targetMode)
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
        installModifierMonitors()

        let token = UUID()
        generation = token
        let alreadyOnDisplay = wasVisible && previousDisplayID == destinationID && p.isVisible

        if let source = handoffFrom ?? interruptedHandoff, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !alreadyOnDisplay {
            contentChrome.setPresentationPose(opacity: 1, translationY: 0)
            startHandoff(from: source, to: targetFrame, panel: p)
            if handoffFrom != nil {
                contentChrome.animateCrossHandoffContentFadeIn()
            }
            if targetMode == .locked {
                NSApp.activate(ignoringOtherApps: true)
                p.orderFrontRegardless()
                p.makeKeyForOpening()
            } else {
                p.orderFrontRegardless()
            }
            onPresentationChanged?()
            return
        }

        contentChrome.clearCrossHandoffContentFade()

        if !p.frame.equalTo(targetFrame) {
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
                p.makeKeyForOpening()
            } else {
                p.orderFrontRegardless()
            }
            onPresentationChanged?()
            return
        }

        let startOpacity: Float = interruptedPose?.opacity ?? 0
        let startY: CGFloat = interruptedPose?.translationY ?? -HoverPopoverMotion.travel
        contentChrome.setPresentationPose(opacity: startOpacity, translationY: startY)
        if targetMode == .locked {
            NSApp.activate(ignoringOtherApps: true)
            p.orderFrontRegardless()
            p.makeKeyForOpening()
        } else {
            p.orderFrontRegardless()
        }

        let openDuration = HoverPopoverMotion.openDuration
        contentChrome.animatePresentation(
            fromOpacity: startOpacity,
            toOpacity: 1,
            fromY: startY,
            toY: 0,
            duration: openDuration,
            timing: HoverPopoverMotion.openTiming
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.presentationCompletionWork = nil
            self.updateMousePassthrough(at: NSEvent.mouseLocation)
        }
        presentationCompletionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + openDuration, execute: work)
        onPresentationChanged?()
    }

    private func startHandoff(from source: HoverPopoverPose, to target: NSRect, panel: RunningAppsPanel) {
        let sourceFrame = source.motionSourceWindowFrame(
            forTargetWindowFrame: target.integral,
            plateInsets: Self.plateInsets
        )
        let movingContent = handoffMotion == nil ? nil : chrome
        _ = handoffMotion?.interrupt()
        movingContent?.removeFromSuperview()
        handoffMotionDestination = target.integral
        handoffMotion = PanelMotion(
            panel: panel,
            to: target,
            alpha: 1,
            curve: HoverPopoverMotion.handoffCurve(from: source.plateFrame, to: Self.plateRect(forWindowFrame: target)),
            from: (frame: sourceFrame, alpha: source.alpha),
            content: movingContent
        ) { [weak self] in
            guard let self else { return }
            self.handoffMotion = nil
            self.handoffMotionDestination = nil
            self.updateMousePassthrough(at: NSEvent.mouseLocation)
        }
    }

    func promoteToLockedOpen() {
        guard mode == .hover, let panel else { return }
        if handoffMotion != nil {
            // The moving host intercepts hit tests. A click must unlock the actual controls immediately.
            stopHandoffMotion()
            chrome?.layoutSubtreeIfNeeded()
            panel.ignoresMouseEvents = !containsPoint(NSEvent.mouseLocation)
        }
        mode = .locked
        stopHoverDismiss()
        panel.allowKeyFocus = true
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKeyForOpening()
        onPresentationChanged?()
    }

    func dismissForHandoff() {
        stopHoverDismiss()
        let hadVisibleState = isVisible || isAnimatingOut || panel?.isVisible == true
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        mode = .hidden
        displayID = nil
        postActionGraceUntil = 0
        generation = UUID()
        finalizeHiddenState(orderOut: true)
        if hadVisibleState {
            onPresentationChanged?()
        }
    }

    func hide(animated: Bool = true) {
        stopHoverDismiss()
        guard isVisible || isAnimatingOut || panel?.isVisible == true else { return }
        if isAnimatingOut && animated && panel?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return
        }
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        mode = .hidden
        displayID = nil
        postActionGraceUntil = 0

        let hideToken = UUID()
        generation = hideToken
        guard let panel else {
            finalizeHiddenState(orderOut: false)
            onPresentationChanged?()
            return
        }

        panel.allowKeyFocus = false
        PanelResizeCursor.clear()
        panel.ignoresMouseEvents = true
        removeModifierMonitors()

        if !animated || !panel.isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finalizeHiddenState(orderOut: true)
            onPresentationChanged?()
            return
        }

        let closeDuration = HoverPopoverMotion.closeDuration
        let closeTiming = HoverPopoverMotion.closeTiming
        if let motion = handoffMotion {
            let dest = motion.destination
            let (liveFrame, liveAlpha) = motion.interrupt()
            handoffMotion = nil
            isAnimatingOut = true
            if let layer = chrome?.layer {
                let sx = liveFrame.width / max(1, dest.width)
                let sy = liveFrame.height / max(1, dest.height)
                let startPos = NSPoint(x: liveFrame.minX - panel.frame.minX, y: liveFrame.minY - panel.frame.minY)
                let endPos = NSPoint(x: startPos.x, y: startPos.y - HoverPopoverMotion.travel)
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

                layer.add(move, forKey: "running-apps-handoff-close-position")
                layer.add(fade, forKey: "running-apps-handoff-close-opacity")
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
            toY: -HoverPopoverMotion.travel,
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
        stopHandoffMotion()
        presentationCompletionWork?.cancel()
        presentationCompletionWork = nil
        idleReleaseWork?.cancel()
        idleReleaseWork = nil
        noticeDismissWork?.cancel()
        noticeDismissWork = nil
        isAnimatingOut = false
        removeModifierMonitors()
        if orderOut {
            lastVisibleDisplayID = nil
        }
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

    func updateSnapshot(_ snapshot: RunningAppsSnapshot) {
        guard currentSnapshot != snapshot else { return }
        currentSnapshot = snapshot
        if let notice = sceneModel?.backgroundStopNotice,
           !snapshot.background.contains(where: { $0.id == notice.entryID }) {
            clearBackgroundStopNotice(reposition: false)
        }
        guard isVisible else { return }
        repositionPanel()
    }

    func handleBackgroundStopFailure(_ entry: RunningAppEntry) {
        guard isVisible, let sceneModel else { return }
        sceneModel.backgroundStopNotice = BackgroundStopNotice(entryID: entry.id, appName: entry.name)
        repositionPanel()
        noticeDismissWork?.cancel()
        let entryID = entry.id
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sceneModel?.backgroundStopNotice?.entryID == entryID else { return }
                self.clearBackgroundStopNotice(reposition: self.isVisible)
            }
        }
        noticeDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: work)
    }

    private func clearBackgroundStopNotice(reposition: Bool) {
        noticeDismissWork?.cancel()
        noticeDismissWork = nil
        guard sceneModel?.backgroundStopNotice != nil else { return }
        sceneModel?.backgroundStopNotice = nil
        if reposition, isVisible {
            repositionPanel()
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

    func applyStyle(_ style: TaskbarStyle) {
        currentStyle = style
        chrome?.applyStyle(style)
        if let panel {
            panel.prefersActiveGlass = style.usesLiquidGlass
            panel.appearance = style.appearance
        }
    }

    // MARK: - Handoff Geometry & Hit Testing

    private static let plateInsets = NSEdgeInsets(
        top: PreviewChrome.shadowInset,
        left: PreviewChrome.shadowInset,
        bottom: PreviewChrome.shadowInset + RunningAppsChrome.motionBottomSlack,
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

    func visiblePlatePose(on displayID: UInt32, forHandoff: Bool = false) -> HoverPopoverPose? {
        guard let panel, panel.isVisible else { return nil }
        if let motion = handoffMotion, let dest = handoffMotionDestination {
            guard isVisible && self.displayID == displayID else { return nil }
            let plate = HoverPopoverPose.livePlateFrame(
                visualWindowFrame: forHandoff ? motion.handoffFrame : motion.visibleFrame,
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
        guard isVisible, let panel, panel.isVisible, NSEvent.pressedMouseButtons == 0, let plate = visibleFrame else { return }
        PanelResizeCursor.update(panel, at: point, in: plate, height: RunningAppsLayout.topChromeInset,
                                 radius: RunningAppsLayout.plateCornerRadius, sideWidth: RunningAppsLayout.resizeEdgeWidth)
    }

    func pointerEvent(
        _ event: NSEvent.EventType?,
        at point: NSPoint,
        overButton: Bool,
        trackingMenu: Bool,
        hideDelay: TimeInterval,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard isVisible else { return }
        lastHideDelay = hideDelay
        lastTrackingMenu = trackingMenu
        updateOptionKeyState(NSEvent.modifierFlags.contains(.option))
        if mode == .locked, event == .leftMouseDown || event == .rightMouseDown,
           !overButton, !trackingMenu, !containsPoint(point) {
            hide(animated: true)
            return
        }
        if resize == nil, sceneModel?.heldPlate != nil, !trackingMenu, !containsPoint(point) {
            sceneModel?.heldPlate = nil
            repositionPanel()
        }
        guard mode == .hover else { return }

        if overButton || containsHoverPoint(point) || trackingMenu {
            stopHoverDismiss()
        } else {
            let remainingGrace = max(0, postActionGraceUntil - now)
            scheduleHoverDismiss(hideDelay: max(hideDelay, remainingGrace))
        }
    }

    private func scheduleHoverDismiss(hideDelay: TimeInterval) {
        guard resize == nil, hoverDismissWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hoverDismissWork = nil
            guard self.mode == .hover else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let remainingGrace = self.postActionGraceUntil - now
            if remainingGrace > 0.01 {
                self.scheduleHoverDismiss(hideDelay: remainingGrace)
                return
            }
            let point = NSEvent.mouseLocation
            if self.containsHoverPoint(point) || self.anchorRect.contains(point) {
                return
            }
            self.hide(animated: true)
        }
        hoverDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: work)
    }

    private func stopHoverDismiss() {
        hoverDismissWork?.cancel()
        hoverDismissWork = nil
    }

    // MARK: - Scene Model & Layout

    private func makeSceneModel(
        snapshot: RunningAppsSnapshot,
        style: TaskbarStyle,
        columns: Int,
        needsVerticalScroll: Bool
    ) -> RunningAppsSceneModel {
        let model = RunningAppsSceneModel(
            snapshot: snapshot,
            style: style,
            columns: columns,
            needsVerticalScroll: needsVerticalScroll
        )
        model.iconProvider = { [weak self] entry in
            self?.iconProvider?(entry) ?? TaskbarIconCache.fallbackApplicationIcon
        }
        model.contextMenuProvider = { [weak self] entry in
            self?.contextMenuProvider?(entry) ?? AppMenu()
        }
        model.onOpenApp = { [weak self] entry in
            guard let self else { return }
            self.hide(animated: true)
            self.onOpenApp?(entry)
        }
        model.onQuitApp = { [weak self] entry, force in
            guard let self else { return }
            self.recordInteractiveAction(keepRowPositions: true)
            self.onQuitApp?(entry, force)
        }
        model.onStopBackgroundApp = { [weak self] entry, force in
            guard let self else { return }
            self.recordInteractiveAction(keepRowPositions: true)
            self.onStopBackgroundApp?(entry, force)
        }
        model.onQuitAllWindowless = { [weak self] targets in
            guard let self else { return }
            self.recordInteractiveAction()
            self.onQuitAllWindowless?(targets)
        }
        model.onOpenBackgroundActivitySettings = { [weak self] in
            guard let self else { return }
            self.hide(animated: true)
            self.onOpenBackgroundActivitySettings?()
        }
        model.onResize = { [weak self] edge, delta, ended in
            guard let self, let screen = currentScreen, let frame = resize?.start ?? visibleFrame else { return }
            stopHoverDismiss()
            // Release the row geometry but keep the original anchor until the pointer leaves.
            sceneModel?.heldPlate?.frozen = nil
            if edge == .maxY {
                let height = min(max(RunningAppsLayout.minimumResizeHeight, (frame.height + delta).rounded()),
                                 floor(screen.visibleFrame.maxY - frame.minY - 8))
                resize = ended ? nil : (frame, nil, height)
                if ended { settings.runningAppsMaximumHeight = height }
            } else {
                // Both sides expand until the opposite edge reaches the screen margin.
                let change = edge == .minX ? -delta : delta
                let space = edge == .minX ? screen.frame.maxX - 8 - frame.maxX : frame.minX - screen.frame.minX - 8
                let center = sceneModel?.heldPlate?.anchorX ?? anchorRect.midX
                let distance = edge == .minX ? center - frame.minX : frame.maxX - center
                let width = min(frame.width + change + space, max(frame.width, 2 * distance) + 2 * change)
                let clipped = min(max(RunningAppsLayout.singleColumnPlateWidth, width.rounded()), screen.frame.width - 16)
                resize = ended ? nil : (frame, clipped, nil)
                if ended { settings.runningAppsWidth = clipped }
            }
            repositionPanel()
        }
        model.onResetSize = { [weak self] in
            guard let self else { return }
            sceneModel?.heldPlate = nil
            settings.runningAppsWidth = nil
            settings.runningAppsMaximumHeight = nil
            repositionPanel()
        }
        model.onDismissBackgroundStopNotice = { [weak self] in
            self?.clearBackgroundStopNotice(reposition: true)
        }
        return model
    }

    private func computePanelLayout(
        anchor: NSRect,
        screen: NSScreen,
        snapshot: RunningAppsSnapshot
    ) -> (frame: NSRect, layout: RunningAppsLayout) {
        let preferredWidth = resize?.width ?? settings.runningAppsWidth
        let maximumHeight = resize?.height ?? settings.runningAppsMaximumHeight
        let room = screen.visibleFrame.maxY - anchor.maxY - HoverPopoverMotion.anchorGap - 8
        let availableHeight = maximumHeight == nil
            ? RunningAppsLayout.availableHeightCap(forVisibleHeight: screen.visibleFrame.height) : room
        let heldFrame = sceneModel?.heldPlate?.frozen?.frame
        let center = sceneModel?.heldPlate?.anchorX ?? anchor.midX
        let layout = RunningAppsLayout.compute(
            snapshot: snapshot,
            availableHeight: availableHeight,
            width: preferredWidth.map { min($0, screen.frame.width - 16) },
            maximumHeight: maximumHeight,
            heldPlateSize: heldFrame?.size,
            hasNotice: sceneModel?.backgroundStopNotice != nil
        )
        let plateWidth = layout.plateWidth
        let plateHeight = resize?.height ?? layout.plateHeight

        let plateX = min(max(heldFrame?.minX ?? (center - plateWidth / 2), screen.frame.minX + 8), screen.frame.maxX - plateWidth - 8).rounded()
        let plateY = min(heldFrame?.minY ?? (anchor.maxY + HoverPopoverMotion.anchorGap), screen.frame.maxY - plateHeight - 8).rounded()
        let plateFrame = NSRect(x: plateX, y: plateY, width: plateWidth, height: plateHeight)

        let windowFrame = NSRect(
            x: plateFrame.minX - Self.plateInsets.left,
            y: plateFrame.minY - Self.plateInsets.bottom,
            width: plateFrame.width + Self.plateInsets.left + Self.plateInsets.right,
            height: plateFrame.height + Self.plateInsets.bottom + Self.plateInsets.top
        )
        return (windowFrame, layout)
    }

    private func repositionPanel() {
        guard let panel, let screen = currentScreen else { return }
        let computed = computePanelLayout(anchor: anchorRect, screen: screen, snapshot: currentSnapshot)
        sceneModel?.updateSnapshot(
            currentSnapshot,
            columns: computed.layout.columns,
            needsVerticalScroll: computed.layout.needsVerticalScroll
        )

        if let motion = handoffMotion {
            guard motion.destination != computed.frame.integral else { return }
            // Background results can resize the destination while the plate is still moving.
            if let displayID, let source = visiblePlatePose(on: displayID),
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                startHandoff(from: source, to: computed.frame, panel: panel)
                return
            }
            stopHandoffMotion()
        }
        if !panel.frame.equalTo(computed.frame) {
            panel.setFrame(computed.frame, display: true)
            chrome?.frame = NSRect(origin: .zero, size: computed.frame.size)
            chrome?.needsLayout = true
            chrome?.layoutSubtreeIfNeeded()
        }
        let point = NSEvent.mouseLocation
        updateMousePassthrough(at: point)
        if mode == .hover, !lastTrackingMenu, !containsHoverPoint(point), !anchorRect.contains(point) {
            let remainingGrace = max(0, postActionGraceUntil - ProcessInfo.processInfo.systemUptime)
            scheduleHoverDismiss(hideDelay: max(lastHideDelay, remainingGrace))
        }
    }

    private static func screenDisplayID(_ screen: NSScreen?) -> UInt32 {
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0
        }
        return number.uint32Value
    }
}
