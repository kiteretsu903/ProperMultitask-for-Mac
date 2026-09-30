import AppKit

private final class ShelfGeniePlane: NSView {
    override var isFlipped: Bool { true }
}

/// Keep live behind-window blur out of the rasterized mesh. Its outline follows
/// the same CA timeline while the existing prepared content/shadow moves as one.
@MainActor final class ShelfGenieSurface: NSView {
    let backdrop = MaterialSurface()
    let backdropMask = CAShapeLayer()
    private let plane = ShelfGeniePlane()
    private weak var host: ShelfRevealHost?
    var revealHost: ShelfRevealHost? { host }
    private var savedBackdrop = true
    var motionLayer: CALayer { plane.layer! }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true
        backdrop.wantsLayer = true; backdrop.tintColor = .clear
        backdrop.layer?.mask = backdropMask
        plane.wantsLayer = true; plane.clipsToBounds = false
        addSubview(backdrop); addSubview(plane)
    }
    required init?(coder: NSCoder) { fatalError() }
    func prepare(host: ShelfRevealHost, source: CGRect, viewport: CGRect, scale: CGFloat) {
        if self.host !== host {
            savedBackdrop = host.canvas.material.backdropVisible
            self.host = host
        }
        frame = CGRect(origin:.zero,size:viewport.size)
        backdrop.frame = bounds; plane.frame = bounds
        backdrop.appearance = host.canvas.usesLiquidGlass ? host.canvas.appearance : host.canvas.effectiveAppearance
        backdrop.material = host.canvas.material.material
        backdrop.renderingMode = host.canvas.material.renderingMode
        backdrop.isHidden = host.canvas.material.isHidden || !savedBackdrop
        host.canvas.material.setBackdropVisible(false)
        host.autoresizingMask = []
        if host.superview !== plane { plane.addSubview(host) }
        host.frame = CGRect(x:source.minX-viewport.minX,y:viewport.maxY-source.maxY,width:source.width,height:source.height)
        host.present(CGRect(origin:.zero,size:host.logicalSize))
        motionLayer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { motionLayer.preferredDynamicRange = .standard }
        motionLayer.rasterizationScale = scale
        // A cached native Glass backing can be black until rasterization ends.
        // Keep Glass controls/folders live for the entire mesh animation.
        motionLayer.shouldRasterize = !host.canvas.usesLiquidGlass
    }
    func refreshBackdrop() {
        guard let host else { return }
        backdrop.appearance = host.canvas.usesLiquidGlass ? host.canvas.appearance : host.canvas.effectiveAppearance
        backdrop.material = host.canvas.material.material
        backdrop.renderingMode = host.canvas.material.renderingMode
        if host.canvas.usesLiquidGlass { motionLayer.shouldRasterize = false }
        backdrop.isHidden = host.canvas.material.isHidden || !savedBackdrop
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshBackdrop()
    }
    func settled() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        motionLayer.shouldRasterize = false
        CATransaction.commit()
    }
    func detach() {
        host?.canvas.material.setBackdropVisible(savedBackdrop)
        host?.removeFromSuperview(); host?.autoresizingMask = [.width,.height]
        host = nil; motionLayer.shouldRasterize = false
        backdropMask.removeAllAnimations(); backdropMask.path = nil
    }
}
