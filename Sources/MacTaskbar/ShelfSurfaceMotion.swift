import AppKit

/// Smooth launch/collapse timing shared across owned Core Animation folder tracks.
@MainActor enum ShelfFolderMotion {
    static func duration(closing: Bool, reduced: Bool) -> Double { reduced ? 0.10 : (closing ? 0.30 : 0.38) }
    static func progress(_ fraction: Double) -> Double {
        let t = min(1,max(0,fraction))
        let remaining = 1-t
        return 1-remaining*remaining*remaining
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

/// A single preview face dissolves into the real collection inside one calibrated
/// Glass 9-slice or Normal backing card on pure Core Animation without crossfades
/// or squashed corners.
@MainActor final class ShelfFolderMorph {
    private weak var sourceTile: ShelfTile?
    private let fallbackTile: ShelfTile?
    let anchor: NSRect
    let overlay = ShelfDragOverlay()
    let artwork = CALayer()
    let artworkMask = CALayer()
    let sourcePreviewLayer = CALayer()
    let sourceBadgeLayer = CALayer()
    let sourcePlate = CAShapeLayer()
    let normalBorder = CAShapeLayer()
    let glassPlate = CALayer()
    let glassShadow = CALayer()
    private let sourceShadow = CALayer()
    private var start: CFTimeInterval = 0
    var motionStartTime: CFTimeInterval { start }
    private var duration: Double = 1
    private var fromProgress: Double = 0
    private var toProgress: Double = 1
    private var expanded = NSRect.zero
    private var cornerReference: CGFloat = 0
    private var badgeAnchorOffset = CGPoint.zero
    var closingBadge: String?
    private var glass = false
    private var glassDark = false
    private var glassSmallOnlyShadow = false
    private(set) var glassPlatePad: CGFloat = 1
    private var glassShadowPad: CGFloat = 36
    private weak var surface: MaterialSurface?

    init(tile: ShelfTile, anchor: NSRect? = nil, mounted: Bool = true, canvas: ShelfCanvas) {
        sourceTile = mounted ? tile : nil; fallbackTile = mounted ? nil : tile
        self.anchor = anchor ?? canvas.convert(tile.visibleArtworkFrame,from:tile)
        sourcePreviewLayer.contentsGravity = .resizeAspect
        sourceBadgeLayer.contentsGravity = .resizeAspect
        sourcePlate.lineWidth = ShelfFolderPlateStyle.lineWidth
        normalBorder.fillColor = nil
        overlay.wantsLayer = true
        overlay.setAccessibilityElement(false); overlay.setAccessibilityHidden(true)
        sourcePreviewLayer.contentsFormat = .RGBA8Uint
        sourceBadgeLayer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) {
            sourcePreviewLayer.preferredDynamicRange = .standard
            sourceBadgeLayer.preferredDynamicRange = .standard
        }
    }
    func outline(_ p: Double) -> NSRect {
        NSRect(x:anchor.minX+(expanded.minX-anchor.minX)*p,y:anchor.minY+(expanded.minY-anchor.minY)*p,
               width:anchor.width+(expanded.width-anchor.width)*p,height:anchor.height+(expanded.height-anchor.height)*p)
    }
    /// Displayed progress from the analytical Core Animation timeline.
    func displayedProgress() -> Double {
        let elapsed = (CACurrentMediaTime()-start)/duration
        return min(1,max(0,fromProgress+(toProgress-fromProgress)*ShelfFolderMotion.progress(elapsed)))
    }
    static func fade(_ p: Double, from: Double, to: Double) -> Double {
        let t = min(1,max(0,(p-from)/(to-from)))
        return t*t*(3-2*t)
    }
    /// Share the foreground dissolve with interruption sampling without a presentation layer.
    static func foregroundOpacity(_ progress: Double) -> Double {
        fade(progress,from:0.10,to:0.70)
    }
    func animate(in canvas: ShelfCanvas, closing: Bool, from initial: Double, duration: Double, displayedOpacities: [Float]? = nil) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        endMotion()
        fromProgress = initial; toProgress = closing ? 0 : 1; self.duration = duration
        prepare(in:canvas)
        // Rendering the cached preview and 9-slice plate must not consume flight time.
        start = CACurrentMediaTime()
        let clip = CALayer()
        // All moving outlines use the canvas's top-left coordinate system.
        canvas.folderForegroundClip.layer?.mask = clip
        animateMask(clip)
        animateMask(artworkMask)
        animatePreview()
        animateBadge()
        if glass { animateGlassPlate() } else { animateNormalPlate(in:canvas) }
        animateForeground(in:canvas,closing:closing,displayedOpacities:displayedOpacities)
        CATransaction.commit()
    }
    private func prepare(in canvas: ShelfCanvas) {
        expanded = canvas.folderFrame; cornerReference = canvas.currentFolderCornerReference
        glass = canvas.rendersLiquidGlass; surface = canvas.folderSurface
        // A retained morph may close after an appearance or material change.
        if sourceTile == nil, let fallback = fallbackTile {
            fallback.appearance = canvas.effectiveAppearance
            fallback.visual.feedback(tile:fallback,animated:false)
        }
        let preview = sourceTile ?? fallbackTile
        let scale = canvas.window?.backingScaleFactor ?? 2
        let dark = canvas.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        sourcePreviewLayer.contents = preview?.folderPreviewImage()
        sourcePreviewLayer.contentsScale = scale
        sourceTile?.setFolderMorphConcealed(true)
        canvas.flushRetainedRootPresentation()
        overlay.frame = canvas.bounds
        canvas.addSubview(overlay,positioned:.below,relativeTo:canvas.folderForegroundClip)
        artwork.frame = overlay.bounds; artwork.mask = artworkMask
        overlay.layer?.addSublayer(artwork)
        artwork.addSublayer(sourcePreviewLayer)
        let resolvedBadge = toProgress == 0 ? closingBadge : preview?.content?.notificationBadge
        if !canvas.editingApps,
           let badgeText = resolvedBadge, !badgeText.isEmpty,
           let preview, preview.content?.presentation == .grid,
           let badgeImage = NotificationBadgeStyle.renderShelfBadgeImage(text:badgeText,dark:dark,scale:scale) {
            let localBadge = NotificationBadgeStyle.shelfGridBadgeFrame(for:badgeText,tileSize:preview.bounds.size,artworkFrame:preview.visibleArtworkFrame)
            let art = preview.visibleArtworkFrame
            let pad = NotificationBadgeStyle.snapshotShadowPad
            let center = CGPoint(x:anchor.minX+(localBadge.midX-art.minX),y:anchor.minY+(localBadge.midY-art.minY))
            badgeAnchorOffset = CGPoint(x:center.x-anchor.maxX,y:center.y-anchor.minY)
            sourceBadgeLayer.contents = badgeImage
            sourceBadgeLayer.contentsScale = scale
            sourceBadgeLayer.bounds = CGRect(origin:.zero,size:CGSize(width:localBadge.width+2*pad,height:localBadge.height+2*pad))
            sourceBadgeLayer.position = center
            overlay.layer?.insertSublayer(sourceBadgeLayer,above:artwork)
        } else {
            sourceBadgeLayer.contents = nil
        }
        if glass {
            canvas.folderSurface.masksOutlineExternally = false
            canvas.folderSurface.frame = canvas.folderFrame
            canvas.folderSurface.layoutSubtreeIfNeeded()
            canvas.folderSurface.isHidden = true
            glassDark = canvas.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let scale = canvas.window?.backingScaleFactor ?? 2
            glassSmallOnlyShadow = !canvas.retainedRootUsesLargeGlassShadow(for:sourceTile)
            ShelfIconGeometry.configureShadow(sourceShadow,body:anchor,cornerReference:cornerReference)
            overlay.layer?.insertSublayer(sourceShadow,at:0)
            let minSize = CGSize(width:min(anchor.width,expanded.width),height:min(anchor.height,expanded.height))
            if let slice = ShelfFolderGlassSliceCache.slice(cornerReference:cornerReference,minSize:minSize,dark:glassDark,opaque:opaque,scale:scale,appearance:canvas.effectiveAppearance) {
                glassPlate.contents = slice.plate
                glassPlate.contentsScale = scale
                glassPlate.contentsCenter = slice.plateCenter
                glassPlate.contentsGravity = .resize
                glassPlate.contentsFormat = .RGBA8Uint
                if #available(macOS 26.0, *) { glassPlate.preferredDynamicRange = .standard }
                glassPlate.opacity = 1
                glassPlatePad = slice.platePad
                if !opaque, let shadow = slice.shadow {
                    glassShadow.contents = shadow
                    glassShadow.contentsScale = scale
                    glassShadow.contentsCenter = slice.shadowCenter
                    glassShadow.contentsGravity = .resize
                    glassShadow.contentsFormat = .RGBA8Uint
                    if #available(macOS 26.0, *) { glassShadow.preferredDynamicRange = .standard }
                    glassShadowPad = slice.shadowPad
                    overlay.layer?.insertSublayer(glassShadow,above:sourceShadow)
                }
                overlay.layer?.insertSublayer(glassPlate,below:artwork)
            }
            return
        }
        canvas.folderSurface.masksOutlineExternally = true
        canvas.folderSurface.frame = canvas.bounds
        canvas.folderSurface.layoutSubtreeIfNeeded()
        sourcePlate.fillColor = preview?.visual.plateFillColor
        sourcePlate.strokeColor = preview?.visual.plateStrokeColor
        normalBorder.strokeColor = canvas.folderSurface.folderBorderColor
        normalBorder.lineWidth = canvas.folderSurface.folderBorderWidth
        ShelfIconGeometry.configureShadow(sourceShadow,body:anchor,cornerReference:cornerReference)
        overlay.layer?.insertSublayer(sourceShadow,at:0)
        overlay.layer?.insertSublayer(sourcePlate,above:sourceShadow)
        overlay.layer?.insertSublayer(normalBorder,above:sourcePlate)
    }
    private func animate(_ layer: CALayer, _ key: String, value: (Double) -> Any) {
        let animation = ShelfFolderMotion.animation(key,duration:duration) { value(fromProgress+(toProgress-fromProgress)*$0) }
        animation.beginTime = layer.convertTime(start,from:nil)
        layer.add(animation,forKey:"shelf-folder-"+key)
    }
    private func animateMask(_ mask: CALayer) {
        mask.backgroundColor = NSColor.black.cgColor
        mask.cornerCurve = .continuous; mask.cornerRadius = cornerReference*TemplateCapsule.continuousCornerFactor
        animate(mask,"bounds") { NSValue(rect:NSRect(origin:.zero,size:self.outline($0).size)) }
        animate(mask,"position") {
            let rect = self.outline($0)
            return NSValue(point:NSPoint(x:rect.midX,y:rect.midY))
        }
    }
    private func animatePreview() {
        animate(sourcePreviewLayer,"bounds") {
            let rect = self.outline($0), scale = min(rect.width/self.anchor.width,rect.height/self.anchor.height)
            return NSValue(rect:NSRect(origin:.zero,size:NSSize(width:self.anchor.width*scale,height:self.anchor.height*scale)))
        }
        animate(sourcePreviewLayer,"position") { let r = self.outline($0); return NSValue(point:NSPoint(x:r.midX,y:r.midY)) }
        animate(sourcePreviewLayer,"opacity") { 1-Self.fade($0,from:0.08,to:0.56) }
    }
    private func animateBadge() {
        guard sourceBadgeLayer.superlayer != nil else { return }
        func visibility(_ p: Double) -> Double { 1 - Self.fade(p,from:0.0,to:0.35) }
        animate(sourceBadgeLayer,"position") {
            let r = self.outline($0)
            return NSValue(point:NSPoint(x:r.maxX+self.badgeAnchorOffset.x,y:r.minY+self.badgeAnchorOffset.y))
        }
        animate(sourceBadgeLayer,"opacity") { visibility($0) }
        animate(sourceBadgeLayer,"transform") {
            let s = 0.72 + 0.28 * visibility($0)
            return NSValue(caTransform3D:CATransform3DMakeScale(s,s,1))
        }
    }
    private func animateGlassPlate() {
        let pad = cornerReference*ShelfIconGeometry.outsetFraction
        animate(sourceShadow,"bounds") { let r = self.outline($0); return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*pad,height:r.height+2*pad)) }
        animate(sourceShadow,"position") { let r = self.outline($0); return NSValue(point:NSPoint(x:r.midX,y:r.midY)) }
        let shadowOpacity = ShelfIconGeometry.shadowOpacity(liquidGlass:true,large:(sourceTile ?? fallbackTile)?.content?.size != .small)
        animate(sourceShadow,"opacity") { (1-$0)*Double(shadowOpacity) }
        if glassShadow.superlayer != nil {
            let sp = glassShadowPad
            animate(glassShadow,"bounds") { let r = self.outline($0); return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*sp,height:r.height+2*sp)) }
            animate(glassShadow,"position") { let r = self.outline($0); return NSValue(point:NSPoint(x:r.midX,y:r.midY)) }
            if glassSmallOnlyShadow {
                let startAlpha = glassDark ? (0.055/0.232) : (0.048/0.142)
                animate(glassShadow,"opacity") { startAlpha+(1-startAlpha)*$0 }
            } else {
                glassShadow.opacity = 1
            }
        }
        let pp = glassPlatePad
        animate(glassPlate,"bounds") { let r = self.outline($0); return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*pp,height:r.height+2*pp)) }
        animate(glassPlate,"position") { let r = self.outline($0); return NSValue(point:NSPoint(x:r.midX,y:r.midY)) }
    }
    private func animateNormalPlate(in canvas: ShelfCanvas) {
        maskNormalSurface(canvas.folderSurface)
        let pad = cornerReference*ShelfIconGeometry.outsetFraction
        animate(sourceShadow,"bounds") { let r = self.outline($0); return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*pad,height:r.height+2*pad)) }
        animate(sourceShadow,"position") { let r = self.outline($0); return NSValue(point:NSPoint(x:r.midX,y:r.midY)) }
        let shadowOpacity = ShelfIconGeometry.shadowOpacity(liquidGlass:false,large:(sourceTile ?? fallbackTile)?.content?.size != .small)
        animate(sourceShadow,"opacity") { (1-$0)*Double(shadowOpacity) }
        animate(sourcePlate,"path") { TemplateCapsule.path(in:self.outline($0),cornerReferenceSize:self.cornerReference) }
        animate(sourcePlate,"opacity") { 1-$0 }
        animate(normalBorder,"path") { TemplateCapsule.path(in:self.outline($0),cornerReferenceSize:self.cornerReference) }
        animate(normalBorder,"opacity") { Double(canvas.folderSurface.alphaValue)*$0 }
        animate(canvas.folderSurface.layer!,"opacity") { Double(canvas.folderSurface.alphaValue)*$0 }
    }
    /// Clip the expanded material in view coordinates. AppKit's relative layer
    /// flip flag does not describe the surface's local Y direction.
    private func maskNormalSurface(_ surface: MaterialSurface) {
        let layer = surface.layer!
        let mask = CAShapeLayer()
        mask.frame = layer.bounds; mask.fillColor = NSColor.black.cgColor
        layer.mask = mask
        let flipped = surface.isFlipped
        let surfaceFrame = surface.frame
        animate(mask,"path") {
            var rect = self.outline($0).offsetBy(dx:-surfaceFrame.minX,dy:-surfaceFrame.minY)
            if !flipped { rect.origin.y = surfaceFrame.height-rect.maxY }
            return TemplateCapsule.path(in:rect,cornerReferenceSize:self.cornerReference)
        }
    }
    private func animateForeground(in canvas: ShelfCanvas, closing: Bool, displayedOpacities: [Float]?) {
        for (index,view) in canvas.folderForegroundViews.enumerated() {
            guard let layer = view.layer else { continue }
            animate(layer,"transform") {
                ShelfFolderGeometry.transform(frame:view.frame,anchor:layer.anchorPoint,inverted:view.isFlipped != canvas.isFlipped,
                    expanded:self.expanded,current:self.outline($0))
            }
            let startingOpacity = displayedOpacities.map { Double($0[index]) } ?? Self.foregroundOpacity(fromProgress)
            animate(layer,"opacity") { p in
                if closing {
                    return startingOpacity*Self.fade(p,from:min(0.18,self.fromProgress*0.5),to:max(0.0001,self.fromProgress))
                }
                return Self.foregroundOpacity(p)
            }
        }
    }
    func endMotion() {
        surface?.layer?.removeAnimation(forKey:"shelf-folder-opacity")
        surface?.layer?.mask?.removeAllAnimations()
        surface?.layer?.mask = nil
        surface?.masksOutlineExternally = false
        glass = false; surface = nil
        for layer in [artworkMask,sourcePreviewLayer,sourceBadgeLayer,sourcePlate,normalBorder,sourceShadow,glassPlate,glassShadow] { layer.removeAllAnimations() }
        for layer in [sourcePlate,normalBorder,sourceShadow,glassShadow,glassPlate,sourcePreviewLayer,sourceBadgeLayer,artwork] { layer.removeFromSuperlayer() }
        sourceBadgeLayer.contents = nil
        overlay.removeFromSuperview()
    }
    func restoreSource() { endMotion(); sourceTile?.setFolderMorphConcealed(false) }
}

