import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Geometry and a fitted acceleration/arrival response shared by compositor motion and intent.
enum ShelfReveal {
    // NSWindow rounds its origin and size separately to points. Align both
    // rectangles first so resizing the animation envelope cannot move its top.
    static let shadowInset: CGFloat = 32
    static func envelope(anchor: NSRect, destination: NSRect) -> NSRect {
        destination.union(anchor).union(frame(progress: 0, anchor: anchor, destination: destination))
            .insetBy(dx:-shadowInset,dy:-shadowInset).integral
    }

    static func frame(progress: Double, anchor: NSRect, destination: NSRect) -> NSRect {
        let p = min(1,max(0,progress))
        let seedScale = min(1,max(1,anchor.width)/max(1,destination.width))
        let scale = seedScale+(1-seedScale)*p
        let size = NSSize(width: destination.width*scale,height: destination.height*scale)
        let center = NSPoint(x: anchor.midX+(destination.midX-anchor.midX)*p,
                             y: anchor.midY+(destination.midY-anchor.midY)*p)
        return NSRect(x: center.x-size.width/2,y: center.y-size.height/2,width: size.width,height: size.height)
    }
    enum Style { case flatScale, softFocus }
    // Monotonic fitted response. No overshoot or terminal bounce;
    // sampled by Core Animation, never by a per-frame AppKit layout timer.
    static func ease(_ fraction: Double) -> Double {
        let t = min(1,max(0,fraction))
        // Visual fit to the reference's short acceleration and long arrival.
        // Invert the cubic's time axis; these are not Apple system constants.
        if t == 0 || t == 1 { return t }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let u = (low+high)/2, v = 1-u
            let x = 3*v*v*u*0.21+3*v*u*u*0.14+u*u*u
            if x < t { low = u } else { high = u }
        }
        let u = (low+high)/2
        return u*u*(3-2*u)
    }

}

