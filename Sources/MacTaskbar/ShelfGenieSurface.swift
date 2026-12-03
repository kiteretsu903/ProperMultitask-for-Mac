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
    let isTabTrack: Bool
}
@available(macOS 26.0, *) final class ShelfGlassControlsState: ObservableObject {
    @Published var poses: [ShelfGlassControlPose] = []
}
@available(macOS 26.0, *) struct ShelfGlassControls: View {
    @ObservedObject var state: ShelfGlassControlsState
    @Environment(\.colorScheme) private var colorScheme
    let size: CGSize
    var body: some View {
        ZStack(alignment:.topLeading) {
            ForEach(state.poses.filter(\.isTabTrack)) { pose in
                ShelfGlassShape(outline:pose.outline)
                    .fill((colorScheme == .dark ? Color.white : .black).opacity(0.08))
                    .frame(width:pose.frame.width,height:pose.frame.height)
                    .position(x:pose.frame.midX,y:pose.frame.midY)
            }
            GlassEffectContainer(spacing:0) {
                ZStack(alignment:.topLeading) {
                    ForEach(state.poses.filter { !$0.isTabTrack }) { pose in
                        Color.clear
                            .frame(width:pose.frame.width,height:pose.frame.height)
                            .glassEffect(.regular,in:ShelfGlassShape(outline:pose.outline))
                            .position(x:pose.frame.midX,y:pose.frame.midY)
                    }
                }
                .frame(width:size.width,height:size.height,alignment:.topLeading)
            }
        }
        .frame(width:size.width,height:size.height,alignment:.topLeading)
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
    private var nativePlates: [(outline: CGPath, isTabTrack: Bool)] = []
    private var controls: (view: NSView, update: ([CGPath], Bool) -> Void)?
    private var restoreOptics: [() -> Void] = []
    private var mainPlate: (outline: CGPath, view: NSView, update: (CGPath, Bool) -> Void, refreshAppearance: () -> Void)?
    private var restoreMainOptics: (() -> Void)?
    private var controlsPrepared = false
    var nativeBackdrop: NSView? { mainPlate?.view }
    private var mainBodyOrigin = CGPoint.zero
    private var mainBodySize = CGSize.zero
    var usesNativeMaterial: Bool { mainPlate != nil || !nativePlates.isEmpty }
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
        backdrop.material = host.canvas.material.material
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
        func add(_ outline: CGPath, from view: NSView, main: Bool = false, isTabTrack: Bool = false) {
            let origin = view.convert(CGPoint.zero,to:plane)
            // All optical sources are unscaled product views in the prepared host.
            let x = origin.x-host.frame.minX, y = origin.y-host.frame.minY
            var transform = view.isFlipped ? CGAffineTransform(translationX:x,y:y) :
                CGAffineTransform(a:1,b:0,c:0,d:-1,tx:x,ty:y)
            let path = outline.copy(using:&transform)!
            if !main { nativePlates.append((path,isTabTrack)); return }
            let state = ShelfGlassOutline()
            let native = NSHostingView(rootView:ShelfGlassMaterial(state:state))
            native.sizingOptions = []; native.clipsToBounds = false
            native.setAccessibilityElement(false)
            let plate = ShelfNativeGlassPlate()
            plate.wantsLayer = true; plate.clipsToBounds = false; plate.appearance = host.canvas.appearance
            plate.addSubview(native)
            addSubview(plate,positioned:.below,relativeTo:plane)
            let update: (CGPath, Bool) -> Void = { [weak plate, weak native, weak canvas = host.canvas] path, visible in
                guard let plate, let native else { return }
                plate.appearance = canvas?.appearance
                plate.isHidden = !visible
                guard visible else { return }
                let frame = path.boundingBoxOfPath; plate.frame = frame
                native.frame = CGRect(origin:.zero,size:frame.size)
                var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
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
        func visit(_ view: NSView) {
            guard !view.isHidden, !view.visibleRect.isEmpty else { return }
            if view === host.canvas.material { return }
            if let material = view as? MaterialSurface, material.usesLiquidGlass {
                if material.backdropVisible { add(material.genieOpticalOutline,from:material); restoreOptics.append(material.suspendGenieOptics()) }
                return
            }
            if let folder = view as? FolderGlassSurface, folder.usesLiquidGlass {
                add(folder.outline,from:folder); restoreOptics.append(folder.suspendGenieOptics()); return
            }
            if let button = view as? NSButton, button.isBordered, button.bezelStyle == .glass {
                add(CGPath(roundedRect:button.bounds,cornerWidth:button.bounds.height/2,cornerHeight:button.bounds.height/2,transform:nil),from:button)
                let tint = button.contentTintColor
                button.isBordered = false; button.contentTintColor = .labelColor
                restoreOptics.append { [weak button] in
                    button?.isBordered = true; button?.contentTintColor = tint
                }
                return
            }
            if let picker = view as? ShelfModePicker {
                let tabs = picker.nativeTabs
                // Keep the flat track behind the selected native glass, matching
                // the layering of the settled segmented control.
                let radius = tabs.bounds.height/2
                add(CGPath(roundedRect:tabs.bounds,cornerWidth:radius,cornerHeight:radius,transform:nil),from:tabs,isTabTrack:true)
                let width = tabs.bounds.width/CGFloat(tabs.segmentCount)
                let selected = CGRect(x:4+CGFloat(tabs.selectedSegment)*width,y:4,width:width-8,height:tabs.bounds.height-8)
                add(CGPath(roundedRect:selected,cornerWidth:selected.height/2,cornerHeight:selected.height/2,transform:nil),from:tabs)
                picker.setGenieOpticsSuspended(true)
                restoreOptics.append { [weak picker] in picker?.setGenieOpticsSuspended(false) }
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
            let tracks = nativePlates.map(\.isTabTrack)
            controls = (native,{ [weak native, weak canvas = host.canvas] paths, visible in
                guard let native else { return }
                native.appearance = canvas?.appearance; native.isHidden = !visible
                guard visible else { return }
                let poses = paths.enumerated().map { index,path in
                    let frame = path.boundingBoxOfPath
                    var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
                    return ShelfGlassControlPose(id:index,frame:frame,outline:Path(path.copy(using:&offset)!),isTabTrack:tracks[index])
                }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { state.poses = poses }
                native.layoutSubtreeIfNeeded()
            })
        }
        controlsPrepared = true
    }
    func presentNativeMaterials(_ map: (CGPath) -> CGPath, visible: Bool) {
        if let mainPlate { mainPlate.update(map(mainPlate.outline),visible) }
        controls?.update(nativePlates.map { map($0.outline) },visible)
    }
    func refreshBackdrop() {
        guard let host else { return }
        mainPlate?.refreshAppearance()
        backdrop.appearance = host.canvas.usesLiquidGlass ? host.canvas.appearance : host.canvas.effectiveAppearance
        backdrop.material = host.canvas.material.material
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
        restoreOptics.reversed().forEach { $0() }; restoreOptics.removeAll(); nativePlates.removeAll()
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
