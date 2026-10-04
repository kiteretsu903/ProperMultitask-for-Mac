import AppKit
import CoreImage

/// A reversible pose of the existing launch-departure visual. No animation
/// clock runs while fingers move; the native window stays at its final frame.
@MainActor final class ShelfGestureFade {
    private struct Saved {
        let view: NSView, layer: CALayer
        let transform: CATransform3D, opacity: Float, filters: [Any]?, mask: CALayer?
        let usesCI: Bool
    }
    private let reduced: Bool
    private let plane: NSView
    private let material: NSView?
    private var saved: [Saved] = []
    private var horizontal: CAGradientLayer?, vertical: CAGradientLayer?
    private let path = "filters.shelfGestureDefocus.inputRadius"
    init(canvas: ShelfCanvas, reduced: Bool, surface: ShelfGlassDepartureSurface? = nil) {
        self.reduced = reduced; plane = surface?.foreground ?? canvas; material = surface?.material
        for view in [plane,material].compactMap({ $0 }) {
            guard let layer = view.layer else { continue }
            saved.append(.init(view:view,layer:layer,transform:layer.transform,opacity:layer.opacity,
                               filters:layer.filters,mask:layer.mask,usesCI:view.layerUsesCoreImageFilters))
        }
        if !reduced, !canvas.usesLiquidGlass || surface != nil, let layer = plane.layer,
           let filter = CIFilter(name:"CIGaussianBlur") {
            filter.name = "shelfGestureDefocus"; filter.setValue(0,forKey:kCIInputRadiusKey)
            plane.layerUsesCoreImageFilters = true; layer.filters = (layer.filters ?? [])+[filter]
            let h = CAGradientLayer(), v = CAGradientLayer()
            for (mask,x) in [(h,true),(v,false)] {
                mask.frame = layer.bounds
                mask.colors = [NSColor.clear.cgColor,NSColor.white.cgColor,NSColor.white.cgColor,NSColor.clear.cgColor]
                mask.startPoint = x ? .init(x:0,y:0.5) : .init(x:0.5,y:0)
                mask.endPoint = x ? .init(x:1,y:0.5) : .init(x:0.5,y:1)
            }
            h.mask = v; layer.mask = h; horizontal = h; vertical = v
        }
    }
    static func sample(_ values: [Double], departure: Double) -> Double {
        let t = min(1,max(0,departure)), times = [0.0,0.30,0.68,1.0]
        let i = min(2,times.dropFirst().prefix { t > $0 }.count)
        let u = (t-times[i])/(times[i+1]-times[i])
        return values[i]+(values[i+1]-values[i])*u
    }
    private static func centered(_ pose: CATransform3D, on layer: CALayer) -> CATransform3D {
        let x = layer.bounds.width*(0.5-layer.anchorPoint.x), y = layer.bounds.height*(0.5-layer.anchorPoint.y)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x,-y,0),pose),CATransform3DMakeTranslation(x,y,0))
    }
    func apply(visibility: Double) {
        let v = min(1,max(0,visibility)), p = 1-v
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let alpha = Float(reduced ? v : Self.sample([1,0.94,0.42,0],departure:p))
        if let layer = plane.layer {
            layer.opacity = alpha
            if !reduced {
                if horizontal != nil {
                    var pose = CATransform3DIdentity; pose.m34 = -1/900
                    layer.transform = Self.centered(CATransform3DTranslate(pose,0,0,-Self.sample([0,16,60,120],departure:p)),on:layer)
                    layer.setValue(Self.sample([0,4,16,28],departure:p),forKeyPath:path)
                    let width = Self.sample([0,18,65,110],departure:p)
                    for (mask,extent) in [(horizontal,layer.bounds.width),(vertical,layer.bounds.height)] {
                        let inset = min(0.45,width/max(1,extent)); mask?.locations = [0,NSNumber(value:inset),NSNumber(value:1-inset),1]
                    }
                } else {
                    let scale = Self.sample([1,0.99,0.965,0.94],departure:p)
                    layer.transform = Self.centered(CATransform3DMakeScale(scale,scale,1),on:layer)
                }
            }
        }
        if let layer = material?.layer {
            layer.opacity = alpha
            if !reduced {
                let scale = Self.sample([1,0.99,0.965,0.94],departure:p)
                layer.transform = Self.centered(CATransform3DMakeScale(scale,scale,1),on:layer)
            }
        }
        CATransaction.commit()
    }
    func cancel() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for state in saved {
            state.layer.transform = state.transform; state.layer.opacity = state.opacity
            state.layer.filters = state.filters; state.layer.mask = state.mask
            state.view.layerUsesCoreImageFilters = state.usesCI
        }
        saved = []; horizontal = nil; vertical = nil; CATransaction.commit()
    }
}
