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
    func transform(_ view:NSView,canvas:ShelfCanvas,origin:CGPoint,travel:CGSize,scale:(Pose)->CGFloat) {
        let layer = view.layer!
        let frame = canvas.convert(view.bounds,from:view)
        let inverted = view.isFlipped != canvas.isFlipped
        let dx = origin.x-frame.minX-frame.width*layer.anchorPoint.x
        let dy = (origin.y-frame.minY-frame.height*(inverted ? 1-layer.anchorPoint.y : layer.anchorPoint.y))*(inverted ? -1 : 1)
        animate(layer,"transform") { pose in
            let s = scale(pose)
            var transform = CATransform3DMakeScale(s,s,1)
            transform.m41 = dx*(1-s)+travel.width*(1-pose.position)
            transform.m42 = dy*(1-s)+travel.height*(1-pose.position)*(inverted ? -1 : 1)
            return NSValue(caTransform3D:transform)
        }
    }
}

/// Carry the visible crop to its matching cells. A different page or an
/// interrupted swipe keeps its clipped content inside the scroll view.
@MainActor final class ShelfFolderMorph {
    private struct Flight {
        let id: String
        let index: Int
        let from, to: CGRect
        let icon: CALayer
    }
    let sourceTile: ShelfTile
    private var flights: [Flight] = []
    private var shadows: [CALayer] = []
    private let previewGrid = CALayer()
    private var icons: [String:CALayer] = [:]
    private var targets: [ShelfTile] = []
    let anchor: NSRect
    let overlay = ShelfDragOverlay()
    let sourceBadgeLayer = CALayer()
    var closingBadge: String?
    private var entranceTarget: CGRect?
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

