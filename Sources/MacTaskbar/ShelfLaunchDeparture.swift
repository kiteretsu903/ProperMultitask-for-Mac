import AppKit
import CoreImage

/// Ordinary foreground diffuses into depth; Glass backgrounds stay live and unfiltered.
@MainActor final class ShelfLaunchDeparture {
    static let duration: TimeInterval = 0.32 / 1.2
    static let animationKey = "shelf-launch-depth"
    static let planeKey = "shelf-launch-plane"
    static let blurPath = "filters.shelfLaunchDefocus.inputRadius"
    private let canvas: ShelfCanvas
    private weak var window: NSWindow?
    private let hadShadow: Bool
    private var cancelled = false
    private var headerLead: TimeInterval = 0
    private struct SavedLayer {
        let view: NSView
        let layer: CALayer
        let transform: CATransform3D
        let anchor: CGPoint
        let position: CGPoint
        let opacity: Float
        let borderColor: CGColor?
        let backgroundColor: CGColor?
        let mask: CALayer?
        let filters: [Any]?
        let usesCoreImage: Bool
    }
    private var saved: [SavedLayer] = []

    init(canvas: ShelfCanvas, reduced: Bool, speed: Double = 1, lead: TimeInterval = 0, elapsed: TimeInterval = 0, motionView: ShelfGlassDepartureSurface? = nil, nativeBackdrop: NSView? = nil, completion: @escaping () -> Void) {
        self.canvas = canvas; window = canvas.window; hadShadow = canvas.window?.hasShadow ?? false
        let plane: NSView = motionView?.foreground ?? canvas
        guard let surface = plane.layer else { completion(); return }
        let rate = max(1,speed)
        let totalDuration = max(0.05,(reduced ? 0.10 : Self.duration) / rate-elapsed)
        let prelude = min(lead,totalDuration*0.3)
        let duration = totalDuration-prelude
        headerLead = prelude
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, !self.cancelled else { return }
                completion()
            }
        }
        remember(plane,layer:surface)
        if let material = motionView?.nativeBackdrop ?? nativeBackdrop ?? motionView?.material, let backing = material.layer {
            remember(material,layer:backing)
            let poses = Self.sampled([1.0,0.99,0.965,0.94]).map {
                NSValue(caTransform3D:Self.centered(CATransform3DMakeScale($0,$0,1),on:backing))
            }
            var motions: [CAAnimation] = [keyframes("opacity",Self.sampled([1,0.94,0.42,0]),duration:duration)]
            if !reduced {
                backing.transform = poses.last!.caTransform3DValue
                motions.append(keyframes("transform",poses,duration:duration))
            }
            backing.opacity = 0
            backing.add(group(motions,duration:duration),forKey:Self.animationKey)
        }
        surface.removeAnimation(forKey:"shelf-reveal")
        var motions: [CAAnimation] = [keyframes("opacity",Self.sampled([Double(surface.opacity),0.94,0.42,0]),duration:duration)]
        if !reduced && canvas.usesLiquidGlass && motionView == nil {
            // Core Image filters, feather masks and perspective on a native Glass
            // ancestor produce a black intermediate backing. Keep its live
            // backdrop sampling and animate only opacity and a small planar scale.
            window?.hasShadow = false
            let poses = Self.sampled([1.0,0.99,0.965,0.94]).map {
                NSValue(caTransform3D:Self.centered(CATransform3DMakeScale($0,$0,1),on:surface))
            }
            surface.transform = poses.last!.caTransform3DValue
            motions.append(keyframes("transform",poses,duration:duration))
        } else if !reduced {
            window?.hasShadow = false
            if let border = surface.borderColor {
                let clear = border.copy(alpha:0)!
                motions.append(fade("borderColor",from:border,to:clear,duration:0.055 / 1.2 / rate))
                surface.borderColor = clear
            }
            // One optical center keeps the plate, live material and all controls
            // together. Its boundary defocuses with the content instead of becoming
            // a crisp, shrinking card. No NSView layout changes during departure.
            let poses = Self.sampled([0.0,16,60,120]).map { depth -> NSValue in
                var perspective = CATransform3DIdentity; perspective.m34 = -1/900
                return NSValue(caTransform3D:Self.centered(CATransform3DTranslate(perspective,0,0,-depth),on:surface))
            }
            surface.transform = poses.last!.caTransform3DValue
            motions.append(keyframes("transform",poses,duration:duration))
            softenBoundary(surface,duration:duration)
            if installBlur(on:plane,layer:surface,radius:28) {
                motions.append(keyframes(Self.blurPath,Self.sampled([0,4,16,28]),duration:duration))
            }
            // Additional content defocus expands the icon's color footprint while
            // the overall plane recedes. Background and icons remain one exit.
            for view in (motionView == nil ? [canvas.scroll,canvas.heading] : []) where !view.isHidden {
                guard let layer = view.layer else { continue }
                remember(view,layer:layer)
                if installBlur(on:view,layer:layer,radius:26) {
                    layer.add(group([keyframes(Self.blurPath,Self.sampled([0,3,14,26]),duration:duration)],duration:duration),forKey:Self.animationKey)
                }
            }
        }
        surface.opacity = 0
        surface.add(group(motions,duration:duration),forKey:Self.animationKey)
        CATransaction.commit()
    }

    /// AppKit owns a view-backed layer's anchor and position and can restore them
    /// during display. Conjugate the pose around its optical center instead of
    /// changing that geometry; otherwise the snapshot shrinks toward its origin.
    private static func centered(_ pose: CATransform3D, on layer: CALayer) -> CATransform3D {
        let x = layer.bounds.width*(0.5-layer.anchorPoint.x)
        let y = layer.bounds.height*(0.5-layer.anchorPoint.y)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x,-y,0),pose),
                                  CATransform3DMakeTranslation(x,y,0))
    }

    private func softenBoundary(_ surface: CALayer, duration: TimeInterval) {
        // Feather inward so native material clipping cannot leave a hard outline.
        // Orthogonal gradient masks multiply their alpha, including at corners.
        let horizontal = CAGradientLayer(), vertical = CAGradientLayer()
        for (mask,axis) in [(horizontal,true),(vertical,false)] {
            mask.frame = surface.bounds
            mask.colors = [NSColor.clear.cgColor,NSColor.white.cgColor,NSColor.white.cgColor,NSColor.clear.cgColor]
            mask.startPoint = axis ? CGPoint(x:0,y:0.5) : CGPoint(x:0.5,y:0)
            mask.endPoint = axis ? CGPoint(x:1,y:0.5) : CGPoint(x:0.5,y:1)
            let extent = axis ? surface.bounds.width : surface.bounds.height
            let stops = Self.sampled([0.0,18,65,110]).map { width -> [NSNumber] in
                let inset = min(0.45,width/max(1,extent))
                return [0,NSNumber(value:inset),NSNumber(value:1-inset),1]
            }
            mask.locations = stops.last
            mask.add(group([keyframes("locations",stops,duration:duration)],duration:duration),forKey:Self.animationKey)
        }
        horizontal.mask = vertical; surface.mask = horizontal
    }

    private func installBlur(on view: NSView, layer: CALayer, radius: Double) -> Bool {
        guard let filter = CIFilter(name:"CIGaussianBlur") else { return false }
        filter.name = "shelfLaunchDefocus"; filter.setValue(0,forKey:kCIInputRadiusKey)
        view.layerUsesCoreImageFilters = true
        layer.filters = (layer.filters ?? [])+[filter]
        layer.setValue(radius,forKeyPath:Self.blurPath)
        return true
    }

    private func remember(_ view: NSView, layer: CALayer) {
        guard !saved.contains(where:{ $0.layer === layer }) else { return }
        saved.append(SavedLayer(view:view,layer:layer,transform:layer.transform,anchor:layer.anchorPoint,
                                position:layer.position,opacity:layer.opacity,borderColor:layer.borderColor,
                                backgroundColor:layer.backgroundColor,mask:layer.mask,filters:layer.filters,usesCoreImage:view.layerUsesCoreImageFilters))
    }
    private func fade(_ path: String, from: Any, to: Any, duration: TimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath:path)
        animation.fromValue = from; animation.toValue = to; animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name:.easeOut)
        animation.fillMode = .forwards; animation.isRemovedOnCompletion = false
        return animation
    }
    private static let knotTimes = [0.0, 0.30, 0.68, 1.0]
    private static let sampleCount = 33
    private static let sampleKeyTimes = (0..<sampleCount).map { NSNumber(value:Double($0)/Double(sampleCount-1)) }
    private static func sampled(_ y: [Double]) -> [Double] {
        precondition(y.count == 4)
        let x = knotTimes
        let h0 = x[1]-x[0], h1 = x[2]-x[1], h2 = x[3]-x[2]
        let d0 = (y[1]-y[0])/h0, d1 = (y[2]-y[1])/h1, d2 = (y[3]-y[2])/h2
        func interior(_ da: Double, _ db: Double, _ ha: Double, _ hb: Double) -> Double {
            guard da*db > 0 else { return 0 }
            let w1 = 2*hb+ha, w2 = hb+2*ha
            return (w1+w2)/(w1/da+w2/db)
        }
        let m = [d0, interior(d0,d1,h0,h1), interior(d1,d2,h1,h2), d2]
        return (0..<sampleCount).map { step in
            let t = Double(step)/Double(sampleCount-1)
            let i = t < x[1] ? 0 : (t < x[2] ? 1 : 2)
            let h = x[i+1]-x[i], s = (t-x[i])/h, s2 = s*s, s3 = s2*s
            return (2*s3-3*s2+1)*y[i] + (s3-2*s2+s)*h*m[i] + (-2*s3+3*s2)*y[i+1] + (s3-s2)*h*m[i+1]
        }
    }
    private func keyframes(_ path: String, _ values: [Any], duration: TimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath:path)
        animation.values = values; animation.keyTimes = Self.sampleKeyTimes
        animation.duration = duration; animation.calculationMode = .linear
        return animation
    }
    private func group(_ animations: [CAAnimation], duration: TimeInterval) -> CAAnimationGroup {
        let group = CAAnimationGroup(); group.animations = animations; group.duration = duration
        group.timingFunction = CAMediaTimingFunction(controlPoints:0.25,0,0.45,1)
        group.fillMode = .both; group.isRemovedOnCompletion = false
        ShelfMotionRate.configure(group)
        guard headerLead > 0 else { return group }
        group.beginTime = headerLead
        let timeline = CAAnimationGroup()
        timeline.animations = [group]; timeline.duration = headerLead+duration
        timeline.fillMode = .both; timeline.isRemovedOnCompletion = false
        ShelfMotionRate.configure(timeline)
        return timeline
    }
    /// Called while hidden, or before a new reveal. Invalidates the old completion.
    func cancel() {
        guard !cancelled else { return }; cancelled = true
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for state in saved.reversed() {
            state.layer.removeAnimation(forKey:Self.animationKey)
            state.layer.removeAnimation(forKey:Self.planeKey)
            state.layer.transform = state.transform; state.layer.anchorPoint = state.anchor
            state.layer.position = state.position; state.layer.opacity = state.opacity
            state.layer.borderColor = state.borderColor; state.layer.backgroundColor = state.backgroundColor
            state.layer.mask = state.mask
            state.layer.filters = state.filters; state.view.layerUsesCoreImageFilters = state.usesCoreImage
        }
        window?.hasShadow = hadShadow
        saved.removeAll(); CATransaction.commit()
    }
}
