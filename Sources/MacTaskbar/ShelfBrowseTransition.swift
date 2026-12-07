import AppKit
import TaskbarCore

/// The live scenes share one prepared CA trajectory for translation, opacity
/// and foreground focus. SwiftUI content and optical hosts retain their identity.
@MainActor final class ShelfBrowseTransition {
    static let animationKey = "shelf-browse-transition"
    static let duration: TimeInterval = 0.24
    private struct Pose: Equatable {
        var alpha: Float
        var x: CGFloat
        static let identity = Pose(alpha:1,x:0)
    }
    @MainActor private final class Scene {
        let view: NSView
        let surface: ShelfContentSurface
        let scroll: ShelfScrollView?
        var base: Pose
        var blur: CGFloat
        init(view:NSView,surface:ShelfContentSurface,scroll:ShelfScrollView? = nil,pose:Pose = .identity) {
            self.view = view; self.surface = surface; self.scroll = scroll
            base = pose; blur = surface.foregroundDefocus
            view.wantsLayer = true
        }
    }
    private struct Chrome {
        let sourceMode: ShelfBrowseMode
        let targetMode: ShelfBrowseMode
        let outgoingViews: [NSView]
        let incomingViews: [NSView]
        let letterIndex: ShelfLetterIndex?
        let previousLetters: Set<String>
    }
    private weak var canvas: ShelfCanvas?
    private var sources: [Scene] = []
    private var incoming: Scene?
    private var previewScene: ShelfBrowseScene?
    private var commitPreview: ((ShelfBrowseScene) -> Void)?
    private var previewFinished: ((ShelfBrowseScene?) -> Void)?
    private var modes: (source:ShelfBrowseMode,target:ShelfBrowseMode)?
    private var pillOrigin: CGPoint?
    private var chrome: Chrome?
    private lazy var sourceIndicators = ShelfPageIndicators()
    private lazy var targetIndicators = ShelfPageIndicators()
    private(set) var ownsIndicatorOverlay = false
    private var timeline: ShelfPageTimeline?
    private var started: TimeInterval = 0
    private var playbackDuration: TimeInterval = 0
    private var epoch: UInt64 = 0
    private var visualSign: CGFloat = -1
    private var pageWidth: CGFloat = 0
    private var distance: CGFloat = 0
    private var reduced = false
    private(set) var previewing = false
    private(set) var travel = 0.0
    var progress: Double { travel/ShelfBrowseMotion.span }
    var active: Bool { incoming != nil || !sources.isEmpty }
    var retiring: [NSView] { sources.map(\.view) }
    var canTakeOver: Bool { !previewing && previewScene != nil && active }
    var targetIsCurrent: Bool { incoming?.scroll === canvas?.scroll }
    var activePair: (source:ShelfBrowseMode,target:ShelfBrowseMode,direction:Double,targetIsCurrent:Bool)? {
        guard let modes else { return nil }
        let dir = ShelfBrowseMode.allCases.firstIndex(of:modes.target)! > ShelfBrowseMode.allCases.firstIndex(of:modes.source)! ? 1.0 : -1.0
        return (modes.source,modes.target,dir,targetIsCurrent)
    }
    init(canvas:ShelfCanvas) {
        self.canvas = canvas
        for indicator in [sourceIndicators,targetIndicators] {
            indicator.setAccessibilityElement(false); indicator.setAccessibilityHidden(true)
        }
    }
    func participatesInTransition(_ view:NSView) -> Bool {
        guard active, let chrome else { return false }
        return chrome.outgoingViews.contains { $0 === view } || chrome.incomingViews.contains { $0 === view }
    }