    private func imageLayer(_ image:CGImage?,in parent:CALayer,frame:CGRect) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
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
        let layout = canvas.pageLayout.geometry
        let indices = layout.indices(on:Int(canvas.offset.rounded()))
        let scale = canvas.window?.backingScaleFactor ?? 2
        func pixel(_ value:CGFloat) -> CGFloat { (value*scale).rounded()/scale }
        let dark = canvas.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let offset = CGPoint(x:anchor.minX-art.minX,y:anchor.minY-art.minY)
        let direct = item.size == .small ? item.previewIDs.count : item.directPreviewCount
        let width = item.previewRowWidth ?? ShelfTileGeometry.previewColumns(size:item.size,count:item.previewIDs.count)
        func pageSlot(_ slot:Int) -> Int { (slot/width)*layout.columns + slot%width }
        let matched = direct > 0 && canvas.offset == 0 && (0..<direct).allSatisfy { slot in
            let cell = pageSlot(slot)
            return slot%width < layout.columns && indices.indices.contains(cell) && canvas.items[indices[cell]].id == item.previewIDs[slot]
        }
        func destination(_ index:Int) -> CGRect {
            let cell = layout.frame(at:index)!
            let art = ShelfTileGeometry(content:canvas.items[index],bounds:CGRect(origin:.zero,size:cell.size)).appArtworkFrame
            let rect = canvas.convert(art.offsetBy(dx:cell.minX,dy:cell.minY),from:canvas.content)
            // SwiftUI rounds the origin and proposed size separately.
            return CGRect(x:pixel(rect.minX),y:pixel(rect.minY),width:pixel(art.width),height:pixel(art.height))
        }
        // The miniature cluster belongs to one slot. Keep it there as it
        // fades, even when the expanded grid has an extra row.
        let corner = item.size.previewCapacity-1
        let cluster = matched && item.size != .small && artwork.count > direct
        let groupFrame = cluster ? sourceTile.previewFrame(corner).offsetBy(dx:offset.x,dy:offset.y) : anchor
        let cell = pageSlot(direct)
        entranceTarget = cluster && width == item.size.previewColumns && direct == corner && indices.indices.contains(cell)
            ? destination(indices[cell]) : nil
        previewGrid.frame = groupFrame
        for (slot,preview) in artwork.enumerated() {
            let from = canvas.backingAlignedRect(preview.frame.offsetBy(dx:offset.x,dy:offset.y),options:.alignAllEdgesNearest)
            if matched && slot < direct && !preview.entrance {
                let index = indices[pageSlot(slot)]
                let target = canvas.items[index]
                let to = destination(index)
                let icon = imageLayer(target.artwork.first ?? preview.image,in:overlay.layer!,frame:to)
                icons[preview.id] = icon
                flights.append(Flight(id:preview.id,index:index,from:from,to:to,icon:icon))
            } else {
                var image = preview.image
                if preview.entrance {
                    let renderer = ImageRenderer(content:ShelfTileArtworkContent(face:face).previewImage(preview)
                        .frame(width:preview.frame.width,height:preview.frame.height)
                        .environment(\.colorScheme,dark ? .dark : .light))
                    renderer.scale = scale
                    image = renderer.cgImage
                }
                let frame = from.offsetBy(dx:-groupFrame.minX,dy:-groupFrame.minY)
                icons[preview.id] = imageLayer(image,in:previewGrid,frame:frame)
            }
        }
        if previewGrid.sublayers?.isEmpty == false { overlay.layer!.addSublayer(previewGrid) }
        sourceTile.setFlyingPreviews(Set(icons.keys))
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
            tile.setFlyingPreviews([flight.id])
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
            motion.animate(flight.icon,"position") {
                NSValue(point:CGPoint(x:a.midX+(b.midX-a.midX)*$0.position,y:a.midY+(b.midY-a.midY)*$0.position))
            }
            motion.animate(flight.icon,"transform") {
                let sx = (a.width+(b.width-a.width)*$0.size)/b.width
                let sy = (a.height+(b.height-a.height)*$0.size)/b.height
                return NSValue(caTransform3D:CATransform3DMakeScale(sx,sy,1))
            }
            let opacity = canvas.items[flight.index].artworkOpacity
            if opacity != 1 { motion.animate(flight.icon,"opacity") { 1+(opacity-1)*$0.image } }
        }
        let frame = canvas.folderFrame
        let center = CGPoint(x:frame.midX,y:frame.midY)
        let travel = CGSize(width:anchor.midX-center.x,height:anchor.midY-center.y)
        let hasSharedIcons = !flights.isEmpty
        func pageOpacity(_ pose:ShelfFolderMotion.Pose) -> Double {
            hasSharedIcons ? Self.fade(pose.position,from:0.68,to:0.91) : Self.fade(pose.position,from:0.43,to:0.67)
        }
        if previewGrid.superlayer != nil {
            // A miniature should never grow past a full-size app while
            // dissolving over a differently packed page.
            let grid = canvas.pageLayout.geometry
            let cell = CGSize(width:grid.gridWidth/CGFloat(grid.columns),height:grid.gridHeight/CGFloat(grid.rows))
            let iconSide = ShelfTileGeometry.gridArtworkFrame(cell,category:false).width
            let previewSide = sourceTile.previewFrame(0).width*(1+2*ShelfIconGeometry.outsetFraction)
            let source = previewGrid.frame
            let target = entranceTarget ?? (hasSharedIcons ? CGRect(x:frame.maxX-cell.width,y:frame.maxY-cell.height,width:cell.width,height:cell.height) : frame)
            let fit = min(target.width/source.width,target.height/source.height,iconSide/previewSide)
            motion.animate(previewGrid,"position") {
                NSValue(point:CGPoint(x:source.midX+(target.midX-source.midX)*$0.position,y:source.midY+(target.midY-source.midY)*$0.position))
            }
            motion.scale(previewGrid) { 1+(fit-1)*$0.size }
            motion.animate(previewGrid,"opacity") { 1-pageOpacity($0) }
        }
        if sourceBadgeLayer.superlayer != nil {
            let layer = sourceBadgeLayer
            let center = layer.position
            motion.animate(layer,"position") { pose in
                NSValue(point:CGPoint(x:center.x+(canvas.bounds.midX-center.x)*0.13*pose.size,
                                      y:center.y+(canvas.bounds.midY-center.y)*0.13*pose.size))
            }
            motion.animate(layer,"opacity") { $0.background }
            motion.scale(layer) { 1-0.13*$0.size }
        }
        let fit = min(anchor.width/frame.width,anchor.height/frame.height)
        for view in canvas.folderForegroundViews where !view.isHidden {
            let layer = view.layer!
            if view === canvas.heading {
                motion.animate(layer,"opacity") { Self.fade($0.position,from:0.76,to:0.95) }
                motion.animate(layer,"transform") { pose in
                    let top = travel.height*(1-pose.position)+(frame.height-anchor.height)*(1-pose.size)/2
                    return NSValue(caTransform3D:CATransform3DMakeTranslation(0,min(top,8*(1-pose.position)),0))
                }
            } else {
                motion.transform(view,canvas:canvas,origin:center,travel:travel) { fit+(1-fit)*$0.size }
                motion.animate(layer,"opacity",pageOpacity)
            }
        }
    }

    func refreshArtwork(_ images:[String:CGImage],source:[CGImage]) {
        // Offscreen anchors have a detached tile outside the retained page.
        if sourceTile.superview == nil { sourceTile.applyArtwork(source) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (id,icon) in icons {
            guard let image = images[id] else { continue }
            icon.backgroundColor = nil
            icon.cornerRadius = 0
            icon.contents = image
        }
        CATransaction.commit()
    }

    func endMotion() {
        for shadow in shadows { shadow.removeFromSuperlayer() }
        shadows.removeAll()
        previewGrid.removeFromSuperlayer()
        previewGrid.removeAllAnimations()
        previewGrid.sublayers = nil
        icons.removeAll()
        for tile in targets { tile.setFlyingPreviews(nil) }
        targets.removeAll()
        for flight in flights { flight.icon.removeFromSuperlayer() }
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
