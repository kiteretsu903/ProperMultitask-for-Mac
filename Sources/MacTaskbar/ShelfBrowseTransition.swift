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
        var frozenPose: Pose?
        init(view:NSView,surface:ShelfContentSurface,scroll:ShelfScrollView? = nil,pose:Pose = .identity) {
            self.view = view; self.surface = surface; self.scroll = scroll
            base = pose; blur = surface.foregroundDefocus
            view.wantsLayer = true
        }
    }
    private weak var canvas: ShelfCanvas?
    private var sources: [Scene] = []
    private var incoming: Scene?
    private var previewCanvas: ShelfCanvas?
    private var commitPreview: ((ShelfCanvas) -> Void)?
    private var previewFinished: (() -> Void)?
    private var modes: (source:ShelfBrowseMode,target:ShelfBrowseMode)?
    private var timeline: ShelfPageTimeline?
    private var started: TimeInterval = 0
    private var playbackDuration: TimeInterval = 0
    private var epoch: UInt64 = 0
    private var direction: CGFloat = -1
    private var distance: CGFloat = 0
    private var reduced = false
    private(set) var previewing = false
    private(set) var progress = 0.0
    var active: Bool { incoming != nil || !sources.isEmpty }
    var retiring: [NSView] { sources.map(\.view) }
    var canTakeOver: Bool { !previewing && previewCanvas != nil && active }
    var targetIsCurrent: Bool { incoming?.scroll === canvas?.scroll }
    init(canvas:ShelfCanvas) { self.canvas = canvas }

    func perform(to mode:ShelfBrowseMode,reduced:Bool,update:() -> Void) {
        guard let canvas else { update(); return }
        if previewing { cancel() }
        let oldSurface = canvas.content
        let viewport = canvas.scroll.frame, document = canvas.scroll.contentView.bounds
        let pose = shown(canvas.scroll)
        oldSurface.setForegroundDefocus(oldSurface.foregroundDefocus)
        oldSurface.freezePresentation()
        if let incoming, incoming.view !== canvas.scroll { sources.append(incoming) }
        sources.removeAll { $0.view === canvas.scroll }
        incoming = nil
        finishPair()
        freezeSources()
        stopPlayback()
        for source in sources {
            canvas.scroll.superview!.addSubview(source.view,positioned:.below,relativeTo:canvas.scroll)
        }
        direction = modeDirection(from:canvas.browseMode,to:mode)
        self.reduced = reduced
        distance = canvas.pageLayout.geometry.width*ShelfBrowseMotion.span
        progress = 0
        update()
        guard canvas.window != nil else { cancel(); return }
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
        display(progress:0)
        animate(to:1,velocity:0,duration:reduced ? 0.10 : Self.duration)
    }

    func beginPreview(target:ShelfCanvas,reduced:Bool,finished:@escaping () -> Void = {},commit:@escaping (ShelfCanvas) -> Void) {
        precondition(!active)
        guard let canvas else { return }
        self.reduced = reduced; direction = modeDirection(from:canvas.browseMode,to:target.browseMode)
        distance = canvas.pageLayout.geometry.width*ShelfBrowseMotion.span
        modes = (canvas.browseMode,target.browseMode)
        previewing = true; progress = 0; previewCanvas = target; commitPreview = commit; previewFinished = finished
        sources = [Scene(view:canvas.scroll,surface:canvas.content,scroll:canvas.scroll)]
        target.content.setAccessibilityHidden(true)
        target.scroll.layer?.opacity = 0
        canvas.scroll.superview!.addSubview(target.scroll,positioned:.above,relativeTo:canvas.scroll)
        incoming = Scene(view:target.scroll,surface:target.content,scroll:target.scroll)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        display(progress:0)
        target.scroll.layer?.opacity = 1
        CATransaction.commit()
        setBodyAccessibility(hidden:true)
    }
    func display(progress:Double) {
        guard let incoming else { return }
        self.progress = min(1,max(0,progress))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for scene in sources { hold(scene,incoming:false) }
        hold(incoming,incoming:true)
        CATransaction.commit()
    }
    func takeOver() -> (source:ShelfBrowseMode,target:ShelfBrowseMode,progress:Double)? {
        guard canTakeOver, let modes else { return nil }
        let motion = currentMotion
        stopPlayback()
        previewing = true
        display(progress:motion.position)
        return (modes.source,modes.target,progress)
    }
    func finishPreview(committing:Bool,velocity:Double = 0) {
        guard previewing, let target = previewCanvas else { return }
        previewing = false
        let change = committing != targetIsCurrent
        // Submit first. State application can lay out native views, but cannot
        // reset these presentation tracks or the already-prepared blur track.
        animate(to:committing ? 1 : 0,velocity:velocity,duration:reduced ? 0.10 : nil)
        if change { commitPreview?(target) }
        setBodyAccessibility(hidden:true)
    }
    private var currentMotion: ShelfPageMotion {
        guard let timeline else { return ShelfPageMotion(position:progress,target:progress) }
        let ratio = timeline.duration/playbackDuration
        var result = timeline.motion(at:(CACurrentMediaTime()-started)*ratio)
        result.velocity *= ratio
        if !reduced, let layer = incoming?.view.layer?.presentation(), distance > 0 {
            result.position = min(1,max(0,1+Double(layer.transform.m41/(direction*distance))))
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
            scene.base = scene.frozenPose ?? shown(scene.view); scene.blur = scene.surface.foregroundDefocus
            scene.surface.setForegroundDefocus(scene.blur)
            setPose(scene.base,on:scene)
        }
    }
    private func pose(_ scene:Scene,at p:Double,incoming:Bool) -> (pose:Pose,blur:CGFloat) {
        let value = ShelfBrowseMotion.pose(progress:p,incoming:incoming,reduced:reduced)
        if incoming { return (Pose(alpha:Float(value.opacity),x:direction*distance*value.x),CGFloat(value.blur)) }
        let blur = reduced ? 0 : scene.blur+(6-scene.blur)*CGFloat(value.blur/6)
        return (Pose(alpha:scene.base.alpha*Float(value.opacity),x:scene.base.x+direction*distance*value.x),blur)
    }
    private func tracks(from:Pose,to:Pose) -> [CAAnimation] {
        func track(_ key:String,_ old:Any,_ new:Any) -> CABasicAnimation {
            let value = CABasicAnimation(keyPath:key); value.fromValue = old; value.toValue = new; return value
        }
        return [track("opacity",from.alpha,to.alpha),track("transform.translation.x",from.x,to.x)]
    }
    private func setPose(_ pose:Pose,on scene:Scene) {
        guard scene.frozenPose != pose else { return }
        scene.frozenPose = pose
        let group = CAAnimationGroup(); group.animations = tracks(from:pose,to:pose)
        group.duration = 1; group.speed = 0; group.timeOffset = 0
        group.fillMode = .both; group.isRemovedOnCompletion = false
        scene.view.layer?.add(group,forKey:Self.animationKey)
    }
    private func hold(_ scene:Scene,incoming:Bool) {
        let value = pose(scene,at:progress,incoming:incoming)
        setPose(value.pose,on:scene)
        scene.surface.foregroundLayer.removeAnimation(forKey:Self.animationKey)
        scene.surface.setForegroundDefocus(value.blur)
    }
    private func animate(to destination:Double,velocity:Double,duration:Double? = nil) {
        stopPlayback()
        let timeline = ShelfPageTimeline(motion:ShelfPageMotion(position:progress,velocity:velocity,target:destination,bounds:0...1),maximumOffset:1)
        self.timeline = timeline; playbackDuration = duration ?? timeline.duration
        started = CACurrentMediaTime()
        let generation = epoch
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.epoch == generation else { return }
                self.cancel()
            }
        }
        func submit(_ scene:Scene,incoming:Bool) {
            let values = timeline.states.map { pose(scene,at:$0.position,incoming:incoming) }
            let keyTimes = values.indices.map { NSNumber(value:Double($0)/Double(values.count-1)) }
            func track(_ key:String,_ samples:[Double]) -> CAKeyframeAnimation {
                let track = CAKeyframeAnimation(keyPath:key)
                track.values = samples; track.keyTimes = keyTimes; track.calculationMode = .linear
                return track
            }
            func add(_ tracks:[CAAnimation],to layer:CALayer) {
                let group = CAAnimationGroup(); group.animations = tracks; group.duration = playbackDuration
                group.beginTime = layer.convertTime(started,from:nil)
                group.fillMode = .both; group.isRemovedOnCompletion = false
                ShelfMotionRate.configure(group)
                layer.add(group,forKey:Self.animationKey)
            }
            scene.frozenPose = nil
            add([track("opacity",values.map { Double($0.pose.alpha) }),track("transform.translation.x",values.map { Double($0.pose.x) })],to:scene.view.layer!)
            if !reduced {
                scene.surface.setForegroundDefocus(values.map(\.blur).max()!)
                add([track(ShelfContentSurface.defocusPath,values.map { Double($0.blur) })],to:scene.surface.foregroundLayer)
            }
        }
        for source in sources { submit(source,incoming:false) }
        if let incoming { submit(incoming,incoming:true) }
        setBodyAccessibility(hidden:true)
        CATransaction.commit()
    }
    private func stopPlayback() { epoch &+= 1; timeline = nil }
    private func finishPair() {
        previewCanvas = nil; commitPreview = nil; modes = nil
        let finished = previewFinished; previewFinished = nil; finished?()
    }
    private func setBodyAccessibility(hidden:Bool) {
        canvas?.content.setAccessibilityHidden(hidden)
        canvas?.pageIndicators.setAccessibilityHidden(hidden)
        canvas?.letterIndex.setAccessibilityHidden(hidden)
    }
    func cancel() {
        stopPlayback()
        previewing = false
        finishPair()
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.surface.restoreForegroundFocus()
            scene.view.layer?.removeAnimation(forKey:Self.animationKey)
            if scene.scroll !== canvas?.scroll { scene.view.removeFromSuperview() }
        }
        sources.removeAll(); incoming = nil; progress = 0
        setBodyAccessibility(hidden:false)
    }
}

private final class ShelfBrowsePlane: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}
