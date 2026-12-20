import AppKit

/// Launch-only surface: ordinary SDR foreground can defocus into depth while
/// a separate native Glass background remains live and unfiltered. The original
/// canvas and field editor stay attached until cancellation or the next reveal.
@MainActor final class ShelfGlassDepartureSurface: NSView {
    let material: MaterialSurface
    let nativeBackdrop: NSView?
    let foreground = NSView()
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    init?(canvas: ShelfCanvas, backing: MaterialSurface, nativeBackdrop: NSView? = nil) {
        let alpha = canvas.alphaValue, hidden = canvas.isHidden
        let materialHidden = canvas.material.isHidden
        let callback = canvas.materialAppearanceChanged
        canvas.materialAppearanceChanged = nil
        canvas.alphaValue = 1; canvas.isHidden = false
        canvas.motionMaterialFallback = true
        canvas.material.isHidden = true
        let rep = canvas.bitmapImageRepForCachingDisplay(in:canvas.bounds)
        if let rep { canvas.cacheDisplay(in:canvas.bounds,to:rep) }
        canvas.motionMaterialFallback = false
        canvas.material.isHidden = materialHidden
        canvas.alphaValue = alpha; canvas.isHidden = hidden
        canvas.materialAppearanceChanged = callback
        guard let rep else { return nil }
        guard let image = rep.cgImage else { return nil }
        material = backing; self.nativeBackdrop = nativeBackdrop
        super.init(frame:canvas.frame)
        wantsLayer = true; clipsToBounds = false
        layer?.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { layer?.preferredDynamicRange = .standard }
        appearance = canvas.effectiveAppearance
        foreground.frame = bounds; foreground.autoresizingMask = [.width,.height]
        foreground.wantsLayer = true; foreground.layer?.contentsFormat = .RGBA8Uint
        foreground.layer?.contents = image; foreground.layer?.contentsGravity = .resize
        foreground.layer?.contentsScale = canvas.window?.backingScaleFactor ?? 2
        if #available(macOS 26.0, *) { foreground.layer?.preferredDynamicRange = .standard }
        addSubview(foreground)
        setAccessibilityElement(false); setAccessibilityHidden(true)
    }
    required init?(coder:NSCoder) { fatalError() }
}

@MainActor final class ShelfGlassDepartureHandoff {
    static let animationKey = "glass-launch-handoff"
    let canvas: ShelfCanvas
    let surface: ShelfGlassDepartureSurface
    private let foregroundState: [(NSView,CGFloat)]
    init?(canvas: ShelfCanvas, backing: MaterialSurface, nativeBackdrop: NSView? = nil) {
        guard canvas.usesLiquidGlass, let parent = canvas.superview,
              let surface = ShelfGlassDepartureSurface(canvas:canvas,backing:backing,nativeBackdrop:nativeBackdrop) else { return nil }
        self.canvas = canvas; self.surface = surface
        foregroundState = canvas.subviews.filter { $0 !== canvas.material }.map { ($0,$0.alphaValue) }
        parent.addSubview(surface,positioned:.above,relativeTo:canvas)
        surface.alphaValue = 0
    }
    func begin(duration: TimeInterval) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (view,start,end) in foregroundState.map({ ($0.0,Float($0.1),Float(0)) })+[(surface as NSView,Float(0),Float(1))] {
            view.alphaValue = CGFloat(end)
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = start; fade.toValue = end; fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            ShelfMotionRate.configure(fade)
            view.layer?.add(fade,forKey:Self.animationKey)
        }
        CATransaction.commit()
    }

    func cancel() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (view,alpha) in foregroundState {
            view.layer?.removeAnimation(forKey:Self.animationKey); view.alphaValue = alpha
        }
        surface.removeFromSuperview()
        CATransaction.commit()
    }
}
