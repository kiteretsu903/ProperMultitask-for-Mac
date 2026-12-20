import AppKit
import SwiftUI

/// Sample once for all tracks. The independent center/width responses are
/// fits to 60 Hz App Library footage, not system constants.
@MainActor struct ShelfFolderMotion {
    struct Pose {
        let position, size, image, background: Double
    }
    let start: CFTimeInterval
    let duration: Double
    let interactiveAt: CFTimeInterval
    private let poses: [Pose]

    // Follow the fitted spring, then join its position and velocity to a
    // cubic that coasts to rest. No late acceleration to meet a deadline.
    nonisolated private static func spring(_ time:Double, duration:Double, omega:Double, damping:Double) -> Double {
        let tail = 0.20
        let join = duration-tail
        let t = min(time,join)*omega
        let k = sqrt(abs(damping*damping-1))
        let sine = (damping < 1 ? sin(t*k) : sinh(t*k))/k
        let cosine = damping < 1 ? cos(t*k) : cosh(t*k)
        let decay = exp(-damping*t)
        let value = 1-decay*(cosine+damping*sine)
        guard time > join else { return value }
        let velocity = omega*decay*sine
        let u = (time-join)/tail
        return value+(1-value)*u*u*(3-2*u)+velocity*tail*u*(1-u)*(1-u)
    }

    init(closing:Bool, reduced:Bool, previous:Self?) {
        let length = reduced ? 0.10 : closing ? 0.775 : 0.80
        duration = length
        let now = CACurrentMediaTime()
        start = now
        interactiveAt = now + (reduced ? length : closing ? 0.53 : 0.55)
        let steps = Int(ceil(length*120))
        let initial = closing ? Pose(position:1,size:1,image:1,background:0) : Pose(position:0,size:0,image:0,background:1)
        let source = previous?.sample(at:now) ?? initial
        let prior = previous?.sample(at:now-1.0/120) ?? source
        poses = (0...steps).map { i in
            let time = length*Double(i)/Double(steps)
            let fraction = time/length
            func spring(_ omega:Double, _ damping:Double) -> Double {
                Self.spring(time,duration:length,omega:omega,damping:damping)
            }
            // Preserve velocity when Escape reverses an opening in flight.
            func travel(_ key:KeyPath<Pose,Double>,_ progress:Double) -> Double {
                let from = source[keyPath:key]
                let end = 1-initial[keyPath:key]
                let velocity = (from-prior[keyPath:key])*120
                let carry = velocity*time*exp(-22*time)*(1-fraction)
                return min(1,max(0,from+(end-from)*progress+carry))
            }
            if reduced {
                let p = travel(\.position,ShelfFolderMorph.fade(fraction,from:0,to:1))
                return Pose(position:p,size:p,image:p,background:1-p)
            }
            let position = travel(\.position,closing ? spring(15.729,1.0688) : spring(11.879,0.9583))
            let size = travel(\.size,closing ? spring(13.168,1.0258) : spring(12.551,0.9905))
            let mix = closing ? ShelfFolderMorph.fade(time,from:0,to:0.17) : ShelfFolderMorph.fade(time,from:0.09,to:0.20)
            let background = closing ? pow(max(0,(time-0.105)/0.165),1.45) : pow(time/0.20,1.75)
            return Pose(position:position,size:size,image:travel(\.image,mix),background:travel(\.background,min(1,background)))
        }
    }

    private func sample(at time:Double) -> Pose {
        let index = min(1,max(0,(time-start)/duration))*Double(poses.count-1)
        let i = min(Int(index),poses.count-2)
        func value(_ key:KeyPath<Pose,Double>) -> Double {
            let a = poses[i][keyPath:key]
            return a+(poses[i+1][keyPath:key]-a)*(index-Double(i))
        }
        return Pose(position:value(\.position),size:value(\.size),image:value(\.image),background:value(\.background))
    }

    func animate(_ layer:CALayer,_ key:String,_ value:(Pose)->Any) {
        let animation = CAKeyframeAnimation(keyPath:key)
        animation.values = poses.map(value)
        animation.calculationMode = .linear
        animation.duration = duration
        animation.beginTime = layer.convertTime(start,from:nil)
        animation.fillMode = .both; animation.isRemovedOnCompletion = false
        ShelfMotionRate.configure(animation)
        layer.add(animation,forKey:"shelf-folder-"+key)
    }

