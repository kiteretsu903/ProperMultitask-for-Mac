import AppKit
import TaskbarCore

/// Fade the native window and its shadow together; interruption keeps the live alpha.
@MainActor private final class FullSizePreviewFade {
    private var pulse: ShelfDisplayPulse?
    init(panel: NSPanel, alpha: CGFloat, duration: Double, completion: @escaping () -> Void) {
        let start = CACurrentMediaTime(), initial = panel.alphaValue
        pulse = ShelfDisplayPulse(window:panel) { [weak self,weak panel] _ in
            guard let self, let panel else { return }
            let progress = min(1,max(0,(CACurrentMediaTime()-start)/duration))
            let eased = 1-pow(1-progress,3)
            panel.alphaValue = initial+(alpha-initial)*eased
            if progress >= 1 { self.cancel(); completion() }
        }
    }
    func cancel() { pulse?.invalidate(); pulse = nil }
    deinit { MainActor.assumeIsolated { pulse?.invalidate() } }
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
    private var fades: [Int:FullSizePreviewFade] = [:]
    private(set) var retiring: [NSPanel] = []
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func fade(_ panel: NSPanel, alpha: CGFloat, duration: Double, completion: @escaping () -> Void = {}) {
        let number = panel.windowNumber
        fades.removeValue(forKey:number)?.cancel()
        guard !reduceMotion() else { panel.alphaValue = alpha; completion(); return }
        fades[number] = FullSizePreviewFade(panel:panel,alpha:alpha,duration:duration) { [weak self] in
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
                if !hovered() || NSEvent.pressedMouseButtons != 0 { self.cancel() }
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
            // Never substitute the thumbnail. Hidden/minimized windows may only
            // use a previously captured image from this full-size specification.
            let image: NSImage?
            if current.minimized || current.appHidden {
                image = snapshots.permitted ? snapshots.cached(current.identity,quality:quality,fullSize:true,size:current.frame.size) : nil
            } else {
                image = await snapshots.capture(current.identity,quality:quality,fullSize:true,allowStale:false,size:current.frame.size)
            }
            guard !Task.isCancelled, let self, self.revision == token else { return }
            guard hovered(), snapshots.permitted, let image, let final = await resolve(),
                  !Task.isCancelled, self.revision == token, final.identity == window.identity, final.frame.size == current.frame.size, hovered() else {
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
            panel.contentView = view; self.panel = panel; self.isPreparing = false; self.request = nil
            panel.alphaValue = self.reduceMotion() ? 1 : 0
            panel.orderFrontRegardless()
            self.fade(panel,alpha:1,duration:0.14)
        }
    }
    func escape() { suppressedIdentity = identity; cancel() }
    func reset(animated: Bool = true) { suppressedIdentity = nil; cancel(animated:animated) }
    func leave(_ id: WindowIdentity) {
        if suppressedIdentity == id { suppressedIdentity = nil }
        cancel(for:id)
    }
    func cancel(for id: WindowIdentity? = nil, animated: Bool = true) {
        if let id, identity != id { return }
        revision = UUID(); request?.cancel(); request = nil
        hoverCheck?.invalidate(); hoverCheck = nil
        if let localKey { NSEvent.removeMonitor(localKey) }; localKey = nil
        if let globalKey { NSEvent.removeMonitor(globalKey) }; globalKey = nil
        if !animated {
            for old in retiring { fades.removeValue(forKey:old.windowNumber)?.cancel(); old.orderOut(nil) }
            retiring.removeAll()
        }
        if let old = panel {
            fades.removeValue(forKey:old.windowNumber)?.cancel()
            if animated && old.alphaValue > 0 && !reduceMotion() {
                retiring.append(old)
                fade(old,alpha:0,duration:0.10) { [weak self] in
                    old.orderOut(nil); self?.retiring.removeAll { $0 === old }
                }
            } else { old.orderOut(nil) }
        }
        panel = nil; identity = nil; isPreparing = false
    }
}
