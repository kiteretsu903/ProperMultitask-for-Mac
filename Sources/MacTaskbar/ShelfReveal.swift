import AppKit
import CoreImage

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
    // Scale uses uniform 2D expansion with cubic-bezier(.16, 1, .3, 1).
    static let flatDuration: TimeInterval = 0.38
    static func flatProgress(_ fraction: Double, from: Double, to: Double) -> Double {
        let x = min(1,max(0,fraction))
        if x == 0 { return from }; if x == 1 { return to }
        var low = 0.0, high = 1.0
        for _ in 0..<18 {
            let t = (low+high)/2, u = 1-t
            let sample = 3*u*u*t*0.16+3*u*t*t*0.3+t*t*t
            if sample < x { low = t } else { high = t }
        }
        let eased = 1-pow(1-(low+high)/2,3)
        return from+(to-from)*eased
    }
    static func flatTransform(progress: Double, size: NSSize, seed: NSRect, final: NSRect) -> CATransform3D {
        let rect = frame(progress:progress,anchor:seed,destination:final)
        let scale = rect.width/max(1,size.width)
        var transform = CATransform3DMakeScale(scale,scale,1)
        transform.m41 = rect.minX-final.minX; transform.m42 = rect.minY-final.minY
        return transform
    }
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
    var softFocusMotion = ShelfSoftFocusMotion(from:0,to:1,velocity:0)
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
        revealPlate?.renderingMode = canvas.material.renderingMode
        revealPlate?.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
        if canvas.usesLiquidGlass { canvas.layer?.shouldRasterize = false }
        guard keepsFlatSurface, let plate = revealPlate else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        savedCompositorMaterialHidden = canvas.material.isHidden
        savedBackground = canvas.layer?.backgroundColor
        plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
        plate.material = canvas.material.material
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
    private var headerViews: [NSView] { [canvas.modePicker,canvas.searchSurface ?? canvas.search,canvas.settingsButton,canvas.densityPicker,canvas.categoryManagerButton,canvas.letterButton] }
    var headerOpacity: Float {
        headerViews.map { $0.layer?.presentation()?.opacity ?? Float($0.alphaValue) }.max() ?? 0
    }
    func setHeaderVisible(_ visible: Bool, duration: TimeInterval = 0, delay: TimeInterval = 0) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for view in headerViews {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let current = layer.presentation()?.opacity ?? Float(view.alphaValue)
            layer.removeAnimation(forKey:Self.headerAnimationKey)
            view.alphaValue = visible ? 1 : 0
            if duration > 0 {
                let fade = CABasicAnimation(keyPath:"opacity")
                fade.fromValue = current; fade.toValue = visible ? 1 : 0
                fade.duration = duration; fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
                if delay > 0 { fade.beginTime = layer.convertTime(CACurrentMediaTime(),from:nil)+delay }
                fade.fillMode = .both
                layer.add(fade,forKey:Self.headerAnimationKey)
            }
        }
        CATransaction.commit()
    }
    func prepareHeader(opening: Bool, speed: Double = 1) -> TimeInterval {
        guard !opening else { return 0 }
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
    func setGestureVisibility(_ value: Double, overpull: Double = 0) {
        setGesturePose(progress:((0.92+0.08*min(1,max(0,value)))*(1+overpull)-0.92)/0.08,alpha:value)
    }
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
        let lead = handoff == nil ? prepareHeader(opening:false,speed:speed) : 0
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
        canvas.layer?.removeAnimation(forKey: "shelf-reveal")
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
    func animate(from source: NSRect, to target: NSRect, fromOpacity: Double, toOpacity: Double,
                 duration: TimeInterval, destination: NSRect? = nil, origin seedOrigin: NSRect? = nil, reduced: Bool = false, delay: TimeInterval = 0) {
        if !reduced {
            animateCompositor(fromProgress:fromOpacity,toProgress:toOpacity,duration:duration,final:destination ?? target,
                              seed:seedOrigin ?? (fromOpacity < toOpacity ? source : target),delay:delay)
            return
        }
        cancelDeparture()
        let final = destination ?? target
        guard let layer = canvas.layer else { return }
        let previous = isRevealing ? layer.presentation() : nil
        let shadowPrevious = isRevealing ? softShadow.presentation() : nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.frame = NSRect(origin:.zero,size:logicalSize)
        canvas.layoutSubtreeIfNeeded()
        layer.anchorPoint = .zero; layer.position = final.origin
        layer.setAffineTransform(.identity)
        layer.opacity = Float(toOpacity)
        let content = [motion("position",from:final.origin,to:final.origin,duration:duration),
                       motion("transform.scale",from:1.0,to:1.0,duration:duration),
                       motion("opacity",from:Double(previous?.opacity ?? Float(fromOpacity)),to:toOpacity,duration:duration)]
        layer.add(group(content,duration:duration,delay:delay),forKey:"shelf-reveal")
        updateShadowShape(); softShadow.position = final.origin
        softShadow.setAffineTransform(.identity); softShadow.opacity = Float(toOpacity)
        softShadow.add(group([motion("position",from:final.origin,to:final.origin,duration:duration),
                              motion("transform.scale",from:1.0,to:1.0,duration:duration),
                              motion("opacity",from:Double(shadowPrevious?.opacity ?? Float(fromOpacity)),to:toOpacity,duration:duration)],duration:duration,delay:delay),forKey:"shelf-reveal")
        CATransaction.commit()
    }
    private func animateCompositor(fromProgress: Double, toProgress: Double, duration: TimeInterval, final: NSRect, seed: NSRect, delay: TimeInterval) {
        cancelDeparture()
        func progress(_ time: Double) -> Double {
            ShelfReveal.flatProgress(time,from:fromProgress,to:toProgress)
        }
        guard let content = canvas.layer, let motionPlane = motionView.layer else { return }
        let previous = isRevealing ? content.presentation() : nil
        let previousMotion = isRevealing ? motionPlane.presentation() : nil
        let previousPlate = isRevealing ? revealPlate?.layer?.presentation() : nil
        let previousShadow = isRevealing ? softShadow.presentation() : nil
        let previousMask = isRevealing ? outlineMask.presentation() : nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let canonical = NSRect(origin:.zero,size:logicalSize)
        clipView.frame = canonical
        motionPlane.bounds = canonical
        if canvas.frame != canonical { canvas.frame = canonical }
        canvas.layoutSubtreeIfNeeded()
        if revealPlate == nil {
            savedBorder = content.borderWidth; savedBackground = content.backgroundColor
            canvas.material.wantsLayer = true
            savedMaterialOpacity = canvas.material.layer?.opacity ?? 1
            let plate = MaterialSurface(frame:canonical)
            plate.wantsLayer = true; plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
            plate.material = canvas.material.material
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
        if revealStyle == .softFocus {
            animateSoftFocus(content:content,motionPlane:motionPlane,final:final,seed:seed,duration:duration)
            CATransaction.commit()
            return
        }
        outlineMask.anchorPoint = .zero; clipView.layer?.mask = canvas.usesLiquidGlass ? nil : outlineMask
        let times = (0...90).map { Double($0)/90 }
        let fields: [WritableKeyPath<CATransform3D,CGFloat>] = [\.m11,\.m12,\.m13,\.m14,\.m21,\.m22,\.m23,\.m24,\.m31,\.m32,\.m33,\.m34,\.m41,\.m42,\.m43,\.m44]
        let plateLayer = revealPlate?.layer
        for (layer,old) in [(Optional(motionPlane),previousMotion),(plateLayer,previousPlate),(content,previous),(softShadow,previousShadow),(Optional(outlineMask),previousMask)] {
            guard let layer else { continue }
            let isContent = layer === content
            let isFlatChild = isContent || layer === plateLayer
            let isContainer = layer === motionPlane || layer === outlineMask
            func opacity(_ p: Double) -> Double {
                if isContainer { return 1 }
                return p
            }
            func transform(_ p: Double) -> CATransform3D {
                ShelfReveal.flatTransform(progress:p,size:logicalSize,seed:seed,final:final)
            }
            let initial = transform(fromProgress), end = transform(toProgress)
            let start = old?.transform ?? initial
            let startOpacity = old?.opacity ?? Float(opacity(fromProgress))
            layer.anchorPoint = .zero; layer.position = isFlatChild ? .zero : final.origin
            layer.transform = isFlatChild ? CATransform3DIdentity : end
            layer.opacity = Float(opacity(toProgress))
            let trajectory = CAKeyframeAnimation(keyPath:"transform")
            trajectory.keyTimes = times.map { NSNumber(value:$0) }
            if !isFlatChild {
                trajectory.values = times.map { time in
                    let p = progress(time)
                    let q = abs(toProgress-fromProgress) > 0.0001 ? (p-fromProgress)/(toProgress-fromProgress) : time
                    var value = transform(p)
                    for field in fields { value[keyPath:field] += (start[keyPath:field]-initial[keyPath:field])*(1-q) }
                    return NSValue(caTransform3D:value)
                }
            }
            trajectory.duration = duration; trajectory.calculationMode = .linear
            var animations: [CAAnimation] = isFlatChild ? [] : [trajectory]
            if layer === outlineMask {
                // Rounded bounds are a compositor primitive. Animating a
                // CAShapeLayer path here was much more expensive on 60 Hz.
                let initialBounds = CGRect(origin:.zero,size:logicalSize)
                let startBounds = old?.bounds ?? initialBounds
                let startRadius = old?.cornerRadius ?? 18
                layer.bounds = initialBounds
                layer.cornerRadius = 18
                for key in ["bounds","cornerRadius"] {
                    let animation = CAKeyframeAnimation(keyPath:key)
                    animation.keyTimes = trajectory.keyTimes
                    animation.values = times.map { time -> Any in
                        let p = progress(time)
                        let q = abs(toProgress-fromProgress) > 0.0001 ? (p-fromProgress)/(toProgress-fromProgress) : time
                        if key == "cornerRadius" { return 18+(startRadius-18)*(1-q) }
                        return NSValue(rect:CGRect(x:0,y:0,
                            width:logicalSize.width+(startBounds.width-logicalSize.width)*(1-q),
                            height:logicalSize.height+(startBounds.height-logicalSize.height)*(1-q)))
                    }
                    animation.duration = duration; animation.calculationMode = .linear
                    animations.append(animation)
                }
            } else if layer !== motionPlane {
                let fade = CAKeyframeAnimation(keyPath:"opacity")
                fade.keyTimes = trajectory.keyTimes
                fade.values = times.map { time in
                    let p = progress(time)
                    let q = abs(toProgress-fromProgress) > 0.0001 ? (p-fromProgress)/(toProgress-fromProgress) : time
                    return opacity(p)
                        + (Double(startOpacity)-opacity(fromProgress))*(1-q)
                }
                fade.duration = duration; fade.calculationMode = .linear
                animations.append(fade)
            }
            layer.add(group(animations,duration:duration,delay:delay),forKey:"shelf-reveal")
        }
        CATransaction.commit()
    }
    /// The native material grows, while the full-size interactive canvas stays
    /// fixed behind a rounded reveal mask. Only its foreground receives blur.
    private func animateSoftFocus(content: CALayer, motionPlane: CALayer,
                                  final: NSRect, seed: NSRect, duration: TimeInterval) {
        let motion = softFocusMotion
        let times = (0...90).map { Double($0)/90 }
        // Every track uses the same timeline. Evaluate the spring and geometry
        // once per sample, rather than again for each foreground/plate track.
        let progress = times.map { motion.value(at:$0*duration) }
        let frames = progress.map { ShelfSoftFocusMotion.frame($0,seed:seed,final:final) }
        let opacities = progress.map { motion.contentOpacity($0) }
        let keyTimes = times.map { NSNumber(value:$0) }
        let last = times.count-1
        func track(_ key: String, _ value: (Int) -> Any) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath:key)
            animation.keyTimes = keyTimes
            animation.values = times.indices.map(value)
            animation.duration = duration; animation.calculationMode = .linear
            return animation
        }
        motionPlane.anchorPoint = .zero; motionPlane.position = final.origin
        motionPlane.transform = CATransform3DIdentity; motionPlane.opacity = 1
        motionPlane.removeAnimation(forKey:"shelf-reveal")
        content.anchorPoint = .zero; content.position = .zero
        content.transform = CATransform3DIdentity
        if !focusInstalled, let filter = CIFilter(name:"CIGaussianBlur") {
            savedFocusFilters = content.filters; savedFocusUsesCI = canvas.layerUsesCoreImageFilters
            filter.name = "shelfRevealFocus"; filter.setValue(0,forKey:kCIInputRadiusKey)
            canvas.layerUsesCoreImageFilters = true
            content.filters = (content.filters ?? [])+[filter]; focusInstalled = true
        }
        // Same 10 pt Gaussian radius and staged opacity as the accepted Pow
        // prototype, ported to AppKit so native controls remain native at rest.
        content.opacity = Float(opacities[last])
        var contentTracks: [CAAnimation] = [track("opacity") { opacities[$0] }]
        if focusInstalled {
            content.setValue(10*(1-opacities[last]),forKeyPath:Self.focusPath)
            contentTracks.append(track(Self.focusPath) { 10*(1-opacities[$0]) })
        }
        content.add(group(contentTracks,duration:duration),forKey:"shelf-reveal")
        let end = frames[last]
        // Mask only the foreground. The native material rim/glow and shadow
        // stay unmasked during the entire motion and its final handoff.
        clipView.layer?.mask = nil
        outlineMask.anchorPoint = .zero; content.mask = outlineMask
        func contentMaskOrigin(_ index: Int) -> NSPoint {
            let f = frames[index]
            return NSPoint(x:f.minX-final.minX,y:f.minY-final.minY)
        }
        outlineMask.transform = CATransform3DIdentity; outlineMask.opacity = 1
        outlineMask.position = contentMaskOrigin(last); outlineMask.bounds = CGRect(origin:.zero,size:end.size)
        outlineMask.cornerRadius = 17+min(1,max(0,motion.to))
        outlineMask.add(group([
            track("position") { NSValue(point:contentMaskOrigin($0)) },
            track("bounds") { NSValue(rect:NSRect(origin:.zero,size:frames[$0].size)) },
            track("cornerRadius") { 17+min(1,max(0,progress[$0])) }
        ],duration:duration),forKey:"shelf-reveal")
        for layer in [revealPlate?.layer,softShadow].compactMap({ $0 }) {
            let plate = layer !== softShadow
            func position(_ index: Int) -> NSPoint {
                let f = frames[index]
                return plate ? NSPoint(x:f.minX-final.minX,y:f.minY-final.minY) : f.origin
            }
            func transform(_ index: Int) -> CATransform3D {
                let f = frames[index]
                return CATransform3DMakeScale(f.width/logicalSize.width,f.height/logicalSize.height,1)
            }
            layer.anchorPoint = .zero; layer.position = position(last); layer.transform = transform(last)
            layer.opacity = Float(min(1,max(0,motion.to*8)))
            layer.add(group([
                track("position") { NSValue(point:position($0)) },
                track("transform") { NSValue(caTransform3D:transform($0)) },
                track("opacity") { min(1,max(0,progress[$0]*8)) }
            ],duration:duration),forKey:"shelf-reveal")
        }
    }
    private func motion(_ path: String, from: Any, to: Any, duration: TimeInterval) -> CAKeyframeAnimation {
        // Basic property interpolation with spring-shaped key times keeps all
        // channels synchronized, including rounded bounds and interrupted poses.
        let animation = CAKeyframeAnimation(keyPath:path)
        let steps = 90
        let times = (0...steps).map { Double($0)/Double(steps) }
        animation.keyTimes = times.map { NSNumber(value:$0) }
        func interpolate(_ p: Double) -> Any {
            if let a = from as? NSNumber, let b = to as? NSNumber { return a.doubleValue+(b.doubleValue-a.doubleValue)*p }
            if let a = from as? CGPoint, let b = to as? CGPoint {
                return NSValue(point:NSPoint(x:a.x+(b.x-a.x)*p,y:a.y+(b.y-a.y)*p))
            }
            preconditionFailure("Unsupported reveal property: \(path)")
        }
        animation.values = times.map { interpolate(ShelfReveal.ease($0)) }
        animation.duration = duration; animation.calculationMode = .linear
        return animation
    }
    private func group(_ animations: [CAAnimation], duration: TimeInterval, delay: TimeInterval = 0) -> CAAnimationGroup {
        let group = CAAnimationGroup(); group.animations = animations; group.duration = duration
        if delay > 0 { group.beginTime = CACurrentMediaTime()+delay }
        group.fillMode = .both; group.isRemovedOnCompletion = false
        return group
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