    func animatePlate(_ layer:CALayer,from source:CGRect,to target:CGRect) {
        animate(layer,"position") {
            NSValue(point:CGPoint(x:source.midX+(target.midX-source.midX)*$0.position,
                                  y:source.midY+(target.midY-source.midY)*$0.position))
        }
        animate(layer,"bounds") {
            NSValue(rect:CGRect(x:0,y:0,width:source.width+(target.width-source.width)*$0.size,
                                height:source.height+(target.height-source.height)*$0.size))
        }
        guard layer.contents == nil else { return }
        let radius = min(source.width,source.height)*0.22
        animate(layer,"cornerRadius") { radius+(layer.cornerRadius-radius)*$0.size }
        animate(layer,"opacity") { ShelfFolderMorph.fade($0.size,from:0,to:0.24) }
    }

    func scale(_ layer:CALayer,_ value:(Pose)->CGFloat) {
        animate(layer,"transform") { pose in
            let s = value(pose)
            return NSValue(caTransform3D:CATransform3DMakeScale(s,s,1))
        }
    }

    /// Scale fixed AppKit geometry about a point in the flipped canvas.
    func transform(_ view:NSView,canvas:ShelfCanvas,origin:CGPoint,scale:(Pose)->CGFloat) {
        let layer = view.layer!
        let frame = canvas.convert(view.bounds,from:view)
        let inverted = view.isFlipped != canvas.isFlipped
        let dx = origin.x-frame.minX-frame.width*layer.anchorPoint.x
        let dy = (origin.y-frame.minY-frame.height*(inverted ? 1-layer.anchorPoint.y : layer.anchorPoint.y))*(inverted ? -1 : 1)
        animate(layer,"transform") { pose in
            let s = scale(pose)
            var transform = CATransform3DMakeScale(s,s,1)
            transform.m41 = dx*(1-s); transform.m42 = dy*(1-s)
            return NSValue(caTransform3D:transform)
        }
    }
}

/// Entrance previews fan out above the retreating grid. Their images dissolve
/// in place, while the real page owns labels and badges.
@MainActor final class ShelfFolderMorph {
    private struct Flight {
        let targetID, previewID: String
        let index: Int
        let opacity: Double
        let from, to: CGRect
        let carrier, icon: CALayer
        let preview: CALayer?
    }
    let sourceTile: ShelfTile
    private var flights: [Flight] = []
    private var shadows: [CALayer] = []
    private let retreating = CALayer()
    private var retreatingIcons: [String:CALayer] = [:]
    var flightIndices: [Int] { flights.map(\.index) }
    private var targets: [ShelfTile] = []
    let anchor: NSRect
    let overlay = ShelfDragOverlay()
    let sourceBadgeLayer = CALayer()
    var closingBadge: String?
    private var origin = CGPoint.zero

    init(tile:ShelfTile,anchor:NSRect? = nil,canvas:ShelfCanvas) {
        sourceTile = tile
        self.anchor = anchor ?? canvas.convert(tile.visibleArtworkFrame,from:tile)
        overlay.wantsLayer = true
        overlay.setAccessibilityElement(false); overlay.setAccessibilityHidden(true)
    }

    nonisolated static func fade(_ p:Double,from:Double,to:Double) -> Double {
        let t = min(1,max(0,(p-from)/(to-from)))
        return t*t*(3-2*t)
    }

    private func imageLayer(_ image:CGImage?,in parent:CALayer,frame:CGRect? = nil) -> CALayer {
        let layer = CALayer()
        layer.frame = frame ?? parent.bounds
        layer.contentsGravity = .resize
        layer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
        if let image, image !== ShelfTileContent.placeholder { layer.contents = image }
        else {
            layer.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            layer.cornerRadius = layer.bounds.width*0.2
        }
        parent.addSublayer(layer)
        return layer
    }

