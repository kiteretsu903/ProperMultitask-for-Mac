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

@available(macOS 26.0, *) struct ShelfGlassControlPose: Identifiable {
    let id: Int
    let frame: CGRect
    let outline: Path
}
@available(macOS 26.0, *) final class ShelfGlassControlsState: ObservableObject {
    @Published var poses: [ShelfGlassControlPose] = []
}
@available(macOS 26.0, *) struct ShelfGlassControls: View {
    @ObservedObject var state: ShelfGlassControlsState
    let size: CGSize
    var body: some View {
        GlassEffectContainer(spacing:0) {
            ZStack(alignment:.topLeading) {
                ForEach(state.poses) { pose in
                    Color.clear
                        .frame(width:pose.frame.width,height:pose.frame.height)
                        .glassEffect(.regular,in:ShelfGlassShape(outline:pose.outline))
                        .position(x:pose.frame.midX,y:pose.frame.midY)
                }
            }.frame(width:size.width,height:size.height,alignment:.topLeading)
        }.frame(width:size.width,height:size.height,alignment:.topLeading)
    }
}

@available(macOS 26.0, *) private final class ShelfGlassControlsHost: NSHostingView<ShelfGlassControls> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ShelfNativeGlassPlate: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ShelfGeniePlane: NSView {
    override var isFlipped: Bool { true }
}

