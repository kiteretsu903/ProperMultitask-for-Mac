import AppKit
import TaskbarCore

/// A single content transition driver for discrete mode choices and interactive
/// edge previews. Public carriers own CA motion; SwiftUI defocuses foreground
/// only, while each scene keeps its live optical hosts.
@MainActor final class ShelfBrowseTransition {
    static let animationKey = "shelf-browse-transition"
    static let duration: TimeInterval = 0.24
    private struct Pose: Equatable {
        var alpha: Float
        var x: CGFloat
        var y: CGFloat
        var scale: CGFloat
        static let identity = Pose(alpha:1,x:0,y:0,scale:1)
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
    private var completion: DispatchWorkItem?
    private var direction: CGFloat = -1
    private var reduced = false
    private(set) var previewing = false
    private(set) var progress = 0.0
    var active: Bool { incoming != nil || !sources.isEmpty }
    var retiring: [NSView] { sources.map(\.view) }
    init(canvas:ShelfCanvas) { self.canvas = canvas }

    func perform(to mode:ShelfBrowseMode,reduced:Bool,update:() -> Void) {
        guard let canvas else { update(); return }
        if previewing { cancel() }
        completion?.cancel(); completion = nil
        let oldSurface = canvas.content
        let viewport = canvas.scroll.frame, document = canvas.scroll.contentView.bounds
        let pose = shown(canvas.scroll)
        oldSurface.setForegroundDefocus(oldSurface.foregroundDefocus)
        oldSurface.freezePresentation()
        // The current scroll view receives the new document. Retain its old
        // document in an owned clip without flattening the optical plane.
        if let incoming, incoming.view !== canvas.scroll {
            // A cancelled preview can still be finishing when a header choice
            // interrupts it. Its target remains a rendered outgoing scene.
            sources.append(incoming)
        }
        sources.removeAll { $0.view === canvas.scroll }
        incoming = nil; previewCanvas = nil; commitPreview = nil
        freezeSources()
        for source in sources {
            canvas.scroll.superview!.addSubview(source.view,positioned:.below,relativeTo:canvas.scroll)
        }
        self.direction = modeDirection(from:canvas.browseMode,to:mode)
        self.reduced = reduced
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
        boundSources()
        setPose(.init(alpha:reduced ? 0.5 : 0,x:reduced ? 0 : -direction*18,y:0,scale:reduced ? 1 : 0.975),on:incoming!)
        incoming!.surface.setForegroundDefocus(reduced ? 0 : 5)
        animate(to:1,duration:reduced ? 0.10 : Self.duration)
    }

    func beginPreview(target:ShelfCanvas,reduced:Bool,commit:@escaping (ShelfCanvas) -> Void) {
        precondition(!active)
        guard let canvas else { return }
        self.reduced = reduced; direction = modeDirection(from:canvas.browseMode,to:target.browseMode)
        previewing = true; progress = 0; previewCanvas = target; commitPreview = commit
        // The source stays in its window and parent: no first-responder handoff
        // occurs during a preview. Only the unfocused target is attached.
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
        guard incoming != nil else { return }
        self.progress = min(1,max(0,progress))
        for source in sources {
            setPose(outgoingPose(source,at:self.progress),on:source)
            source.surface.setForegroundDefocus(reduced ? 0 : source.blur+(5-source.blur)*self.progress)
        }
        setPose(incomingPose(at:self.progress),on:incoming!)
        incoming!.surface.setForegroundDefocus(reduced ? 0 : 5*(1-self.progress))
    }
    func finishPreview(committing:Bool) {
        guard previewing, let target = previewCanvas else { return }
        previewing = false
        let commit = commitPreview; commitPreview = nil
        if committing { commit?(target) }
        // State application may reset a native view's model transform. The
        // frozen public CA pose remains authoritative until this short finish.
        animate(to:committing ? 1 : 0,duration:reduced ? 0.10 : 0.18)
    }

