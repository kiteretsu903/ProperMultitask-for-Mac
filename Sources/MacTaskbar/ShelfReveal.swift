import AppKit
import SwiftUI
import TaskbarCore
import CoreImage
import CoreImage.CIFilterBuiltins

/// Geometry and a fitted acceleration/arrival response shared by compositor motion and intent.
enum ShelfReveal {
    // NSWindow rounds its origin and size separately to points. Align both
    // rectangles first so resizing the animation envelope cannot move its top.
    static let shadowInset: CGFloat = 32
    static func shadowExterior(_ contour: CGPath) -> CGPath {
        let path = CGMutablePath()
        path.addRect(contour.boundingBox.insetBy(dx:-shadowInset,dy:-shadowInset))
        path.addPath(contour)
        return path
    }

    static func envelope(anchor: NSRect, destination: NSRect) -> NSRect {
        // The artwork scales uniformly even when the launcher is wider than the panel aspect ratio.
        let artworkHeight = destination.height*anchor.width/destination.width
        let artworkSeed = anchor.insetBy(dx:0,dy:(anchor.height-artworkHeight)/2)
        return destination.union(anchor).union(artworkSeed).insetBy(dx:-shadowInset,dy:-shadowInset).integral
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

/// Centered scale + opacity response when App Panel presents without a taskbar anchor.
/// Uses the same centered geometry space as ShelfGestureOverpull without Genie,
/// taskbar-anchored Scale, or Soft Focus blur.
final class ShelfCenteredRevealMotion {
    static let openDuration: TimeInterval = 0.20
    static let closeDuration: TimeInterval = 0.16
    static let reducedDuration: TimeInterval = 0.10

    var start: CFTimeInterval
    let duration: TimeInterval
    let reduced: Bool
    let closing: Bool
    let poses: [Double]

    init(closing: Bool, reduced: Bool, from: Double, speed: ShelfAnimationSpeed = .normal) {
        start = CACurrentMediaTime()
        self.closing = closing
        self.reduced = reduced
        let origin = min(1, max(0, from))
        let target = closing ? 0.0 : 1.0
        let distance = abs(target - origin)
        let rate = reduced ? 1 : speed.centeredPlaybackRate
        let base = reduced ? Self.reducedDuration : (closing ? Self.closeDuration : Self.openDuration) / rate
        let floor = reduced ? 0.04 : 0.06 / rate
        duration = distance > 0 ? max(floor, base * distance) : 0
        let steps = max(2, Int(ceil(max(duration, 0.04) * 120)))
        poses = (0...steps).map { i in
            let t = Double(i) / Double(steps)
            let eased: Double
            if reduced {
                eased = ShelfReveal.ease(t)
            } else if closing {
                eased = t * t * (3 - 2 * t)
            } else {
                let u = 1 - t
                eased = 1 - u * u * u
            }
            return origin + (target - origin) * eased
        }
    }

    func sample(at time: CFTimeInterval) -> Double {
        guard duration > 0 else { return poses.last ?? (closing ? 0 : 1) }
        let index = min(1, max(0, (time - start) / duration)) * Double(poses.count - 1)
        let i = min(Int(index), poses.count - 2)
        let t = index - Double(i)
        return poses[i] + (poses[i + 1] - poses[i]) * t
    }
}

/// Transform the rendered tree without resizing AppKit controls or their field editor.
@MainActor final class ShelfRevealHost: NSView {
    let canvas: ShelfCanvas
    let shadowInset: CGFloat
    let softShadow = CALayer()
    private let shadowMask = CAShapeLayer()
    // A separate parent mask clips the cached plane without invalidating its
    // texture every frame. It is removed before native hit testing resumes.
    private let clipView = ShelfRevealClipView()
    // The foreground scales uniformly. Native glass is a sibling with independent axes.
    private let motionView = ShelfRevealClipView()
    private let outlineMask = CAShapeLayer()
    private let glassMask = CAShapeLayer()
    private var scalePlans: [Bool:ShelfScalePlan] = [:]
    private var movingGrid: (layer:CALayer, scale:CGFloat, raster:CGFloat)?

    // Leave the actual button visible where the moving material overlaps it.
    // This contour stays in window coordinates while the panel tilts and shrinks.
    private let launcherMask = CAShapeLayer()
    private func exposeLauncher(_ seed: CGRect) {
        let shape = ConcentricCapsule.launcher(height:seed.height)
        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(shape.path(in:seed))
        launcherMask.bounds = bounds
        launcherMask.position = CGPoint(x:bounds.midX,y:bounds.midY)
        launcherMask.contentsScale = window?.backingScaleFactor ?? 2
        launcherMask.fillRule = .evenOdd
        launcherMask.path = cutout
        layer?.mask = launcherMask
    }

    private func stopScale() {
        guard let grid = movingGrid else { return }
        layer?.mask = nil
        grid.layer.removeAnimation(forKey:ShelfScalePlan.gridKey)
        grid.layer.contentsScale = grid.scale
        grid.layer.rasterizationScale = grid.raster
        movingGrid = nil
        for layer in [outlineMask,glassMask,softShadow,shadowMask] {
            layer.removeAnimation(forKey:"shelf-reveal")
        }
        revealPlate?.layer?.mask = nil
    }

    private func scalePlan(_ motion:ShelfRevealMotion,seed:CGRect,final:CGRect) -> ShelfScalePlan {
        let geometry = ShelfScalePlan.Geometry(seed:seed,final:final,grid:canvas.scroll.frame,
            glass:canvas.usesLiquidGlass,anchor:flatPlate.layer!.anchorPoint)
        if motion.fullTravel, let plan = scalePlans[motion.closing],
           plan.geometry == geometry, plan.duration == motion.duration { return plan }
        let plan = ShelfScalePlan(motion,geometry)
        if motion.fullTravel {
            scalePlans[motion.closing] = plan
        }
        return plan
    }

    private func preparePlate(_ final:CGRect) {
        let glass = canvas.usesLiquidGlass, content = canvas.layer!
        if revealPlate == nil {
            savedBorder = content.borderWidth; savedBackground = content.backgroundColor
            canvas.material.wantsLayer = true
            savedMaterialOpacity = canvas.material.layer!.opacity
            let plate = flatPlate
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
            plate.layer?.shouldRasterize = false
            revealPlate = plate
        }
        let parent = glass ? self : motionView
        if flatPlate.superview !== parent {
            flatPlate.removeFromSuperview()
            parent.addSubview(flatPlate,positioned:.below,relativeTo:glass ? clipView : canvas)
        }
        if !glass { flatPlate.setShape(radius:0) }
        flatPlate.frame = glass ? final : CGRect(origin:.zero,size:logicalSize)
        flatPlate.layer?.zPosition = glass ? 0 : -1
        content.borderWidth = 0; content.backgroundColor = NSColor.clear.cgColor
        canvas.material.layer?.opacity = 0
        // Native backdrop planes can survive a zero layer opacity inside a
        // rasterized ancestor. Exclude the resting material from the moving
        // icon plane; the live sibling plate owns blur until handoff.
        if savedCompositorMaterialHidden == nil {
            savedCompositorMaterialHidden = canvas.material.isHidden
        }
        canvas.material.isHidden = true
    }

    // Only a completed Scale close can carry its attached material into
    // the next button opening. Cancellation, gestures and Genie release it.
    func finishClosedReveal() {
        let preserve = movingGrid != nil
        cancelReveal(keepingFlatBackdrop:preserve)
        if preserve {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            motionView.layer?.transform = CATransform3DIdentity
            motionView.layer?.anchorPoint = .zero
            clipView.frame = NSRect(origin:.zero,size:logicalSize)
            motionView.frame = NSRect(origin:.zero,size:logicalSize)
            motionView.layer?.position = .zero
            flatPlate.layer?.transform = CATransform3DIdentity
            flatPlate.layer?.opacity = 1
            CATransaction.commit()
        }
    }

    func prepareScale(_ animation:ShelfAnimation,seed:CGRect,final:CGRect) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.layoutSubtreeIfNeeded()
        preparePlate(final)
        if canvas.usesLiquidGlass { flatPlate.setShape(radius:18) }
        CATransaction.commit()
        let motion = ShelfRevealMotion(animation:animation,closing:false,reduced:false,from:0,previous:nil)
        _ = scalePlan(motion,seed:seed,final:final)
    }

    private func playScale(_ motion:ShelfRevealMotion,seed:CGRect,final:CGRect) {
        let plate = flatPlate.layer!, plane = motionView.layer!, content = canvas.layer!
        let plan = scalePlan(motion,seed:seed,final:final)
        exposeLauncher(seed)
        let scale = window?.backingScaleFactor ?? 2
        let bounds = CGRect(origin:.zero,size:logicalSize)
        for layer in [softShadow,outlineMask,plane] {
            layer.anchorPoint = .zero; layer.position = plan.to; layer.transform = plan.transform
        }
        updateShadowShape(plan.contour)
        softShadow.opacity = plan.alpha
        outlineMask.bounds = bounds; outlineMask.contentsScale = scale; outlineMask.path = plan.contour
        clipView.layer?.mask = outlineMask
        plane.opacity = 1
        content.anchorPoint = .zero; content.position = .zero; content.transform = CATransform3DIdentity
        content.opacity = plan.alpha
        plate.opacity = 1
        if let mask = plan.liveMask {
            flatPlate.setShape(radius:18)
            plate.transform = plan.surface
            let inset = ShelfReveal.shadowInset
            glassMask.bounds = bounds.insetBy(dx:-inset,dy:-inset)
            glassMask.position = CGPoint(x:bounds.midX,y:bounds.midY)
            glassMask.contentsScale = scale
            glassMask.path = CGPath(rect:glassMask.bounds,transform:nil)
            plate.mask = glassMask
            glassMask.add(mask,forKey:"shelf-reveal")
        }
        // Submit every track with the same implicit CA transaction start.
        // A separate clock on the masks or shadow can lead the first visible frame.
        softShadow.add(plan.shadow,forKey:"shelf-reveal")
        if let exterior = plan.shadowMask { shadowMask.add(exterior,forKey:"shelf-reveal") }
        outlineMask.add(plan.mask,forKey:"shelf-reveal")
        plane.add(plan.movement,forKey:"shelf-reveal")
        if let surface = plan.plate { plate.add(surface,forKey:"shelf-reveal") }
        content.add(plan.art,forKey:"shelf-reveal")
        let grid = canvas.scroll.layer!
        movingGrid = (grid,grid.contentsScale,grid.rasterizationScale)
        grid.rasterizationScale = scale; grid.contentsScale = scale
        plan.playGrid(on:grid)
    }

    private var cornerPulse: ShelfDisplayPulse?
    private var rasterizedSurface: (layer: CALayer, enabled: Bool, scale: CGFloat)?
    private var savedFocusFilters: [Any]?
    private var savedFocusUsesCI = false
    private var focusInstalled = false
    static let focusPath = "filters.shelfRevealFocus.inputRadius"
    var logicalSize: NSSize
    private lazy var flatPlate = MaterialSurface(frame:canvas.bounds)
    private var revealPlate: MaterialSurface?
    var keepsFlatSurface: Bool { revealPlate != nil }
    private func stopCornerUpdates() {
        cornerPulse?.invalidate(); cornerPulse = nil
    }
    private func restorePlateContour() {
        // An appearance change can leave the retained plate outside the
        // foreground mask until the next animation.
        flatPlate.setShape(radius:canvas.usesLiquidGlass || flatPlate.superview === self ? 18 : 0)
        clipView.layer?.mask = canvas.usesLiquidGlass ? nil : outlineMask
    }
    // Keep the very same live blur and shadow through the final frame.
    // Only release artwork rasterization so native controls can resume drawing.
    @discardableResult func settleFlatReveal() -> Bool {
        guard keepsFlatSurface, let motion = motionView.layer else { return false }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stopCornerUpdates()
        stopScale()
        for layer in [motion,canvas.layer,revealPlate?.layer,softShadow,shadowMask,outlineMask].compactMap({ $0 }) {
            layer.removeAnimation(forKey:"shelf-reveal")
        }
        // Match AppKit hit testing (including clipView bounds) to the final CA
        // position without moving any pixels or resizing the native window/backdrop
        // sampling region.
        let settledOrigin = NSPoint(x:clipView.frame.minX+motion.position.x,y:clipView.frame.minY+motion.position.y)
        motion.transform = CATransform3DIdentity
        motion.anchorPoint = .zero
        clipView.frame = NSRect(origin:settledOrigin,size:logicalSize)
        motionView.frame = NSRect(origin:.zero,size:logicalSize)
        motion.position = .zero
        outlineMask.anchorPoint = .zero
        outlineMask.position = .zero
        outlineMask.transform = CATransform3DIdentity
        restoreFocusFilter()
        if let saved = rasterizedSurface {
            saved.layer.shouldRasterize = saved.enabled
            saved.layer.rasterizationScale = saved.scale
            rasterizedSurface = nil
        }
        restorePlateContour()
        CATransaction.commit()
        return true
    }
    private func refreshRetainedMaterial() {
        softShadow.mask = canvas.usesLiquidGlass ? shadowMask : nil
        if canvas.usesLiquidGlass { canvas.layer?.shouldRasterize = false }
        guard keepsFlatSurface, let plate = revealPlate else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        savedCompositorMaterialHidden = canvas.material.isHidden
        savedBackground = canvas.layer?.backgroundColor
        plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
        plate.renderingMode = canvas.material.renderingMode
        if !isRevealing { restorePlateContour() }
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
        // Native glass samples the entire shadow silhouette, including the area under the plate.
        shadowMask.fillRule = .evenOdd
        softShadow.mask = canvas.usesLiquidGlass ? shadowMask : nil
        if #available(macOS 26.0, *) { softShadow.preferredDynamicRange = .standard }
        layer?.addSublayer(softShadow)
        clipView.frame = NSRect(origin:.zero,size:logicalSize)
        clipView.wantsLayer = true; clipView.clipsToBounds = false
        clipView.autoresizingMask = []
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
    private var headerViews: [NSView] { [canvas.modePicker,canvas.search,canvas.settingsButton,canvas.actionCenterButton,canvas.densityPicker,canvas.categoryManagerButton] }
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
                ShelfMotionRate.configure(fade)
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
    private func updateShadowShape(_ contour: CGPath? = nil) {
        softShadow.bounds = NSRect(origin:.zero,size:logicalSize)
        let path = contour ?? RoundedRectangle(cornerRadius:18).path(in:softShadow.bounds).cgPath
        softShadow.shadowPath = path
        shadowMask.bounds = softShadow.bounds.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
        shadowMask.position = CGPoint(x:softShadow.bounds.midX,y:softShadow.bounds.midY)
        shadowMask.contentsScale = window?.backingScaleFactor ?? 2
        shadowMask.path = ShelfReveal.shadowExterior(path)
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
        ShelfMotionRate.configure(fade)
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
    func present(_ frame: NSRect, preparingScale: Bool = false) {
        cancelDeparture(); cancelReveal(keepingFlatBackdrop:preparingScale && keepsFlatSurface)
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
        stopCornerUpdates()
        stopScale()
        if keepingFlatBackdrop { restorePlateContour() }
        outlineMask.removeAnimation(forKey:"shelf-reveal"); clipView.layer?.mask = nil
        motionView.layer?.removeAnimation(forKey:"shelf-reveal")
        if !keepingFlatBackdrop {
            motionView.layer?.transform = CATransform3DIdentity
            motionView.layer?.anchorPoint = .zero
            clipView.frame = NSRect(origin:.zero,size:logicalSize)
            motionView.frame = NSRect(origin:.zero,size:logicalSize)
            motionView.layer?.position = .zero
            motionView.layer?.opacity = 1
        }
        revealPlate?.layer?.removeAnimation(forKey:"shelf-reveal")
        canvas.layer?.removeAnimation(forKey: "shelf-reveal")
        softShadow.removeAnimation(forKey:"shelf-reveal")
        shadowMask.removeAnimation(forKey:"shelf-reveal")
        if !keepingFlatBackdrop {
            softShadow.transform = CATransform3DIdentity
            softShadow.opacity = 1
        }
        restoreFocusFilter()
        if !keepingFlatBackdrop, let hidden = savedCompositorMaterialHidden {
            canvas.material.isHidden = hidden; savedCompositorMaterialHidden = nil
        }
        if !keepingFlatBackdrop, revealPlate != nil {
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
    private func centeredPoseTransform(progress: Double, on layer: CALayer) -> CATransform3D {
        let frame = ShelfGestureOverpull.presentationFrame(NSRect(origin:.zero,size:logicalSize),progress:progress)
        let scale = logicalSize.width > 0 ? frame.width/logicalSize.width : CGFloat(0.92+0.08*progress)
        let dx = layer.bounds.width*(0.5-layer.anchorPoint.x)
        let dy = layer.bounds.height*(0.5-layer.anchorPoint.y)
        var transform = CATransform3DMakeScale(scale,scale,1)
        transform.m41 = dx*(1-scale)
        transform.m42 = dy*(1-scale)
        return transform
    }
    func settleCenteredReveal() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        motionView.layer?.removeAnimation(forKey:"shelf-reveal")
        motionView.layer?.transform = CATransform3DIdentity
        motionView.layer?.opacity = 1
        softShadow.removeAnimation(forKey:"shelf-reveal")
        softShadow.transform = CATransform3DIdentity
        softShadow.opacity = 1
        CATransaction.commit()
    }
    func animateCentered(_ motion: ShelfCenteredRevealMotion) {
        cancelDeparture()
        cancelReveal()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let canonical = NSRect(origin:.zero,size:logicalSize)
        clipView.frame = canonical
        motionView.frame = canonical
        if canvas.frame != canonical { canvas.frame = canonical }
        canvas.layoutSubtreeIfNeeded()
        updateShadowShape()
        let content = canvas.layer!, motionPlane = motionView.layer!
        content.anchorPoint = .zero; content.position = .zero
        content.transform = CATransform3DIdentity; content.opacity = 1
        let poses = motion.poses
        let last = poses.count-1
        let opacityValues = poses.map { NSNumber(value:$0) }
        for layer in [motionPlane,softShadow] {
            layer.anchorPoint = .zero
            layer.position = .zero
            layer.opacity = Float(poses[last])
            var tracks: [CAAnimation] = [ShelfSpring.track("opacity",values:opacityValues,duration:motion.duration)]
            if motion.reduced {
                layer.transform = CATransform3DIdentity
            } else {
                let transforms = poses.map { NSValue(caTransform3D:centeredPoseTransform(progress:$0,on:layer)) }
                layer.transform = transforms[last].caTransform3DValue
                tracks.append(ShelfSpring.track("transform",values:transforms,duration:motion.duration))
            }
            let group = CAAnimationGroup()
            group.animations = tracks
            group.duration = motion.duration
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            ShelfMotionRate.configure(group)
            layer.add(group,forKey:"shelf-reveal")
        }
    }
    func animate(_ motion:ShelfRevealMotion,origin seed:NSRect,destination final:NSRect,softFocus:Bool) {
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
            group.fillMode = .both; group.isRemovedOnCompletion = false
            ShelfMotionRate.configure(group)
            layer.add(group,forKey:"shelf-reveal")
        }
        if motion.reduced {
            cancelReveal()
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
        let glass = canvas.usesLiquidGlass
        // A reversal starts directly at the sampled pose, without first
        // sending the retained plate through the fully open shape.
        stopCornerUpdates()
        stopScale()
        let canonical = NSRect(origin:.zero,size:logicalSize)
        clipView.frame = canonical
        motionPlane.bounds = canonical
        if canvas.frame != canonical { canvas.frame = canonical }
        canvas.layoutSubtreeIfNeeded()
        preparePlate(final)
        if motion.spatial {
            playScale(motion,seed:seed,final:final)
            return
        }
        // Freeze the native tree once, then animate compositor properties only.
        if rasterizedSurface == nil {
            rasterizedSurface = (content,content.shouldRasterize,content.rasterizationScale)
            content.rasterizationScale = window?.backingScaleFactor ?? 2
            // Core Image already renders Soft Focus into an intermediate
            // texture. A second rasterized foreground can cache an opaque
            // background on its cold first frame and reveal the live material
            // only when that cache is released at settlement.
            content.shouldRasterize = !canvas.usesLiquidGlass && !softFocus
        }
        // Keep the icons uniform as the aperture changes aspect ratio.
        let widthScale = seed.width/final.width
        let seedScale = glass ? widthScale : max(widthScale,seed.height/final.height)
        let transforms = poses.map { pose in
            let scale = seedScale+(1-seedScale)*pose.size
            return NSValue(caTransform3D:CATransform3DMakeScale(scale,scale,1))
        }
        let positions = poses.indices.map { i in
            let scale = transforms[i].caTransform3DValue
            return NSValue(point:CGPoint(
                x:seed.midX+(final.midX-seed.midX)*poses[i].position-logicalSize.width*scale.m11/2,
                y:seed.midY+(final.midY-seed.midY)*poses[i].position-logicalSize.height*scale.m22/2))
        }
        func moving(_ layer:CALayer) -> [CAAnimation] {
            layer.anchorPoint = .zero; layer.position = positions[last].pointValue
            layer.transform = transforms[last].caTransform3DValue
            return [ShelfSpring.track("position",values:positions,duration:motion.duration),
                    ShelfSpring.track("transform",values:transforms,duration:motion.duration)]
        }
        let alpha = poses.map { min(1,$0.size*8) }
        func fade(_ layer:CALayer) -> CAAnimation {
            layer.opacity = Float(alpha[last])
            return track("opacity") { alpha[$0] }
        }
        var shadowTracks = moving(softShadow)+[fade(softShadow)]
        content.anchorPoint = .zero; content.position = .zero; content.transform = CATransform3DIdentity
        motionPlane.opacity = 1
        let launcher = ConcentricCapsule.launcher(height:seed.height)
        func contour(_ p: Double) -> (CGSize,ConcentricCapsule) {
            let size = CGSize(width:seed.width+(final.width-seed.width)*p,
                              height:seed.height+(final.height-seed.height)*p)
            return (size,launcher.expanded(toRadius:18,progress:ShelfFolderMorph.fade(p,from:0,to:0.60)))
        }
        // Undo the artwork scale for the shadow and foreground mask. Native glass
        // draws its own unmasked edge at the same size in screen points.
        let paths = poses.indices.map { i -> CGPath in
            let (size,shape) = contour(poses[i].size)
            let scale = transforms[i].caTransform3DValue.m11
            let rect = CGRect(x:(logicalSize.width*scale-size.width)/2,y:(logicalSize.height*scale-size.height)/2,
                              width:size.width,height:size.height)
            var inverse = CGAffineTransform(scaleX:1/scale,y:1/scale)
            return shape.path(in:rect).copy(using:&inverse)!
        }
        updateShadowShape(paths[last])
        shadowTracks.append(track("shadowPath") { paths[$0] })
        if glass { play(shadowMask,[track("path") { ShelfReveal.shadowExterior(paths[$0]) }]) }
        // Only the foreground crosses this mask in Glass mode. Keep the
        // native highlight outside the clipped subtree throughout playback.
        clipView.layer?.mask = outlineMask
        outlineMask.bounds = canonical
        outlineMask.contentsScale = window?.backingScaleFactor ?? 2
        outlineMask.path = paths[last]
        play(outlineMask,moving(outlineMask)+[track("path") { paths[$0] }])
        play(softShadow,shadowTracks)
        play(motionPlane,moving(motionPlane))
        let plate = flatPlate.layer!
        var plateTracks = [fade(plate)]
        if glass {
            // Keep AppKit's frame and anchor untouched. Both axes and the
            // center travel with the foreground even if the main thread stalls.
            let anchor = plate.anchorPoint
            plateTracks.append(track("transform") { i in
                let pose = poses[i]
                let (size,_) = contour(pose.size)
                var transform = CATransform3DMakeScale(size.width/final.width,size.height/final.height,1)
                transform.m41 = (seed.midX-final.midX)*(1-pose.position)+(final.width-size.width)*(0.5-anchor.x)
                transform.m42 = (seed.midY-final.midY)*(1-pose.position)+(final.height-size.height)*(0.5-anchor.y)
                return NSValue(caTransform3D:transform)
            })
            let surface = flatPlate
            var lastCorners = CGSize(width:-1,height:-1)
            func correctCorners(_ pose: ShelfSpring.Pose) {
                let (size,shape) = contour(pose.size)
                let next = CGSize(width:shape.effectiveRadius*final.width/size.width,
                                  height:shape.effectiveRadius*final.height/size.height)
                guard abs(next.width-lastCorners.width) > 0.05 || abs(next.height-lastCorners.height) > 0.05 else { return }
                lastCorners = next
                surface.setRevealCorners(next)
            }
            correctCorners(poses[0])
            if let window {
                cornerPulse = ShelfDisplayPulse(window:window,owner:self) { link in
                    correctCorners(motion.sample(at:link.targetTimestamp))
                }
            }
        }
        play(plate,plateTracks)
        let visibility = poses.map { softFocus ? ShelfFolderMorph.fade($0.size,from:0.50,to:0.88) : $0.size }
        content.opacity = Float(visibility[last])
        let artwork = track("opacity") { visibility[$0] }
        guard softFocus else { play(content,[artwork]); return }
        if !focusInstalled {
            let filter = CIFilter.gaussianBlur()
            savedFocusFilters = content.filters; savedFocusUsesCI = canvas.layerUsesCoreImageFilters
            filter.name = "shelfRevealFocus"; filter.radius = 0
            canvas.layerUsesCoreImageFilters = true
            content.filters = (content.filters ?? [])+[filter]; focusInstalled = true
        }
        let blur = poses.map { 12*(1-ShelfFolderMorph.fade($0.size,from:0.60,to:0.99)) }
        content.setValue(blur[last],forKeyPath:Self.focusPath)
        play(content,[artwork,track(Self.focusPath) { blur[$0] }])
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
