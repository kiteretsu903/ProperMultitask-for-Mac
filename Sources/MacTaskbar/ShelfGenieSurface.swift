import AppKit
import SwiftUI

@available(macOS 26.0, *) private final class ShelfGlassOutline: ObservableObject {
    @Published var path = Path()
}
@available(macOS 26.0, *) private struct ShelfGlassShape: Shape {
    let outline: Path
    func path(in rect: CGRect) -> Path { outline }
}
@available(macOS 26.0, *) private struct ShelfGlassMaterial: View {
    @ObservedObject var state: ShelfGlassOutline
    var body: some View {
        Color.clear.glassEffect(.regular,in:ShelfGlassShape(outline:state.path))
    }
}

@available(macOS 26.0, *) private final class ShelfNativeGlassPlate: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
private final class ShelfGeniePlane: NSView {
    override var isFlipped: Bool { true }
}

@MainActor final class ShelfGenieSurface: NSView {
    let backdrop = MaterialSurface()
    let backdropMask = CAShapeLayer()
    private let plane = ShelfGeniePlane()
    private let shadowPlane = ShelfGeniePlane()
    private let shadowCoordinates = ShelfGeniePlane()
    private weak var host: ShelfRevealHost?
    var revealHost: ShelfRevealHost? { host }
    private var savedBackdrop = true
    private var pageOptics: [ShelfPageOpticalPlayback] = []
    private var mainPlate: (outline: CGPath, view: NSView, update: (CGPath, Bool) -> Void, refreshAppearance: () -> Void)?
    private var restoreMainOptics: (() -> Void)?
    private var controlsPrepared = false
    var nativeBackdrop: NSView? { mainPlate?.view }
    /// The rendered contour's bounds, independent of its native carrier.
    var nativeBackdropMaterialFrame: CGRect? {
        guard #available(macOS 26.0,*), let plate = mainPlate?.view,
              let native = plate.subviews.first as? NSHostingView<ShelfGlassMaterial> else { return nil }
        let base = plate.convert(native.rootView.state.path.boundingRect,to:self)
        guard !gestureBackdropPose.isIdentity else { return base }
        let t = CGAffineTransform(translationX:-mainBodyOrigin.x,y:-mainBodyOrigin.y)
            .concatenating(gestureBackdropPose)
            .concatenating(CGAffineTransform(translationX:mainBodyOrigin.x,y:mainBodyOrigin.y))
        return base.applying(t)
    }
    private var mainBodyOrigin = CGPoint.zero
    private var mainBodySize = CGSize.zero
    private var gestureBackdropPose = CGAffineTransform.identity
    private var restingMainPlateConfigured = false
    var usesNativeMaterial: Bool { mainPlate != nil || !pageOptics.isEmpty }
    var motionLayer: CALayer { plane.layer! }
    var nativeShadowLayer: CALayer? { shadowPlane.superview == nil ? nil : shadowPlane.layer }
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
        restingMainPlateConfigured = false; gestureBackdropPose = .identity
        mainPlate?.view.layer?.setAffineTransform(.identity)
        frame = CGRect(origin:.zero,size:viewport.size)
        backdrop.frame = bounds; plane.frame = bounds
        backdrop.appearance = host.canvas.usesLiquidGlass ? host.canvas.appearance : host.canvas.effectiveAppearance
        backdrop.renderingMode = host.canvas.material.renderingMode
        backdrop.isHidden = host.canvas.material.backdropVisible || host.canvas.usesLiquidGlass || host.canvas.material.isHidden || !savedBackdrop
        if host.canvas.usesLiquidGlass, restoreMainOptics == nil {
            restoreMainOptics = host.canvas.material.suspendGenieOptics()
        }
        host.canvas.material.setBackdropVisible(false)
        host.autoresizingMask = []
        if host.superview !== plane { plane.addSubview(host) }
        host.frame = CGRect(x:source.minX-viewport.minX,y:viewport.maxY-source.maxY,width:source.width,height:source.height)
        // Gesture warmup can leave a translated bounds origin on the retained
        // host. Mesh source coordinates always include the standard shadow inset.
        host.setBoundsOrigin(CGPoint(x:-host.shadowInset,y:-host.shadowInset))
        host.present(CGRect(origin:.zero,size:host.logicalSize))
        host.layoutSubtreeIfNeeded()
        let body = host.canvas.convert(host.canvas.bounds,to:self)
        mainBodyOrigin = body.origin; mainBodySize = body.size
        host.gestureBackdropPose = { [weak self] pose in self?.presentGestureBackdrop(pose) }
        if host.canvas.usesLiquidGlass, #available(macOS 26.0, *) {
            host.canvas.setGenieSecondaryPlates(true)
            if !controlsPrepared {
                prepareNativePlates(host:host)
                if mainPlate != nil { placeShadowBehindGlass(host) }
                backdrop.isHidden = true
            }
        }
        refreshBackdrop()
        motionLayer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { motionLayer.preferredDynamicRange = .standard }
        motionLayer.rasterizationScale = scale
        // Secondary glass surfaces use calibrated SDR plates inside motionLayer
        // during Genie, so motionLayer contains zero live behind-window blur
        // and can rasterize into one GPU mesh texture when idle.
        motionLayer.shouldRasterize = !host.canvas.usesLiquidGlass || !host.canvas.content.hasActiveMotion
    }
    private func placeShadowBehindGlass(_ host: ShelfRevealHost) {
        // The foreground mesh originally carried the shadow above the separate
        // glass. Keep its geometry and warp, but move it below the optical layers.
        if shadowPlane.superview == nil {
            shadowPlane.wantsLayer = true; shadowPlane.clipsToBounds = false
            shadowCoordinates.wantsLayer = true; shadowCoordinates.clipsToBounds = false
            shadowPlane.addSubview(shadowCoordinates)
            addSubview(shadowPlane,positioned:.below,relativeTo:backdrop)
            shadowCoordinates.layer?.addSublayer(host.softShadow)
        }
        shadowPlane.frame = bounds
        shadowCoordinates.frame = host.frame
        shadowCoordinates.bounds = host.bounds
    }

    @available(macOS 26.0, *)
    private func prepareNativePlates(host: ShelfRevealHost) {
        func addMain(_ outline: CGPath, from view: NSView) {
            let origin = view.convert(CGPoint.zero,to:plane)
            // All optical sources are unscaled product views in the prepared host.
            let x = origin.x-host.frame.minX, y = origin.y-host.frame.minY
            var transform = view.isFlipped ? CGAffineTransform(translationX:x,y:y) :
                CGAffineTransform(a:1,b:0,c:0,d:-1,tx:x,ty:y)
            let path = outline.copy(using:&transform)!
            let state = ShelfGlassOutline()
            let native = NSHostingView(rootView:ShelfGlassMaterial(state:state))
            native.sizingOptions = []; native.clipsToBounds = false
            native.setAccessibilityElement(false)
            let plate = ShelfNativeGlassPlate()
            plate.wantsLayer = true; plate.clipsToBounds = false; plate.appearance = host.canvas.appearance
            plate.addSubview(native)
            addSubview(plate,positioned:.below,relativeTo:plane)
            let update: (CGPath, Bool) -> Void = { [weak self, weak plate, weak native, weak canvas = host.canvas] path, visible in
                guard let self, let plate, let native else { return }
                plate.appearance = canvas?.appearance
                plate.isHidden = !visible
                guard visible else { return }
                if plate.frame != self.bounds { plate.frame = self.bounds }
                if native.frame != plate.bounds { native.frame = plate.bounds }
                var offset = CGAffineTransform(translationX:-plate.frame.minX,y:-plate.frame.minY)
                let outline = Path(path.copy(using:&offset)!)
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { state.path = outline }
                native.layoutSubtreeIfNeeded()
            }
            mainPlate = (path,plate,update,{ [weak plate, weak canvas = host.canvas] in plate?.appearance = canvas?.appearance })
        }
        // The main canvas plate was hidden before traversal; its original visibility
        // is recorded separately. Secondary surfaces stay inside motionLayer as
        // SDR plates unless active editing removal badges must remain above artwork.
        if savedBackdrop, mainPlate == nil { addMain(host.canvas.material.genieOpticalOutline,from:host.canvas.material) }
        if host.canvas.editingApps {
            let pages = host.canvas.content.beginBadgeOpticalPlayback(in:self,sourcePlane:plane,sourceFrame:host.frame)
            for page in pages {
                for optical in page.planes { addSubview(optical.view,positioned:optical.aboveForeground ? .above : .below,relativeTo:plane) }
            }
            pageOptics.append(contentsOf:pages)
        }
        controlsPrepared = true
    }
    func presentNativeMaterials(_ map: @escaping (CGPath) -> CGPath, visible: Bool) {
        gestureBackdropPose = .identity
        restingMainPlateConfigured = false
        if let mainPlate {
            mainPlate.view.layer?.setAffineTransform(.identity)
            mainPlate.update(map(mainPlate.outline),visible)
        }
        guard !pageOptics.isEmpty else { return }
        let warp = ShelfOpticalWarp(map:map,time:CACurrentMediaTime())
        pageOptics.forEach { $0.present(warp,visible:visible) }
    }
    func refreshBackdrop() {
        guard let host else { return }
        mainPlate?.refreshAppearance()
        pageOptics.forEach { $0.planes.forEach { $0.view.appearance = host.canvas.effectiveAppearance } }
        backdrop.appearance = host.canvas.usesLiquidGlass ? host.canvas.appearance : host.canvas.effectiveAppearance
        backdrop.renderingMode = host.canvas.material.renderingMode
        if host.canvas.usesLiquidGlass {
            motionLayer.shouldRasterize = controlsPrepared && !host.canvas.content.hasActiveMotion
        }
        backdrop.isHidden = host.canvas.material.backdropVisible || host.canvas.usesLiquidGlass || host.canvas.material.isHidden || !savedBackdrop
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshBackdrop()
    }
    func settled() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        motionLayer.shouldRasterize = false
        // Keep the main native backing and its optical history through the final
        // frame. Switching to the canvas's AppKit plate changes its luminance.
        if host?.canvas.usesLiquidGlass == true {
            // Interactive search can finish an opening before progress reaches 0.
            // Reset the retained plate along with the foreground's identity mesh.
            presentGestureBackdrop(.identity)
            restoreControlPlates(crossfade:ShelfGlassHandoff.duration)
        }
        CATransaction.commit()
    }
    func restoreForMaterialChange() {
        restoreNativePlates(); backdrop.isHidden = true
    }
    private func restoreControlPlates(crossfade: TimeInterval) {
        pageOptics.forEach { $0.restore() }; pageOptics.removeAll()
        host?.canvas.setGenieSecondaryPlates(false,crossfade:crossfade)
        controlsPrepared = false
    }
    private func restoreNativePlates() {
        restoreControlPlates(crossfade:0)
        mainPlate?.view.removeFromSuperview(); mainPlate = nil
        if shadowPlane.superview != nil {
            if let host { host.layer?.addSublayer(host.softShadow) }
            shadowPlane.removeFromSuperview()
        }
        restoreMainOptics?(); restoreMainOptics = nil
        host?.canvas.material.setBackdropVisible(savedBackdrop)
    }
    func placeHost(_ frame: CGRect, in envelope: CGRect, opacity: Double, draw: Bool) {
        guard let host, let window else { return }
        window.disableScreenUpdatesUntilFlush()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        window.setFrame(envelope,display:false)
        self.frame = CGRect(origin:.zero,size:envelope.size); plane.frame = bounds
        host.frame = bounds
        host.setBoundsOrigin(CGPoint(x:envelope.minX-frame.minX,y:frame.maxY-envelope.maxY))
        host.present(CGRect(origin:.zero,size:host.logicalSize))
        if shadowPlane.superview != nil { placeShadowBehindGlass(host) }
        mainBodyOrigin = CGPoint(x:frame.minX-envelope.minX,y:envelope.maxY-frame.maxY)
        mainBodySize = frame.size
        restingMainPlateConfigured = false
        presentGestureBackdrop(.identity)
        host.layoutSubtreeIfNeeded(); window.alphaValue = opacity
        CATransaction.commit()
        if draw { CATransaction.flush(); window.displayIfNeeded() }
    }
    private func presentGestureBackdrop(_ pose: CGAffineTransform) {
        guard let mainPlate else { return }
        gestureBackdropPose = pose
        if !restingMainPlateConfigured || mainPlate.view.frame != bounds {
            let box = mainPlate.outline.boundingBoxOfPath
            var transform = CGAffineTransform(translationX:-box.minX,y:-box.minY)
                .concatenating(CGAffineTransform(scaleX:mainBodySize.width/box.width,y:mainBodySize.height/box.height))
                .concatenating(CGAffineTransform(translationX:mainBodyOrigin.x,y:mainBodyOrigin.y))
            mainPlate.view.layer?.setAffineTransform(.identity)
            mainPlate.update(mainPlate.outline.copy(using:&transform)!,true)
            restingMainPlateConfigured = true
        }
        guard let layer = mainPlate.view.layer else { return }
        if pose.isIdentity {
            layer.setAffineTransform(.identity)
            return
        }
        let anchor = CGPoint(x:mainPlate.view.bounds.width*layer.anchorPoint.x,
                             y:mainPlate.view.bounds.height*layer.anchorPoint.y)
        let bodyTransform = CGAffineTransform(translationX:-mainBodyOrigin.x,y:-mainBodyOrigin.y)
            .concatenating(pose)
            .concatenating(CGAffineTransform(translationX:mainBodyOrigin.x,y:mainBodyOrigin.y))
        let layerTransform = CGAffineTransform(translationX:anchor.x,y:anchor.y)
            .concatenating(bodyTransform)
            .concatenating(CGAffineTransform(translationX:-anchor.x,y:-anchor.y))
        layer.setAffineTransform(layerTransform)
    }
    func detach() {
        host?.gestureBackdropPose = nil
        host?.canvas.material.setBackdropVisible(savedBackdrop)
        host?.removeFromSuperview(); host?.autoresizingMask = [.width,.height]
        restoreNativePlates()
        host = nil; motionLayer.shouldRasterize = false
        backdropMask.removeAllAnimations(); backdropMask.path = nil
    }
}