/// Fit the foreground into the live outline without stretching app artwork.
@MainActor enum ShelfFolderGeometry {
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
    private var displayPulse: ShelfDisplayPulse?
    private unowned let canvas: ShelfCanvas
    init(canvas:ShelfCanvas) {
        self.canvas = canvas; surface.layer?.opacity = 0
    }
    private func cancelMotion() {
        displayPulse?.invalidate(); displayPulse = nil
    }
    private func present(_ rect:CGRect) {
        surface.present(CGPath(roundedRect:rect,cornerWidth:14,cornerHeight:14,transform:nil),glass:true,calibrated:canvas.calibratedGlassControls)
    }
    func update(animated:Bool = true) {
        let tile = canvas.content.preparedTiles.first {
            $0.content?.presentation == .list && ($0.pressed || ($0.chosen && canvas.keyboardFocusVisible))
        }
        guard canvas.rendersLiquidGlass, canvas.verticalList, !canvas.editingApps, let tile else {
            cancelMotion()
            if !canvas.rendersLiquidGlass || !canvas.verticalList {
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
                present(target)
            }
        } else if displayPulse == nil || !animated { cancelMotion(); present(target) }
        ShelfInteractionMotion.set(surface.layer!,"opacity",Float(1),duration:0.12,animated:animated)
    }
}