    func prepare(in canvas:ShelfCanvas,closing:Bool) {
        overlay.frame = canvas.bounds
        // Keep destination labels and notification badges in front of the moving artwork.
        canvas.addSubview(overlay,positioned:.below,relativeTo:canvas.folderForegroundClip)
        let item = sourceTile.content!
        let face = ShelfTileFace(item:item,size:sourceTile.bounds.size)
        let art = sourceTile.visibleArtworkFrame
        let artwork = face.previews
        let previews = artwork.filter {
            !$0.entrance && ($0.target == item.id || item.previewIDs.count <= item.directPreviewCount)
        }
        let offset = CGPoint(x:anchor.minX-art.minX,y:anchor.minY-art.minY)
        // Match the grid's backing-pixel edges, including rectangular rounding
        // of a square icon. Keep the two axes independent during the flight.
        func previewRect(_ preview:ShelfPreview) -> CGRect {
            canvas.backingAlignedRect(preview.frame.offsetBy(dx:offset.x,dy:offset.y),options:.alignAllEdgesNearest)
        }
        let cluster = previews.reduce(CGRect.null) { $0.union($1.frame) }
        let start = cluster.isNull ? art : cluster
        origin = CGPoint(x:start.midX+offset.x,y:start.midY+offset.y)
        let layout = canvas.pageLayout.geometry
        let indices = layout.indices(on:Int(canvas.offset.rounded()))
        let columns = min(layout.columns,indices.count)
        var destinations = Array(indices.indices)
        if item.size != .small, item.directPreviewCount < item.previewIDs.count, columns >= 2 {
            // The four miniatures expand into the outer slots of the first rows.
            let corners = [0,columns-1,columns,columns-2]
            var seen = Set<Int>()
            destinations = (corners+destinations).filter { indices.indices.contains($0) && seen.insert($0).inserted }
        }
        let scale = canvas.window?.backingScaleFactor ?? 2
        func pixel(_ value:CGFloat) -> CGFloat { (value*scale).rounded()/scale }
        var flying = Set<String>()
        for (preview,slot) in zip(previews,destinations) {
            let index = indices[slot]
            guard let cell = layout.frame(at:index) else { continue }
            let target = canvas.items[index]
            let art = ShelfTileGeometry(content:target,bounds:CGRect(origin:.zero,size:cell.size)).appArtworkFrame
            let targetRect = canvas.convert(art.offsetBy(dx:cell.minX,dy:cell.minY),from:canvas.content)
            // SwiftUI rounds the grid image's origin and proposed size separately.
            let to = CGRect(x:pixel(targetRect.minX),y:pixel(targetRect.minY),
                            width:pixel(art.width),height:pixel(art.height))
            let from = previewRect(preview)
            let carrier = CALayer()
            carrier.bounds = CGRect(origin:.zero,size:to.size)
            overlay.layer!.addSublayer(carrier)
            let identical = preview.image === target.artwork.first && (preview.id == target.id || preview.image !== ShelfTileContent.placeholder)
            let old = identical ? nil : imageLayer(preview.image,in:carrier)
            let icon = imageLayer(target.artwork.first,in:carrier)
            flying.insert(preview.id)
            flights.append(Flight(targetID:target.id,previewID:preview.id,index:index,opacity:target.artworkOpacity,from:from,to:to,carrier:carrier,icon:icon,preview:old))
        }
        let dark = canvas.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        // Unpaired previews retreat with Home, but must stay above their own
        // glass until handoff. Otherwise its tint pops on and off over them.
        if canvas.rendersLiquidGlass, let host = canvas.folderPlate.superlayer {
            retreating.frame = CGRect(origin:offset,size:face.size)
            for preview in artwork where !flying.contains(preview.id) {
                var image = preview.image
                if preview.entrance {
                    let renderer = ImageRenderer(content:ShelfTileArtworkContent(face:face).previewImage(preview)
                        .frame(width:preview.frame.width,height:preview.frame.height)
                        .environment(\.colorScheme,dark ? .dark : .light))
                    renderer.scale = scale
                    image = renderer.cgImage
                }
                let frame = previewRect(preview).offsetBy(dx:-offset.x,dy:-offset.y)
                retreatingIcons[preview.id] = imageLayer(image,in:retreating,frame:frame)
                flying.insert(preview.id)
            }
            if !retreatingIcons.isEmpty { host.insertSublayer(retreating,above:canvas.folderPlate) }
        }
        sourceTile.setFlyingPreviews(flying)
        hideTargets(in:canvas.content)
        if !canvas.editingApps, let text = closing ? closingBadge : item.notificationBadge,
           !text.isEmpty, let image = NotificationBadgeStyle.renderShelfBadgeImage(text:text,dark:dark,scale:scale) {
            let rect = NotificationBadgeStyle.shelfGridBadgeFrame(for:text,tileSize:sourceTile.bounds.size,artworkFrame:art)
            let pad = NotificationBadgeStyle.snapshotShadowPad
            sourceBadgeLayer.contents = image
            sourceBadgeLayer.contentsScale = scale
            sourceBadgeLayer.frame = rect.offsetBy(dx:offset.x,dy:offset.y).insetBy(dx:-pad,dy:-pad)
            overlay.layer!.addSublayer(sourceBadgeLayer)
        }
    }

    func hideTargets(in content:ShelfContentSurface) {
        targets = flights.compactMap { flight in
            guard let tile = content.tile(at:flight.index) else { return nil }
            tile.setFlyingPreviews([flight.targetID])
            return tile
        }
    }

