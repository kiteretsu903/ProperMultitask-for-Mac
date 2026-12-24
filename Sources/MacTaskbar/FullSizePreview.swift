import AppKit
import TaskbarCore

/// Fade the native window and its shadow together; interruption keeps the live alpha.
@MainActor private final class FullSizePreviewFade {
    private var pulse: ShelfDisplayPulse?
    private var deadline: DispatchWorkItem?
    private var completion: (() -> Void)?
    private weak var panel: NSPanel?
    private let alpha: CGFloat
    init(panel: NSPanel, alpha: CGFloat, duration: Double, completion: @escaping () -> Void) {
        self.panel = panel; self.alpha = alpha; self.completion = completion
        let start = CACurrentMediaTime(), initial = panel.alphaValue
        pulse = ShelfDisplayPulse(window:panel) { [weak self,weak panel] _ in
            guard let self, let panel else { return }
            let progress = min(1,max(0,(CACurrentMediaTime()-start)/duration))
            let eased = 1-pow(1-progress,3)
            panel.alphaValue = initial+(alpha-initial)*eased
            if progress >= 1 { self.finish() }
        }
        // A display can stop delivering frames (sleep, Space/display change).
        // Retirement must still complete without a display-link callback.
        let end = DispatchWorkItem { [weak self] in self?.finish() }
        deadline = end; DispatchQueue.main.asyncAfter(deadline:.now()+duration+0.06,execute:end)
    }
    private func finish() {
        guard let completion else { return }
        panel?.alphaValue = alpha; cancel(); completion()
    }
    func cancel() { pulse?.invalidate(); pulse = nil; deadline?.cancel(); deadline = nil; completion = nil }
    deinit { MainActor.assumeIsolated { cancel() } }
}

/// One ad hoc high-resolution request, owned by the card that is still hovered.
/// The display panel is below the thumbnails and never participates in hit tests.
@MainActor final class FullSizePreviewController {
    private(set) var panel: NSPanel?
    private(set) var backdropPanels: [NSPanel] = []
    private(set) var identity: WindowIdentity?
    private(set) var isPreparing = false
    var onActivityChanged: (() -> Void)?
    private var revision = UUID()
    private var request: Task<Void,Never>?
    private var liveRefreshTimer: Timer?
    private var liveRefreshTask: Task<Void,Never>?
    private var syncedWindows: [WindowIdentity:TrackedWindow]?
    private var protectedSize: CGSize?
    private var hoverCheck: Timer?
    private var localKey: Any?
    private var globalKey: Any?
    private var suppressedIdentity: WindowIdentity?
    private var cacheReleases: [Int:() -> Void] = [:]
    private var fades: [Int:FullSizePreviewFade] = [:]
    private(set) var retiring: [NSPanel] = []
    private enum Phase { case hover, pressing, activating }
    private var phase = Phase.hover
    private var activation: Task<Void,Never>?
    private var deadline: DispatchWorkItem?
    var selectionHeld: Bool { phase != .hover }

