import AppKit
import TaskbarCore

/// The live scenes share one prepared CA trajectory for translation, scale,
/// 3D perspective tilt, and opacity. SwiftUI content and optical hosts retain their identity.
@MainActor final class ShelfBrowseTransition {
    static let animationKey = "shelf-browse-transition"
    private static let inputKey = "shelf-browse-input"
    private struct Pose: Equatable {
        var alpha: Float
        var x: CGFloat
        var scale: CGFloat
        var tilt: CGFloat
        static let identity = Pose(alpha:1,x:0,scale:1,tilt:0)
    }
    @MainActor private final class Scene {
        let view: NSView
        let surface: ShelfContentSurface
        let scroll: ShelfScrollView?
        var base: Pose
        var targetX: CGFloat
        var targetTilt: CGFloat
        var fadesOut: Bool
        var reused: Bool
        var quickFade: Bool
        init(view:NSView,surface:ShelfContentSurface,scroll:ShelfScrollView? = nil,pose:Pose = .identity,
             targetX:CGFloat = 0,targetTilt:CGFloat = 0,fadesOut:Bool = false,reused:Bool = false,quickFade:Bool = false) {
            self.view = view; self.surface = surface; self.scroll = scroll
            base = pose; self.targetX = targetX; self.targetTilt = targetTilt; self.fadesOut = fadesOut
            self.reused = reused; self.quickFade = quickFade
            view.wantsLayer = true
        }
    }
    private final class PlaybackStart: NSObject, CAAnimationDelegate {
        var started: TimeInterval = 0
        private(set) var committed = false
        func animationDidStart(_ anim: CAAnimation) {
            committed = true
            started = CACurrentMediaTime()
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
    private var playbackStart: PlaybackStart?
    private var started: TimeInterval = 0
    private var playbackDuration: TimeInterval = 0
    private var epoch: UInt64 = 0
    private var visualSign: CGFloat = -1
    private var pageWidth: CGFloat = 0
    private var distance: CGFloat = 0
    private var reduced = false
    private(set) var previewing = false
    private(set) var travel = 0.0
    private var lastDirectDirection: Double = 0
    private var directTween: (from: Double, to: Double, start: CFTimeInterval, duration: TimeInterval)?
    private var displayedDirectTravel: Double {
        guard let tween = directTween else { return travel }
        let t = min(1,max(0,(CACurrentMediaTime()-tween.start)/tween.duration))
        return tween.from+(tween.to-tween.from)*t
    }
    var progress: Double { travel/ShelfBrowseMotion.span }
    var active: Bool { incoming != nil || !sources.isEmpty || !pendingChromeViews.isEmpty }
    var nearRest: Bool {
        guard !previewing, active, targetIsCurrent, let incoming else { return false }
        if reduced {
            return playbackCommitted && (CACurrentMediaTime()-(playbackStart?.started ?? started)) >= playbackDuration*0.85
        }
        return playbackCommitted && abs(shownScene(incoming,incoming:true).x) <= 6
    }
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

    private var playbackCommitted: Bool { timeline != nil && playbackStart?.committed == true }

    private static func layerTransform(x: CGFloat, scale: CGFloat, tilt: CGFloat, size: CGSize) -> CATransform3D {
        let hasScale = abs(scale-1) > 1e-6
        let hasTilt = abs(tilt) > 1e-6
        guard hasScale || hasTilt else { return CATransform3DMakeTranslation(x,0,0) }
        let cx = size.width*0.5, cy = size.height*0.5
        let toCenter = CATransform3DMakeTranslation(-cx,-cy,0)
        var core = hasScale ? CATransform3DMakeScale(scale,scale,1) : CATransform3DIdentity
        if hasTilt {
            var perspective = CATransform3DIdentity
            perspective.m34 = -1/CGFloat(ShelfBrowseMotion.perspectiveDistance)
            let rotated = CATransform3DRotate(perspective,tilt,0,1,0)
            core = CATransform3DConcat(core,rotated)
        }
        let back = CATransform3DMakeTranslation(cx+x,cy,0)
        return CATransform3DConcat(CATransform3DConcat(toCenter,core),back)
    }

    private static func extractTransform(_ transform: CATransform3D, size: CGSize) -> (x: CGFloat, scale: CGFloat, tilt: CGFloat) {
        let scale = max(0.001,transform.m22)
        let sinTilt = max(-1,min(1,-transform.m13/scale))
        let tilt = asin(sinTilt)
        let cx = size.width*0.5, cy = size.height*0.5
        let w = cx*transform.m14+cy*transform.m24+transform.m44
        let projectedCenterX = (cx*transform.m11+cy*transform.m21+transform.m41)/max(0.001,w)
        return (projectedCenterX-cx,scale,tilt)
    }

    private func prepareIncomingForWindow(_ scroll:ShelfScrollView,surface:ShelfContentSurface) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        surface.unfreezePresentation()
        scroll.layer?.opacity = 1
        scroll.layer?.transform = CATransform3DIdentity
        surface.prepare()
        for tile in surface.preparedTiles { tile.visual.feedback(tile:tile,animated:false) }
        scroll.layoutSubtreeIfNeeded()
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
        oldSurface.freezePresentation()
        freezeSources()
        if let incoming, incoming.view !== oldScroll {
            incoming.base = shownScene(incoming,incoming:true)
            sources.append(incoming)
        }
        sources.removeAll { $0.view === oldScroll }
        incoming = nil
        let previousFinished = previewFinished; previewFinished = nil
        let previousScene = previewScene ?? retiredScene
        previewScene = nil; retiredScene = nil; commitPreview = nil; modes = nil
        previousFinished?(previousScene.flatMap { $0.scroll.superview !== canvas.rootBackdrop ? $0 : nil })
        stopPlayback()
        for source in sources {
            canvas.scroll.superview!.addSubview(source.view,positioned:.below,relativeTo:canvas.scroll)
        }
        visualSign = modeDirection(from:oldMode,to:mode)
        self.reduced = reduced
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
        let reusedPose = sources.first(where:{ $0.view === canvas.scroll })?.base
        sources.removeAll { $0.view === canvas.scroll }
        pageWidth = max(canvas.pageLayout.geometry.width,canvas.bounds.width)
        distance = pageWidth+CGFloat(ShelfBrowseMotion.gap)
        for source in sources {
            let exitSign: CGFloat = source.base.x == 0 ? visualSign : (source.base.x < 0 ? -1 : 1)
            source.targetX = exitSign*distance
            source.targetTilt = exitSign*CGFloat(ShelfBrowseMotion.maxTiltRadians)
            source.fadesOut = true
            source.quickFade = reusedPose == nil && source.base.x*visualSign < 0
        }
        let keepsScroll = oldScroll !== canvas.scroll && !oldScroll.isHidden
        let exitTilt = visualSign*CGFloat(ShelfBrowseMotion.maxTiltRadians)
        if keepsScroll {
            canvas.scroll.superview!.addSubview(oldScroll,positioned:.below,relativeTo:canvas.scroll)
            sources.append(Scene(view:oldScroll,surface:oldSurface,scroll:oldScroll,pose:oldPose,targetX:visualSign*distance,targetTilt:exitTilt,fadesOut:oldPose != .identity))
        } else if oldSurface !== canvas.content {
            let clip = ShelfBrowsePlane(frame:viewport)
            clip.wantsLayer = true; clip.clipsToBounds = true
            clip.setAccessibilityHidden(true); clip.addSubview(oldSurface)
            oldSurface.frame.origin = NSPoint(x:-document.minX,y:-document.minY)
            canvas.scroll.superview!.addSubview(clip,positioned:.below,relativeTo:canvas.scroll)
            sources.append(Scene(view:clip,surface:oldSurface,pose:oldPose,targetX:visualSign*distance,targetTilt:exitTilt,fadesOut:oldPose != .identity))
        }
        prepareIncomingForWindow(canvas.scroll,surface:canvas.content)
        previewFinished = finished
        if let retired, keepsScroll, sources.count == 1 {
            // A grid interrupted between pages would snap to its bookmark on reversal.
            if reusedPose == nil, retired.alignedWithPage, canReverse(to:retired), let commitTakeover {
                previewScene = retired; commitPreview = commitTakeover
            } else { retiredScene = retired }
        }
        incoming = Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll,pose:reusedPose ?? .identity,reused:reusedPose != nil)
        while sources.count > 3 {
            let index = sources.indices.min { sources[$0].base.alpha < sources[$1].base.alpha }!
            sources.remove(at:index).view.removeFromSuperview()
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
        distance = pageWidth+CGFloat(ShelfBrowseMotion.gap)
        modes = (sourceMode,target.mode)
        pillOrigin = nil
        previewing = true; travel = 0; lastDirectDirection = 0; directTween = nil; previewScene = target; commitPreview = commit; previewFinished = finished
        sources = [Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll,targetX:visualSign*distance,targetTilt:visualSign*CGFloat(ShelfBrowseMotion.maxTiltRadians))]
        canvas.scroll.superview!.addSubview(target.scroll,positioned:.above,relativeTo:canvas.scroll)
        prepareIncomingForWindow(target.scroll,surface:target.content)
        target.content.setAccessibilityHidden(true)
        incoming = Scene(view:target.scroll,surface:target.content,scroll:target.scroll)
        removeLayerAnimations()
        prepareChrome(sourceMode:sourceMode,targetMode:target.mode,sourcePages:canvas.pages,sourcePage:canvas.targetPage,
                      targetPages:target.pages,targetPage:target.page,
                      sourceLetters:sourceMode == .list ? canvas.letterIndex.available : [],
                      targetLetters:target.availableLetters)
        display(travel:0)
        setBodyAccessibility(hidden:true)
    }
    func display(travel:Double) {
        guard let incoming else { return }
        let visual = displayedDirectTravel
        let clamped = min(ShelfBrowseMotion.span,max(0,travel))
        let delta = clamped-self.travel
        let reversed = delta != 0 && lastDirectDirection != 0 && delta*lastDirectDirection < 0
        if delta != 0 { lastDirectDirection = delta > 0 ? 1 : -1 }
        self.travel = clamped
        let p = progress
        let visualDelta = clamped-visual
        let smoothJump = previewing && !reduced && !reversed && abs(visualDelta) > 0.06 && abs(visualDelta) < 0.45
        let smoothingDuration = smoothJump ? min(0.024,abs(visualDelta)/5) : 0
        directTween = smoothingDuration > 0 ? (visual,clamped,CACurrentMediaTime(),smoothingDuration) : nil
        let fromProgress = visual/ShelfBrowseMotion.span
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources {
            applyDirectPose(scene,fromProgress:fromProgress,progress:p,incoming:false,smoothingDuration:smoothingDuration)
        }
        applyDirectPose(incoming,fromProgress:fromProgress,progress:p,incoming:true,smoothingDuration:smoothingDuration)
        updateChromeDirect(progress:p)
        CATransaction.commit()
    }
    func takeOver() -> (source:ShelfBrowseMode,target:ShelfBrowseMode,travel:Double)? {
        guard canTakeOver, let modes else { return nil }
        let currentTravel = currentMotion.position
        stopPlayback()
        removeLayerAnimations()
        previewing = true
        lastDirectDirection = 0
        directTween = nil
        travel = currentTravel
        display(travel:currentTravel)
        return (modes.source,modes.target,travel)
    }
    func finishPreview(committing:Bool,velocity:Double = 0) {
        guard previewing, let target = previewScene, let modes else { return }
        travel = displayedDirectTravel
        previewing = false
        lastDirectDirection = 0
        directTween = nil
        removeInputAnimations()
        let change = committing != targetIsCurrent
        let finalMode = committing ? modes.target : modes.source
        let destination = committing ? ShelfBrowseMotion.span : 0
        if change { commitPreview?(target) }
        setBodyAccessibility(hidden:true)
        let cappedVelocity = min(ShelfBrowseMotion.maximumReleaseVelocity,max(-ShelfBrowseMotion.maximumReleaseVelocity,velocity))
        animate(to:destination,velocity:cappedVelocity,duration:reduced ? 0.10 : nil,finalMode:finalMode)
    }
    private var currentMotion: ShelfPageMotion {
        guard let timeline else { return ShelfPageMotion(position:travel,target:travel,omega:ShelfBrowseMotion.springOmega) }
        guard playbackCommitted, let start = playbackStart else {
            var initial = timeline.states[0]
            initial.velocity = 0
            return initial
        }
        let ratio = timeline.duration/playbackDuration
        var result = timeline.motion(at:(CACurrentMediaTime()-start.started)*ratio)
        result.velocity *= ratio
        if !reduced, let incoming, !incoming.reused, let layer = incoming.view.layer?.presentation(), distance > 0 {
            let extracted = Self.extractTransform(layer.transform,size:incoming.view.bounds.size)
            let p = 1+Double(extracted.x)/Double(visualSign*distance)
            result.position = min(ShelfBrowseMotion.span,max(0,ShelfBrowseMotion.span*p))
        }
        return result
    }
    private func modeDirection(from:ShelfBrowseMode,to:ShelfBrowseMode) -> CGFloat {
        ShelfBrowseMode.allCases.firstIndex(of:to)! > ShelfBrowseMode.allCases.firstIndex(of:from)! ? -1 : 1
    }
    private func shown(_ view:NSView) -> Pose {
        let layer = view.layer?.presentation() ?? view.layer
        let extracted = Self.extractTransform(layer?.transform ?? CATransform3DIdentity,size:view.bounds.size)
        return Pose(alpha:layer?.opacity ?? 1,x:extracted.x,scale:extracted.scale,tilt:extracted.tilt)
    }
    private func shownScene(_ scene:Scene,incoming isIncoming:Bool) -> Pose {
        if timeline != nil, !playbackCommitted || scene.view.layer?.presentation() == nil {
            return pose(scene,at:currentMotion.position/ShelfBrowseMotion.span,incoming:isIncoming)
        }
        return shown(scene.view)
    }
    private func freezeSources() {
        for scene in sources {
            scene.base = shownScene(scene,incoming:false)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.removeAnimation(forKey:Self.inputKey)
            scene.view.layer?.opacity = scene.base.alpha
            scene.view.layer?.transform = Self.layerTransform(x:scene.base.x,scale:scene.base.scale,tilt:scene.base.tilt,size:scene.view.bounds.size)
            CATransaction.commit()
        }
    }
    private func pose(_ scene:Scene,at p:Double,incoming:Bool) -> Pose {
        let clamped = min(1,max(0,p))
        if incoming && scene.reused {
            let s = clamped*clamped*(3-2*clamped)
            let alpha = scene.base.alpha+(1-scene.base.alpha)*Float(s)
            let x = reduced ? 0 : scene.base.x*CGFloat(1-clamped)
            let scale = reduced ? 1 : scene.base.scale+(1-scene.base.scale)*CGFloat(s)
            let tilt = reduced ? 0 : scene.base.tilt*CGFloat(1-s)
            return Pose(alpha:alpha,x:x,scale:scale,tilt:tilt)
        }
        let value = ShelfBrowseMotion.pose(progress:clamped,incoming:incoming,reduced:reduced)
        if incoming {
            let tilt = reduced ? 0 : -visualSign*CGFloat(ShelfBrowseMotion.maxTiltRadians*value.tilt)
            return Pose(alpha:Float(value.opacity),x:visualSign*distance*CGFloat(value.x),scale:CGFloat(value.scale),tilt:tilt)
        }
        let alpha: Float
        if scene.quickFade {
            let t = min(1,max(0,clamped/0.22))
            alpha = scene.base.alpha*Float(1-t*t*(3-2*t))
        } else if scene.fadesOut {
            alpha = scene.base.alpha*Float(ShelfBrowseMotion.chromeOpacity(progress:clamped,incoming:false))
        } else {
            alpha = scene.base.alpha*Float(value.opacity)
        }
        let x = reduced ? 0 : scene.base.x+(scene.targetX-scene.base.x)*CGFloat(value.x)
        let recessionFraction = (1-value.scale)/max(1e-6,1-ShelfBrowseMotion.recessionScale)
        let targetScale = min(scene.base.scale,CGFloat(ShelfBrowseMotion.recessionScale))
        let scale = reduced ? 1 : scene.base.scale+(targetScale-scene.base.scale)*CGFloat(recessionFraction)
        let tilt = reduced ? 0 : scene.base.tilt+(scene.targetTilt-scene.base.tilt)*CGFloat(value.tilt)
        return Pose(alpha:alpha,x:x,scale:scale,tilt:tilt)
    }
    private func applyDirectPose(_ scene:Scene,fromProgress:Double,progress p:Double,incoming:Bool,smoothingDuration:TimeInterval) {
        guard let layer = scene.view.layer else { return }
        let value = pose(scene,at:p,incoming:incoming)
        let targetTransform = Self.layerTransform(x:value.x,scale:value.scale,tilt:value.tilt,size:scene.view.bounds.size)
        if smoothingDuration > 0 {
            let fromPose = pose(scene,at:fromProgress,incoming:incoming)
            let fromTransform = Self.layerTransform(x:fromPose.x,scale:fromPose.scale,tilt:fromPose.tilt,size:scene.view.bounds.size)
            layer.removeAnimation(forKey:Self.inputKey)
            layer.opacity = value.alpha
            layer.transform = targetTransform
            let opacityAnim = CABasicAnimation(keyPath:"opacity")
            opacityAnim.fromValue = fromPose.alpha; opacityAnim.toValue = value.alpha
            let transformAnim = CABasicAnimation(keyPath:"transform")
            transformAnim.fromValue = NSValue(caTransform3D:fromTransform)
            transformAnim.toValue = NSValue(caTransform3D:targetTransform)
            let group = CAAnimationGroup()
            group.animations = [opacityAnim,transformAnim]
            group.duration = smoothingDuration
            group.timingFunction = CAMediaTimingFunction(name:.linear)
            ShelfMotionRate.configure(group)
            layer.add(group,forKey:Self.inputKey)
        } else {
            layer.removeAnimation(forKey:Self.inputKey)
            layer.opacity = value.alpha
            layer.transform = targetTransform
        }
    }
    private func removeInputAnimations() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.view.layer?.removeAnimation(forKey:Self.inputKey)
        }
        CATransaction.commit()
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
        let alpha = ShelfBrowseMotion.chromeOpacity(progress:p,incoming:incoming)
        return incoming ? base+(1-base)*alpha : base*alpha
    }
    private func removeLayerAnimations() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.removeAnimation(forKey:Self.inputKey)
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
        let startTracker = PlaybackStart()
        playbackStart = startTracker
        let motion = ShelfPageMotion(position:travel,velocity:velocity,target:destinationTravel,
                                     bounds:0...ShelfBrowseMotion.span,omega:ShelfBrowseMotion.springOmega)
        let timeline = ShelfPageTimeline(motion:motion,maximumOffset:ShelfBrowseMotion.span)
        self.timeline = timeline
        playbackDuration = max(1.0/120,duration ?? timeline.duration)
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
        func track(_ key:String,_ samples:[Any]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath:key)
            animation.values = samples; animation.keyTimes = keyTimes; animation.calculationMode = .linear
            ShelfMotionRate.configure(animation)
            return animation
        }
        func add(_ tracks:[CAAnimation],to layer:CALayer,delegate:CAAnimationDelegate? = nil) {
            let group = CAAnimationGroup(); group.animations = tracks; group.duration = playbackDuration
            group.fillMode = .both; group.isRemovedOnCompletion = false
            group.delegate = delegate
            ShelfMotionRate.configure(group)
            layer.add(group,forKey:Self.animationKey)
        }
        func submit(_ scene:Scene,incoming:Bool,delegate:CAAnimationDelegate?) {
            let size = scene.view.bounds.size
            let values = progressSamples.map { pose(scene,at:$0,incoming:incoming) }
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.removeAnimation(forKey:Self.inputKey)
            scene.view.layer?.opacity = values.last!.alpha
            scene.view.layer?.transform = Self.layerTransform(x:values.last!.x,scale:values.last!.scale,tilt:values.last!.tilt,size:size)
            let transforms = values.map { NSValue(caTransform3D:Self.layerTransform(x:$0.x,scale:$0.scale,tilt:$0.tilt,size:size)) }
            add([track("opacity",values.map { Double($0.alpha) }),track("transform",transforms)],to:scene.view.layer!,delegate:delegate)
        }
        var delegateAssigned = false
        if let incoming {
            submit(incoming,incoming:true,delegate:startTracker)
            delegateAssigned = true
        }
        for source in sources {
            submit(source,incoming:false,delegate:delegateAssigned ? nil : startTracker)
            delegateAssigned = true
        }
        if let chrome {
            canvas.modePicker.animateSelection(from:chrome.sourceMode,to:chrome.targetMode,fromPosition:pillOrigin,progressSamples:progressSamples,
                                               keyTimes:keyTimes,duration:playbackDuration,finalMode:finalMode)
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
        started = CACurrentMediaTime()
        CATransaction.commit()
    }
    private func stopPlayback() { epoch &+= 1; timeline = nil; playbackStart = nil }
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
        sources.removeAll(); incoming = nil; travel = 0; lastDirectDirection = 0; directTween = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in allScenes {
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            scene.view.layer?.removeAnimation(forKey:Self.inputKey)
            scene.view.layer?.opacity = 1
            scene.view.layer?.transform = CATransform3DIdentity
            if scene.scroll !== canvas.scroll {
                for tile in scene.surface.preparedTiles { tile.cancelTransientPress() }
                if let retired, scene.scroll === retired.scroll {
                    canvas.parkBrowseScene(retired)
                } else {
                    scene.surface.unfreezePresentation()
                    scene.surface.setAccessibilityHidden(true)
                    scene.view.removeFromSuperview()
                }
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
