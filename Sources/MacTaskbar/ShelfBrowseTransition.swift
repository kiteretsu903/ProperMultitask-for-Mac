import AppKit
import TaskbarCore

/// The live scenes share one prepared CA trajectory for translation, scale,
/// 3D perspective tilt, and opacity. SwiftUI content and optical hosts retain their identity.
@MainActor final class ShelfBrowseTransition {
    static let animationKey = "shelf-browse-transition"
    static let handoffAnimationKey = "shelf-browse-handoff"
    private static let handoffDuration: TimeInterval = 0.18
    private static let handoffSamples = 24
    private struct Pose: Equatable {
        var alpha: Float
        var x: CGFloat
        var scale: CGFloat
        var tilt: CGFloat
        static let identity = Pose(alpha:1,x:0,scale:1,tilt:0)
        var isNearIdentity: Bool {
            abs(x) <= 0.5 && abs(scale-1) <= 0.001 && abs(tilt) <= 0.001 && abs(alpha-1) <= 0.005
        }
    }
    @MainActor private final class Scene {
        let stage: ShelfBrowseStage
        let surface: ShelfContentSurface
        let scroll: ShelfScrollView?
        let pivot: CGPoint
        var base: Pose
        var startX: CGFloat
        var targetX: CGFloat
        var targetTilt: CGFloat
        var returnBlendOrigin: Double?
        var fadesOut: Bool
        var reused: Bool
        var quickFade: Bool
        var retired: ShelfBrowseScene?
        var retiredFinished: ((ShelfBrowseScene?) -> Void)?
        init(stage:ShelfBrowseStage,surface:ShelfContentSurface,scroll:ShelfScrollView? = nil,pivot:CGPoint,
             pose:Pose = .identity,startX:CGFloat = 0,targetX:CGFloat = 0,targetTilt:CGFloat = 0,
             fadesOut:Bool = false,reused:Bool = false,quickFade:Bool = false,
             retired:ShelfBrowseScene? = nil,retiredFinished:((ShelfBrowseScene?) -> Void)? = nil) {
            self.stage = stage; self.surface = surface; self.scroll = scroll; self.pivot = pivot
            base = pose; self.startX = startX; self.targetX = targetX; self.targetTilt = targetTilt
            self.fadesOut = fadesOut; self.reused = reused; self.quickFade = quickFade
            self.retired = retired; self.retiredFinished = retiredFinished
            stage.wantsLayer = true
        }
    }
    private struct HandoffLive {
        let id: UInt64
        let stage: ShelfBrowseStage
        let startPose: Pose
        let pivot: CGPoint
    }
    private struct HandoffExit {
        let id: UInt64
        let stage: ShelfBrowseStage
        let surface: ShelfContentSurface
        let scroll: ShelfScrollView?
        let pivot: CGPoint
        let startPose: Pose
        let retired: ShelfBrowseScene?
        let finished: ((ShelfBrowseScene?) -> Void)?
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
    private var handoffEpoch: UInt64 = 0
    private var handoffLive: HandoffLive?
    private var handoffExits: [HandoffExit] = []
    var onHandoffComplete: (() -> Void)?
    private var visualSign: CGFloat = -1
    private var pageWidth: CGFloat = 0
    private var distance: CGFloat = 0
    private var reduced = false
    private(set) var previewing = false
    private(set) var travel = 0.0
    var progress: Double { travel/ShelfBrowseMotion.span }
    var active: Bool { incoming != nil || !sources.isEmpty || !pendingChromeViews.isEmpty }
    var hasHandoff: Bool { handoffLive != nil || !handoffExits.isEmpty }
    var liveStageAnimating: Bool { handoffLive != nil }
    var nearRest: Bool {
        if !active, let live = handoffLive {
            return abs(shownStage(live.stage,pivot:live.pivot,fallback:live.startPose).x) <= 6
        }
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

    private static func lerpPose(_ a: Pose, _ b: Pose, _ t: Double) -> Pose {
        let f = CGFloat(t), ff = Float(t)
        return Pose(alpha:a.alpha+(b.alpha-a.alpha)*ff,
                    x:a.x+(b.x-a.x)*f,
                    scale:a.scale+(b.scale-a.scale)*f,
                    tilt:a.tilt+(b.tilt-a.tilt)*f)
    }

    private static func layerTransform(x: CGFloat, scale: CGFloat, tilt: CGFloat, center: CGPoint) -> CATransform3D {
        let hasScale = abs(scale-1) > 1e-6
        let hasTilt = abs(tilt) > 1e-6
        guard hasScale || hasTilt else { return CATransform3DMakeTranslation(x,0,0) }
        let toCenter = CATransform3DMakeTranslation(-center.x,-center.y,0)
        var core = hasScale ? CATransform3DMakeScale(scale,scale,1) : CATransform3DIdentity
        if hasTilt {
            var perspective = CATransform3DIdentity
            perspective.m34 = -1/CGFloat(ShelfBrowseMotion.perspectiveDistance)
            let rotated = CATransform3DRotate(perspective,tilt,0,1,0)
            core = CATransform3DConcat(core,rotated)
        }
        let back = CATransform3DMakeTranslation(center.x+x,center.y,0)
        return CATransform3DConcat(CATransform3DConcat(toCenter,core),back)
    }

    private static func extractTransform(_ transform: CATransform3D, center: CGPoint) -> (x: CGFloat, scale: CGFloat, tilt: CGFloat) {
        let scale = max(0.001,transform.m22)
        let sinTilt = max(-1,min(1,-transform.m13/scale))
        let tilt = asin(sinTilt)
        let w = center.x*transform.m14+center.y*transform.m24+transform.m44
        let projectedCenterX = (center.x*transform.m11+center.y*transform.m21+transform.m41)/max(0.001,w)
        return (projectedCenterX-center.x,scale,tilt)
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
        let oldStage = canvas.browseStage
        let oldScroll = canvas.scroll
        let oldSurface = canvas.content
        let viewport = canvas.scroll.frame, document = canvas.scroll.contentView.bounds
        let oldPivot = CGPoint(x:viewport.midX,y:viewport.midY)
        let oldPose: Pose
        if let incoming, incoming.stage === oldStage {
            oldPose = shownScene(incoming,incoming:true)
        } else if let source = sources.first(where:{ $0.stage === oldStage }) {
            oldPose = shownScene(source,incoming:false)
        } else if let handoffPose = consumeHandoffLive(for:oldStage,pivot:oldPivot) {
            oldPose = handoffPose
        } else {
            oldPose = shownStage(oldStage,pivot:oldPivot)
        }
        var initialChromeOpacity: [ObjectIdentifier:Float] = [:]
        for view in [canvas.densityPicker,canvas.categoryManagerButton,canvas.letterIndex] as [NSView] {
            initialChromeOpacity[ObjectIdentifier(view)] = displayedOpacity(view)
        }
        for tile in oldSurface.preparedTiles { tile.cancelTransientPress() }
        oldSurface.freezePresentation()
        freezeSources()
        if let incoming, incoming.stage !== oldStage {
            incoming.base = shownScene(incoming,incoming:true)
            sources.append(incoming)
        }
        sources.removeAll { $0.stage === oldStage }
        incoming = nil
        let previousFinished = previewFinished; previewFinished = nil
        let previousScene = previewScene ?? retiredScene
        previewScene = nil; retiredScene = nil; commitPreview = nil; modes = nil
        previousFinished?(previousScene.flatMap { $0.stage.superview !== canvas.rootBackdrop ? $0 : nil })
        stopPlayback()
        for source in sources {
            canvas.rootBackdrop.addSubview(source.stage,positioned:.below,relativeTo:canvas.browseStage)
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
        let newStage = canvas.browseStage
        let newPivot = CGPoint(x:canvas.scroll.frame.midX,y:canvas.scroll.frame.midY)
        let reusedPose = sources.first(where:{ $0.stage === newStage })?.base
            ?? reclaimHandoffExit(for:newStage)
        sources.removeAll { $0.stage === newStage }
        pageWidth = max(canvas.pageLayout.geometry.width,canvas.bounds.width)
        distance = pageWidth+CGFloat(ShelfBrowseMotion.gap)
        for source in sources {
            let exitSign: CGFloat = source.base.x == 0 ? visualSign : (source.base.x < 0 ? -1 : 1)
            source.targetX = exitSign*distance
            source.targetTilt = exitSign*CGFloat(ShelfBrowseMotion.maxTiltRadians)
            source.fadesOut = true
            source.quickFade = reusedPose == nil && source.base.x*visualSign < 0
            canvas.rootBackdrop.addSubview(source.stage,positioned:.below,relativeTo:newStage)
        }
        let keepsScroll = oldScroll !== canvas.scroll && !oldScroll.isHidden && oldStage !== newStage
        let exitTilt = visualSign*CGFloat(ShelfBrowseMotion.maxTiltRadians)
        if keepsScroll {
            oldStage.frame = canvas.rootBackdrop.bounds
            canvas.rootBackdrop.addSubview(oldStage,positioned:.below,relativeTo:newStage)
            sources.append(Scene(stage:oldStage,surface:oldSurface,scroll:oldScroll,pivot:oldPivot,pose:oldPose,targetX:visualSign*distance,targetTilt:exitTilt,fadesOut:oldPose != .identity))
        } else if oldSurface !== canvas.content {
            let clip = ShelfBrowsePlane(frame:viewport)
            clip.wantsLayer = true; clip.clipsToBounds = true
            clip.setAccessibilityHidden(true); clip.addSubview(oldSurface)
            oldSurface.frame.origin = NSPoint(x:-document.minX,y:-document.minY)
            let clipStage = ShelfBrowseStage(frame:canvas.rootBackdrop.bounds)
            clipStage.interactive = false; clipStage.wantsLayer = true; clipStage.clipsToBounds = false
            clipStage.setAccessibilityElement(false); clipStage.setAccessibilityHidden(true)
            clipStage.addSubview(clip)
            canvas.rootBackdrop.addSubview(clipStage,positioned:.below,relativeTo:newStage)
            sources.append(Scene(stage:clipStage,surface:oldSurface,pivot:oldPivot,pose:oldPose,targetX:visualSign*distance,targetTilt:exitTilt,fadesOut:oldPose != .identity))
        }
        prepareIncomingForWindow(canvas.scroll,surface:canvas.content)
        previewFinished = finished
        if let retired, keepsScroll, sources.count == 1 {
            // A grid interrupted between pages would snap to its bookmark on reversal.
            if reusedPose == nil, retired.alignedWithPage, canReverse(to:retired), let commitTakeover {
                previewScene = retired; commitPreview = commitTakeover
            } else { retiredScene = retired }
        }
        incoming = Scene(stage:newStage,surface:canvas.content,scroll:canvas.scroll,pivot:newPivot,
                         pose:reusedPose ?? .identity,startX:-visualSign*distance,reused:reusedPose != nil)
        while sources.count > 3 {
            let index = sources.indices.min { sources[$0].base.alpha < sources[$1].base.alpha }!
            sources.remove(at:index).stage.removeFromSuperview()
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
        precondition(!previewing)
        canvas.suspendPointerLight()
        let liveStage = canvas.browseStage
        let livePivot = CGPoint(x:canvas.scroll.frame.midX,y:canvas.scroll.frame.midY)
        let wasActive = active
        let pillStart = wasActive ? canvas.modePicker.displayedPillPosition : nil
        var initialChromeOpacity: [ObjectIdentifier:Float]?
        if wasActive {
            var opacities: [ObjectIdentifier:Float] = [:]
            for view in [canvas.densityPicker,canvas.categoryManagerButton,canvas.letterIndex] as [NSView] {
                opacities[ObjectIdentifier(view)] = displayedOpacity(view)
            }
            initialChromeOpacity = opacities
        }
        let oldPose: Pose
        if wasActive {
            if let incoming, incoming.stage === liveStage {
                oldPose = shownScene(incoming,incoming:true)
            } else if let source = sources.first(where:{ $0.stage === liveStage }) {
                oldPose = shownScene(source,incoming:false)
            } else {
                oldPose = shownStage(liveStage,pivot:livePivot)
            }
        } else if let handoffPose = consumeHandoffLive(for:liveStage,pivot:livePivot) {
            oldPose = handoffPose
        } else {
            oldPose = .identity
        }
        _ = reclaimHandoffExit(for:target.stage)
        var immediateRetire: (ShelfBrowseScene?, ((ShelfBrowseScene?) -> Void)?)?
        var carriedSources: [Scene] = []
        if wasActive {
            var displaced: [(scene:Scene,pose:Pose,isIncoming:Bool)] = []
            for source in sources where source.stage !== liveStage && source.stage !== target.stage {
                displaced.append((source,shownScene(source,incoming:false),false))
            }
            if let incoming, incoming.stage !== liveStage && incoming.stage !== target.stage {
                displaced.append((incoming,shownScene(incoming,incoming:true),true))
            }
            let oldRetired = previewScene ?? retiredScene
            let oldFinished = previewFinished
            let oldVisualSign = visualSign
            let oldDistance = distance > 0 ? distance : (canvas.pageLayout.geometry.width+CGFloat(ShelfBrowseMotion.gap))
            stopPlayback()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            liveStage.layer?.removeAnimation(forKey:Self.animationKey)
            for item in displaced {
                item.scene.stage.layer?.removeAnimation(forKey:Self.animationKey)
            }
            target.stage.layer?.removeAnimation(forKey:Self.animationKey)
            CATransaction.commit()
            sources.removeAll(); incoming = nil
            previewScene = nil; retiredScene = nil; commitPreview = nil; previewFinished = nil; modes = nil
            var retiredOwned = false
            for item in displaced {
                let scene = item.scene
                let livePose = item.pose
                let ownsRetired = oldRetired != nil && scene.scroll === oldRetired?.scroll
                let exitSign: CGFloat = livePose.x != 0 ? (livePose.x < 0 ? -1 : 1) : (item.isIncoming ? -oldVisualSign : oldVisualSign)
                let visible = !reduced && canvas.window != nil && livePose.alpha > 0.01 && abs(livePose.x) < oldDistance-1
                if visible {
                    // Keep the displaced scene coordinated with gesture progress so holding a
                    // chained swipe never leaves an empty viewport behind the settling live stage.
                    if ownsRetired { retiredOwned = true }
                    scene.base = livePose
                    scene.targetX = exitSign*oldDistance
                    scene.targetTilt = exitSign*CGFloat(ShelfBrowseMotion.maxTiltRadians)
                    scene.returnBlendOrigin = nil
                    scene.fadesOut = true
                    scene.quickFade = false
                    if ownsRetired {
                        scene.retired = oldRetired
                        scene.retiredFinished = oldFinished
                    }
                    carriedSources.append(scene)
                } else {
                    cleanupRetiringStage(scene.stage,surface:scene.surface,scroll:scene.scroll,retired:ownsRetired ? oldRetired : nil)
                    if let extra = scene.retired { scene.retiredFinished?(extra) }
                }
            }
            if !retiredOwned, let oldFinished {
                let sceneToPass = oldRetired.flatMap { $0.stage !== target.stage && $0.stage.superview !== canvas.rootBackdrop ? $0 : nil }
                immediateRetire = (sceneToPass,oldFinished)
            }
        }
        let sourceMode = canvas.browseMode
        self.reduced = reduced
        visualSign = modeDirection(from:sourceMode,to:target.mode)
        pageWidth = canvas.pageLayout.geometry.width
        distance = pageWidth+CGFloat(ShelfBrowseMotion.gap)
        modes = (sourceMode,target.mode)
        pillOrigin = pillStart
        previewing = true; travel = 0; previewScene = target; commitPreview = commit; previewFinished = finished
        let extraStart = (!reduced && oldPose.x*visualSign < 0) ? oldPose.x : 0
        let incomingStartX = -visualSign*distance+extraStart
        let primarySource = Scene(stage:liveStage,surface:canvas.content,scroll:canvas.scroll,pivot:livePivot,
                                  pose:reduced ? .identity : oldPose,
                                  targetX:visualSign*distance,targetTilt:visualSign*CGFloat(ShelfBrowseMotion.maxTiltRadians))
        sources = carriedSources+[primarySource]
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for carried in carriedSources {
            canvas.rootBackdrop.addSubview(carried.stage,positioned:.below,relativeTo:liveStage)
        }
        target.stage.layer?.removeAnimation(forKey:Self.animationKey)
        target.stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
        target.stage.layer?.opacity = 0
        target.stage.frame = canvas.rootBackdrop.bounds
        canvas.rootBackdrop.addSubview(target.stage,positioned:.above,relativeTo:liveStage)
        prepareIncomingForWindow(target.scroll,surface:target.content)
        target.content.setAccessibilityHidden(true)
        let targetPivot = CGPoint(x:target.scroll.frame.midX,y:target.scroll.frame.midY)
        incoming = Scene(stage:target.stage,surface:target.content,scroll:target.scroll,pivot:targetPivot,startX:incomingStartX)
        removeLayerAnimations()
        prepareChrome(sourceMode:sourceMode,targetMode:target.mode,sourcePages:canvas.pages,sourcePage:canvas.targetPage,
                      targetPages:target.pages,targetPage:target.page,
                      sourceLetters:sourceMode == .list ? canvas.letterIndex.available : [],
                      targetLetters:target.availableLetters,
                      initialChromeOpacity:initialChromeOpacity)
        display(travel:0)
        setBodyAccessibility(hidden:true)
        CATransaction.commit()
        if let immediateRetire { immediateRetire.1?(immediateRetire.0) }
    }
    func display(travel:Double) {
        guard let incoming else { return }
        self.travel = min(ShelfBrowseMotion.span,max(0,travel))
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
        let currentP = currentTravel/ShelfBrowseMotion.span
        for source in sources {
            if let origin = source.returnBlendOrigin {
                let blend = min(1,max(0,currentP/max(1e-4,origin)))
                source.base = Self.lerpPose(.identity,source.base,blend)
                source.returnBlendOrigin = nil
            }
        }
        stopPlayback()
        removeLayerAnimations()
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
        if !committing {
            if change { commitPreview?(target) }
            // Any earlier displaced scenes carried into a chained preview exit offscreen
            // instead of reversing back into view when returning to the source section.
            let carried = sources.filter { $0.stage !== canvas.browseStage }
            if !carried.isEmpty {
                sources.removeAll { $0.stage !== canvas.browseStage }
                let displaced = carried.map { ($0,shownScene($0,incoming:false),false) }
                let oldDistance = distance > 0 ? distance : (canvas.pageLayout.geometry.width+CGFloat(ShelfBrowseMotion.gap))
                _ = handOffDisplaced(displaced,visualSign:visualSign,distance:oldDistance,
                                     retired:nil,finished:nil,reduced:reduced)
            }
            if travel <= 1e-4 && sources.contains(where:{ !$0.base.isNearIdentity }) {
                retireForHandoff()
                return
            }
            for source in sources where !source.base.isNearIdentity {
                source.returnBlendOrigin = max(1e-4,progress)
            }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            setBodyAccessibility(hidden:true)
            let cappedVelocity = min(ShelfBrowseMotion.maximumReleaseVelocity,max(-ShelfBrowseMotion.maximumReleaseVelocity,velocity))
            animate(to:destination,velocity:cappedVelocity,duration:reduced ? 0.10 : nil,finalMode:finalMode)
            CATransaction.commit()
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if change { commitPreview?(target) }
        setBodyAccessibility(hidden:true)
        let cappedVelocity = min(ShelfBrowseMotion.maximumReleaseVelocity,max(-ShelfBrowseMotion.maximumReleaseVelocity,velocity))
        animate(to:destination,velocity:cappedVelocity,duration:reduced ? 0.10 : nil,finalMode:finalMode)
        CATransaction.commit()
    }
    /// Retires active section-transition ownership immediately while smoothly
    /// gliding any residual stage pose to identity and finishing offscreen exits.
    func retireForHandoff() {
        guard active else { return }
        guard !reduced, canvas.window != nil else { cancel(); return }
        let liveStage = canvas.browseStage
        let livePivot = CGPoint(x:canvas.scroll.frame.midX,y:canvas.scroll.frame.midY)
        let livePose: Pose
        if let incoming, incoming.stage === liveStage {
            livePose = shownScene(incoming,incoming:true)
        } else if let source = sources.first(where:{ $0.stage === liveStage }) {
            livePose = shownScene(source,incoming:false)
        } else {
            livePose = shownStage(liveStage,pivot:livePivot)
        }
        var displaced: [(scene:Scene,pose:Pose,isIncoming:Bool)] = []
        for source in sources where source.stage !== liveStage {
            displaced.append((source,shownScene(source,incoming:false),false))
        }
        if let incoming, incoming.stage !== liveStage {
            displaced.append((incoming,shownScene(incoming,incoming:true),true))
        }
        let oldFinished = previewFinished; previewFinished = nil
        let oldRetired = previewScene ?? retiredScene
        previewScene = nil; retiredScene = nil; commitPreview = nil; modes = nil; pillOrigin = nil
        let oldChrome = chrome; chrome = nil
        let preZeroed = preZeroedChromeViews; preZeroedChromeViews.removeAll()
        pendingChromeViews.removeAll()
        let oldVisualSign = visualSign
        let oldDistance = distance > 0 ? distance : (canvas.pageLayout.geometry.width+CGFloat(ShelfBrowseMotion.gap))
        stopPlayback()
        previewing = false
        sources.removeAll(); incoming = nil; travel = 0
        var immediateRetire = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        liveStage.layer?.removeAnimation(forKey:Self.animationKey)
        for item in displaced {
            item.scene.stage.layer?.removeAnimation(forKey:Self.animationKey)
        }
        canvas.content.setAccessibilityHidden(false)
        clearChromeOverlays()
        canvas.refreshBrowseChromeVisibility()
        let cleanupViews = (oldChrome?.outgoingViews.map(\.view) ?? [])+(oldChrome?.incomingViews.map(\.view) ?? [])+preZeroed
        for view in cleanupViews {
            view.layer?.removeAnimation(forKey:Self.animationKey)
            view.layer?.removeAnimation(forKey:"opacity")
            view.layer?.opacity = Float(view.alphaValue)
        }
        startHandoffLive(stage:liveStage,from:livePose,pivot:livePivot)
        let retiredOwned = handOffDisplaced(displaced,visualSign:oldVisualSign,distance:oldDistance,
                                            retired:oldRetired,finished:oldFinished,reduced:false)
        immediateRetire = !retiredOwned
        CATransaction.commit()
        canvas.modePicker.finishInteractiveSelection()
        canvas.pageLayout.preparedPageRange = nil
        canvas.content.prepare()
        setBodyAccessibility(hidden:false)
        if immediateRetire { oldFinished?(oldRetired) }
    }
    private func startHandoffLive(stage:ShelfBrowseStage,from startPose:Pose,pivot:CGPoint) {
        if let existing = handoffLive {
            handoffLive = nil
            existing.stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
            if existing.stage !== stage {
                existing.stage.layer?.opacity = 1
                existing.stage.layer?.sublayerTransform = CATransform3DIdentity
            }
        }
        guard let layer = stage.layer else { return }
        guard !startPose.isNearIdentity else {
            layer.removeAnimation(forKey:Self.handoffAnimationKey)
            layer.opacity = 1
            layer.sublayerTransform = CATransform3DIdentity
            return
        }
        handoffEpoch &+= 1
        let id = handoffEpoch
        handoffLive = HandoffLive(id:id,stage:stage,startPose:startPose,pivot:pivot)
        let group = makeHandoffAnimation(from:startPose,to:.identity,pivot:pivot)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.handoffLive?.id == id else { return }
                self.handoffLive = nil
                CATransaction.begin(); CATransaction.setDisableActions(true)
                stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
                stage.layer?.opacity = 1
                stage.layer?.sublayerTransform = CATransform3DIdentity
                CATransaction.commit()
                self.onHandoffComplete?()
            }
        }
        layer.removeAnimation(forKey:Self.handoffAnimationKey)
        layer.opacity = 1
        layer.sublayerTransform = CATransform3DIdentity
        layer.add(group,forKey:Self.handoffAnimationKey)
        CATransaction.commit()
    }
    /// Starts independent exit animations for displaced scenes and returns
    /// whether one of them owns retiring/invoking `finished` for `retired`.
    private func handOffDisplaced(_ displaced:[(scene:Scene,pose:Pose,isIncoming:Bool)],
                                  visualSign:CGFloat,distance:CGFloat,
                                  retired:ShelfBrowseScene?,finished:((ShelfBrowseScene?) -> Void)?,
                                  reduced:Bool) -> Bool {
        var retiredOwned = false
        for item in displaced {
            let scene = item.scene
            let livePose = item.pose
            let sceneRetired = scene.retired ?? (retired != nil && scene.scroll === retired?.scroll ? retired : nil)
            let sceneFinished = scene.retired != nil ? scene.retiredFinished : (sceneRetired != nil ? finished : nil)
            let ownsRetired = retired != nil && scene.scroll === retired?.scroll
            if ownsRetired { retiredOwned = true }
            let exitSign: CGFloat = livePose.x != 0 ? (livePose.x < 0 ? -1 : 1) : (item.isIncoming ? -visualSign : visualSign)
            let visible = !reduced && canvas.window != nil && livePose.alpha > 0.01 && abs(livePose.x) < distance-1
            if visible, let layer = scene.stage.layer {
                handoffEpoch &+= 1
                let id = handoffEpoch
                let endPose = Pose(alpha:0,x:exitSign*distance,
                                   scale:min(livePose.scale,CGFloat(ShelfBrowseMotion.recessionScale)),
                                   tilt:exitSign*CGFloat(ShelfBrowseMotion.maxTiltRadians))
                let exit = HandoffExit(id:id,stage:scene.stage,surface:scene.surface,scroll:scene.scroll,
                                       pivot:scene.pivot,startPose:livePose,
                                       retired:sceneRetired,
                                       finished:sceneFinished)
                scene.retired = nil; scene.retiredFinished = nil
                handoffExits.append(exit)
                let group = makeHandoffAnimation(from:livePose,to:endPose,pivot:scene.pivot)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                CATransaction.setCompletionBlock { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let index = self.handoffExits.firstIndex(where:{ $0.id == id }) else { return }
                        let done = self.handoffExits.remove(at:index)
                        self.cleanupHandoffExit(done)
                    }
                }
                canvas.rootBackdrop.addSubview(scene.stage,positioned:.below,relativeTo:canvas.browseStage)
                layer.removeAnimation(forKey:Self.handoffAnimationKey)
                layer.opacity = 0
                layer.sublayerTransform = Self.layerTransform(x:endPose.x,scale:endPose.scale,tilt:endPose.tilt,center:scene.pivot)
                layer.add(group,forKey:Self.handoffAnimationKey)
                CATransaction.commit()
            } else {
                cleanupRetiringStage(scene.stage,surface:scene.surface,scroll:scene.scroll,retired:sceneRetired)
                let extraFinished = scene.retired != nil ? scene.retiredFinished : nil
                let extraRetired = scene.retired
                scene.retired = nil; scene.retiredFinished = nil
                extraFinished?(extraRetired)
                if ownsRetired { retiredOwned = false }
            }
        }
        return retiredOwned
    }
    private func makeHandoffAnimation(from start:Pose,to end:Pose,pivot:CGPoint) -> CAAnimationGroup {
        let count = Self.handoffSamples
        let keyTimes = (0...count).map { NSNumber(value:Double($0)/Double(count)) }
        var opacities: [Double] = []
        var transforms: [NSValue] = []
        opacities.reserveCapacity(count+1)
        transforms.reserveCapacity(count+1)
        for i in 0...count {
            let u = Double(i)/Double(count)
            let inv = 1-u
            let t = 1-inv*inv*inv
            let value = Self.lerpPose(start,end,t)
            opacities.append(Double(value.alpha))
            transforms.append(NSValue(caTransform3D:Self.layerTransform(x:value.x,scale:value.scale,tilt:value.tilt,center:pivot)))
        }
        let opAnim = CAKeyframeAnimation(keyPath:"opacity")
        opAnim.values = opacities; opAnim.keyTimes = keyTimes; opAnim.calculationMode = .linear
        ShelfMotionRate.configure(opAnim)
        let tAnim = CAKeyframeAnimation(keyPath:"sublayerTransform")
        tAnim.values = transforms; tAnim.keyTimes = keyTimes; tAnim.calculationMode = .linear
        ShelfMotionRate.configure(tAnim)
        let group = CAAnimationGroup()
        group.animations = [opAnim,tAnim]
        group.duration = Self.handoffDuration
        group.fillMode = .both
        group.isRemovedOnCompletion = false
        ShelfMotionRate.configure(group)
        return group
    }
    private func cleanupRetiringStage(_ stage:ShelfBrowseStage,surface:ShelfContentSurface,scroll:ShelfScrollView?,retired:ShelfBrowseScene?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stage.layer?.removeAnimation(forKey:Self.animationKey)
        stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
        stage.layer?.opacity = 1
        stage.layer?.sublayerTransform = CATransform3DIdentity
        if scroll !== canvas.scroll {
            for tile in surface.preparedTiles { tile.cancelTransientPress() }
            if let retired, scroll === retired.scroll {
                canvas.parkBrowseScene(retired)
            } else {
                surface.unfreezePresentation()
                surface.setAccessibilityHidden(true)
                stage.removeFromSuperview()
            }
        } else { surface.setAccessibilityHidden(false) }
        CATransaction.commit()
    }
    private func cleanupHandoffExit(_ exit:HandoffExit) {
        cleanupRetiringStage(exit.stage,surface:exit.surface,scroll:exit.scroll,retired:exit.retired)
        exit.finished?(exit.retired)
    }
    private func consumeHandoffLive(for stage:ShelfBrowseStage,pivot:CGPoint) -> Pose? {
        guard let live = handoffLive else { return nil }
        handoffLive = nil
        if live.stage === stage {
            let pose = shownStage(stage,pivot:pivot,fallback:live.startPose)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
            CATransaction.commit()
            return pose
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        live.stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
        live.stage.layer?.opacity = 1
        live.stage.layer?.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
        return nil
    }
    private func reclaimHandoffExit(for stage:ShelfBrowseStage) -> Pose? {
        guard let index = handoffExits.firstIndex(where:{ $0.stage === stage }) else { return nil }
        let exit = handoffExits.remove(at:index)
        let pose = shownStage(exit.stage,pivot:exit.pivot,fallback:exit.startPose)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        exit.stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
        CATransaction.commit()
        return pose
    }
    private func cancelHandoff() {
        let live = handoffLive; handoffLive = nil
        let exits = handoffExits; handoffExits.removeAll()
        if let live {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            live.stage.layer?.removeAnimation(forKey:Self.handoffAnimationKey)
            live.stage.layer?.opacity = 1
            live.stage.layer?.sublayerTransform = CATransform3DIdentity
            CATransaction.commit()
        }
        for exit in exits { cleanupHandoffExit(exit) }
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
        if !reduced, let incoming, !incoming.reused, let layer = incoming.stage.layer?.presentation(), abs(incoming.startX) > 0.5 {
            let extracted = Self.extractTransform(layer.sublayerTransform,center:incoming.pivot)
            let p = 1-Double(extracted.x)/Double(incoming.startX)
            result.position = min(ShelfBrowseMotion.span,max(0,ShelfBrowseMotion.span*p))
        }
        return result
    }
    private func modeDirection(from:ShelfBrowseMode,to:ShelfBrowseMode) -> CGFloat {
        ShelfBrowseMode.allCases.firstIndex(of:to)! > ShelfBrowseMode.allCases.firstIndex(of:from)! ? -1 : 1
    }
    private func shownStage(_ stage:ShelfBrowseStage,pivot:CGPoint,fallback:Pose? = nil) -> Pose {
        if let presentation = stage.layer?.presentation() {
            let extracted = Self.extractTransform(presentation.sublayerTransform,center:pivot)
            return Pose(alpha:presentation.opacity,x:extracted.x,scale:extracted.scale,tilt:extracted.tilt)
        }
        if let fallback { return fallback }
        let layer = stage.layer
        let extracted = Self.extractTransform(layer?.sublayerTransform ?? CATransform3DIdentity,center:pivot)
        return Pose(alpha:layer?.opacity ?? 1,x:extracted.x,scale:extracted.scale,tilt:extracted.tilt)
    }
    private func shownScene(_ scene:Scene,incoming isIncoming:Bool) -> Pose {
        if timeline != nil, !playbackCommitted || scene.stage.layer?.presentation() == nil {
            return pose(scene,at:currentMotion.position/ShelfBrowseMotion.span,incoming:isIncoming)
        }
        return shownStage(scene.stage,pivot:scene.pivot)
    }
    private func freezeSources() {
        for scene in sources {
            scene.base = shownScene(scene,incoming:false)
            scene.returnBlendOrigin = nil
            CATransaction.begin(); CATransaction.setDisableActions(true)
            scene.stage.layer?.removeAnimation(forKey:Self.animationKey)
            scene.stage.layer?.opacity = scene.base.alpha
            scene.stage.layer?.sublayerTransform = Self.layerTransform(x:scene.base.x,scale:scene.base.scale,tilt:scene.base.tilt,center:scene.pivot)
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
            return Pose(alpha:Float(value.opacity),x:reduced ? 0 : -scene.startX*CGFloat(value.x),scale:CGFloat(value.scale),tilt:tilt)
        }
        let base: Pose
        if let origin = scene.returnBlendOrigin {
            let blend = min(1,max(0,clamped/max(1e-4,origin)))
            base = Self.lerpPose(.identity,scene.base,blend)
        } else {
            base = scene.base
        }
        let alpha: Float
        if scene.quickFade {
            let t = min(1,max(0,clamped/0.22))
            alpha = base.alpha*Float(1-t*t*(3-2*t))
        } else if scene.fadesOut {
            alpha = base.alpha*Float(ShelfBrowseMotion.chromeOpacity(progress:clamped,incoming:false))
        } else {
            alpha = base.alpha*Float(value.opacity)
        }
        let x = reduced ? 0 : base.x+(scene.targetX-base.x)*CGFloat(value.x)
        let recessionFraction = (1-value.scale)/max(1e-6,1-ShelfBrowseMotion.recessionScale)
        let targetScale = min(base.scale,CGFloat(ShelfBrowseMotion.recessionScale))
        let scale = reduced ? 1 : base.scale+(targetScale-base.scale)*CGFloat(recessionFraction)
        let tilt = reduced ? 0 : base.tilt+(scene.targetTilt-base.tilt)*CGFloat(value.tilt)
        return Pose(alpha:alpha,x:x,scale:scale,tilt:tilt)
    }
    private func applyDirectPose(_ scene:Scene,progress p:Double,incoming:Bool) {
        guard let layer = scene.stage.layer else { return }
        let value = pose(scene,at:p,incoming:incoming)
        layer.opacity = value.alpha
        layer.sublayerTransform = Self.layerTransform(x:value.x,scale:value.scale,tilt:value.tilt,center:scene.pivot)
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
            scene.stage.layer?.removeAnimation(forKey:Self.animationKey)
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
            let values = progressSamples.map { pose(scene,at:$0,incoming:incoming) }
            scene.stage.layer?.removeAnimation(forKey:Self.animationKey)
            scene.stage.layer?.opacity = values.last!.alpha
            scene.stage.layer?.sublayerTransform = Self.layerTransform(x:values.last!.x,scale:values.last!.scale,tilt:values.last!.tilt,center:scene.pivot)
            let transforms = values.map { NSValue(caTransform3D:Self.layerTransform(x:$0.x,scale:$0.scale,tilt:$0.tilt,center:scene.pivot)) }
            add([track("opacity",values.map { Double($0.alpha) }),track("sublayerTransform",transforms)],to:scene.stage.layer!,delegate:delegate)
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
        sources.removeAll(); incoming = nil; travel = 0
        var extraFinished: [(ShelfBrowseScene?, ((ShelfBrowseScene?) -> Void)?)] = []
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in allScenes {
            let sceneRetired = scene.retired ?? (retired != nil && scene.scroll === retired?.scroll ? retired : nil)
            cleanupRetiringStage(scene.stage,surface:scene.surface,scroll:scene.scroll,retired:sceneRetired)
            if let extra = scene.retired {
                extraFinished.append((extra,scene.retiredFinished))
                scene.retired = nil; scene.retiredFinished = nil
            }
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
        cancelHandoff()
        canvas.modePicker.finishInteractiveSelection()
        canvas.pageLayout.preparedPageRange = nil
        canvas.content.prepare()
        setBodyAccessibility(hidden:false)
        for item in extraFinished { item.1?(item.0) }
        finished?(retired)
    }
}

private final class ShelfBrowsePlane: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}