/// Transform the rendered tree without resizing AppKit controls or their field editor.
@MainActor final class ShelfRevealHost: NSView {
    let canvas: ShelfCanvas
    let shadowInset: CGFloat
    let softShadow = CALayer()
    // A separate parent mask clips the cached plane without invalidating its
    // texture every frame. It is removed before native hit testing resumes.
    private let clipView = ShelfRevealClipView()
    // Keep native backdrop and cached artwork in one flat local stacking order.
    // Scale moves this common parent without changing native control geometry.
    private let motionView = ShelfRevealClipView()
    let outlineMask = CALayer()
    private var shadowRasterization: (enabled: Bool, scale: CGFloat)?
    var revealStyle: ShelfReveal.Style = .flatScale
    private var rasterizedSurface: (layer: CALayer, enabled: Bool, scale: CGFloat)?
    private var savedFocusFilters: [Any]?
    private var savedFocusUsesCI = false
    private var focusInstalled = false
    static let focusPath = "filters.shelfRevealFocus.inputRadius"
    var logicalSize: NSSize
    private var revealPlate: MaterialSurface?
    var keepsFlatSurface: Bool { revealPlate != nil }
    // Keep the very same live blur and cached shadow through the final frame.
    // Only release artwork rasterization so native controls can resume drawing.
    @discardableResult func settleFlatReveal() -> Bool {
        guard keepsFlatSurface, let motion = motionView.layer else { return false }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for layer in [motion,canvas.layer,revealPlate?.layer,softShadow,outlineMask].compactMap({ $0 }) {
            layer.removeAnimation(forKey:"shelf-reveal")
        }
        // Match AppKit hit testing to the final CA position without moving any
        // pixels or resizing the native window/backdrop sampling region.
        motionView.setFrameOrigin(motion.position)
        restoreFocusFilter()
        if let saved = rasterizedSurface {
            saved.layer.shouldRasterize = saved.enabled
            saved.layer.rasterizationScale = saved.scale
            rasterizedSurface = nil
        }
        // Glass has the same unclipped native glow during motion and at rest.
        // Normal keeps its contour mask.
        if canvas.usesLiquidGlass { clipView.layer?.mask = nil }
        CATransaction.commit()
        return true
    }
    private func refreshRetainedMaterial() {
        if canvas.usesLiquidGlass { canvas.layer?.shouldRasterize = false }
        guard keepsFlatSurface, let plate = revealPlate else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        savedCompositorMaterialHidden = canvas.material.isHidden
        savedBackground = canvas.layer?.backgroundColor
        plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
        plate.renderingMode = canvas.material.renderingMode
        plate.setShape(radius:canvas.usesLiquidGlass || revealStyle == .softFocus ? 18 : 0)
        clipView.layer?.mask = canvas.usesLiquidGlass || revealStyle == .softFocus ? nil : outlineMask
        plate.setBackdropVisible(!canvas.material.isHidden)
        plate.tintColor = canvas.material.isHidden
            ? (savedBackground.flatMap { NSColor(cgColor:$0) } ?? .windowBackgroundColor)
            : canvas.material.tintColor
        canvas.material.isHidden = true; canvas.layer?.backgroundColor = NSColor.clear.cgColor
        CATransaction.commit()
    }
    private var savedBorder: CGFloat = 0
    private var savedBackground: CGColor?
    private var savedMaterialOpacity: Float = 1
    private var savedCompositorMaterialHidden: Bool?
    var windowWarpActive = false
    var isRevealing: Bool { windowWarpActive || motionView.layer?.animation(forKey: "shelf-reveal") != nil || canvas.layer?.animation(forKey: "shelf-reveal") != nil }
    private(set) var departure: ShelfLaunchDeparture?
    private(set) var glassDeparture: ShelfGlassDepartureHandoff?
    private var gestureReducedMotion: Bool?
    var isTrackingGesture: Bool { gestureReducedMotion != nil }
    init(canvas: ShelfCanvas, shadowInset: CGFloat = 0) {
        self.shadowInset = shadowInset
        self.canvas = canvas; logicalSize = canvas.bounds.size
        super.init(frame: canvas.frame); wantsLayer = true
        clipsToBounds = false
        setBoundsOrigin(NSPoint(x:-shadowInset,y:-shadowInset))
        softShadow.anchorPoint = .zero; softShadow.zPosition = -1
        softShadow.shadowColor = NSColor(srgbRed:0,green:0,blue:0,alpha:1).cgColor
        softShadow.shadowRadius = 12; softShadow.shadowOffset = CGSize(width:0,height:3)
        softShadow.shadowOpacity = 0.22; softShadow.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { softShadow.preferredDynamicRange = .standard }
        layer?.addSublayer(softShadow)
        clipView.frame = NSRect(origin:.zero,size:logicalSize)
        clipView.wantsLayer = true; clipView.clipsToBounds = false
        clipView.autoresizingMask = []
        outlineMask.backgroundColor = NSColor.white.cgColor
        outlineMask.cornerCurve = .continuous
        outlineMask.masksToBounds = true
        outlineMask.contentsScale = 2
        motionView.frame = clipView.bounds
        motionView.wantsLayer = true; motionView.clipsToBounds = false
        motionView.autoresizingMask = []
        canvas.autoresizingMask = []; motionView.addSubview(canvas)
        clipView.addSubview(motionView); addSubview(clipView)
        canvas.materialAppearanceChanged = { [weak self] in self?.refreshRetainedMaterial() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func resizeSubviews(withOldSize oldSize: NSSize) {}
    static let headerAnimationKey = "shelf-header-opacity"
    private var headerViews: [NSView] { [canvas.modePicker,canvas.search,canvas.settingsButton,canvas.actionCenterButton,canvas.densityPicker,canvas.categoryManagerButton,canvas.letterButton] }
    var headerOpacity: Float {
        headerViews.map { $0.layer?.presentation()?.opacity ?? Float($0.alphaValue) }.max() ?? 0
    }
    func setHeaderVisible(_ visible: Bool, duration: TimeInterval = 0) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for view in headerViews {
            view.wantsLayer = true
            let layer = view.layer!
            let current = layer.presentation()?.opacity ?? Float(view.alphaValue)
            layer.removeAnimation(forKey:Self.headerAnimationKey)
            view.alphaValue = visible ? 1 : 0
            if duration > 0 {
                let fade = CABasicAnimation(keyPath:"opacity")
                fade.fromValue = current; fade.toValue = visible ? 1 : 0
                fade.duration = duration; fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
                fade.fillMode = .both
                layer.add(fade,forKey:Self.headerAnimationKey)
            }
        }
        CATransaction.commit()
    }
    func prepareHeader(speed: Double = 1) -> TimeInterval {
        let fade = 0.07*Double(headerOpacity)/max(1,speed)
        setHeaderVisible(false,duration:fade)
        // The header leads slightly, but continues fading while the plate moves.
        return min(0.02/max(1,speed),fade)
    }
    private func updateShadowShape() {
        softShadow.bounds = NSRect(origin:.zero,size:logicalSize)
        softShadow.shadowPath = CGPath(roundedRect:softShadow.bounds,cornerWidth:18,cornerHeight:18,transform:nil)
    }
    func cancelDeparture() {
        departure?.cancel(); departure = nil
        glassDeparture?.cancel(); glassDeparture = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if isTrackingGesture {
            gestureReducedMotion = nil
            motionView.layer?.setAffineTransform(.identity)
            softShadow.setAffineTransform(.identity)
        }
        softShadow.removeAnimation(forKey:"shelf-shadow-departure"); softShadow.opacity = 1
        CATransaction.commit()
    }
    func beginGesturePresentation(reduced: Bool) {
        cancelDeparture()
        if reduced {
            // A newly starting physical gesture observes the current setting.
            // Finish any inherited scale at this boundary, preserving alpha.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            motionView.layer?.setAffineTransform(.identity); softShadow.setAffineTransform(.identity)
            CATransaction.commit()
        }
        gestureReducedMotion = reduced
    }
    /// Resize the native envelope and move the host's coordinate origin in a
    /// single drawing transaction, leaving the logical canvas in screen place.
    func place(_ frame: NSRect, in envelope: NSRect, opacity: Double, draw: Bool = true) {
        window?.disableScreenUpdatesUntilFlush()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        window?.setFrame(envelope,display:false)
        setBoundsOrigin(NSPoint(x:envelope.minX-frame.minX,y:frame.maxY-envelope.maxY))
        present(NSRect(origin:.zero,size:frame.size))
        layoutSubtreeIfNeeded()
        window?.alphaValue = opacity
        CATransaction.commit()
        if draw { CATransaction.flush(); window?.displayIfNeeded() }
    }
    var gestureBackdropPose: ((CGAffineTransform) -> Void)?
    func setGesturePose(progress: Double, alpha: Double) {
        guard let reduced = gestureReducedMotion else { return }
        if !reduced {
            // Reveal and extra stretch share one center and uniform scale,
            // including when the surface crosses a taskbar or display edge.
            let frame = ShelfGestureOverpull.presentationFrame(NSRect(origin:.zero,size:logicalSize),
                                                               progress:progress)
            let scale = frame.width/logicalSize.width
            let pose = CGAffineTransform(a:scale,b:0,c:0,d:scale,
                                         tx:frame.minX,ty:logicalSize.height-frame.maxY)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            motionView.layer?.setAffineTransform(pose); softShadow.setAffineTransform(pose)
            gestureBackdropPose?(pose)
            CATransaction.commit()
        }
        window?.alphaValue = min(1,max(0,alpha))
    }
    func depart(reduced: Bool, speed: Double = 1, nativeBackdrop: NSView? = nil, completion: @escaping () -> Void) {
        cancelDeparture()
        cancelReveal(keepingFlatBackdrop:canvas.usesLiquidGlass && keepsFlatSurface)
        let handoff = !reduced ? ShelfGlassDepartureHandoff(canvas:canvas,backing:revealPlate ?? canvas.material,nativeBackdrop:nativeBackdrop) : nil
        let lead = handoff == nil ? prepareHeader(speed:speed) : 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = softShadow.presentation()?.opacity ?? softShadow.opacity; fade.toValue = 0
        fade.duration = 0.08/max(1,speed); fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
        softShadow.opacity = 0; softShadow.add(fade,forKey:"shelf-shadow-departure")
        CATransaction.commit()
        if let handoff {
            glassDeparture = handoff
            // Begin movement with the optical handoff, without a stationary prelude.
            handoff.begin(duration:0.065/max(1,speed))
            departure = ShelfLaunchDeparture(canvas:canvas,reduced:false,speed:speed,motionView:handoff.surface,completion:completion)
        } else {
            departure = ShelfLaunchDeparture(canvas:canvas,reduced:reduced,speed:speed,lead:reduced ? 0 : lead,nativeBackdrop:nativeBackdrop,completion:completion)
        }
    }
    func present(_ frame: NSRect) {
        cancelDeparture(); cancelReveal()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        clipView.frame = NSRect(origin:.zero,size:logicalSize)
        motionView.frame = NSRect(origin:.zero,size:logicalSize)
        updateShadowShape(); softShadow.position = frame.origin
        softShadow.setAffineTransform(CGAffineTransform(scaleX:frame.width/logicalSize.width,y:frame.height/logicalSize.height))
        softShadow.opacity = 1
        canvas.layer?.opacity = 1
        canvas.frame = NSRect(origin: .zero,size: logicalSize)
        canvas.layer?.anchorPoint = .zero
        canvas.layer?.position = frame.origin
        canvas.layer?.setAffineTransform(CGAffineTransform(scaleX: frame.width/logicalSize.width,y: frame.height/logicalSize.height))
        CATransaction.commit()
    }
    func cancelReveal(keepingFlatBackdrop: Bool = false) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let saved = rasterizedSurface {
            saved.layer.shouldRasterize = saved.enabled
            saved.layer.rasterizationScale = saved.scale
            rasterizedSurface = nil
        }
        if let saved = shadowRasterization {
            softShadow.shouldRasterize = saved.enabled; softShadow.rasterizationScale = saved.scale
            shadowRasterization = nil
        }
        outlineMask.removeAllAnimations(); clipView.layer?.mask = nil
        motionView.layer?.removeAnimation(forKey:"shelf-reveal")
        if !keepingFlatBackdrop {
            motionView.layer?.anchorPoint = .zero; motionView.layer?.position = .zero
            motionView.layer?.transform = CATransform3DIdentity; motionView.layer?.opacity = 1
        }
        canvas.layer?.removeAnimation(forKey: "shelf-reveal")
        softShadow.removeAnimation(forKey:"shelf-reveal")
        restoreFocusFilter()
        if !keepingFlatBackdrop, let hidden = savedCompositorMaterialHidden {
            canvas.material.isHidden = hidden; savedCompositorMaterialHidden = nil
        }
        if !keepingFlatBackdrop, revealPlate != nil {
            canvas.layer?.mask = nil
            canvas.layer?.borderWidth = savedBorder
            canvas.layer?.backgroundColor = savedBackground
            canvas.material.layer?.opacity = savedMaterialOpacity
            revealPlate?.removeFromSuperview(); revealPlate = nil
        }
        CATransaction.commit()
    }
    private func restoreFocusFilter() {
        guard focusInstalled else { return }
        canvas.layer?.filters = savedFocusFilters
        canvas.layerUsesCoreImageFilters = savedFocusUsesCI
        savedFocusFilters = nil; focusInstalled = false
    }
    func animate(_ motion:ShelfRevealMotion,origin seed:NSRect,destination final:NSRect) {
        cancelDeparture()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let content = canvas.layer!, motionPlane = motionView.layer!
        let poses = motion.poses
        let last = poses.count-1
        func track(_ key:String,_ value:(Int)->Any) -> CAKeyframeAnimation {
            ShelfSpring.track(key,values:poses.indices.map(value),duration:motion.duration)
        }
        func play(_ layer:CALayer,_ tracks:[CAAnimation]) {
            let group = CAAnimationGroup()
            group.animations = tracks
            group.duration = motion.duration
            group.beginTime = layer.convertTime(motion.start,from:nil)
            group.fillMode = .both; group.isRemovedOnCompletion = false
            ShelfMotionRate.configure(group)
            layer.add(group,forKey:"shelf-reveal")
        }
        if motion.reduced {
            canvas.frame = NSRect(origin:.zero,size:logicalSize)
            canvas.layoutSubtreeIfNeeded()
            updateShadowShape()
            for layer in [content,softShadow] {
                layer.anchorPoint = .zero; layer.position = final.origin
                layer.transform = CATransform3DIdentity
                layer.opacity = Float(poses[last].size)
                play(layer,[track("opacity") { poses[$0].size }])
            }
            return
        }
        let canonical = NSRect(origin:.zero,size:logicalSize)
        clipView.frame = canonical
        motionPlane.bounds = canonical
        if canvas.frame != canonical { canvas.frame = canonical }
        canvas.layoutSubtreeIfNeeded()
        if revealPlate == nil {
            savedBorder = content.borderWidth; savedBackground = content.backgroundColor
            canvas.material.wantsLayer = true
            savedMaterialOpacity = canvas.material.layer!.opacity
            let plate = MaterialSurface(frame:canonical)
            plate.wantsLayer = true; plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
            plate.renderingMode = canvas.material.renderingMode
            plate.backdropSamplingOutset = canvas.material.backdropSamplingOutset
            // Rasterizing a live NSVisualEffectView caches its rectangular
            // WindowServer backing outside the moving contour. Keep this
            // plate live while the separate icon plane remains rasterized.
            plate.setBackdropVisible(!canvas.material.isHidden)
            if canvas.material.isHidden {
                plate.tintColor = savedBackground.flatMap { NSColor(cgColor:$0) } ?? .windowBackgroundColor
            } else {
                plate.tintColor = canvas.material.tintColor
            }
            // Normal relies on the moving mask. Glass needs its own native
            // curved edge so the settled corner includes the system highlight.
            plate.setShape(radius:canvas.usesLiquidGlass || revealStyle == .softFocus ? 18 : 0)
            plate.layer?.shouldRasterize = false
            // The native backdrop stays behind the artwork while their common
            // parent carries the flat Scale transform.
            plate.layer?.zPosition = -1
            motionView.addSubview(plate,positioned:.below,relativeTo:canvas)
            revealPlate = plate
        }
        content.borderWidth = 0; content.backgroundColor = NSColor.clear.cgColor
        canvas.material.layer?.opacity = 0
        // Native backdrop planes can survive a zero layer opacity inside a
        // rasterized ancestor. Exclude the resting material from the moving
        // icon plane; the live sibling plate owns blur until handoff.
        if savedCompositorMaterialHidden == nil {
            savedCompositorMaterialHidden = canvas.material.isHidden
        }
        canvas.material.isHidden = true
        // Freeze the native tree once, then animate compositor properties only.
        if rasterizedSurface == nil {
            rasterizedSurface = (content,content.shouldRasterize,content.rasterizationScale)
            content.rasterizationScale = window?.backingScaleFactor ?? 2
            // Core Image already renders Soft Focus into an intermediate
            // texture. A second rasterized foreground can cache an opaque
            // background on its cold first frame and reveal the live material
            // only when that cache is released at settlement.
            content.shouldRasterize = !canvas.usesLiquidGlass && revealStyle != .softFocus
        }
        if shadowRasterization == nil {
            shadowRasterization = (softShadow.shouldRasterize,softShadow.rasterizationScale)
            softShadow.rasterizationScale = window?.backingScaleFactor ?? 2
            softShadow.shouldRasterize = true
        }
        updateShadowShape()
        // Both styles use the same center, edge, shadow and timing samples.
        // Scale moves the common parent. Soft Focus moves only the material
        // under a stationary canvas, revealing the foreground through a mask.
        let focus = revealStyle == .softFocus
        let frames = poses.map { pose -> CGRect in
            let w = seed.width+(final.width-seed.width)*pose.size
            let h = seed.height+(final.height-seed.height)*pose.size
            return CGRect(x:seed.midX+(final.midX-seed.midX)*pose.position-w/2,
                          y:seed.midY+(final.midY-seed.midY)*pose.position-h/2,width:w,height:h)
        }
        let plate = revealPlate!.layer!
        let transforms = frames.map { NSValue(caTransform3D:CATransform3DMakeScale(
            $0.width/logicalSize.width,$0.height/logicalSize.height,1)) }
        func position(_ index:Int,local:Bool) -> CGPoint {
            let point = frames[index].origin
            return local ? CGPoint(x:point.x-final.minX,y:point.y-final.minY) : point
        }
        func moving(_ layer:CALayer,local:Bool) -> [CAAnimation] {
            layer.anchorPoint = .zero; layer.position = position(last,local:local)
            layer.transform = transforms[last].caTransform3DValue
            return [track("position") { NSValue(point:position($0,local:local)) },
                    track("transform") { transforms[$0] }]
        }
        let alpha = poses.map { focus ? min(1,$0.size*8) : $0.size }
        func fade(_ layer:CALayer) -> CAAnimation {
            layer.opacity = Float(alpha[last])
            return track("opacity") { alpha[$0] }
        }
        play(softShadow,moving(softShadow,local:false)+[fade(softShadow)])
        content.anchorPoint = .zero; content.position = .zero; content.transform = CATransform3DIdentity
        motionPlane.opacity = 1
        outlineMask.anchorPoint = .zero
        if !focus {
            content.mask = nil
            clipView.layer?.mask = canvas.usesLiquidGlass ? nil : outlineMask
            if !canvas.usesLiquidGlass {
                outlineMask.bounds = canonical
                outlineMask.cornerRadius = 18
                play(outlineMask,moving(outlineMask,local:false))
            }
            play(motionPlane,moving(motionPlane,local:false))
            plate.anchorPoint = .zero; plate.position = .zero; plate.transform = CATransform3DIdentity
            play(plate,[fade(plate)])
            play(content,[fade(content)])
            return
        }
        motionPlane.anchorPoint = .zero; motionPlane.position = final.origin
        motionPlane.transform = CATransform3DIdentity
        motionPlane.removeAnimation(forKey:"shelf-reveal")
        play(plate,moving(plate,local:true)+[fade(plate)])
        clipView.layer?.mask = nil
        content.mask = outlineMask
        outlineMask.transform = CATransform3DIdentity
        outlineMask.position = position(last,local:true)
        outlineMask.bounds = CGRect(origin:.zero,size:frames[last].size)
        outlineMask.cornerRadius = 17+poses[last].size
        play(outlineMask,[
            track("position") { NSValue(point:position($0,local:true)) },
            track("bounds") { NSValue(rect:NSRect(origin:.zero,size:frames[$0].size)) },
            track("cornerRadius") { 17+poses[$0].size }
        ])
        if !focusInstalled {
            let filter = CIFilter.gaussianBlur()
            savedFocusFilters = content.filters; savedFocusUsesCI = canvas.layerUsesCoreImageFilters
            filter.name = "shelfRevealFocus"; filter.radius = 0
            canvas.layerUsesCoreImageFilters = true
            content.filters = (content.filters ?? [])+[filter]; focusInstalled = true
        }
        let opacity = poses.map { ShelfFolderMorph.fade($0.size,from:0.35,to:0.95) }
        content.opacity = Float(opacity[last])
        content.setValue(10*(1-opacity[last]),forKeyPath:Self.focusPath)
        play(content,[track("opacity") { opacity[$0] },track(Self.focusPath) { 10*(1-opacity[$0]) }])
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard departure == nil, glassDeparture == nil, !isTrackingGesture, !isRevealing else { return nil }
        guard canvas.layer?.affineTransform().isIdentity == true, canvas.layer?.position == .zero else { return nil }
        let hit = super.hitTest(point)
        if let hit, headerViews.contains(where: { hit === $0 || hit.isDescendant(of:$0) }), headerOpacity < 0.95 { return nil }
        return hit
    }
}

private final class ShelfRevealClipView: NSView {
    override var isFlipped: Bool { true }
    override func resizeSubviews(withOldSize oldSize: NSSize) {}
}
