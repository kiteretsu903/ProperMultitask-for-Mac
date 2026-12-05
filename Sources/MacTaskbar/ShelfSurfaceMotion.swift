import AppKit

/// A normalized critically damped response: brief acceleration, fast travel,
/// and a stable arrival. Geometry and compositor feedback share this timeline.
@MainActor enum ShelfFolderMotion {
    static func duration(closing: Bool, reduced: Bool) -> Double { reduced ? 0.10 : (closing ? 0.22 : 0.28) }
    static func progress(_ fraction: Double) -> Double {
        let t = min(1,max(0,fraction))
        if t == 0 || t == 1 { return t }
        let response = 8.0
        return (1-(1+response*t)*exp(-response*t))/(1-(1+response)*exp(-response))
    }
    static func animation(_ key: String, duration: Double, value: (Double) -> Any) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath:key)
        animation.values = (0...120).map { value(progress(Double($0)/120)) }
        animation.calculationMode = .linear; animation.duration = duration
        animation.fillMode = .both; animation.isRemovedOnCompletion = false
        ShelfMotionRate.configure(animation)
        return animation
    }
}

/// Resize the actual native plate. Scaling its backing layer stretches an
/// already-rendered material instead of letting AppKit resolve the new outline.
@MainActor final class ShelfSurfaceMotion {
    private var pulse: Timer?
    private var displayPulse: ShelfDisplayPulse?
    private(set) var radius: CGFloat = 16
    private(set) var active = false
    func cancel() {
        pulse?.invalidate(); pulse = nil
        displayPulse?.invalidate(); displayPulse = nil
        active = false
    }
    func animate(_ surface: MaterialSurface, from source: NSRect, to target: NSRect,
                 fromRadius: CGFloat, toRadius: CGFloat, duration: Double,
                 startTime: CFTimeInterval? = nil, progress: @escaping (Double) -> Double = ShelfReveal.ease,
                 onFrame: ((NSRect) -> Void)? = nil) {
        cancel(); active = true; radius = fromRadius
        func apply(_ surface: MaterialSurface, _ progress: CGFloat) {
            let rect = NSRect(x:source.minX+(target.minX-source.minX)*progress,
                              y:source.minY+(target.minY-source.minY)*progress,
                              width:source.width+(target.width-source.width)*progress,
                              height:source.height+(target.height-source.height)*progress)
            self.radius = fromRadius+(toRadius-fromRadius)*progress
            CATransaction.begin(); CATransaction.setDisableActions(true)
            surface.frame = rect
            if surface.folderCornerReference != nil { surface.setFolderShape(cornerReferenceSize:self.radius/0.365) }
            else { surface.setShape(radius:self.radius) }
            onFrame?(rect)
            CATransaction.commit()
        }
        apply(surface,0)
        let start = startTime ?? CACurrentMediaTime()
        if let window = surface.window {
            displayPulse = ShelfDisplayPulse(window:window,owner:self) { [weak self, weak surface] link in
                guard let self, let surface else { self?.cancel(); return }
                let time = min(1,max(0,(max(CACurrentMediaTime(),link.targetTimestamp)-start)/duration))
                apply(surface,CGFloat(progress(time)))
                if time >= 1 { self.cancel() }
            }
        } else {
            let timer = Timer(timeInterval:1/120,repeats:true) { [weak self, weak surface] timer in
                MainActor.assumeIsolated {
                    guard let self, let surface else { timer.invalidate(); return }
                    let time = min(1,max(0,(CACurrentMediaTime()-start)/duration))
                    apply(surface,CGFloat(progress(time)))
                    if time >= 1 { self.cancel() }
                }
            }
            pulse = timer; RunLoop.main.add(timer,forMode:.common)
        }
    }
}

