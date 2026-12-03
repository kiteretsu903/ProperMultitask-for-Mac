import AppKit
import CoreImage

/// Geometry and a fitted acceleration/arrival response shared by compositor motion and intent.
enum ShelfReveal {
    static var timingFunction: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1) }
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
    enum Style { case expansion, spatial, buttonSpatial, compositorTilt, flatScale, softFocus }
    // The pre-depth Scale candidate: uniform 2D expansion and the original
    // cubic-bezier(.16, 1, .3, 1), played by the current compositor pipeline.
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
    // Fit the playback clock to the supplied normal-speed phone reference.
    // Keep the approved shape/travel tracks on their own phase, so changing
    // acceleration does not change the contour at a given expansion amount.
    static let duration: TimeInterval = 0.30
    private struct MotionCurve {
        static let times: [Double] = [0,0.05,0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9,1]
        let values: [Double]
        let slopes: [Double]
        init(_ values: [Double], settles: Bool = false) {
            precondition(values.count == Self.times.count)
            self.values = values
            let x = Self.times
            let secants = (0..<(values.count-1)).map { (values[$0+1]-values[$0])/(x[$0+1]-x[$0]) }
            var slopes = Array(repeating:0.0,count:values.count)
            func endpoint(_ first: Int, _ second: Int, _ h0: Double, _ h1: Double) -> Double {
                let d0 = secants[first], d1 = secants[second]
                let estimate = ((2*h0+h1)*d0-h0*d1)/(h0+h1)
                if estimate <= 0 { return 0 }
                if d0*d1 < 0 { return min(estimate,3*d0) }
                return estimate
            }
            slopes[0] = endpoint(0,1,x[1]-x[0],x[2]-x[1])
            for i in 1..<(values.count-1) {
                let before = secants[i-1], after = secants[i]
                guard before > 0, after > 0 else { continue }
                let h0 = x[i]-x[i-1], h1 = x[i+1]-x[i]
                let w0 = 2*h1+h0, w1 = h1+2*h0
                slopes[i] = (w0+w1)/(w0/before+w1/after)
            }
            slopes[values.count-1] = endpoint(secants.count-1,secants.count-2,
                x[x.count-1]-x[x.count-2],x[x.count-2]-x[x.count-3])
            if settles { slopes[values.count-1] = 0 }
            self.slopes = slopes
        }
        func value(_ fraction: Double) -> Double {
            let t = min(1,max(0,fraction))
            if t == 0 || t == 1 { return t }
            let x = Self.times
            var index = 0
            while index+1 < x.count-1 && t > x[index+1] { index += 1 }
            let h = x[index+1]-x[index], u = (t-x[index])/h, u2 = u*u, u3 = u2*u
            let value = (2*u3-3*u2+1)*values[index] +
                (u3-2*u2+u)*h*slopes[index] +
                (-2*u3+3*u2)*values[index+1] +
                (u3-u2)*h*slopes[index+1]
            return min(1,max(0,value))
        }
    }
    private static let playback = MotionCurve([0.0,0.0204,0.0928,0.3167,0.516,0.7061,0.8353,0.9135,0.9581,0.983,0.994,1.0],settles:true)
    private static let longSide = MotionCurve([0,0.063,0.162,0.424,0.644,0.790,0.880,0.934,0.964,0.983,0.994,1])
    private static let shortSide = MotionCurve([0,0.099,0.234,0.549,0.785,0.936,1,1,1,1,1,1])
    // Optical approximation of the rounded early frames in the supplied iOS
    // 26 phone clips. Release *relative* roundness as the card grows; a fixed
    // point-radius bump made the expanding plate become rectangular too soon.
    // These are fitted design values, not undocumented Apple constants.
    private static let cornerRelease = MotionCurve([0,0.01,0.045,0.20,0.45,0.70,0.865,0.94,0.98,0.994,0.999,1])
    private static let longTravel = MotionCurve([0,0.088,0.212,0.487,0.692,0.821,0.898,0.944,0.968,0.986,0.993,1])
    private static let shortTravel = MotionCurve([0,0.143,0.329,0.685,0.883,0.971,1,1,1,1,1,1])
    // Compositor keyframes query the inverse thousands of times during one
    // reveal. Build a small monotone lookup once instead of bisecting for
    // every layer and every property on the main thread.
    private static let inverseLongSide = inverseSamples(longSide)
    private static let inversePlayback = inverseSamples(playback)
    private static func inverseSamples(_ curve: MotionCurve) -> [Double] {
        (0...256).map { sample in
            let p = Double(sample)/256
            if sample == 0 || sample == 256 { return p }
            let values = curve.values, times = MotionCurve.times
            var index = 0
            while index+1 < values.count-1 && p > values[index+1] { index += 1 }
            var low = times[index], high = times[index+1]
            for _ in 0..<12 {
                let middle = (low+high)/2
                if curve.value(middle) < p { low = middle } else { high = middle }
            }
            return (low+high)/2
        }
    }
    private static func time(for progress: Double) -> Double { inverse(progress,using:inverseLongSide) }
    private static func playbackTime(for progress: Double) -> Double { inverse(progress,using:inversePlayback) }
    private static func inverse(_ progress: Double, using samples: [Double]) -> Double {
        let p = min(1,max(0,progress))
        if p == 0 || p == 1 { return p }
        let position = p*256, index = min(255,Int(position)), fraction = position-Double(index)
        return samples[index]*(1-fraction)+samples[index+1]*fraction
    }
    static func motionProgress(_ fraction: Double, from: Double, to: Double) -> Double {
        let t = min(1,max(0,fraction))
        return playback.value(playbackTime(for:from)+(playbackTime(for:to)-playbackTime(for:from))*t)
    }
    static func motionDuration(from: Double, to: Double) -> TimeInterval {
        abs(playbackTime(for:to)-playbackTime(for:from))*duration
    }
    static func spatialTransform(progress: Double, size: NSSize, foreground: Bool) -> CATransform3D {
        let remaining = 1-min(1,max(0,progress))
        guard remaining > 0 else { return CATransform3DIdentity }
        let cx = size.width/2, cy = size.height/2
        var perspective = CATransform3DIdentity; perspective.m34 = -1/1100
        let angle = (foreground ? 1.5 : 2.4)*Double.pi/180*remaining
        let depth = (foreground ? 64.0 : 96.0)*remaining
        var pose = CATransform3DRotate(perspective,angle,1,0,0)
        pose = CATransform3DTranslate(pose,0,8*remaining,-depth)
        // Conjugate around the optical center without changing AppKit's anchor
        // or hit-test geometry. At rest the complete transform is identity.
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-cx,-cy,0),pose),CATransform3DMakeTranslation(cx,cy,0))
    }
    static func buttonTransform(progress: Double, size: NSSize, seed: NSRect, final: NSRect, foreground: Bool) -> CATransform3D {
        let p = min(1,max(0,progress))
        guard p < 1 else { return CATransform3DIdentity }
        // Progress has already passed through the damped response. Keep travel,
        // scale, depth and focus on that one clock; easing twice makes the panel
        // jump to almost full size before its contents have become visible.
        let travel = p
        let scale = min(1,seed.width/max(1,size.width))
        let s = scale+(1-scale)*travel
        let dx = (seed.midX-final.midX)*(1-travel)
        let dy = (seed.midY-final.midY)*(1-travel)
        var placement = CATransform3DMakeScale(s,s,1)
        placement.m41 = size.width*(1-s)/2+dx
        placement.m42 = size.height*(1-s)/2+dy
        return CATransform3DConcat(spatialTransform(progress:p,size:size,foreground:foreground),placement)
    }
    static func tiltedButtonTransform(progress: Double, size: NSSize, seed: NSRect, final: NSRect,
                                      flattenContent: Bool = false) -> CATransform3D {
        let p = min(1,max(0,progress)), remaining = 1-p
        guard remaining > 0 else { return CATransform3DIdentity }
        let direction = min(1,max(-1,(seed.midX-final.midX)/max(1,size.width/2)))
        var pose = CATransform3DIdentity
        // The reference's center travels on separate horizontal and vertical
        // tracks. Match those without changing the cached content's geometry.
        let tilt = 1-p*p*p*p
        let time = Self.time(for:p)
        let landscape = size.width >= size.height
        let travelX = (landscape ? longTravel : shortTravel).value(time)
        let travelY = (landscape ? shortTravel : longTravel).value(time)
        pose.m34 = -1/max(1100,size.width*1.15)
        pose = CATransform3DRotate(pose,-11*Double.pi/180*tilt,1,0,0)
        pose = CATransform3DRotate(pose,3*Double.pi/180*direction*tilt,0,1,0)
        pose = CATransform3DTranslate(pose,0,0,-80*remaining)
        let cx = size.width/2, cy = size.height/2
        pose = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-cx,-cy,0),pose),CATransform3DMakeTranslation(cx,cy,0))
        // The cached canvas is one plane. Give its contents the same visible
        // width and height as the outer contour instead of enlarging them
        // uniformly and clipping the overflowing icons at the mask edge.
        let shape = outline(progress:p,size:size,seed:seed)
        let scaleX = flattenContent ? shape.rect.width*shape.scale/max(1,size.width) : shape.scale
        let scaleY = flattenContent ? shape.rect.height*shape.scale/max(1,size.height) : shape.scale
        var placement = CATransform3DMakeScale(scaleX,scaleY,1)
        placement.m41 = cx*(1-scaleX)+(seed.midX-final.midX)*(1-travelX)
        placement.m42 = cy*(1-scaleY)+(seed.midY-final.midY)*(1-travelY)
        return CATransform3DConcat(pose,placement)
    }
    static func spatialOpacity(_ progress: Double, foreground: Bool) -> Double {
        let t = min(1,max(0,(progress-(foreground ? 0.10 : 0))/(foreground ? 0.90 : 0.82)))
        return t*t*(3-2*t)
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
    struct Outline {
        var rect: CGRect
        var radius: CGFloat
        var scale: CGFloat
    }
    static func outline(progress: Double, size: NSSize, seed: NSRect) -> Outline {
        let p = min(1,max(0,progress))
        let side = min(max(1,seed.width),min(size.width,size.height))
        // Start at the square button; the shorter dimension reaches full size
        // first, as it does in the reference. No overshoot at the destination.
        let shorter = shortSide.value(Self.time(for:p))
        let width = side+(size.width-side)*(size.width < size.height ? shorter : p)
        let height = side+(size.height-side)*(size.height < size.width ? shorter : p)
        let scale = max(width/max(1,size.width),height/max(1,size.height))
        let rect = CGRect(x:(size.width-width/scale)/2,y:(size.height-height/scale)/2,width:width/scale,height:height/scale)
        let release = cornerRelease.value(Self.time(for:p))
        let finalFraction = min(0.5,18/min(size.width,size.height))
        let roundness = 0.28*(1-release)+finalFraction*release
        let radius = min(width,height)*roundness/scale
        return Outline(rect:rect,radius:min(radius,min(rect.width,rect.height)/2),scale:scale)
    }
    static func maskTransform(progress: Double, size: NSSize, seed: NSRect, final: NSRect) -> CATransform3D {
        let rect = outline(progress:progress,size:size,seed:seed).rect
        return CATransform3DConcat(CATransform3DMakeTranslation(rect.minX,rect.minY,0),
            tiltedButtonTransform(progress:progress,size:size,seed:seed,final:final))
    }
    static func shadowTransform(progress: Double, size: NSSize, seed: NSRect, final: NSRect) -> CATransform3D {
        let rect = outline(progress:progress,size:size,seed:seed).rect
        let t = tiltedButtonTransform(progress:progress,size:size,seed:seed,final:final)
        let corners = [CGPoint(x:rect.minX,y:rect.minY),CGPoint(x:rect.maxX,y:rect.minY),CGPoint(x:rect.minX,y:rect.maxY),CGPoint(x:rect.maxX,y:rect.maxY)]
        let points = corners.map { p -> CGPoint in
            let w = p.x*t.m14+p.y*t.m24+t.m44
            return CGPoint(x:(p.x*t.m11+p.y*t.m21+t.m41)/w,y:(p.x*t.m12+p.y*t.m22+t.m42)/w)
        }
        let x = points.map(\.x), y = points.map(\.y)
        var pose = CATransform3DMakeScale((x.max()!-x.min()!)/size.width,(y.max()!-y.min()!)/size.height,1)
        pose.m41 = x.min()!; pose.m42 = y.min()!
        return pose
    }
    static func cardOpacity(_ progress: Double) -> Double {
        // Show the acceleration, not just its already-expanded tail.
        let p = min(1,max(0,progress/0.18))
        return p*p*(3-2*p)
    }
    static func stagedContentOpacity(_ progress: Double) -> Double {
        // Let the plate establish its depth before the grid becomes legible.
        // The same progress function plays backwards on dismissal.
        let t = min(1,max(0,(progress-0.52)/0.43))
        return t*t*(3-2*t)
    }
    static func contentScale(_ progress: Double) -> Double { 0.96+0.04*progress }
    static func contentOpacity(_ progress: Double) -> Double {
        let t = min(1,max(0,(progress-0.45)/0.55))
        return t*t*(3-2*t)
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
    // Only this common parent receives perspective; separate native backing
    // planes can otherwise intersect despite identical sibling transforms.
    private let motionView = ShelfRevealClipView()
    let outlineMask = CALayer()
    private var shadowRasterization: (enabled: Bool, scale: CGFloat)?
    var revealStyle: ShelfReveal.Style = .compositorTilt
    private var rasterizedSurface: (layer: CALayer, enabled: Bool, scale: CGFloat)?
    private var savedFocusFilters: [Any]?
    private var savedFocusUsesCI = false
    private var focusInstalled = false
    static let focusPath = "filters.shelfRevealFocus.inputRadius"
    var logicalSize: NSSize
    private var revealPlate: MaterialSurface?
    var keepsFlatSurface: Bool { (revealStyle == .flatScale || revealStyle == .softFocus) && revealPlate != nil }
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
    func revealHeader(over duration: TimeInterval) {
        let fade = min(duration,max(0.06,duration*0.28))
        setHeaderVisible(true,duration:fade,delay:duration-fade)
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
        if (revealStyle == .compositorTilt || revealStyle == .flatScale || revealStyle == .softFocus), !reduced {
            animateCompositor(fromProgress:fromOpacity,toProgress:toOpacity,duration:duration,final:destination ?? target,
                              seed:seedOrigin ?? (fromOpacity < toOpacity ? source : target),delay:delay)
            return
        }
        if revealStyle != .expansion, !reduced {
            animateSpatial(fromProgress:fromOpacity,toProgress:toOpacity,duration:duration,final:destination ?? target,seed:seedOrigin ?? (fromOpacity < toOpacity ? source : target),delay:delay)
            return
        }
        cancelDeparture()
        let final = destination ?? target
        guard let layer = canvas.layer else { return }
        // Read presentation values before touching model values, including on a
        // rapid reverse. Keep the same animation envelope until the final handoff.
        let previous = isRevealing ? layer.presentation() : nil
        let platePrevious = revealPlate?.layer?.presentation()
        let shadowPrevious = isRevealing ? softShadow.presentation() : nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.frame = NSRect(origin: .zero,size: logicalSize)
        canvas.layoutSubtreeIfNeeded()
        layer.anchorPoint = .zero
        let fromScale = reduced ? 1 : ShelfReveal.contentScale(fromOpacity)
        let toScale = reduced ? 1 : ShelfReveal.contentScale(toOpacity)
        func origin(_ scale: Double) -> NSPoint {
            NSPoint(x:final.minX+logicalSize.width*(1-scale)/2,
                    y:final.minY+logicalSize.height*(1-scale)/2)
        }
        let startPosition = previous?.position ?? origin(fromScale)
        let startScale = (previous?.value(forKeyPath:"transform.scale") as? Double) ?? fromScale
        let startOpacity = Double(previous?.opacity ?? Float(reduced ? fromOpacity : ShelfReveal.contentOpacity(fromOpacity)))
        layer.position = origin(toScale)
        layer.setAffineTransform(CGAffineTransform(scaleX:toScale,y:toScale))
        layer.opacity = Float(reduced ? toOpacity : ShelfReveal.contentOpacity(toOpacity))
        let fadeStart = ShelfReveal.contentOpacity(fromOpacity)
        let fadeEnd = ShelfReveal.contentOpacity(toOpacity)
        let contentFade: (Double) -> Double = { p in
            guard !reduced, abs(fadeEnd-fadeStart) > 0.0001 else { return p }
            return (ShelfReveal.contentOpacity(fromOpacity+(toOpacity-fromOpacity)*p)-fadeStart)/(fadeEnd-fadeStart)
        }
        let content = [motion("position",from:startPosition,to:layer.position,duration:duration),
                       motion("transform.scale",from:startScale,to:toScale,duration:duration),
                       motion("opacity",from:startOpacity,to:Double(layer.opacity),duration:duration,progress:contentFade)]
        layer.add(group(content,duration:duration,delay:delay),forKey:"shelf-reveal")
        updateShadowShape()
        let shadowPosition = shadowPrevious?.position ?? source.origin
        let shadowScale = (shadowPrevious?.value(forKeyPath:"transform.scale") as? NSNumber)?.doubleValue ?? Double(source.width/logicalSize.width)
        let shadowOpacity = shadowPrevious?.opacity ?? Float(fromOpacity)
        softShadow.position = target.origin
        softShadow.setAffineTransform(CGAffineTransform(scaleX:target.width/logicalSize.width,y:target.height/logicalSize.height))
        softShadow.opacity = Float(toOpacity)
        softShadow.add(group([motion("position",from:shadowPosition,to:target.origin,duration:duration),
                              motion("transform.scale",from:shadowScale,to:Double(target.width/logicalSize.width),duration:duration),
                              motion("opacity",from:Double(shadowOpacity),to:toOpacity,duration:duration)],duration:duration,delay:delay),forKey:"shelf-reveal")
        if !reduced {
            if revealPlate == nil {
                savedBorder = layer.borderWidth; savedBackground = layer.backgroundColor
                savedMaterialOpacity = canvas.material.layer?.opacity ?? 1
                let plate = MaterialSurface(frame:NSRect(origin:.zero,size:logicalSize))
                plate.wantsLayer = true; plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
                plate.material = canvas.material.material
                plate.renderingMode = canvas.material.renderingMode
                plate.tintColor = canvas.material.isHidden ? (savedBackground.flatMap { NSColor(cgColor:$0) } ?? .windowBackgroundColor) : canvas.material.tintColor
                plate.setShape(radius:18)
                plate.layer?.cornerRadius = 18; plate.layer?.cornerCurve = .continuous
                plate.layer?.borderWidth = 0; plate.layer?.zPosition = -0.5
                addSubview(plate,positioned:.below,relativeTo:canvas); revealPlate = plate
            }
            layer.borderWidth = 0; layer.backgroundColor = NSColor.clear.cgColor
            canvas.material.wantsLayer = true; canvas.material.layer?.opacity = 0
            if let plate = revealPlate?.layer {
                let seed = source.width/logicalSize.width, end = target.width/logicalSize.width
                let position = platePrevious?.position ?? source.origin
                let scale = (platePrevious?.value(forKeyPath:"transform.scale") as? Double) ?? seed
                let opacity = Double(platePrevious?.opacity ?? Float(fromOpacity))
                plate.anchorPoint = .zero; plate.position = target.origin
                plate.setAffineTransform(CGAffineTransform(scaleX:end,y:end)); plate.opacity = Float(toOpacity)
                plate.add(group([motion("position",from:position,to:target.origin,duration:duration),
                                 motion("transform.scale",from:scale,to:end,duration:duration),
                                 motion("opacity",from:opacity,to:toOpacity,duration:duration)],duration:duration,delay:delay),forKey:"shelf-reveal")
            }
            // Fade complete icons in as the plate grows. A moving hard mask
            // slices them along a visible rectangular edge during the reveal.

        }
        CATransaction.commit()
    }
    private func animateCompositor(fromProgress: Double, toProgress: Double, duration: TimeInterval, final: NSRect, seed: NSRect, delay: TimeInterval) {
        cancelDeparture()
        let flat = revealStyle == .flatScale
        func progress(_ time: Double) -> Double {
            flat ? ShelfReveal.flatProgress(time,from:fromProgress,to:toProgress)
                 : ShelfReveal.motionProgress(time,from:fromProgress,to:toProgress)
        }
        func outline(_ p: Double) -> ShelfReveal.Outline {
            flat ? ShelfReveal.Outline(rect:NSRect(origin:.zero,size:logicalSize),radius:18,scale:1)
                 : ShelfReveal.outline(progress:p,size:logicalSize,seed:seed)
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
            // These siblings stay flat; their common parent owns perspective.
            // The native backdrop must remain behind the cached artwork.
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
        outlineMask.anchorPoint = .zero; clipView.layer?.mask = flat && canvas.usesLiquidGlass ? nil : outlineMask
        let times = (0...90).map { Double($0)/90 }
        let fields: [WritableKeyPath<CATransform3D,CGFloat>] = [\.m11,\.m12,\.m13,\.m14,\.m21,\.m22,\.m23,\.m24,\.m31,\.m32,\.m33,\.m34,\.m41,\.m42,\.m43,\.m44]
        let initialOutline = outline(fromProgress)
        let endOutline = outline(toProgress)
        let plateLayer = revealPlate?.layer
        for (layer,old) in [(Optional(motionPlane),previousMotion),(plateLayer,previousPlate),(content,previous),(softShadow,previousShadow),(Optional(outlineMask),previousMask)] {
            guard let layer else { continue }
            let isContent = layer === content
            let isFlatChild = isContent || layer === plateLayer
            let isContainer = layer === motionPlane || layer === outlineMask
            func opacity(_ p: Double) -> Double {
                if isContainer { return 1 }
                if flat { return p }
                return isContent ? ShelfReveal.stagedContentOpacity(p) : ShelfReveal.cardOpacity(p)
            }
            func transform(_ p: Double) -> CATransform3D {
                if flat { return ShelfReveal.flatTransform(progress:p,size:logicalSize,seed:seed,final:final) }
                if layer === outlineMask { return ShelfReveal.maskTransform(progress:p,size:logicalSize,seed:seed,final:final) }
                // A cached, planar shadow stays behind the nested content. It
                // follows the projected envelope without re-blurring a new path.
                if layer === softShadow { return ShelfReveal.shadowTransform(progress:p,size:logicalSize,seed:seed,final:final) }
                return ShelfReveal.tiltedButtonTransform(progress:p,size:logicalSize,seed:seed,final:final,
                                                         flattenContent:true)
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
                let initialBounds = CGRect(origin:.zero,size:initialOutline.rect.size)
                let startBounds = old?.bounds ?? initialBounds
                let startRadius = old?.cornerRadius ?? initialOutline.radius
                layer.bounds = CGRect(origin:.zero,size:endOutline.rect.size)
                layer.cornerRadius = endOutline.radius
                for key in ["bounds","cornerRadius"] {
                    let animation = CAKeyframeAnimation(keyPath:key)
                    animation.keyTimes = trajectory.keyTimes
                    animation.values = times.map { time -> Any in
                        let p = progress(time)
                        let q = abs(toProgress-fromProgress) > 0.0001 ? (p-fromProgress)/(toProgress-fromProgress) : time
                        let outline = outline(p)
                        if key == "cornerRadius" { return outline.radius+(startRadius-initialOutline.radius)*(1-q) }
                        return NSValue(rect:CGRect(x:0,y:0,
                            width:outline.rect.width+(startBounds.width-initialBounds.width)*(1-q),
                            height:outline.rect.height+(startBounds.height-initialBounds.height)*(1-q)))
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
    private func animateSpatial(fromProgress: Double, toProgress: Double, duration: TimeInterval, final: NSRect, seed: NSRect, delay: TimeInterval) {
        cancelDeparture()
        guard let content = canvas.layer else { return }
        let contentPrevious = isRevealing ? content.presentation() : nil
        let platePrevious = revealPlate?.layer?.presentation()
        let shadowPrevious = isRevealing ? softShadow.presentation() : nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.frame = NSRect(origin:.zero,size:logicalSize); canvas.layoutSubtreeIfNeeded()
        if revealPlate == nil {
            savedBorder = content.borderWidth; savedBackground = content.backgroundColor
            savedMaterialOpacity = canvas.material.layer?.opacity ?? 1
            let plate = MaterialSurface(frame:NSRect(origin:.zero,size:logicalSize))
            plate.wantsLayer = true; plate.appearance = canvas.usesLiquidGlass ? canvas.appearance : canvas.effectiveAppearance
            plate.material = canvas.material.material
            plate.tintColor = canvas.material.isHidden ? (savedBackground.flatMap { NSColor(cgColor:$0) } ?? .windowBackgroundColor) : canvas.material.tintColor
            plate.renderingMode = canvas.material.renderingMode
            plate.setShape(radius:18)
            plate.layer?.cornerRadius = 18; plate.layer?.cornerCurve = .continuous
            plate.layer?.borderWidth = 0; plate.layer?.zPosition = -0.5
            addSubview(plate,positioned:.below,relativeTo:canvas); revealPlate = plate
        }
        content.borderWidth = 0; content.backgroundColor = NSColor.clear.cgColor
        canvas.material.wantsLayer = true; canvas.material.layer?.opacity = 0
        if !focusInstalled, let filter = CIFilter(name:"CIGaussianBlur") {
            savedFocusFilters = content.filters; savedFocusUsesCI = canvas.layerUsesCoreImageFilters
            filter.name = "shelfRevealFocus"; filter.setValue(0,forKey:kCIInputRadiusKey)
            canvas.layerUsesCoreImageFilters = true
            content.filters = (content.filters ?? [])+[filter]; focusInstalled = true
        }
        func pose(_ layer: CALayer, previous: CALayer?, foreground: Bool) -> [CAAnimation] {
            func transform(_ p: Double) -> CATransform3D {
                if revealStyle == .buttonSpatial {
                    return ShelfReveal.buttonTransform(progress:p,size:logicalSize,seed:seed,final:final,foreground:foreground)
                }
                return ShelfReveal.spatialTransform(progress:p,size:logicalSize,foreground:foreground)
            }
            func opacity(_ p: Double) -> Double {
                // Match the original spatial reveal's continuous fade so motion
                // is visible from the beginning, without a late opacity surge.
                if revealStyle == .buttonSpatial { return min(1,max(0,p)) }
                return ShelfReveal.spatialOpacity(p,foreground:foreground)
            }
            let nominalStart = transform(fromProgress)
            let start = previous?.transform ?? nominalStart
            let end = transform(toProgress)
            let startOpacity = Double(previous?.opacity ?? Float(opacity(fromProgress)))
            let endOpacity = opacity(toProgress)
            layer.anchorPoint = .zero; layer.position = final.origin
            layer.transform = end; layer.opacity = Float(endOpacity)
            if revealStyle != .buttonSpatial {
                return [motion("transform",from:NSValue(caTransform3D:start),to:NSValue(caTransform3D:end),duration:duration),
                        motion("opacity",from:startOpacity,to:endOpacity,duration:duration)]
            }
            let times = (0...90).map { Double($0)/90 }
            let trajectory = CAKeyframeAnimation(keyPath:"transform")
            trajectory.keyTimes = times.map { NSNumber(value:$0) }
            trajectory.values = times.map { time in
                let q = ShelfReveal.ease(time)
                var value = transform(fromProgress+(toProgress-fromProgress)*q)
                // Interrupted transitions begin at the live compositor pose.
                // Fade the deviation from the canonical path to zero at rest.
                let fields: [WritableKeyPath<CATransform3D,CGFloat>] = [\.m11,\.m12,\.m13,\.m14,\.m21,\.m22,\.m23,\.m24,\.m31,\.m32,\.m33,\.m34,\.m41,\.m42,\.m43,\.m44]
                for field in fields { value[keyPath:field] += (start[keyPath:field]-nominalStart[keyPath:field])*(1-q) }
                return NSValue(caTransform3D:value)
            }
            trajectory.duration = duration; trajectory.calculationMode = .linear
            let fade = CAKeyframeAnimation(keyPath:"opacity")
            fade.keyTimes = trajectory.keyTimes
            fade.values = times.map { time in
                let q = ShelfReveal.ease(time)
                return opacity(fromProgress+(toProgress-fromProgress)*q)+(startOpacity-opacity(fromProgress))*(1-q)
            }
            fade.duration = duration; fade.calculationMode = .linear
            return [trajectory,fade]
        }
        var contentMotions = pose(content,previous:contentPrevious,foreground:true)
        if focusInstalled {
            let start = (contentPrevious?.value(forKeyPath:Self.focusPath) as? NSNumber)?.doubleValue ?? 9*(1-fromProgress)
            let end = 9*(1-toProgress)
            content.setValue(end,forKeyPath:Self.focusPath)
            contentMotions.append(motion(Self.focusPath,from:start,to:end,duration:duration))
        }
        content.add(group(contentMotions,duration:duration,delay:delay),forKey:"shelf-reveal")
        updateShadowShape()
        softShadow.add(group(pose(softShadow,previous:shadowPrevious,foreground:false),duration:duration,delay:delay),forKey:"shelf-reveal")
        if let plate = revealPlate?.layer {
            plate.add(group(pose(plate,previous:platePrevious,foreground:false),duration:duration,delay:delay),forKey:"shelf-reveal")
            // Feather the plate itself while it approaches. The app grid remains
            // unmasked, avoiding the rectangular slicing seen in earlier reveals.
            if plate.mask == nil {
                let horizontal = CAGradientLayer(), vertical = CAGradientLayer()
                horizontal.mask = vertical; plate.mask = horizontal
                for (mask,axis) in [(horizontal,true),(vertical,false)] {
                    mask.frame = NSRect(origin:.zero,size:logicalSize)
                    mask.colors = [NSColor.clear.cgColor,NSColor.white.cgColor,NSColor.white.cgColor,NSColor.clear.cgColor]
                    mask.startPoint = axis ? CGPoint(x:0,y:0.5) : CGPoint(x:0.5,y:0)
                    mask.endPoint = axis ? CGPoint(x:1,y:0.5) : CGPoint(x:0.5,y:1)
                }
            }
            if let horizontal = plate.mask as? CAGradientLayer, let vertical = horizontal.mask as? CAGradientLayer {
                for (mask,extent) in [(horizontal,logicalSize.width),(vertical,logicalSize.height)] {
                    func stops(_ p: Double) -> [NSNumber] {
                        let width = 12*pow(1-min(1,max(0,p)),2)/max(1,extent)
                        return [0,NSNumber(value:width),NSNumber(value:1-width),1]
                    }
                    let start = (mask.presentation() as? CAGradientLayer)?.locations ?? stops(fromProgress)
                    mask.locations = stops(toProgress)
                    mask.add(group([motion("locations",from:start,to:stops(toProgress),duration:duration)],duration:duration,delay:delay),forKey:"shelf-reveal")
                }
            }
        }
        CATransaction.commit()
    }
    private func motion(_ path: String, from: Any, to: Any, duration: TimeInterval, progress: ((Double) -> Double)? = nil) -> CAKeyframeAnimation {
        // Basic property interpolation with spring-shaped key times keeps all
        // channels synchronized, including rounded bounds and interrupted poses.
        let animation = CAKeyframeAnimation(keyPath:path)
        let steps = 90
        let times = (0...steps).map { Double($0)/Double(steps) }
        animation.keyTimes = times.map { NSNumber(value:$0) }
        func interpolate(_ p: Double) -> Any {
            if let a = from as? NSNumber, let b = to as? NSNumber { return a.doubleValue+(b.doubleValue-a.doubleValue)*p }
            if let a = from as? [NSNumber], let b = to as? [NSNumber] {
                return zip(a,b).map { NSNumber(value:$0.doubleValue+($1.doubleValue-$0.doubleValue)*p) }
            }
            if path == "transform", let a = from as? NSValue, let b = to as? NSValue {
                let a = a.caTransform3DValue, b = b.caTransform3DValue
                var t = CATransform3DIdentity
                t.m11 = a.m11+(b.m11-a.m11)*p
                t.m12 = a.m12+(b.m12-a.m12)*p
                t.m13 = a.m13+(b.m13-a.m13)*p
                t.m14 = a.m14+(b.m14-a.m14)*p
                t.m21 = a.m21+(b.m21-a.m21)*p
                t.m22 = a.m22+(b.m22-a.m22)*p
                t.m23 = a.m23+(b.m23-a.m23)*p
                t.m24 = a.m24+(b.m24-a.m24)*p
                t.m31 = a.m31+(b.m31-a.m31)*p
                t.m32 = a.m32+(b.m32-a.m32)*p
                t.m33 = a.m33+(b.m33-a.m33)*p
                t.m34 = a.m34+(b.m34-a.m34)*p
                t.m41 = a.m41+(b.m41-a.m41)*p
                t.m42 = a.m42+(b.m42-a.m42)*p
                t.m43 = a.m43+(b.m43-a.m43)*p
                t.m44 = a.m44+(b.m44-a.m44)*p
                return NSValue(caTransform3D:t)
            }
            if let a = from as? CGPoint, let b = to as? CGPoint {
                return NSValue(point:NSPoint(x:a.x+(b.x-a.x)*p,y:a.y+(b.y-a.y)*p))
            }
            if let a = from as? CGRect, let b = to as? CGRect {
                return NSValue(rect:NSRect(x:a.minX+(b.minX-a.minX)*p,y:a.minY+(b.minY-a.minY)*p,
                                          width:a.width+(b.width-a.width)*p,height:a.height+(b.height-a.height)*p))
            }
            preconditionFailure("Unsupported reveal property: \(path)")
        }
        animation.values = times.map { interpolate(progress?(ShelfReveal.ease($0)) ?? ShelfReveal.ease($0)) }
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