    private func setDeadline(_ seconds: Double) {
        deadline?.cancel()
        let token = revision
        let end = DispatchWorkItem { [weak self] in
            guard let self, self.revision == token else { return }
            self.cancel(animated:false)
        }
        deadline = end; DispatchQueue.main.asyncAfter(deadline:.now()+seconds,execute:end)
    }
    @discardableResult func holdForSelection(_ id: WindowIdentity) -> Bool {
        guard identity == id, panel != nil, phase != .activating else { return false }
        if phase == .hover { phase = .pressing; setDeadline(2) }
        return true
    }
    func isActivating(_ id: WindowIdentity) -> Bool { identity == id && phase == .activating }
    @discardableResult func beginActivation(_ id: WindowIdentity, smoothTransition: Bool = true, ready: @escaping () async -> Bool) -> UUID? {
        guard smoothTransition else { cancel(animated:false); return nil }
        guard identity == id, let panel, panel.isVisible else { return nil }
        revision = UUID(); let token = revision
        request?.cancel(); request = nil; isPreparing = false
        stopLiveRefresh()
        hoverCheck?.invalidate(); hoverCheck = nil
        phase = .activating; setDeadline(3)
        // Stop any in-progress fade-in so clicking mid-entrance never keeps darkening before reversing.
        fades.removeValue(forKey:panel.windowNumber)?.cancel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var cutoutApplied = false
        if !reduceMotion && panel.alphaValue >= 0.99 {
            applyBackdropCutout(for:panel.frame)
            cutoutApplied = true
        }
        for veil in backdropPanels {
            fades.removeValue(forKey:veil.windowNumber)?.cancel()
            if !reduceMotion && veil.alphaValue > 0 {
                fade(veil,alpha:0,duration:0.14) { [weak self] in
                    veil.orderOut(nil)
                    self?.backdropPanels.removeAll { $0 === veil }
                    self?.retiring.removeAll { $0 === veil }
                }
            } else {
                veil.orderOut(nil)
            }
        }
        backdropPanels.removeAll { !$0.isVisible }
        activation?.cancel()
        activation = Task { [weak self] in
            var confirmations = 0
            while !Task.isCancelled {
                let confirmed = await ready()
                guard !Task.isCancelled, let self, self.revision == token, self.phase == .activating else { return }
                if confirmed {
                    confirmations += 1
                    if !cutoutApplied, let currentPanel = self.panel {
                        self.applyBackdropCutout(for:currentPanel.frame)
                        cutoutApplied = true
                    }
                    // Real window is already on top of normal level; drop preview shadow to avoid double shadows.
                    self.panel?.hasShadow = false
                    if confirmations >= 2 { self.completeActivation(); return }
                } else {
                    confirmations = 0
                    self.panel?.hasShadow = true
                }
                try? await Task.sleep(nanoseconds:20_000_000)
            }
        }
        return token
    }
    func activationFailed(_ token: UUID) {
        guard revision == token, phase == .activating else { return }
        cancel(animated:false)
    }
    private func applyBackdropCutout(for windowFrame: CGRect) {
        guard windowFrame.width > 0, windowFrame.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for veil in backdropPanels where veil.isVisible {
            guard let scrim = veil.contentView, let layer = scrim.layer else { continue }
            let hole = windowFrame.offsetBy(dx:-veil.frame.minX,dy:-veil.frame.minY)
            guard scrim.bounds.intersects(hole) else { continue }
            let mask = CAShapeLayer()
            mask.frame = scrim.bounds
            mask.fillRule = .evenOdd
            let cutout = CGMutablePath()
            cutout.addRect(scrim.bounds)
            let radius = min(12,hole.width/2,hole.height/2)
            cutout.addRoundedRect(in:hole,cornerWidth:radius,cornerHeight:radius)
            mask.path = cutout
            layer.mask = mask
        }
    }
    private func completeActivation() {
        let wasActive = panel != nil || isPreparing
        revision = UUID(); request?.cancel(); request = nil
        stopLiveRefresh(); protectedSize = nil
        activation?.cancel(); activation = nil; deadline?.cancel(); deadline = nil; phase = .hover
        hoverCheck?.invalidate(); hoverCheck = nil
        if let localKey { NSEvent.removeMonitor(localKey) }; localKey = nil
        if let globalKey { NSEvent.removeMonitor(globalKey) }; globalKey = nil
        // Preserve already-running backdrop fade-outs while handing off immediately to the live window.
        let oldBackdrops = backdropPanels
        backdropPanels.removeAll()
        for veil in oldBackdrops {
            if veil.isVisible && fades[veil.windowNumber] != nil {
                retiring.append(veil)
            } else {
                fades.removeValue(forKey:veil.windowNumber)?.cancel()
                veil.orderOut(nil)
            }
        }
        if let old = panel {
            fades.removeValue(forKey:old.windowNumber)?.cancel()
            old.orderOut(nil)
            cacheReleases.removeValue(forKey:old.windowNumber)?()
        }
        panel = nil; identity = nil; isPreparing = false
        if wasActive { onActivityChanged?() }
    }

    private func fade(_ panel: NSPanel, alpha: CGFloat, duration: Double, completion: @escaping () -> Void = {}) {
        let number = panel.windowNumber
        fades.removeValue(forKey:number)?.cancel()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { panel.alphaValue = alpha; completion(); return }
        fades[number] = FullSizePreviewFade(panel:panel,alpha:alpha,duration:duration) { [weak self] in
            self?.fades[number] = nil; completion()
        }
    }