    // Carry both resting shadows with the rim, preserving their fixed outsets.
    // The settled panel has no drop shadow. Size also tracks mid-flight reversals.
    func animateShadows(of glass:ShelfFolderGlass,to frame:CGRect,motion:ShelfFolderMotion) {
        guard let slice = glass.slice, let host = glass.layer.superlayer else { return }
        func attach(_ shadow:CALayer, pad:CGFloat, opacity:Double) {
            host.insertSublayer(shadow,below:glass.layer)
            shadows.append(shadow)
            motion.animatePlate(shadow,from:anchor.insetBy(dx:-pad,dy:-pad),to:shadow.frame)
            motion.animate(shadow,"opacity") { opacity*(1-$0.size) }
        }
        if let image = slice.shadow {
            let shadow = CALayer()
            shadow.contents = image
            shadow.contentsScale = glass.layer.contentsScale
            shadow.contentsCenter = slice.shadowCenter
            shadow.frame = frame.insetBy(dx:-slice.shadowPad,dy:-slice.shadowPad)
            attach(shadow,pad:slice.shadowPad,opacity:1)
        }
        if ShelfIconGeometry.shadowImage != nil {
            let shadow = CALayer()
            let span = sourceTile.folderContour.span
            ShelfIconGeometry.configureShadow(shadow,body:frame,cornerReference:span)
            let opacity = ShelfIconGeometry.shadowOpacity(liquidGlass:true,large:sourceTile.content?.size != .small)
            attach(shadow,pad:span*ShelfIconGeometry.outsetFraction,opacity:Double(opacity))
        }
    }

    func animate(in canvas:ShelfCanvas,motion:ShelfFolderMotion) {
        for flight in flights {
            let a = flight.from, b = flight.to
            motion.animate(flight.carrier,"position") {
                NSValue(point:CGPoint(x:a.midX+(b.midX-a.midX)*$0.position,y:a.midY+(b.midY-a.midY)*$0.position))
            }
            motion.animate(flight.carrier,"transform") {
                let sx = (a.width+(b.width-a.width)*$0.size)/b.width
                let sy = (a.height+(b.height-a.height)*$0.size)/b.height
                return NSValue(caTransform3D:CATransform3DMakeScale(sx,sy,1))
            }
            let opacity = flight.opacity
            if let preview = flight.preview {
                motion.animate(preview,"opacity") { 1-$0.image }
                motion.animate(flight.icon,"opacity") { $0.image*opacity }
            } else if opacity != 1 {
                motion.animate(flight.icon,"opacity") { 1+(opacity-1)*$0.image }
            }
        }
        for layer in [retreating,sourceBadgeLayer] where layer.superlayer != nil {
            let center = layer.position
            motion.animate(layer,"position") { pose in
                NSValue(point:CGPoint(x:center.x+(canvas.bounds.midX-center.x)*0.13*pose.size,
                                      y:center.y+(canvas.bounds.midY-center.y)*0.13*pose.size))
            }
            motion.animate(layer,"opacity") { $0.background }
            motion.scale(layer) { 1-0.13*$0.size }
        }
        for view in canvas.folderForegroundViews where !view.isHidden {
            motion.transform(view,canvas:canvas,origin:origin) { max(0.001,$0.position) }
            let title = view === canvas.heading
            motion.animate(view.layer!,"opacity") {
                title ? Self.fade($0.position,from:0.55,to:0.91) : Self.fade($0.position,from:0.24,to:0.68)
            }
        }
    }

    func refreshArtwork(_ images:[String:CGImage],source:[CGImage]) {
        // Offscreen anchors have a detached tile outside the retained page.
        if sourceTile.superview == nil { sourceTile.applyArtwork(source) }
        guard !flights.isEmpty || !retreatingIcons.isEmpty else { return }
        func refresh(_ layer:CALayer,_ id:String) {
            guard let image = images[id] else { return }
            layer.backgroundColor = nil
            layer.cornerRadius = 0
            layer.contents = image
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (id,icon) in retreatingIcons { refresh(icon,id) }
        for flight in flights {
            refresh(flight.icon,flight.targetID)
            if let preview = flight.preview { refresh(preview,flight.previewID) }
        }
        CATransaction.commit()
    }

    func endMotion() {
        for shadow in shadows { shadow.removeFromSuperlayer() }
        shadows.removeAll()
        retreating.removeFromSuperlayer()
        retreating.removeAllAnimations()
        retreating.sublayers = nil
        retreatingIcons.removeAll()
        for tile in targets { tile.setFlyingPreviews(nil) }
        targets.removeAll()
        for flight in flights { flight.carrier.removeFromSuperlayer() }
        flights.removeAll()
        sourceBadgeLayer.removeAllAnimations()
        sourceBadgeLayer.removeFromSuperlayer()
        sourceBadgeLayer.contents = nil
        overlay.removeFromSuperview()
    }
    func restoreSource() { endMotion(); sourceTile.setFlyingPreviews(nil) }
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