/// One visible shell and identity-matched SDR artwork bridge the root preview
/// and expanded collection. The real cells stay mounted for a clean handoff.
@MainActor final class ShelfFolderMorph {
    struct Seed { let id: String; let frame: NSRect; let contents: Any? }
    struct Flight {
        let id: String
        let layer: CALayer
        let source: NSRect
        let target: NSRect
        let previewed: Bool
        var sourceOnly = false
        var caption: CALayer?
        var captionTarget = NSRect.zero
    }
    static let expandedCornerReference: CGFloat = 16/0.365
    private weak var sourceTile: ShelfTile?
    let anchor: NSRect
    let seeds: [Seed]
    let overlay = ShelfDragOverlay()
    private(set) var flights: [Flight] = []
    private weak var collection: ShelfContentSurface?
    private var collectionAlpha: CGFloat = 1
    private var collectionHidden = false
    let artwork = CALayer()
    let artworkMask = CAShapeLayer()
    // Normal folders use a flat icon plate at rest and a live menu material
    // when expanded. Blend them along the geometry, rather than swapping them
    // in the final frame. Glass retains its single native optical backing.
    let sourcePlate = CAShapeLayer()
    let sourceShadow = CALayer()
    let sourceCornerSize: CGFloat
    private let shadowOpacity: Float
    private weak var normalSurface: MaterialSurface?
    private var expandedAlpha: CGFloat = 1
    init(tile: ShelfTile, canvas: ShelfCanvas) {
        sourceTile = tile; anchor = canvas.convert(tile.visibleArtworkFrame,from:tile)
        sourceCornerSize = tile.folderCornerReferenceSize
        shadowOpacity = ShelfIconGeometry.shadowOpacity(liquidGlass:canvas.rendersLiquidGlass,large:tile.content?.size != .small)
        sourcePlate.fillColor = tile.visual.plateFillColor
        sourcePlate.strokeColor = tile.visual.plateStrokeColor
        sourcePlate.lineWidth = ShelfFolderPlateStyle.lineWidth
        sourcePlate.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { sourcePlate.preferredDynamicRange = .standard }
        let ids = tile.content?.previewIDs ?? []
        seeds = zip(ids,tile.visual.previews).map { Seed(id:$0.0,frame:canvas.convert($0.1.frame,from:tile),contents:$0.1.image) }
        overlay.wantsLayer = true; overlay.layer?.isGeometryFlipped = true
        overlay.setAccessibilityElement(false); overlay.setAccessibilityHidden(true)
    }
    func begin(in canvas: ShelfCanvas) {
        endMotion()
        sourceTile?.setFolderMorphConcealed(true)
        overlay.frame = canvas.bounds
        canvas.addSubview(overlay,positioned:.below,relativeTo:canvas.liftOverlay)
        overlay.layer?.addSublayer(sourceShadow)
        if !canvas.rendersLiquidGlass {
            normalSurface = canvas.folderSurface
            expandedAlpha = canvas.folderSurface.alphaValue
            overlay.layer?.addSublayer(sourcePlate)
        }
        artwork.frame = overlay.bounds; artwork.mask = artworkMask
        artworkMask.frame = artwork.bounds
        overlay.layer?.addSublayer(artwork)
        collection = canvas.content; collectionAlpha = canvas.content.alphaValue
        collectionHidden = canvas.content.isHidden
        // Keep cells mounted for handoff, but remove their native drawing from
        // the compositor. Opacity alone can leave AppKit backing content visible
        // while its scroll layer is transformed during a closing transition.
        canvas.content.alphaValue = 0
        canvas.content.isHidden = true
        let indexed = Dictionary(seeds.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let expanded = canvas.folderSurface.frame
        let page = max(0,min(canvas.pages-1,Int(canvas.offset.rounded())))
        var visible = Set<String>()
        for index in canvas.pageLayout.geometry.indices(on:page) {
            guard canvas.items.indices.contains(index),
                  let attributes = canvas.pageLayout.frame(at:index) else { continue }
            let value = canvas.items[index]
            let tile = ShelfTile(frame:NSRect(origin:.zero,size:attributes.size))
            tile.appearance = canvas.effectiveAppearance; tile.configure(value,canvas:canvas)
            let target = canvas.convert(tile.artworkFrame.offsetBy(dx:attributes.minX,dy:attributes.minY),from:canvas.content)
            let seed = indexed[value.id]
            let source = seed?.frame ?? ShelfFolderGeometry.pose(target,expanded:expanded,current:anchor)
            let layer = CALayer(); layer.contents = seed?.contents ?? value.artwork.first
            layer.contentsGravity = .resizeAspect; layer.frame = source
            layer.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
            artwork.addSublayer(layer)
            let caption = CALayer(); caption.contents = tile.captionImage(scale:canvas.window?.backingScaleFactor ?? 2)
            caption.contentsGravity = .resize; caption.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { caption.preferredDynamicRange = .standard }
            artwork.addSublayer(caption)
            let captionTarget = canvas.convert(tile.captionFrame.offsetBy(dx:attributes.minX,dy:attributes.minY),from:canvas.content)
            flights.append(Flight(id:value.id,layer:layer,source:source,target:target,previewed:seed != nil,caption:caption,captionTarget:captionTarget))
            visible.insert(value.id)
        }
        // After paging, previews absent from this page still return to their
        // original root positions. Neighboring pages never enter this overlay.
        for seed in seeds where !visible.contains(seed.id) {
            let layer = CALayer(); layer.contents = seed.contents; layer.contentsGravity = .resizeAspect
            artwork.addSublayer(layer)
            let target = NSRect(x:expanded.midX,y:expanded.midY,width:0,height:0)
            flights.append(Flight(id:seed.id,layer:layer,source:seed.frame,target:target,previewed:true,sourceOnly:true))
        }
    }

    func update(outline: NSRect, expanded: NSRect) {
        let delta = expanded.width-anchor.width
        let heightDelta = expanded.height-anchor.height
        let progress = min(1,max(0,abs(delta) > 0.001 ? (outline.width-anchor.width)/delta : (abs(heightDelta) > 0.001 ? (outline.height-anchor.height)/heightDelta : 1)))
        ShelfIconGeometry.configureShadow(sourceShadow,body:outline,cornerReference:sourceCornerSize+(Self.expandedCornerReference-sourceCornerSize)*progress)
        sourceShadow.opacity = shadowOpacity*Float(1-progress)
        if let normalSurface {
            sourcePlate.path = TemplateCapsule.path(in:outline,cornerReferenceSize:sourceCornerSize+(Self.expandedCornerReference-sourceCornerSize)*progress)
            sourcePlate.opacity = Float(1-progress)
            normalSurface.alphaValue = expandedAlpha*progress
        }
        artworkMask.path = TemplateCapsule.path(in:outline,cornerReferenceSize:sourceCornerSize+(Self.expandedCornerReference-sourceCornerSize)*progress)
        artworkMask.fillColor = NSColor.white.cgColor
        for flight in flights {
            let a = flight.source, b = flight.target
            let current = flight.previewed ? NSRect(x:a.minX+(b.minX-a.minX)*progress,y:a.minY+(b.minY-a.minY)*progress,
                width:a.width+(b.width-a.width)*progress,height:a.height+(b.height-a.height)*progress)
                : ShelfFolderGeometry.pose(b,expanded:expanded,current:outline)
            flight.layer.frame = current
            // Let previews spread before adding full-grid icons and captions.
            flight.layer.opacity = flight.sourceOnly ? Float(1-progress) : (flight.previewed ? 1 : Float(Self.fade(progress,from:0.65,to:0.95)))
            if let caption = flight.caption {
                let scale = current.width/max(1,b.width)
                let c = flight.captionTarget
                caption.frame = NSRect(x:current.midX+(c.midX-b.midX)*scale-c.width*scale/2,
                    y:current.midY+(c.midY-b.midY)*scale-c.height*scale/2,width:c.width*scale,height:c.height*scale)
                caption.opacity = Float(Self.fade(progress,from:0.78,to:1))
            }
        }
    }
    private static func fade(_ progress: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        let t = min(1,max(0,(progress-start)/(end-start)))
        return t*t*(3-2*t)
    }
    func endMotion() {
        normalSurface?.alphaValue = expandedAlpha; normalSurface = nil
        sourcePlate.removeFromSuperlayer()
        sourceShadow.removeFromSuperlayer()
        collection?.alphaValue = collectionAlpha; collection?.isHidden = collectionHidden; collection = nil
        flights.forEach { $0.layer.removeFromSuperlayer(); $0.caption?.removeFromSuperlayer() }; flights.removeAll()
        artwork.removeFromSuperlayer()
        overlay.removeFromSuperview()
    }
    func restoreSource() { endMotion(); sourceTile?.setFolderMorphConcealed(false) }
}

/// Fit the foreground into the live outline without stretching app artwork.
@MainActor enum ShelfFolderGeometry {
    static func pose(_ frame: NSRect, expanded: NSRect, current: NSRect) -> NSRect {
        let scale = min(current.width/max(1,expanded.width),current.height/max(1,expanded.height))
        return NSRect(x:current.midX+(frame.midX-expanded.midX)*scale-frame.width*scale/2,
                      y:current.midY+(frame.midY-expanded.midY)*scale-frame.height*scale/2,
                      width:frame.width*scale,height:frame.height*scale)
    }
    static func transform(frame: NSRect, anchor: CGPoint, inverted: Bool, expanded: NSRect, current: NSRect) -> CATransform3D {
        let scale = min(current.width/max(1,expanded.width),current.height/max(1,expanded.height))
        // NSView backing layers may have no public superlayer. Translate in the
        // view's local orientation: an unflipped scroll view pivots at its bottom
        // edge inside the flipped canvas, and positive layer y points upward.
        let pivot = CGPoint(x:frame.minX+anchor.x*frame.width,y:frame.minY+(inverted ? 1-anchor.y : anchor.y)*frame.height)
        var transform = CATransform3DMakeScale(scale,scale,1)
        transform.m41 = current.midX+(pivot.x-expanded.midX)*scale-pivot.x
        transform.m42 = (current.midY+(pivot.y-expanded.midY)*scale-pivot.y)*(inverted ? -1 : 1)
        return transform
    }
}

@MainActor final class ShelfListSelection {
    let surface = ShelfControlPlate(role:.selection)
    private var pulse: Timer?
    private var displayPulse: ShelfDisplayPulse?
    private weak var canvas: ShelfCanvas?
    init(canvas:ShelfCanvas) {
        self.canvas = canvas; surface.layer?.opacity = 0
    }
    private func cancelMotion() {
        pulse?.invalidate(); pulse = nil
        displayPulse?.invalidate(); displayPulse = nil
    }
    private func present(_ rect:CGRect) {
        surface.present(CGPath(roundedRect:rect,cornerWidth:14,cornerHeight:14,transform:nil),glass:true)
    }
    func update(animated:Bool = true) {
        guard let canvas else { return }
        let tile = canvas.content.preparedTiles.first {
            $0.content?.presentation == .list && ($0.pressed || ($0.chosen && canvas.keyboardFocusVisible))
        }
        guard canvas.rendersLiquidGlass, canvas.verticalList, !canvas.editingApps, let tile else {
            cancelMotion()
            if !canvas.rendersLiquidGlass || !canvas.verticalList {
                surface.setMotionPlate(false)
                surface.removeFromSuperview()
            }
            ShelfInteractionMotion.set(surface.layer!,"opacity",Float(0),duration:0.12,animated:animated)
            return
        }
        let mounted = surface.superview === canvas.content
        if !mounted { surface.removeFromSuperview(); canvas.content.addSubview(surface,positioned:.below,relativeTo:nil) }
        let target = canvas.content.convert(tile.listSelectionFrame,from:tile)
        let visible = mounted && surface.layer!.opacity > 0
        if animated && visible && !ShelfInteractionMotion.reduced && surface.faceFrame != target {
            cancelMotion()
            let source = surface.faceFrame, start = CACurrentMediaTime()
            let step: (Double) -> Void = { [weak self] now in
                guard let self else { return }
                let time = min(1,max(0,(now-start)/0.20)), t = ShelfReveal.ease(time)
                self.present(CGRect(x:source.minX+(target.minX-source.minX)*t,y:source.minY+(target.minY-source.minY)*t,
                                    width:source.width+(target.width-source.width)*t,height:source.height+(target.height-source.height)*t))
                if time >= 1 { self.cancelMotion() }
            }
            if let window = canvas.window {
                displayPulse = ShelfDisplayPulse(window:window,owner:self) { link in
                    step(max(CACurrentMediaTime(),link.targetTimestamp))
                }
            } else {
                let timer = Timer(timeInterval:1/120,repeats:true) { [weak self] timer in
                    MainActor.assumeIsolated {
                        guard self != nil else { timer.invalidate(); return }
                        step(CACurrentMediaTime())
                    }
                }
                pulse = timer; RunLoop.main.add(timer,forMode:.common)
            }
        } else if (pulse == nil && displayPulse == nil) || !animated { cancelMotion(); present(target) }
        ShelfInteractionMotion.set(surface.layer!,"opacity",Float(1),duration:0.12,animated:animated)
    }
}