    func syncWindows(_ byID: [WindowIdentity:TrackedWindow]) {
        syncedWindows = byID
        if let id = identity, let live = byID[id], live.minimized || live.appHidden {
            liveRefreshTask?.cancel(); liveRefreshTask = nil
        }
    }
    private func stopLiveRefresh() {
        liveRefreshTimer?.invalidate(); liveRefreshTimer = nil
        liveRefreshTask?.cancel(); liveRefreshTask = nil
    }
    private func makeBackdropPanel(for screen: NSScreen) -> NSPanel {
        let backdrop = NSPanel(contentRect:screen.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        backdrop.title = "Full-size preview backdrop"
        backdrop.setAccessibilityIdentifier("full-size-preview-backdrop")
        // TaskbarPanel runs at .floating (isFloatingPanel = true); stay below it and above normal windows.
        backdrop.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue-1)
        backdrop.isOpaque = false; backdrop.backgroundColor = .clear
        backdrop.hasShadow = false; backdrop.hidesOnDeactivate = false; backdrop.ignoresMouseEvents = true
        backdrop.collectionBehavior = [.canJoinAllSpaces,.transient,.fullScreenAuxiliary,.ignoresCycle]
        backdrop.animationBehavior = .none
        let scrim = NSView(frame:NSRect(origin:.zero,size:screen.frame.size))
        scrim.autoresizingMask = [.width,.height]
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.20).cgColor
        backdrop.contentView = scrim
        return backdrop
    }
    private func startLiveRefresh(token: UUID, snapshots: SnapshotService, quality: PreviewCaptureQuality,
                                  hovered: @escaping () -> Bool, resolve: @escaping () async -> TrackedWindow?) {
        stopLiveRefresh()
        let interval = SnapshotService.freshnessInterval
        let timer = Timer(timeInterval:interval,repeats:true) { [weak self,weak snapshots] _ in
            MainActor.assumeIsolated {
                guard let self, let snapshots, self.revision == token, self.phase == .hover,
                      let targetID = self.identity, self.panel?.isVisible == true, self.liveRefreshTask == nil,
                      hovered(), snapshots.permitted else { return }
                if let synced = self.syncedWindows {
                    guard let live = synced[targetID], !live.minimized, !live.appHidden else { return }
                }
                self.liveRefreshTask = Task { [weak self] in
                    defer {
                        if let self, self.revision == token { self.liveRefreshTask = nil }
                    }
                    guard let current = await resolve(), !Task.isCancelled, let self,
                          self.revision == token, self.phase == .hover, hovered(),
                          !current.minimized, !current.appHidden,
                          Self.validScreenFrame(current.frame,primaryHeight:DisplayState.primaryHeight) != nil else { return }
                    let newRelease: (() -> Void)? = current.frame.size != self.protectedSize
                        ? snapshots.protectFullSize(current.identity,quality:quality,size:current.frame.size)
                        : nil
                    var transferred = false
                    defer { if !transferred { newRelease?() } }
                    let policyRevision = snapshots.protectionRevision
                    let image = await snapshots.capture(current.identity,fresh:true,quality:quality,fullSize:true,
                                                        allowStale:false,size:current.frame.size)
                    guard !Task.isCancelled, self.revision == token, self.phase == .hover, hovered(),
                          snapshots.protectionRevision == policyRevision, snapshots.permitted,
                          let image, let panel = self.panel, let surface = panel.contentView as? FullSizePreviewSurface else { return }
                    guard let updated = await resolve(), !Task.isCancelled, self.revision == token,
                          self.phase == .hover, hovered(), snapshots.protectionRevision == policyRevision,
                          !updated.minimized, !updated.appHidden, updated.frame.size == current.frame.size,
                          let frame = Self.validScreenFrame(updated.frame,primaryHeight:DisplayState.primaryHeight) else { return }
                    if let newRelease {
                        self.cacheReleases[panel.windowNumber]?()
                        self.cacheReleases[panel.windowNumber] = newRelease
                        transferred = true
                        self.protectedSize = updated.frame.size
                    }
                    if panel.frame != frame { panel.setFrame(frame,display:true) }
                    surface.update(image:image)
                }
            }
        }
        timer.tolerance = min(0.25,interval*0.1)
        liveRefreshTimer = timer
        RunLoop.main.add(timer,forMode:.common)
    }

    static func screenFrame(_ cgFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x:cgFrame.minX,y:primaryHeight-cgFrame.maxY,width:cgFrame.width,height:cgFrame.height)
    }
    static func validScreenFrame(_ cgFrame: CGRect, primaryHeight: CGFloat) -> CGRect? {
        guard cgFrame.origin.x.isFinite, cgFrame.origin.y.isFinite,
              cgFrame.size.width.isFinite, cgFrame.size.height.isFinite,
              cgFrame.size.width > 0, cgFrame.size.height > 0,
              cgFrame.size.width <= 32768, cgFrame.size.height <= 32768 else { return nil }
        let frame = screenFrame(cgFrame,primaryHeight:primaryHeight)
        guard NSScreen.screens.contains(where:{ $0.frame.intersects(frame) }) else { return nil }
        return frame
    }
    func schedule(_ window: TrackedWindow, snapshots: SnapshotService, quality: PreviewCaptureQuality,
                  delay: Double, backdrop: Bool = true, hovered: @escaping () -> Bool,
                  resolve: @escaping () async -> TrackedWindow?) {
        guard suppressedIdentity != window.identity else { return }
        cancel()
        guard hovered() else { return }
        identity = window.identity; isPreparing = true
        onActivityChanged?()
        let token = revision
        let check = Timer(timeInterval:0.02,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.revision == token else { return }
                // The global button state can change before AppKit delivers
                // mouseDown/mouseUp. Polling must not retire the image ahead
                // of those events; selection tracking or its deadline ends it.
                if self.phase == .pressing { return }
                if NSEvent.pressedMouseButtons != 0 {
                    if let id = self.identity, self.panel != nil { self.holdForSelection(id) }
                    else { self.cancel() }
                } else if !hovered() { self.cancel() }
            }
        }
        hoverCheck = check; RunLoop.main.add(check,forMode:.common)
        localKey = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53 { MainActor.assumeIsolated { self?.escape() } }
            return event
        }
        globalKey = NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53 { MainActor.assumeIsolated { self?.escape() } }
        }
        request = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds:UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, hovered(), let current = await resolve(),
                  Self.validScreenFrame(current.frame,primaryHeight:DisplayState.primaryHeight) != nil else {
                if self?.revision == token { self?.cancel() }; return
            }
            // Capture full quality on demand, including hidden/minimized windows.
            // If the OS cannot capture that window, only a matching full-size
            // image may be reused. Never enlarge the thumbnail as a substitute.
            let release = snapshots.protectFullSize(current.identity,quality:quality,size:current.frame.size)
            var transferred = false
            defer { if !transferred { release() } }
            let policyRevision=snapshots.protectionRevision
            let image = await snapshots.capture(current.identity,quality:quality,fullSize:true,
                                                allowStale:current.minimized || current.appHidden || snapshots.protectionActive,size:current.frame.size)
            guard !Task.isCancelled, let self, self.revision == token else { return }
            guard hovered(), snapshots.protectionRevision == policyRevision, snapshots.permitted, let image, let final = await resolve(),
                  !Task.isCancelled, self.revision == token, snapshots.protectionRevision == policyRevision,
                  final.frame.size == current.frame.size, hovered(),
                  let frame = Self.validScreenFrame(final.frame,primaryHeight:DisplayState.primaryHeight) else {
                if self.revision == token { self.cancel() }; return
            }
            let panel = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.title = "Full-size window preview"
            panel.setAccessibilityIdentifier("full-size-window-preview")
            panel.level = NSWindow.Level(rawValue:NSWindow.Level.popUpMenu.rawValue-1)
            panel.isOpaque = false; panel.backgroundColor = .clear
            panel.hasShadow = true; panel.hidesOnDeactivate = false; panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces,.transient,.fullScreenAuxiliary,.ignoresCycle]
            panel.animationBehavior = .none
            let view = FullSizePreviewSurface(image:image,label:"Full-size preview of \(final.title.isEmpty ? final.appName : final.title)",frame:NSRect(origin:.zero,size:frame.size))
            let backdrops = backdrop ? NSScreen.screens.map(self.makeBackdropPanel(for:)) : []
            self.cacheReleases[panel.windowNumber] = release; transferred = true
            self.protectedSize = final.frame.size
            panel.contentView = view; self.panel = panel; self.backdropPanels = backdrops; self.isPreparing = false; self.request = nil
            self.onActivityChanged?()
            let initialAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
            for veil in backdrops {
                veil.alphaValue = initialAlpha
                veil.orderFrontRegardless()
                self.fade(veil,alpha:1,duration:0.20)
            }
            panel.alphaValue = initialAlpha
            panel.orderFrontRegardless()
            self.fade(panel,alpha:1,duration:0.14)
            self.startLiveRefresh(token:token,snapshots:snapshots,quality:quality,hovered:hovered,resolve:resolve)
        }
    }
    func escape() { suppressedIdentity = identity; cancel() }
    func reset(animated: Bool = true) { suppressedIdentity = nil; cancel(animated:animated) }
    func leave(_ id: WindowIdentity) {
        if identity == id, selectionHeld { return }
        if suppressedIdentity == id { suppressedIdentity = nil }
        cancel(for:id)
    }
    func cancel(for id: WindowIdentity? = nil, animated: Bool = true, fadeDuration: Double = 0.10, backdropFadeDuration: Double? = nil) {
        let wasActive = panel != nil || isPreparing
        if let id, identity != id { return }
        revision = UUID(); request?.cancel(); request = nil
        stopLiveRefresh(); protectedSize = nil
        activation?.cancel(); activation = nil; deadline?.cancel(); deadline = nil; phase = .hover
        hoverCheck?.invalidate(); hoverCheck = nil
        if let localKey { NSEvent.removeMonitor(localKey) }; localKey = nil
        if let globalKey { NSEvent.removeMonitor(globalKey) }; globalKey = nil
        if !animated {
            for old in retiring { fades.removeValue(forKey:old.windowNumber)?.cancel(); old.orderOut(nil); cacheReleases.removeValue(forKey:old.windowNumber)?() }
            retiring.removeAll()
        }
        let oldBackdrops = backdropPanels
        backdropPanels.removeAll()
        let veilDuration = backdropFadeDuration ?? (fadeDuration+0.06)
        for veil in oldBackdrops {
            fades.removeValue(forKey:veil.windowNumber)?.cancel()
            if animated && veil.alphaValue > 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                retiring.append(veil)
                fade(veil,alpha:0,duration:veilDuration) { [weak self] in
                    veil.orderOut(nil); self?.retiring.removeAll { $0 === veil }
                }
            } else { veil.orderOut(nil) }
        }
        if let old = panel {
            fades.removeValue(forKey:old.windowNumber)?.cancel()
            if animated && old.alphaValue > 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                retiring.append(old)
                fade(old,alpha:0,duration:fadeDuration) { [weak self] in
                    old.orderOut(nil); self?.cacheReleases.removeValue(forKey:old.windowNumber)?(); self?.retiring.removeAll { $0 === old }
                }
            } else { old.orderOut(nil); cacheReleases.removeValue(forKey:old.windowNumber)?() }
        }
        panel = nil; identity = nil; isPreparing = false
        if wasActive { onActivityChanged?() }
    }
    deinit {
        MainActor.assumeIsolated {
            request?.cancel(); stopLiveRefresh(); activation?.cancel(); deadline?.cancel(); hoverCheck?.invalidate()
            if let localKey { NSEvent.removeMonitor(localKey) }
            if let globalKey { NSEvent.removeMonitor(globalKey) }
            fades.values.forEach { $0.cancel() }
            backdropPanels.forEach { $0.orderOut(nil) }
            panel?.orderOut(nil); retiring.forEach { $0.orderOut(nil) }; cacheReleases.values.forEach { $0() }
        }
    }
}
