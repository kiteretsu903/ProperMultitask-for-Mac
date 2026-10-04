import AppKit
import TaskbarCore

/// Fade the native window and its shadow together; interruption keeps the live alpha.
@MainActor private final class FullSizePreviewFade {
    private var pulse: ShelfDisplayPulse?
    private var deadline: DispatchWorkItem?
    private var completion: (() -> Void)?
    private weak var panel: NSPanel?
    private let alpha: CGFloat
    init(panel: NSPanel, alpha: CGFloat, duration: Double, framesEnabled: Bool, completion: @escaping () -> Void) {
        self.panel = panel; self.alpha = alpha; self.completion = completion
        let start = CACurrentMediaTime(), initial = panel.alphaValue
        if framesEnabled { pulse = ShelfDisplayPulse(window:panel) { [weak self,weak panel] _ in
            guard let self, let panel else { return }
            let progress = min(1,max(0,(CACurrentMediaTime()-start)/duration))
            let eased = 1-pow(1-progress,3)
            panel.alphaValue = initial+(alpha-initial)*eased
            if progress >= 1 { self.finish() }
        } }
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
    private(set) var identity: WindowIdentity?
    private(set) var isPreparing = false
    private var revision = UUID()
    private var request: Task<Void,Never>?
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
    private let animationFramesEnabled: Bool
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var mousePressed: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var selectionHeld: Bool { phase != .hover }
    init(animationFramesEnabled: Bool = true) { self.animationFramesEnabled = animationFramesEnabled }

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
        hoverCheck?.invalidate(); hoverCheck = nil
        phase = .activating; setDeadline(3)
        activation?.cancel()
        activation = Task { [weak self] in
            var confirmations = 0
            while !Task.isCancelled {
                let confirmed = await ready()
                guard !Task.isCancelled, let self, self.revision == token, self.phase == .activating else { return }
                confirmations = confirmed ? confirmations+1 : 0
                if confirmations >= 2 { self.cancel(fadeDuration:0.08); return }
                try? await Task.sleep(nanoseconds:20_000_000)
            }
        }
        return token
    }
    func activationFailed(_ token: UUID) {
        guard revision == token, phase == .activating else { return }
        cancel(animated:false)
    }

    private func fade(_ panel: NSPanel, alpha: CGFloat, duration: Double, completion: @escaping () -> Void = {}) {
        let number = panel.windowNumber
        fades.removeValue(forKey:number)?.cancel()
        guard !reduceMotion() else { panel.alphaValue = alpha; completion(); return }
        fades[number] = FullSizePreviewFade(panel:panel,alpha:alpha,duration:duration,framesEnabled:animationFramesEnabled) { [weak self] in
            self?.fades[number] = nil; completion()
        }
    }

    static func screenFrame(_ cgFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x:cgFrame.minX,y:primaryHeight-cgFrame.maxY,width:cgFrame.width,height:cgFrame.height)
    }
    func schedule(_ window: TrackedWindow, snapshots: SnapshotService, quality: PreviewCaptureQuality,
                  delay: Double, hovered: @escaping () -> Bool,
                  resolve: @escaping () async -> TrackedWindow?) {
        guard suppressedIdentity != window.identity else { return }
        cancel()
        guard hovered() else { return }
        identity = window.identity; isPreparing = true
        let token = revision
        let check = Timer(timeInterval:0.02,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.revision == token else { return }
                // The global button state can change before AppKit delivers
                // mouseDown/mouseUp. Polling must not retire the image ahead
                // of those events; selection tracking or its deadline ends it.
                if self.phase == .pressing { return }
                if self.mousePressed() {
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
            guard !Task.isCancelled, hovered(), let current = await resolve(), current.identity == window.identity else {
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
                  final.identity == window.identity, final.frame.size == current.frame.size, hovered() else {
                if self.revision == token { self.cancel() }; return
            }
            let frame = Self.screenFrame(final.frame,primaryHeight:DisplayState.primaryHeight)
            guard frame.width > 0, frame.height > 0, [frame.minX,frame.minY,frame.width,frame.height].allSatisfy(\.isFinite),
                  NSScreen.screens.contains(where:{ $0.frame.intersects(frame) }) else { self.cancel(); return }
            let panel = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.title = "Full-size window preview"
            panel.setAccessibilityIdentifier("full-size-window-preview")
            panel.level = NSWindow.Level(rawValue:NSWindow.Level.popUpMenu.rawValue-1)
            panel.isOpaque = false; panel.backgroundColor = .clear
            panel.hasShadow = true; panel.hidesOnDeactivate = false; panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces,.transient,.fullScreenAuxiliary,.ignoresCycle]
            panel.animationBehavior = .none
            let view = NSImageView(frame:NSRect(origin:.zero,size:frame.size))
            view.image = image; view.imageScaling = .scaleProportionallyUpOrDown
            view.preferredImageDynamicRange = .standard
            view.setAccessibilityLabel("Full-size preview of \(final.title.isEmpty ? final.appName : final.title)")
            self.cacheReleases[panel.windowNumber] = release; transferred = true
            panel.contentView = view; self.panel = panel; self.isPreparing = false; self.request = nil
            panel.alphaValue = self.reduceMotion() ? 1 : 0
            panel.orderFrontRegardless()
            self.fade(panel,alpha:1,duration:0.14)
        }
    }
    func escape() { suppressedIdentity = identity; cancel() }
    func reset(animated: Bool = true) { suppressedIdentity = nil; cancel(animated:animated) }
    func leave(_ id: WindowIdentity) {
        if identity == id, selectionHeld { return }
        if suppressedIdentity == id { suppressedIdentity = nil }
        cancel(for:id)
    }
    func cancel(for id: WindowIdentity? = nil, animated: Bool = true, fadeDuration: Double = 0.10) {
        if let id, identity != id { return }
        revision = UUID(); request?.cancel(); request = nil
        activation?.cancel(); activation = nil; deadline?.cancel(); deadline = nil; phase = .hover
        hoverCheck?.invalidate(); hoverCheck = nil
        if let localKey { NSEvent.removeMonitor(localKey) }; localKey = nil
        if let globalKey { NSEvent.removeMonitor(globalKey) }; globalKey = nil
        if !animated {
            for old in retiring { fades.removeValue(forKey:old.windowNumber)?.cancel(); old.orderOut(nil); cacheReleases.removeValue(forKey:old.windowNumber)?() }
            retiring.removeAll()
        }
        if let old = panel {
            fades.removeValue(forKey:old.windowNumber)?.cancel()
            if animated && old.alphaValue > 0 && !reduceMotion() {
                retiring.append(old)
                fade(old,alpha:0,duration:fadeDuration) { [weak self] in
                    old.orderOut(nil); self?.cacheReleases.removeValue(forKey:old.windowNumber)?(); self?.retiring.removeAll { $0 === old }
                }
            } else { old.orderOut(nil); cacheReleases.removeValue(forKey:old.windowNumber)?() }
        }
        panel = nil; identity = nil; isPreparing = false
    }
    deinit {
        MainActor.assumeIsolated {
            request?.cancel(); activation?.cancel(); deadline?.cancel(); hoverCheck?.invalidate()
            if let localKey { NSEvent.removeMonitor(localKey) }
            if let globalKey { NSEvent.removeMonitor(globalKey) }
            fades.values.forEach { $0.cancel() }
            panel?.orderOut(nil); retiring.forEach { $0.orderOut(nil) }; cacheReleases.values.forEach { $0() }
        }
    }
}