/// Keep live behind-window blur out of the rasterized mesh. Its outline follows
/// the same CA timeline while the existing prepared content/shadow moves as one.
@MainActor final class ShelfGenieSurface: NSView {
    let backdrop = MaterialSurface()
    let backdropMask = CAShapeLayer()
    private let plane = ShelfGeniePlane()
    private let shadowPlane = ShelfGeniePlane()
    private let shadowCoordinates = ShelfGeniePlane()
    private weak var host: ShelfRevealHost?
    var revealHost: ShelfRevealHost? { host }
    private var savedBackdrop = true
    private var nativePlates: [CGPath] = []
    private var controls: (view: NSView, update: ([CGPath], Bool) -> Void)?
    private var persistentControls: [(plate:ShelfControlPlate, outline:CGPath)] = []
    private var restoreOptics: [() -> Void] = []
    private var pageOptics: [ShelfPageOpticalPlayback] = []
    private var mainPlate: (outline: CGPath, view: NSView, update: (CGPath, Bool) -> Void, refreshAppearance: () -> Void)?
    private var restoreMainOptics: (() -> Void)?
    private var controlsPrepared = false
    var nativeBackdrop: NSView? { mainPlate?.view }
    /// The rendered contour's bounds, independent of its native carrier.
    var nativeBackdropMaterialFrame: CGRect? {
        guard #available(macOS 26.0,*), let plate = mainPlate?.view,
              let native = plate.subviews.first as? NSHostingView<ShelfGlassMaterial> else { return nil }
        return plate.convert(native.rootView.state.path.boundingRect,to:self)
    }
    private var mainBodyOrigin = CGPoint.zero
    private var mainBodySize = CGSize.zero
    var usesNativeMaterial: Bool { mainPlate != nil || !nativePlates.isEmpty || !persistentControls.isEmpty || !pageOptics.isEmpty }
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
        if host.canvas.usesLiquidGlass, #available(macOS 26.0, *), !controlsPrepared {
            prepareNativePlates(host:host)
            if mainPlate != nil { placeShadowBehindGlass(host) }
            backdrop.isHidden = true
        }
        refreshBackdrop()
        motionLayer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { motionLayer.preferredDynamicRange = .standard }
        motionLayer.rasterizationScale = scale
        // Only foreground enters the mesh in Glass mode. Its optical plates
        // remain live siblings and are restored to the controls at the endpoint.
        motionLayer.shouldRasterize = !host.canvas.usesLiquidGlass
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
        func add(_ outline: CGPath, from view: NSView, main: Bool = false) {
            let origin = view.convert(CGPoint.zero,to:plane)
            // All optical sources are unscaled product views in the prepared host.
            let x = origin.x-host.frame.minX, y = origin.y-host.frame.minY
            var transform = view.isFlipped ? CGAffineTransform(translationX:x,y:y) :
                CGAffineTransform(a:1,b:0,c:0,d:-1,tx:x,ty:y)
            let path = outline.copy(using:&transform)!
            if !main { nativePlates.append(path); return }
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
        // is recorded separately. Foreground remains in the mesh at every pose.
        if savedBackdrop, mainPlate == nil { add(host.canvas.material.genieOpticalOutline,from:host.canvas.material,main:true) }
        func attachPersistent(_ plates:[ShelfControlPlate], restore:@escaping () -> Void) {
            for plate in plates {
                let origin = plate.convert(CGPoint.zero,to:plane)
                var transform = CGAffineTransform(translationX:origin.x-host.frame.minX,y:origin.y-host.frame.minY)
                let outline = plate.outline.copy(using:&transform)!
                persistentControls.append((plate,outline))
                let restingOrigin = plate.convert(CGPoint.zero,to:self)
                var restingTransform = CGAffineTransform(translationX:restingOrigin.x,y:restingOrigin.y)
                let restingPath = plate.outline.copy(using:&restingTransform)!
                plate.appearance = host.canvas.appearance
                addSubview(plate,positioned:.below,relativeTo:plane)
                plate.present(restingPath,glass:true,carrier:bounds)
            }
            restoreOptics.append(restore)
        }
        func visit(_ view: NSView) {
            guard !view.isHidden, !view.visibleRect.isEmpty else { return }
            if view === host.canvas.material { return }
            if let content = view as? ShelfContentSurface {
                let pages = content.beginOpticalPlayback(in:self,sourcePlane:plane,sourceFrame:host.frame)
                for page in pages {
                    for optical in page.planes { addSubview(optical.view,positioned:optical.aboveForeground ? .above : .below,relativeTo:plane) }
                }
                pageOptics.append(contentsOf:pages)
                for tile in content.preparedTiles { visit(tile) }
                if content === host.canvas.content {
                    let selection = host.canvas.listSelection
                    attachPersistent(selection.beginOpticalPlayback()) { [weak selection] in selection?.endOpticalPlayback() }
                }
                return
            }
            if let material = view as? MaterialSurface, material.usesLiquidGlass {
                if material.backdropVisible { add(material.genieOpticalOutline,from:material); restoreOptics.append(material.suspendGenieOptics()) }
                return
            }
            if let search = view as? ShelfSearchControl {
                attachPersistent(search.beginOpticalPlayback()) { [weak search] in search?.endOpticalPlayback() }
                return
            }
            if let picker = view as? ShelfModePicker {
                attachPersistent(picker.beginOpticalPlayback()) { [weak picker] in picker?.endOpticalPlayback() }
                return
            }
            if let action = view as? ShelfHeaderAction {
                attachPersistent(action.beginOpticalPlayback()) { [weak action] in action?.endOpticalPlayback() }
                return
            }
            for child in view.subviews { visit(child) }
        }
        visit(host.canvas)
        if !nativePlates.isEmpty {
            let state = ShelfGlassControlsState()
            let native = ShelfGlassControlsHost(rootView:ShelfGlassControls(state:state,size:bounds.size))
            native.sizingOptions = []; native.clipsToBounds = false
            native.frame = bounds; native.appearance = host.canvas.appearance; native.isHidden = true
            native.setAccessibilityElement(false)
            addSubview(native,positioned:.below,relativeTo:plane)
            controls = (native,{ [weak native, weak canvas = host.canvas] paths, visible in
                guard let native else { return }
                native.appearance = canvas?.appearance; native.isHidden = !visible
                guard visible else { return }
                let poses = paths.enumerated().map { index,path in
                    let frame = path.boundingBoxOfPath
                    var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
                    return ShelfGlassControlPose(id:index,frame:frame,outline:Path(path.copy(using:&offset)!))
                }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { state.poses = poses }
                native.layoutSubtreeIfNeeded()
            })
        }
        controlsPrepared = true
    }
    func presentNativeMaterials(_ map: @escaping (CGPath) -> CGPath, visible: Bool) {
        if let mainPlate { mainPlate.update(map(mainPlate.outline),visible) }
        controls?.update(nativePlates.map(map),visible)
        let warp = ShelfOpticalWarp(map:map,time:CACurrentMediaTime())
        pageOptics.forEach { $0.present(warp,visible:visible) }
        for control in persistentControls { control.plate.present(map(control.outline),glass:true,visible:visible,carrier:bounds) }
    }
    func refreshBackdrop() {
        guard let host else { return }
        mainPlate?.refreshAppearance()
        pageOptics.forEach { $0.planes.forEach { $0.view.appearance = host.canvas.effectiveAppearance } }
        for control in persistentControls { control.plate.appearance = host.canvas.appearance }
        backdrop.appearance = host.canvas.usesLiquidGlass ? host.canvas.appearance : host.canvas.effectiveAppearance
        backdrop.renderingMode = host.canvas.material.renderingMode
        if host.canvas.usesLiquidGlass { motionLayer.shouldRasterize = false }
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
            restoreControlPlates()
        }
        CATransaction.commit()
    }
    func restoreForMaterialChange() {
        restoreNativePlates(); backdrop.isHidden = true
    }
    private func restoreControlPlates() {
        pageOptics.forEach { $0.restore() }; pageOptics.removeAll()
        restoreOptics.reversed().forEach { $0() }; restoreOptics.removeAll(); nativePlates.removeAll(); persistentControls.removeAll()
        controls?.view.removeFromSuperview(); controls = nil
        controlsPrepared = false
    }
    private func restoreNativePlates() {
        restoreControlPlates()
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
        presentGestureBackdrop(.identity)
        host.layoutSubtreeIfNeeded(); window.alphaValue = opacity
        CATransaction.commit()
        if draw { CATransaction.flush(); window.displayIfNeeded() }
    }
    private func presentGestureBackdrop(_ pose: CGAffineTransform) {
        guard let mainPlate else { return }
        let box = mainPlate.outline.boundingBoxOfPath
        var transform = CGAffineTransform(translationX:-box.minX,y:-box.minY)
            .concatenating(CGAffineTransform(scaleX:mainBodySize.width/box.width,y:mainBodySize.height/box.height))
            .concatenating(pose)
            .concatenating(CGAffineTransform(translationX:mainBodyOrigin.x,y:mainBodyOrigin.y))
        mainPlate.update(mainPlate.outline.copy(using:&transform)!,true)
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