    func perform(to mode:ShelfBrowseMode,targetPages:Int? = nil,targetPage:Int? = nil,targetLetters:Set<String>? = nil,reduced:Bool,update:() -> Void) {
        guard let canvas else { update(); return }
        if previewing { cancel() }
        let oldMode = canvas.browseMode
        let pillStart = active ? canvas.modePicker.displayedPillPosition : nil
        let oldPages = canvas.pages
        let oldPage = canvas.targetPage
        let oldLetters = oldMode == .list ? canvas.letterIndex.available : []
        let oldScroll = canvas.scroll
        let oldSurface = canvas.content
        let viewport = canvas.scroll.frame, document = canvas.scroll.contentView.bounds
        let pose = shown(canvas.scroll)
        if !reduced {
            if !oldSurface.defocusActive { oldSurface.beginDefocusOverlay(appearance:canvas.effectiveAppearance) }
            else { oldSurface.setForegroundDefocus(oldSurface.foregroundDefocus) }
        }
        oldSurface.freezePresentation()
        if let incoming, incoming.view !== canvas.scroll { sources.append(incoming) }
        sources.removeAll { $0.view === canvas.scroll }
        incoming = nil
        let finished = previewFinished; previewFinished = nil
        previewScene = nil; commitPreview = nil; modes = nil
        finished?(nil)
        freezeSources()
        stopPlayback()
        for source in sources {
            canvas.scroll.superview!.addSubview(source.view,positioned:.below,relativeTo:canvas.scroll)
        }
        visualSign = modeDirection(from:oldMode,to:mode)
        self.reduced = reduced
        pageWidth = canvas.pageLayout.geometry.width
        distance = pageWidth*ShelfBrowseMotion.span
        modes = (oldMode,mode)
        pillOrigin = pillStart
        travel = 0
        update()
        guard canvas.window != nil else { cancel(); return }
        if oldScroll !== canvas.scroll { oldScroll.removeFromSuperview() }
        if oldSurface !== canvas.content {
            let clip = ShelfBrowsePlane(frame:viewport)
            clip.wantsLayer = true; clip.clipsToBounds = true; clip.bounds = document
            clip.setAccessibilityHidden(true); clip.addSubview(oldSurface)
            oldSurface.frame.origin = .zero
            canvas.scroll.superview!.addSubview(clip,positioned:.below,relativeTo:canvas.scroll)
            sources.append(Scene(view:clip,surface:oldSurface,pose:pose))
        }
        incoming = Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll)
        while sources.count > 3 {
            let index = sources.indices.min { sources[$0].base.alpha < sources[$1].base.alpha }!
            sources.remove(at:index).view.removeFromSuperview()
        }
        if !reduced {
            incoming?.surface.beginDefocusOverlay(appearance:canvas.effectiveAppearance)
        }
        prepareChrome(sourceMode:oldMode,targetMode:mode,sourcePages:oldPages,sourcePage:oldPage,
                      targetPages:targetPages ?? canvas.pages,targetPage:targetPage ?? canvas.targetPage,
                      sourceLetters:oldLetters,targetLetters:targetLetters ?? canvas.letterIndex.available)
        display(travel:0)
        animate(to:ShelfBrowseMotion.span,velocity:0,duration:reduced ? 0.10 : Self.duration,finalMode:mode)
    }

    func beginPreview(target:ShelfBrowseScene,reduced:Bool,finished:@escaping (ShelfBrowseScene?) -> Void = { _ in },commit:@escaping (ShelfBrowseScene) -> Void) {
        precondition(!active)
        guard let canvas else { return }
        let sourceMode = canvas.browseMode
        self.reduced = reduced
        visualSign = modeDirection(from:sourceMode,to:target.mode)
        pageWidth = canvas.pageLayout.geometry.width
        distance = pageWidth*ShelfBrowseMotion.span
        modes = (sourceMode,target.mode)
        pillOrigin = nil
        previewing = true; travel = 0; previewScene = target; commitPreview = commit; previewFinished = finished
        sources = [Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll)]
        target.content.unfreezePresentation()
        target.content.setAccessibilityHidden(true)
        target.scroll.layer?.opacity = 0
        canvas.scroll.superview!.addSubview(target.scroll,positioned:.above,relativeTo:canvas.scroll)
        incoming = Scene(view:target.scroll,surface:target.content,scroll:target.scroll)
        removeLayerAnimations()
        if !reduced {
            canvas.content.beginDefocusOverlay(appearance:canvas.effectiveAppearance)
            target.content.beginDefocusOverlay(appearance:canvas.effectiveAppearance)
        }
        prepareChrome(sourceMode:sourceMode,targetMode:target.mode,sourcePages:canvas.pages,sourcePage:canvas.targetPage,
                      targetPages:target.pages,targetPage:target.page,
                      sourceLetters:sourceMode == .list ? canvas.letterIndex.available : [],
                      targetLetters:target.availableLetters)
        display(travel:0)
        setBodyAccessibility(hidden:true)
    }
    func display(travel:Double) {
        guard let incoming else { return }
        self.travel = min(ShelfBrowseMotion.span+ShelfBrowseMotion.maxOverpull,max(0,travel))
        let p = progress
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources { applyDirectPose(scene,progress:p,incoming:false) }
        applyDirectPose(incoming,progress:p,incoming:true)
        updateChromeDirect(progress:p)
        CATransaction.commit()
    }
    func takeOver() -> (source:ShelfBrowseMode,target:ShelfBrowseMode,travel:Double)? {
        guard canTakeOver, let modes else { return nil }
        let currentTravel: Double
        if !reduced, let layer = incoming?.view.layer?.presentation(), pageWidth > 0 {
            currentTravel = ShelfBrowseMotion.span+Double(layer.transform.m41)/Double(visualSign*pageWidth)
        } else {
            currentTravel = currentMotion.position
        }
        stopPlayback()
        removeLayerAnimations()
        if !reduced, let appearance = canvas?.effectiveAppearance {
            for scene in sources+(incoming.map { [$0] } ?? []) where !scene.surface.defocusActive {
                scene.surface.beginDefocusOverlay(appearance:appearance)
            }
        }
        for scene in sources+(incoming.map { [$0] } ?? []) { scene.surface.invalidateDefocusAmount() }
        previewing = true
        display(travel:currentTravel)
        return (modes.source,modes.target,travel)
    }
    func finishPreview(committing:Bool,velocity:Double = 0) {
        guard previewing, let target = previewScene, let modes else { return }
        previewing = false
        let change = committing != targetIsCurrent
        let finalMode = committing ? modes.target : modes.source
        let destination = committing ? ShelfBrowseMotion.span : 0
        // Submit first. State application can lay out native views, but cannot
        // reset these presentation tracks or the already-prepared blur track.
        animate(to:destination,velocity:velocity,duration:reduced ? 0.10 : nil,finalMode:finalMode)
        if change { commitPreview?(target) }
        setBodyAccessibility(hidden:true)
    }
    private var currentMotion: ShelfPageMotion {
        guard let timeline else { return ShelfPageMotion(position:travel,target:travel) }
        let ratio = playbackDuration > 0 ? timeline.duration/playbackDuration : 1
        var result = timeline.motion(at:(CACurrentMediaTime()-started)*ratio)
        result.velocity *= ratio
        if !reduced, let layer = incoming?.view.layer?.presentation(), pageWidth > 0 {
            result.position = ShelfBrowseMotion.span+Double(layer.transform.m41)/Double(visualSign*pageWidth)
        }
        return result
    }
    private func modeDirection(from:ShelfBrowseMode,to:ShelfBrowseMode) -> CGFloat {
        ShelfBrowseMode.allCases.firstIndex(of:to)! > ShelfBrowseMode.allCases.firstIndex(of:from)! ? -1 : 1
    }
    private func shown(_ view:NSView) -> Pose {
        let layer = view.layer?.presentation() ?? view.layer
        return Pose(alpha:layer?.opacity ?? 1,x:layer?.transform.m41 ?? 0)
    }
    private func freezeSources() {
        for scene in sources {
            scene.base = shown(scene.view); scene.blur = scene.surface.foregroundDefocus
            scene.surface.setForegroundDefocus(scene.blur)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.opacity = scene.base.alpha
            scene.view.layer?.transform = CATransform3DMakeTranslation(scene.base.x,0,0)
            CATransaction.commit()
        }
    }
    private func pose(_ scene:Scene,at p:Double,incoming:Bool) -> (pose:Pose,blur:CGFloat) {
        let value = ShelfBrowseMotion.pose(progress:p,incoming:incoming,reduced:reduced)
        if incoming { return (Pose(alpha:Float(value.opacity),x:visualSign*distance*value.x),CGFloat(value.blur)) }
        let blur = reduced ? 0 : scene.blur+(6-scene.blur)*CGFloat(value.blur/6)
        return (Pose(alpha:scene.base.alpha*Float(value.opacity),x:scene.base.x+visualSign*distance*value.x),blur)
    }
    private func applyDirectPose(_ scene:Scene,progress p:Double,incoming:Bool) {
        let value = pose(scene,at:p,incoming:incoming)
        scene.view.layer?.opacity = value.pose.alpha
        scene.view.layer?.transform = CATransform3DMakeTranslation(value.pose.x,0,0)
        if !reduced { scene.surface.setForegroundDefocus(value.blur) }
    }
    private func removeLayerAnimations() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.surface.foregroundLayer.removeAnimation(forKey:Self.animationKey)
            scene.surface.defocusLayer.removeAnimation(forKey:Self.animationKey)
        }
        if let chrome {
            for view in chrome.outgoingViews+chrome.incomingViews { view.layer?.removeAnimation(forKey:Self.animationKey) }
        }
        for indicator in [sourceIndicators,targetIndicators] { indicator.layer?.removeAnimation(forKey:Self.animationKey) }
        CATransaction.commit()
    }
    private func prepareChrome(sourceMode:ShelfBrowseMode,targetMode:ShelfBrowseMode,
                               sourcePages:Int,sourcePage:Int,targetPages:Int,targetPage:Int,
                               sourceLetters:Set<String>,targetLetters:Set<String>) {
        if let previous = chrome {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for view in previous.outgoingViews+previous.incomingViews {
                view.layer?.removeAnimation(forKey:Self.animationKey)
                view.layer?.opacity = 1
            }
            CATransaction.commit()
            chrome = nil
        }
        clearChromeOverlays()
        guard let canvas else { return }
        var outgoingViews: [NSView] = []
        var incomingViews: [NSView] = []
        let showHeaderAux = !canvas.folderPresented && !canvas.searching && !canvas.searchHeaderAnimating
        if showHeaderAux, sourceMode != targetMode {
            if sourceMode == .categories {
                outgoingViews.append(contentsOf:[canvas.densityPicker,canvas.categoryManagerButton])
            } else if targetMode == .categories {
                incomingViews.append(contentsOf:[canvas.densityPicker,canvas.categoryManagerButton])
            }
            if sourceMode == .list, !sourceLetters.isEmpty {
                outgoingViews.append(canvas.letterIndex)
            } else if targetMode == .list, !targetLetters.isEmpty {
                canvas.letterIndex.configure(available:targetLetters)
                incomingViews.append(canvas.letterIndex)
            }
        }
        var hasIndicators = false
        if !canvas.folderPresented {
            if sourcePages > 1 {
                sourceIndicators.present(pages:sourcePages,target:sourcePage,settled:sourcePage,
                                         frame:canvas.indicatorLayout(for:sourcePages,target:sourcePage))
                canvas.addSubview(sourceIndicators,positioned:.above,relativeTo:canvas.pageIndicators)
                outgoingViews.append(sourceIndicators)
                hasIndicators = true
            }
            if targetPages > 1 {
                targetIndicators.present(pages:targetPages,target:targetPage,settled:targetPage,
                                         frame:canvas.indicatorLayout(for:targetPages,target:targetPage))
                canvas.addSubview(targetIndicators,positioned:.above,relativeTo:canvas.pageIndicators)
                incomingViews.append(targetIndicators)
                hasIndicators = true
            }
        }
        ownsIndicatorOverlay = hasIndicators
        chrome = Chrome(sourceMode:sourceMode,targetMode:targetMode,outgoingViews:outgoingViews,
                        incomingViews:incomingViews,letterIndex:canvas.letterIndex,previousLetters:sourceLetters)
        canvas.refreshBrowseChromeVisibility()
        for view in outgoingViews+incomingViews { view.isHidden = false }
    }
    private func updateChromeDirect(progress p:Double) {
        guard let canvas, let chrome else { return }
        canvas.modePicker.setInteractiveSelection(from:chrome.sourceMode,to:chrome.targetMode,progress:p,originPosition:pillOrigin)
        let outAlpha = Float(ShelfBrowseMotion.pose(progress:p,incoming:false,reduced:reduced).opacity)
        let inAlpha = Float(ShelfBrowseMotion.pose(progress:p,incoming:true,reduced:reduced).opacity)
        for view in chrome.outgoingViews { view.layer?.opacity = outAlpha }
        for view in chrome.incomingViews { view.layer?.opacity = inAlpha }
    }
    private func clearChromeOverlays() {
        for indicator in [sourceIndicators,targetIndicators] {
            indicator.layer?.removeAnimation(forKey:Self.animationKey)
            indicator.layer?.opacity = 1
            indicator.removeFromSuperview()
        }
        ownsIndicatorOverlay = false
    }
    private func animate(to destinationTravel:Double,velocity:Double,duration:Double? = nil,finalMode:ShelfBrowseMode) {
        stopPlayback()
        let maxTravel = ShelfBrowseMotion.span+ShelfBrowseMotion.maxOverpull
        let motion = ShelfPageMotion(position:travel,velocity:velocity,target:destinationTravel,bounds:0...maxTravel)
        let timeline = ShelfPageTimeline(motion:motion,maximumOffset:maxTravel)
        self.timeline = timeline
        playbackDuration = max(1.0/120,duration ?? timeline.duration)
        started = CACurrentMediaTime()
        let generation = epoch
        let progressSamples = timeline.states.map { $0.position/ShelfBrowseMotion.span }
        let keyTimes = progressSamples.indices.map { NSNumber(value:Double($0)/Double(max(1,progressSamples.count-1))) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.epoch == generation else { return }
                self.cancel()
            }
        }
        func track(_ key:String,_ samples:[Double]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath:key)
            animation.values = samples; animation.keyTimes = keyTimes; animation.calculationMode = .linear
            return animation
        }
        func add(_ tracks:[CAAnimation],to layer:CALayer) {
            let group = CAAnimationGroup(); group.animations = tracks; group.duration = playbackDuration
            group.beginTime = layer.convertTime(started,from:nil)
            group.fillMode = .both; group.isRemovedOnCompletion = false
            ShelfMotionRate.configure(group)
            layer.add(group,forKey:Self.animationKey)
        }
        func submit(_ scene:Scene,incoming:Bool) {
            let values = progressSamples.map { pose(scene,at:$0,incoming:incoming) }
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            add([track("opacity",values.map { Double($0.pose.alpha) }),track("transform.translation.x",values.map { Double($0.pose.x) })],to:scene.view.layer!)
            if !reduced && scene.surface.defocusActive {
                scene.surface.foregroundLayer.removeAnimation(forKey:Self.animationKey)
                scene.surface.defocusLayer.removeAnimation(forKey:Self.animationKey)
                let amounts = values.map { min(1,max(0,Double($0.blur)/Double(ShelfContentSurface.defocusMaxRadius))) }
                let sharpSamples = amounts.map(ShelfContentSurface.sharpOpacity(for:))
                let blurSamples = amounts.map(ShelfContentSurface.blurOpacity(for:))
                scene.surface.applyAnimatedDefocusEnd(amount:amounts.last ?? 0)
                add([track("opacity",sharpSamples)],to:scene.surface.foregroundLayer)
                add([track("opacity",blurSamples)],to:scene.surface.defocusLayer)
            }
        }
        for source in sources { submit(source,incoming:false) }
        if let incoming { submit(incoming,incoming:true) }
        if let chrome, let canvas {
            canvas.modePicker.animateSelection(from:chrome.sourceMode,to:chrome.targetMode,fromPosition:pillOrigin,progressSamples:progressSamples,
                                               keyTimes:keyTimes,duration:playbackDuration,beginTime:started,finalMode:finalMode)
            let outAlpha = progressSamples.map { ShelfBrowseMotion.pose(progress:$0,incoming:false,reduced:reduced).opacity }
            let inAlpha = progressSamples.map { ShelfBrowseMotion.pose(progress:$0,incoming:true,reduced:reduced).opacity }
            for view in chrome.outgoingViews where view.layer != nil {
                view.layer!.removeAnimation(forKey:Self.animationKey)
                add([track("opacity",outAlpha)],to:view.layer!)
            }
            for view in chrome.incomingViews where view.layer != nil {
                view.layer!.removeAnimation(forKey:Self.animationKey)
                add([track("opacity",inAlpha)],to:view.layer!)
            }
        }
        setBodyAccessibility(hidden:true)
        CATransaction.commit()
    }
    private func stopPlayback() { epoch &+= 1; timeline = nil }
    private func setBodyAccessibility(hidden:Bool) {
        canvas?.content.setAccessibilityHidden(hidden)
        canvas?.pageIndicators.setAccessibilityHidden(hidden)
        canvas?.letterIndex.setAccessibilityHidden(hidden)
    }
    func cancel() {
        stopPlayback()
        previewing = false
        let finished = previewFinished; previewFinished = nil
        let retired = previewScene; previewScene = nil; commitPreview = nil; modes = nil; pillOrigin = nil
        let oldChrome = chrome; chrome = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.surface.restoreForegroundFocus()
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.opacity = 1
            scene.view.layer?.transform = CATransform3DIdentity
            if scene.scroll !== canvas?.scroll { scene.view.removeFromSuperview() }
            else { scene.surface.setAccessibilityHidden(false) }
        }
        if let oldChrome {
            for view in oldChrome.outgoingViews+oldChrome.incomingViews {
                view.layer?.removeAnimation(forKey:Self.animationKey)
                view.layer?.opacity = 1
            }
        }
        clearChromeOverlays()
        CATransaction.commit()
        sources.removeAll(); incoming = nil; travel = 0
        canvas?.modePicker.finishInteractiveSelection()
        canvas?.pageLayout.preparedPageRange = nil
        canvas?.content.prepare()
        canvas?.refreshBrowseChromeVisibility()
        setBodyAccessibility(hidden:false)
        finished?(retired)
    }
}

private final class ShelfBrowsePlane: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}
