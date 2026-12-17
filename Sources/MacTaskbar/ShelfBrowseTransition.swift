import AppKit
import TaskbarCore

/// The live scenes share one prepared CA trajectory for translation, opacity
/// and foreground focus. SwiftUI content and optical hosts retain their identity.
@MainActor final class ShelfBrowseTransition {
    static let animationKey = "shelf-browse-transition"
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
    private struct ChromeItem {
        let view: NSView
        let baseAlpha: Float
    }
    private struct Chrome {
        let sourceMode: ShelfBrowseMode
        let targetMode: ShelfBrowseMode
        let outgoingViews: [ChromeItem]
        let incomingViews: [ChromeItem]
    }
    private unowned let canvas: ShelfCanvas
    private var sources: [Scene] = []
    private var incoming: Scene?
    private var retiredScene: ShelfBrowseScene?
    private var previewScene: ShelfBrowseScene?
    private var commitPreview: ((ShelfBrowseScene) -> Void)?
    private var previewFinished: ((ShelfBrowseScene?) -> Void)?
    private var modes: (source:ShelfBrowseMode,target:ShelfBrowseMode)?
    private var pillOrigin: CGPoint?
    private var chrome: Chrome?
    private var pendingChromeViews: [NSView] = []
    private var preZeroedChromeViews: [NSView] = []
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
    var active: Bool { incoming != nil || !sources.isEmpty || !pendingChromeViews.isEmpty }
    var canTakeOver: Bool {
        guard !previewing, active, let previewScene else { return false }
        // Committing a reversal swaps the live page and the retained scene.
        return canReverse(to:previewScene)
    }
    private func canReverse(to scene:ShelfBrowseScene) -> Bool {
        let modes = ShelfBrowseMode.allCases
        let reverseStep: Double = modes.firstIndex(of:scene.mode)! > modes.firstIndex(of:canvas.browseMode)! ? 1 : -1
        let origin = ShelfBrowseEdgeOrigin(mode:canvas.browseMode,targetPage:canvas.targetPage,pages:canvas.pages)
        return scene.canvasSize == canvas.bounds.size && origin.neighbor(for:reverseStep) == scene.mode
    }
    var targetIsCurrent: Bool { incoming?.scroll === canvas.scroll }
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
        if pendingChromeViews.contains(where:{ $0 === view }) { return true }
        guard active, let chrome else { return false }
        return chrome.outgoingViews.contains { $0.view === view } || chrome.incomingViews.contains { $0.view === view }
    }

    private var playbackCommitted: Bool { timeline != nil && CACurrentMediaTime()-started >= 1.0/120 }

    private func prepareIncomingForWindow(_ scroll:ShelfScrollView,surface:ShelfContentSurface) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        surface.unfreezePresentation()
        scroll.layer?.opacity = 1
        scroll.layer?.transform = CATransform3DIdentity
        scroll.layoutSubtreeIfNeeded()
        surface.prepareForDisplay()
        for tile in surface.preparedTiles { tile.visual.feedback(tile:tile,animated:false) }
        scroll.displayIfNeeded()
        CATransaction.commit()
    }

    func perform(to mode:ShelfBrowseMode,targetPages:Int?,targetPage:Int?,targetLetters:Set<String>?,
                 retired:ShelfBrowseScene?,reduced:Bool,finished:@escaping (ShelfBrowseScene?) -> Void,
                 commitTakeover:((ShelfBrowseScene) -> Void)?,update:() -> Void) {
        canvas.suspendPointerLight()
        if previewing { cancel() }
        let oldMode = canvas.browseMode
        let pillStart = active ? canvas.modePicker.displayedPillPosition : nil
        let oldPages = canvas.pages
        let oldPage = canvas.targetPage
        let oldLetters = oldMode == .list ? canvas.letterIndex.available : []
        let oldScroll = canvas.scroll
        let oldSurface = canvas.content
        let viewport = canvas.scroll.frame, document = canvas.scroll.contentView.bounds
        let oldPose: Pose
        if let incoming, incoming.view === oldScroll {
            oldPose = shownScene(incoming,incoming:true)
        } else if let source = sources.first(where:{ $0.view === oldScroll }) {
            oldPose = shownScene(source,incoming:false)
        } else {
            oldPose = shown(oldScroll)
        }
        var initialChromeOpacity: [ObjectIdentifier:Float] = [:]
        for view in [canvas.densityPicker,canvas.categoryManagerButton,canvas.letterIndex] as [NSView] {
            initialChromeOpacity[ObjectIdentifier(view)] = displayedOpacity(view)
        }
        for tile in oldSurface.preparedTiles { tile.cancelTransientPress() }
        if !reduced {
            if !oldSurface.defocusActive { oldSurface.beginDefocusOverlay(appearance:canvas.effectiveAppearance) }
            else { oldSurface.setForegroundDefocus(oldSurface.foregroundDefocus) }
        }
        oldSurface.freezePresentation()
        freezeSources()
        if let incoming, incoming.view !== oldScroll {
            incoming.base = shownScene(incoming,incoming:true)
            incoming.blur = incoming.surface.foregroundDefocus
            sources.append(incoming)
        }
        sources.removeAll { $0.view === oldScroll }
        incoming = nil
        let previousFinished = previewFinished; previewFinished = nil
        let previousScene = previewScene ?? retiredScene
        previewScene = nil; retiredScene = nil; commitPreview = nil; modes = nil
        previousFinished?(previousScene.flatMap { $0.scroll.superview == nil ? $0 : nil })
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
        var pending: [NSView] = []
        if (oldMode == .categories) != (mode == .categories) {
            pending.append(contentsOf:[canvas.densityPicker,canvas.categoryManagerButton])
        }
        if (oldMode == .list) != (mode == .list) {
            pending.append(canvas.letterIndex)
        }
        pendingChromeViews = pending
        var preZeroViews: [NSView] = []
        if mode == .categories && oldMode != .categories {
            preZeroViews.append(contentsOf:[canvas.densityPicker,canvas.categoryManagerButton])
        } else if mode == .list && oldMode != .list {
            preZeroViews.append(canvas.letterIndex)
        }
        var preZeroed: [NSView] = []
        if !preZeroViews.isEmpty {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for view in preZeroViews where view.isHidden {
                view.wantsLayer = true
                view.layer?.removeAnimation(forKey:Self.animationKey)
                view.layer?.removeAnimation(forKey:"opacity")
                view.layer?.opacity = 0
                preZeroed.append(view)
            }
            CATransaction.commit()
        }
        preZeroedChromeViews = preZeroed
        update()
        guard canvas.window != nil else { cancel(); return }
        let keepsScroll = oldScroll !== canvas.scroll && !oldScroll.isHidden
        if keepsScroll {
            canvas.scroll.superview!.addSubview(oldScroll,positioned:.below,relativeTo:canvas.scroll)
            sources.append(Scene(view:oldScroll,surface:oldSurface,scroll:oldScroll,pose:oldPose))
        } else if oldSurface !== canvas.content {
            let clip = ShelfBrowsePlane(frame:viewport)
            clip.wantsLayer = true; clip.clipsToBounds = true; clip.bounds = document
            clip.setAccessibilityHidden(true); clip.addSubview(oldSurface)
            oldSurface.frame.origin = .zero
            canvas.scroll.superview!.addSubview(clip,positioned:.below,relativeTo:canvas.scroll)
            sources.append(Scene(view:clip,surface:oldSurface,pose:oldPose))
        }
        prepareIncomingForWindow(canvas.scroll,surface:canvas.content)
        previewFinished = finished
        if let retired, keepsScroll, sources.count == 1 {
            // A grid interrupted between pages would snap to its bookmark on reversal.
            if retired.alignedWithPage, canReverse(to:retired), let commitTakeover {
                previewScene = retired; commitPreview = commitTakeover
            } else { retiredScene = retired }
        }
        incoming = Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll)
        while sources.count > 3 {
            let index = sources.indices.min { sources[$0].base.alpha < sources[$1].base.alpha }!
            sources.remove(at:index).view.removeFromSuperview()
        }
        if !reduced {
            incoming?.surface.beginDefocusOverlay(appearance:canvas.effectiveAppearance)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pendingChromeViews.removeAll()
        prepareChrome(sourceMode:oldMode,targetMode:mode,sourcePages:oldPages,sourcePage:oldPage,
                      targetPages:targetPages ?? canvas.pages,targetPage:targetPage ?? canvas.targetPage,
                      sourceLetters:oldLetters,targetLetters:targetLetters ?? canvas.letterIndex.available,
                      initialChromeOpacity:initialChromeOpacity)
        display(travel:0)
        animate(to:ShelfBrowseMotion.span,velocity:0,duration:reduced ? 0.10 : nil,finalMode:mode)
        CATransaction.commit()
    }

    func beginPreview(target:ShelfBrowseScene,reduced:Bool,finished:@escaping (ShelfBrowseScene?) -> Void = { _ in },commit:@escaping (ShelfBrowseScene) -> Void) {
        precondition(!active)
        canvas.suspendPointerLight()
        let sourceMode = canvas.browseMode
        self.reduced = reduced
        visualSign = modeDirection(from:sourceMode,to:target.mode)
        pageWidth = canvas.pageLayout.geometry.width
        distance = pageWidth*ShelfBrowseMotion.span
        modes = (sourceMode,target.mode)
        pillOrigin = nil
        previewing = true; travel = 0; previewScene = target; commitPreview = commit; previewFinished = finished
        sources = [Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll)]
        canvas.scroll.superview!.addSubview(target.scroll,positioned:.above,relativeTo:canvas.scroll)
        prepareIncomingForWindow(target.scroll,surface:target.content)
        target.content.setAccessibilityHidden(true)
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
        let currentTravel = currentMotion.position
        stopPlayback()
        removeLayerAnimations()
        if !reduced {
            let appearance = canvas.effectiveAppearance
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
        let ratio = timeline.duration/playbackDuration
        var result = timeline.motion(at:(CACurrentMediaTime()-started)*ratio)
        result.velocity *= ratio
        if playbackCommitted, !reduced, let layer = incoming?.view.layer?.presentation(), pageWidth > 0 {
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
    private func shownScene(_ scene:Scene,incoming isIncoming:Bool) -> Pose {
        if timeline != nil, !playbackCommitted || scene.view.layer?.presentation() == nil {
            return pose(scene,at:currentMotion.position/ShelfBrowseMotion.span,incoming:isIncoming).pose
        }
        return shown(scene.view)
    }
    private func freezeSources() {
        for scene in sources {
            scene.base = shownScene(scene,incoming:false); scene.blur = scene.surface.foregroundDefocus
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
    private func displayedOpacity(_ view:NSView) -> Float {
        if timeline != nil, !playbackCommitted || view.layer?.presentation() == nil, let chrome {
            let p = currentMotion.position/ShelfBrowseMotion.span
            if let item = chrome.outgoingViews.first(where:{ $0.view === view }) {
                return Float(chromeOpacity(for:item,incoming:false,progress:p))
            }
            if let item = chrome.incomingViews.first(where:{ $0.view === view }) {
                return Float(chromeOpacity(for:item,incoming:true,progress:p))
            }
        }
        return view.isHidden ? 0 : (view.layer?.presentation()?.opacity ?? view.layer?.opacity ?? Float(view.alphaValue))
    }
    private func chromeOpacity(for item:ChromeItem,incoming:Bool,progress p:Double) -> Double {
        let base = Double(item.baseAlpha)
        let alpha = ShelfBrowseMotion.pose(progress:p,incoming:incoming,reduced:reduced).opacity
        return incoming ? base+(1-base)*alpha : base*alpha
    }
    private func removeLayerAnimations() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.surface.foregroundLayer.removeAnimation(forKey:Self.animationKey)
            scene.surface.defocusLayer.removeAnimation(forKey:Self.animationKey)
        }
        if let chrome {
            for item in chrome.outgoingViews+chrome.incomingViews {
                item.view.layer?.removeAnimation(forKey:Self.animationKey)
                item.view.layer?.removeAnimation(forKey:"opacity")
            }
        }
        for indicator in [sourceIndicators,targetIndicators] { indicator.layer?.removeAnimation(forKey:Self.animationKey) }
        CATransaction.commit()
    }
    private func prepareChrome(sourceMode:ShelfBrowseMode,targetMode:ShelfBrowseMode,
                               sourcePages:Int,sourcePage:Int,targetPages:Int,targetPage:Int,
                               sourceLetters:Set<String>,targetLetters:Set<String>,
                               initialChromeOpacity:[ObjectIdentifier:Float]? = nil) {
        let previous = chrome
        let preZeroed = preZeroedChromeViews
        chrome = nil
        preZeroedChromeViews.removeAll()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        clearChromeOverlays()
        var outgoingViews: [ChromeItem] = []
        var incomingViews: [ChromeItem] = []
        func appendOutgoing(_ view:NSView) {
            let base = initialChromeOpacity?[ObjectIdentifier(view)] ?? displayedOpacity(view)
            guard base > 0.001 else { return }
            outgoingViews.append(ChromeItem(view:view,baseAlpha:base))
        }
        func appendIncoming(_ view:NSView) {
            let base = initialChromeOpacity?[ObjectIdentifier(view)] ?? 0
            incomingViews.append(ChromeItem(view:view,baseAlpha:base))
        }
        let showHeaderAux = !canvas.folderPresented && !canvas.searching && !canvas.searchHeaderAnimating
        if showHeaderAux, sourceMode != targetMode {
            if sourceMode == .categories {
                appendOutgoing(canvas.densityPicker)
                appendOutgoing(canvas.categoryManagerButton)
            } else if targetMode == .categories {
                appendIncoming(canvas.densityPicker)
                appendIncoming(canvas.categoryManagerButton)
            }
            if sourceMode == .list, !sourceLetters.isEmpty {
                appendOutgoing(canvas.letterIndex)
            } else if targetMode == .list, !targetLetters.isEmpty {
                canvas.letterIndex.configure(available:targetLetters)
                appendIncoming(canvas.letterIndex)
            }
        }
        var hasIndicators = false
        if !canvas.folderPresented {
            if sourcePages > 1 {
                sourceIndicators.present(pages:sourcePages,target:sourcePage,settled:sourcePage,
                                         frame:canvas.indicatorLayout(for:sourcePages,target:sourcePage))
                canvas.addSubview(sourceIndicators,positioned:.above,relativeTo:canvas.pageIndicators)
                outgoingViews.append(ChromeItem(view:sourceIndicators,baseAlpha:1))
                hasIndicators = true
            }
            if targetPages > 1 {
                targetIndicators.present(pages:targetPages,target:targetPage,settled:targetPage,
                                         frame:canvas.indicatorLayout(for:targetPages,target:targetPage))
                canvas.addSubview(targetIndicators,positioned:.above,relativeTo:canvas.pageIndicators)
                incomingViews.append(ChromeItem(view:targetIndicators,baseAlpha:0))
                hasIndicators = true
            }
        }
        ownsIndicatorOverlay = hasIndicators
        chrome = Chrome(sourceMode:sourceMode,targetMode:targetMode,outgoingViews:outgoingViews,
                        incomingViews:incomingViews)
        let activeChrome = outgoingViews+incomingViews
        for item in activeChrome {
            item.view.wantsLayer = true
            item.view.layer?.removeAnimation(forKey:Self.animationKey)
            item.view.layer?.removeAnimation(forKey:"opacity")
            item.view.layer?.opacity = item.baseAlpha
        }
        canvas.refreshBrowseChromeVisibility()
        for item in activeChrome { item.view.isHidden = false }
        let cleanupViews = (previous?.outgoingViews.map(\.view) ?? [])+(previous?.incomingViews.map(\.view) ?? [])+preZeroed
        for view in cleanupViews where !activeChrome.contains(where:{ $0.view === view }) {
            view.layer?.removeAnimation(forKey:Self.animationKey)
            view.layer?.removeAnimation(forKey:"opacity")
            view.layer?.opacity = Float(view.alphaValue)
        }
        CATransaction.commit()
    }
    private func updateChromeDirect(progress p:Double) {
        guard let chrome else { return }
        canvas.modePicker.setInteractiveSelection(from:chrome.sourceMode,to:chrome.targetMode,progress:p,originPosition:pillOrigin)
        for item in chrome.outgoingViews {
            item.view.layer?.opacity = Float(chromeOpacity(for:item,incoming:false,progress:p))
        }
        for item in chrome.incomingViews {
            item.view.layer?.opacity = Float(chromeOpacity(for:item,incoming:true,progress:p))
        }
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
        let keyTimes = progressSamples.indices.map { NSNumber(value:Double($0)/Double(progressSamples.count-1)) }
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
            ShelfMotionRate.configure(animation)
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
            scene.view.layer?.opacity = values.last!.pose.alpha
            scene.view.layer?.transform = CATransform3DMakeTranslation(values.last!.pose.x,0,0)
            add([track("opacity",values.map { Double($0.pose.alpha) }),track("transform.translation.x",values.map { Double($0.pose.x) })],to:scene.view.layer!)
            if !reduced && scene.surface.defocusActive {
                scene.surface.foregroundLayer.removeAnimation(forKey:Self.animationKey)
                scene.surface.defocusLayer.removeAnimation(forKey:Self.animationKey)
                let amounts = values.map { Double($0.blur)/Double(ShelfContentSurface.defocusMaxRadius) }
                let sharpSamples = amounts.map(ShelfContentSurface.sharpOpacity(for:))
                let blurSamples = amounts.map(ShelfContentSurface.blurOpacity(for:))
                scene.surface.applyAnimatedDefocusEnd(amount:amounts.last!)
                add([track("opacity",sharpSamples)],to:scene.surface.foregroundLayer)
                add([track("opacity",blurSamples)],to:scene.surface.defocusLayer)
            }
        }
        for source in sources { submit(source,incoming:false) }
        if let incoming { submit(incoming,incoming:true) }
        if let chrome {
            canvas.modePicker.animateSelection(from:chrome.sourceMode,to:chrome.targetMode,fromPosition:pillOrigin,progressSamples:progressSamples,
                                               keyTimes:keyTimes,duration:playbackDuration,beginTime:started,finalMode:finalMode)
            for item in chrome.outgoingViews {
                let layer = item.view.layer!
                layer.removeAnimation(forKey:Self.animationKey)
                layer.removeAnimation(forKey:"opacity")
                let samples = progressSamples.map { chromeOpacity(for:item,incoming:false,progress:$0) }
                layer.opacity = Float(samples.last!)
                add([track("opacity",samples)],to:layer)
            }
            for item in chrome.incomingViews {
                let layer = item.view.layer!
                layer.removeAnimation(forKey:Self.animationKey)
                layer.removeAnimation(forKey:"opacity")
                let samples = progressSamples.map { chromeOpacity(for:item,incoming:true,progress:$0) }
                layer.opacity = Float(samples.last!)
                add([track("opacity",samples)],to:layer)
            }
        }
        setBodyAccessibility(hidden:true)
        CATransaction.commit()
    }
    private func stopPlayback() { epoch &+= 1; timeline = nil }
    private func setBodyAccessibility(hidden:Bool) {
        canvas.content.setAccessibilityHidden(hidden)
        canvas.pageIndicators.setAccessibilityHidden(hidden)
        canvas.letterIndex.setAccessibilityHidden(hidden)
    }
    func cancel() {
        stopPlayback()
        previewing = false
        let allScenes = sources+(incoming.map { [$0] } ?? [])
        let finished = previewFinished; previewFinished = nil
        let retired = previewScene ?? retiredScene; previewScene = nil; retiredScene = nil; commitPreview = nil; modes = nil; pillOrigin = nil
        let oldChrome = chrome; chrome = nil
        let preZeroed = preZeroedChromeViews; preZeroedChromeViews.removeAll()
        pendingChromeViews.removeAll()
        sources.removeAll(); incoming = nil; travel = 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in allScenes {
            scene.surface.restoreForegroundFocus()
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.opacity = 1
            scene.view.layer?.transform = CATransform3DIdentity
            if scene.scroll !== canvas.scroll {
                for tile in scene.surface.preparedTiles { tile.cancelTransientPress() }
                scene.surface.unfreezePresentation()
                scene.surface.setAccessibilityHidden(true)
                scene.view.removeFromSuperview()
            } else { scene.surface.setAccessibilityHidden(false) }
        }
        clearChromeOverlays()
        canvas.refreshBrowseChromeVisibility()
        let cleanupViews = (oldChrome?.outgoingViews.map(\.view) ?? [])+(oldChrome?.incomingViews.map(\.view) ?? [])+preZeroed
        for view in cleanupViews {
            view.layer?.removeAnimation(forKey:Self.animationKey)
            view.layer?.removeAnimation(forKey:"opacity")
            view.layer?.opacity = Float(view.alphaValue)
        }
        CATransaction.commit()
        canvas.modePicker.finishInteractiveSelection()
        canvas.pageLayout.preparedPageRange = nil
        canvas.content.prepare()
        setBodyAccessibility(hidden:false)
        finished?(retired)
    }
}

private final class ShelfBrowsePlane: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}