    private func modeDirection(from:ShelfBrowseMode,to:ShelfBrowseMode) -> CGFloat {
        ShelfBrowseMode.allCases.firstIndex(of:to)! > ShelfBrowseMode.allCases.firstIndex(of:from)! ? -1 : 1
    }
    private func shown(_ view:NSView) -> Pose {
        let layer = view.layer?.presentation() ?? view.layer
        return Pose(alpha:layer?.opacity ?? 1,x:layer?.transform.m41 ?? 0,y:layer?.transform.m42 ?? 0,scale:layer?.transform.m11 ?? 1)
    }
    private func freezeSources() {
        for scene in sources {
            scene.base = scene.frozenPose ?? shown(scene.view); scene.blur = scene.surface.foregroundDefocus
            scene.surface.setForegroundDefocus(scene.blur)
            setPose(scene.base,on:scene)
        }
    }
    private func boundSources() {
        while sources.count > 3 {
            let index = sources.indices.min { sources[$0].base.alpha < sources[$1].base.alpha }!
            sources.remove(at:index).view.removeFromSuperview()
        }
    }
    private func outgoingPose(_ scene:Scene,at progress:Double) -> Pose {
        Pose(alpha:scene.base.alpha*Float(1-progress),
             x:scene.base.x+(reduced ? 0 : direction*18*progress),y:scene.base.y,
             scale:scene.base.scale*(reduced ? 1 : 1-0.025*progress))
    }
    private func incomingPose(at progress:Double) -> Pose {
        Pose(alpha:Float(progress),x:reduced ? 0 : -direction*18*(1-progress),y:0,scale:reduced ? 1 : 0.975+0.025*progress)
    }
    private func tracks(from:Pose,to:Pose) -> [CAAnimation] {
        func track(_ key:String,_ old:Any,_ new:Any) -> CABasicAnimation {
            let value = CABasicAnimation(keyPath:key); value.fromValue = old; value.toValue = new; return value
        }
        return [track("opacity",from.alpha,to.alpha),track("transform.translation.x",from.x,to.x),
                track("transform.translation.y",from.y,to.y),track("transform.scale",from.scale,to.scale)]
    }
    private func setPose(_ pose:Pose,on scene:Scene) {
        guard scene.frozenPose != pose else { return }
        scene.frozenPose = pose
        let group = CAAnimationGroup(); group.animations = tracks(from:pose,to:pose)
        group.duration = 1; group.speed = 0; group.timeOffset = 0
        group.fillMode = .both; group.isRemovedOnCompletion = false
        scene.view.layer?.add(group,forKey:Self.animationKey)
    }
    private func animate(_ scene:Scene,to pose:Pose,duration:Double) {
        let from = scene.frozenPose ?? shown(scene.view); scene.frozenPose = nil
        let group = CAAnimationGroup(); group.animations = tracks(from:from,to:pose)
        group.duration = duration; group.fillMode = .both; group.isRemovedOnCompletion = false
        group.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        scene.view.layer?.add(group,forKey:Self.animationKey)
    }
    private func animate(to progress:Double,duration:Double) {
        completion?.cancel(); completion = nil
        for source in sources {
            animate(source,to:outgoingPose(source,at:progress),duration:duration)
            source.surface.setForegroundDefocus(reduced ? 0 : source.blur+(5-source.blur)*progress,duration:duration)
        }
        if let incoming {
            animate(incoming,to:incomingPose(at:progress),duration:duration)
            incoming.surface.setForegroundDefocus(reduced ? 0 : 5*(1-progress),duration:duration)
        }
        setBodyAccessibility(hidden:true)
        let end = DispatchWorkItem { [weak self] in self?.cancel() }
        completion = end; DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:end)
    }
    private func setBodyAccessibility(hidden:Bool) {
        canvas?.content.setAccessibilityHidden(hidden)
        canvas?.pageIndicators.setAccessibilityHidden(hidden)
        canvas?.letterIndex.setAccessibilityHidden(hidden)
    }
    func cancel() {
        completion?.cancel(); completion = nil
        previewing = false; previewCanvas = nil; commitPreview = nil
        for scene in sources+(incoming.map { [$0] } ?? []) {
            scene.surface.setForegroundDefocus(0)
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
