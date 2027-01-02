import AppKit
import SwiftUI

@MainActor struct ShelfFolderMotion {
    struct Pose {
        let position, size, image, background: Double

        func frame(from source:CGRect,to target:CGRect) -> CGRect {
            let width = source.width+(target.width-source.width)*size
            let height = source.height+(target.height-source.height)*size
            return CGRect(x:source.midX+(target.midX-source.midX)*position-width/2,
                          y:source.midY+(target.midY-source.midY)*position-height/2,
                          width:width,height:height)
        }
    }
    let start: CFTimeInterval
    let duration: Double
    let interactiveAt: CFTimeInterval
    let poses: [Pose]

    init(closing:Bool, reduced:Bool, previous:Self?) {
        let length = reduced ? 0.10 : ShelfSpring.duration(closing:closing)
        duration = length
        let now = CACurrentMediaTime()
        start = now
        interactiveAt = now + (reduced ? length : closing ? 0.53 : ShelfSpring.openingInteractionDelay)
        let steps = Int(ceil(length*120))
        let initial = closing ? Pose(position:1,size:1,image:1,background:0) : Pose(position:0,size:0,image:0,background:1)
        let source = previous?.sample(at:now) ?? initial
        let prior = previous?.sample(at:now-1.0/120) ?? source
        let geometry = reduced ? [] : ShelfSpring.samples(closing:closing,duration:length,
            from:.init(position:source.position,size:source.size),prior:.init(position:prior.position,size:prior.size))
        poses = (0...steps).map { i in
            let time = length*Double(i)/Double(steps)
            let fraction = time/length
            func travel(_ key:KeyPath<Pose,Double>,_ progress:Double) -> Double {
                ShelfSpring.travel(from:source[keyPath:key],prior:prior[keyPath:key],to:1-initial[keyPath:key],
                                   progress:progress,elapsed:time,referenceTime:time,fraction:fraction)
            }
            if reduced {
                let p = travel(\.position,ShelfFolderMorph.fade(fraction,from:0,to:1))
                return Pose(position:p,size:p,image:p,background:1-p)
            }
            // Visibility has its own time domain. Reusing position compresses
            // the closing reveal into just a couple of display frames.
            let mix = closing ? ShelfFolderMorph.fade(time,from:0.01,to:0.19) : ShelfFolderMorph.fade(time,from:0.065,to:0.34)
            let background = closing ? pow(max(0,(time-0.105)/0.165),1.45) : pow(time/0.20,1.75)
            return Pose(position:geometry[i].position,size:geometry[i].size,image:closing ? source.image*(1-mix) : mix,background:travel(\.background,min(1,background)))
        }
    }

    fileprivate func sample(at time:Double) -> Pose {
        let index = min(1,max(0,(time-start)/duration))*Double(poses.count-1)
        let i = min(Int(index),poses.count-2)
        func value(_ key:KeyPath<Pose,Double>) -> Double {
            let a = poses[i][keyPath:key]
            return a+(poses[i+1][keyPath:key]-a)*(index-Double(i))
        }
        return Pose(position:value(\.position),size:value(\.size),image:value(\.image),background:value(\.background))
    }

    func animate(_ layer:CALayer,_ key:String,_ value:(Pose)->Any) {
        animate(layer,key,values:poses.map(value))
    }

    func animate(_ layer:CALayer,_ key:String,values:[Any]) {
        let animation = ShelfSpring.track(key,values:values,duration:duration)
        animation.beginTime = layer.convertTime(start,from:nil)
        animation.fillMode = .both; animation.isRemovedOnCompletion = false
        ShelfMotionRate.configure(animation)
        layer.add(animation,forKey:"shelf-folder-"+key)
    }

    func animatePlate(_ layer:CALayer,from source:CGRect,to target:CGRect) {
        let frames = poses.map { $0.frame(from:source,to:target) }
        animate(layer,"position",values:frames.map { NSValue(point:CGPoint(x:$0.midX,y:$0.midY)) })
        animate(layer,"bounds",values:frames.map { NSValue(rect:CGRect(origin:.zero,size:$0.size)) })
    }

    func animatePath(_ material:ShelfFolderMaterial,on layer:CALayer,from source:CGSize,to target:CGSize) {
        animate(layer,"path") {
            let size = CGSize(width:source.width+(target.width-source.width)*$0.size,
                              height:source.height+(target.height-source.height)*$0.size)
            return material.path(in:CGRect(origin:.zero,size:size),progress:$0.size)
        }
    }

    func scale(_ layer:CALayer,_ value:(Pose)->CGFloat) {
        animate(layer,"transform") { pose in
            let s = value(pose)
            return NSValue(caTransform3D:CATransform3DMakeScale(s,s,1))
        }
    }

    /// Scale fixed AppKit geometry about a point in the flipped canvas.
    func transform(_ view:NSView,canvas:ShelfCanvas,origin:CGPoint,travel:CGSize,scale:(Pose)->CGSize) {
        let layer = view.layer!
        let frame = canvas.convert(view.bounds,from:view)
        let inverted = view.isFlipped != canvas.isFlipped
        let dx = origin.x-frame.minX-frame.width*layer.anchorPoint.x
        let dy = (origin.y-frame.minY-frame.height*(inverted ? 1-layer.anchorPoint.y : layer.anchorPoint.y))*(inverted ? -1 : 1)
        animate(layer,"transform") { pose in
            let s = scale(pose)
            var transform = CATransform3DMakeScale(s.width,s.height,1)
            transform.m41 = dx*(1-s.width)+travel.width*(1-pose.position)
            transform.m42 = dy*(1-s.height)+travel.height*(1-pose.position)*(inverted ? -1 : 1)
            return NSValue(caTransform3D:transform)
        }
    }
}

// Core Animation moves the label page. Only the difference between each
// actual origin and that uniform grid needs correcting in local coordinates.
@MainActor struct ShelfFolderLabels {
    let motion: ShelfFolderMotion
    let initialScale: CGSize
    let offsets: [String:CGSize]

    func position(_ center:CGPoint,for id:String,factor:CGSize) -> CGPoint {
        guard let d = offsets[id] else { return center }
        return CGPoint(x:center.x+d.width*factor.width,y:center.y+d.height*factor.height)
    }

    func factor(at time:Double) -> CGSize {
        let p = motion.sample(at:time).position
        let remaining = 1-p
        return CGSize(width:remaining/(p+initialScale.width*remaining),
                      height:remaining/(p+initialScale.height*remaining))
    }
}

/// Carry the visible crop to its matching cells. A different page or an
/// interrupted swipe keeps its clipped content inside the scroll view.
@MainActor final class ShelfFolderMorph {
    private struct Flight {
        let id: String
        let index: Int
        let to: CGRect
        let icon: CALayer
        let from: CGPoint
        let previewSize: CGSize?
        var revealed: Bool { previewSize == nil }
        let compact: Bool
    }

    let sourceTile: ShelfTile
    private var flights: [Flight] = []
    private var firstIcon = CGRect.zero
    private var labelPitch = CGSize.zero
    private var labelPage: ShelfContentSurface?
    private var compactSide: CGFloat = 0
    private var compactPitch: CGFloat = 0
    private var shadows: [CALayer] = []
    private let previewGrid = CALayer()
    private var icons: [String:CALayer] = [:]
    private var targets: [ShelfTile] = []
    var anchor: NSRect
    let overlay = ShelfDragOverlay()
    let sourceBadgeLayer = CALayer()
    var closingBadge: String?
    init(tile:ShelfTile,anchor:NSRect? = nil,canvas:ShelfCanvas) {
        sourceTile = tile
        // SwiftUI pixel-aligns the plate slot independently of the AppKit tile.
        let plate = tile.visual.state.folderPlate(liquidGlass:canvas.rendersLiquidGlass)
        self.anchor = anchor ?? plate.thumbnailFrame(in:canvas.layer!) ?? canvas.convert(tile.visibleArtworkFrame,from:tile)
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
            layer.cornerCurve = .continuous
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
        func previewRect(_ preview:ShelfPreview) -> CGRect {
            canvas.backingAlignedRect(preview.frame.offsetBy(dx:offset.x,dy:offset.y),options:.alignAllEdgesNearest)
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
        var carried = Set<String>()
        previewGrid.frame = groupFrame
        if matched {
            // Precompute one fixed origin for every icon, including cells
            // outside the crop. The moving rim controls visibility only.
            let origin = sourceTile.previewFrame(0)
            let outset = origin.width*ShelfIconGeometry.outsetFraction
            firstIcon = origin.insetBy(dx:-outset,dy:-outset).offsetBy(dx:offset.x,dy:offset.y)
            let mini = sourceTile.entrancePreviewFrame(0)
            compactSide = cluster ? mini.width*(1+2*ShelfIconGeometry.outsetFraction) : firstIcon.width
            compactPitch = cluster ? sourceTile.entrancePreviewFrame(1).midX-mini.midX : firstIcon.width
            let dx = sourceTile.previewFrame(1).midX-origin.midX
            let dy = sourceTile.previewFrame(width).midY-origin.midY
            let rows = min(item.size.previewRows,layout.rows)
            // Unseen cells begin in the margin, not beyond the rim. A long
            // row must not wait for the plate to catch up to a distant icon.
            func axis(_ count:Int,_ visible:Int,_ pitch:CGFloat,_ span:CGFloat) -> [CGFloat] {
                let last = CGFloat(visible-1)*pitch
                let step = min(compactPitch,(span-last)/CGFloat(max(1,count-visible)))
                return (0..<count).map { $0 < visible ? CGFloat($0)*pitch : last+CGFloat($0-visible+1)*step }
            }
            let xs = axis(layout.columns,width,dx,anchor.maxX-firstIcon.midX)
            let ys = axis(layout.rows,rows,dy,anchor.maxY-firstIcon.midY)
            // The label page is a single layer. Match its outer cell centers.
            labelPitch = CGSize(width:xs.count > 1 ? xs.last!/CGFloat(xs.count-1) : dx,
                                height:ys.count > 1 ? ys.last!/CGFloat(ys.count-1) : dy)
            for (cell,index) in indices.enumerated() {
                let row = cell/layout.columns, column = cell%layout.columns
                let slot = row*width+column
                let shared = column < width && slot < direct
                let target = canvas.items[index]
                let to = destination(index)
                let mini = cluster && row >= item.size.previewRows-1 && row <= item.size.previewRows &&
                    column >= width-1 && column <= width ? artwork.dropFirst(direct).first { $0.id == target.id } : nil
                if mini != nil { carried.insert(target.id) }
                let preview = shared ? artwork[slot] : mini
                let image = target.artwork.first ?? preview?.image
                let icon = imageLayer(image,in:overlay.layer!,frame:to)
                icon.isHidden = target.id == canvas.dragLiftID
                let rect = preview.map(previewRect)
                let from = rect.map { CGPoint(x:$0.midX,y:$0.midY) }
                    ?? CGPoint(x:firstIcon.midX+xs[column],y:firstIcon.midY+ys[row])
                flights.append(Flight(id:target.id,index:index,to:to,icon:icon,from:from,previewSize:rect?.size,compact:!shared))
            }
        }
        for preview in artwork.dropFirst(matched ? direct : 0) where !carried.contains(preview.id) {
            let from = previewRect(preview)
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
        if previewGrid.sublayers?.isEmpty == false { overlay.layer!.addSublayer(previewGrid) }
        sourceTile.setFlyingPreviews(Set(artwork.map(\.id)))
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
    // Fade the tile shadows as the panel shadow takes over, including mid-flight reversals.
    func animateShadows(of plate:ShelfFolderPlate,to frame:CGRect,motion:ShelfFolderMotion) {
        guard let host = plate.layer.superlayer else { return }
        func attach(_ shadow:CALayer, pad:CGFloat, opacity:Double) {
            host.insertSublayer(shadow,below:plate.layer)
            shadows.append(shadow)
            let rect = overlay.backingAlignedRect(anchor.insetBy(dx:-pad,dy:-pad),options:.alignAllEdgesNearest)
            motion.animatePlate(shadow,from:rect,to:shadow.frame)
            motion.animate(shadow,"opacity") { opacity*(1-$0.size) }
        }
        if let slice = plate.slice, let image = slice.shadow {
            let shadow = CALayer()
            shadow.contents = image
            shadow.contentsScale = plate.layer.contentsScale
            shadow.contentsCenter = slice.shadowCenter
            shadow.frame = frame.insetBy(dx:-slice.shadowPad,dy:-slice.shadowPad)
            attach(shadow,pad:slice.shadowPad,opacity:1)
        }
        if ShelfIconGeometry.shadowImage != nil {
            let shadow = CALayer()
            let reference = sourceTile.folderContour.shadowReference(in:sourceTile.visibleArtworkFrame.size)
            ShelfIconGeometry.configureShadow(shadow,body:frame,cornerReference:reference)
            let opacity = ShelfIconGeometry.shadowOpacity(liquidGlass:plate.slice != nil,large:sourceTile.content?.size != .small)
            attach(shadow,pad:reference*ShelfIconGeometry.outsetFraction,opacity:Double(opacity))
        }
    }

    func animate(in canvas:ShelfCanvas,motion:ShelfFolderMotion) {
        let frame = canvas.folderFrame
        let center = CGPoint(x:frame.midX,y:frame.midY)
        let travel = CGSize(width:anchor.midX-center.x,height:anchor.midY-center.y)
        let grid = canvas.pageLayout.geometry
        let cell = CGSize(width:grid.gridWidth/CGFloat(grid.columns),height:grid.gridHeight/CGFloat(grid.rows))
        let hasSharedIcons = !flights.isEmpty
        func pageOpacity(_ pose:ShelfFolderMotion.Pose) -> Double {
            hasSharedIcons ? Self.fade(pose.image,from:0.42,to:1) : Self.fade(pose.position,from:0.43,to:0.67)
        }
        if let first = flights.first {
            let origin = CGPoint(x:first.to.midX,y:first.to.midY)
            let delta = CGSize(width:firstIcon.midX-origin.x,height:firstIcon.midY-origin.y)
            let poses = motion.poses
            let regular: [CGFloat] = poses.map { firstIcon.width+(first.to.width-firstIcon.width)*$0.size }
            // Grow the corner and newly exposed icons together. Ease out the
            // initial size difference, limited by space between moving centers.
            let compact: [CGFloat] = zip(poses,regular).map { pose,side in
                let remaining = (1-pose.size)*(1-Self.fade(pose.size,from:0,to:0.68))
                let desired: CGFloat = side-(firstIcon.width-compactSide)*remaining
                let separation: CGFloat = compactPitch+(min(cell.width,cell.height)-compactPitch)*pose.position
                return min(desired,separation/(1.08*ShelfIconGeometry.bodyFraction))
            }
            let compactScale = compact.map { NSValue(caTransform3D:CATransform3DMakeScale($0/first.to.width,$0/first.to.height,1)) }
            let rim = poses.map { pose in
                CGPoint(x:center.x+travel.width*(1-pose.position)+(anchor.width+(frame.width-anchor.width)*pose.size)/2,
                        y:center.y+travel.height*(1-pose.position)+(anchor.height+(frame.height-anchor.height)*pose.size)/2)
            }
            // Fade the additional cells in together once their tightest
            // horizontal and vertical gaps leave room for their neighbors.
            var gap = CGSize(width:cell.width,height:cell.height)
            for (slot,flight) in flights.enumerated() where flight.revealed {
                if slot%grid.columns > 0 {
                    gap.width = min(gap.width,flight.from.x-flights[slot-1].from.x)
                }
                if slot >= grid.columns {
                    gap.height = min(gap.height,flight.from.y-flights[slot-grid.columns].from.y)
                }
            }
            let reveal = poses.indices.map { i in
                let t = poses[i].position
                let spacing = min(gap.width+(cell.width-gap.width)*t,gap.height+(cell.height-gap.height)*t)
                let span = (regular[i]+compact[i])*0.5*ShelfIconGeometry.bodyFraction
                return poses[i].image*Self.fade(spacing/span,from:1,to:1.12)
            }
            var visibility = poses.map(\.image)
            for flight in flights {
                let dx = flight.to.midX-flight.from.x, dy = flight.to.midY-flight.from.y
                let points = poses.map { CGPoint(x:flight.from.x+dx*$0.position,y:flight.from.y+dy*$0.position) }
                motion.animate(flight.icon,"position",values:points.map { NSValue(point:$0) })
                if let size = flight.previewSize {
                    // The resting image snaps each edge independently, even within one row.
                    let sides = flight.compact ? compact : regular
                    let initial = flight.compact ? compactSide : firstIcon.width
                    motion.animate(flight.icon,"transform",values:poses.indices.map { i in
                        let remaining = 1-poses[i].size
                        let w = sides[i]+(size.width-initial)*remaining
                        let h = sides[i]+(size.height-initial)*remaining
                        return NSValue(caTransform3D:CATransform3DMakeScale(w/flight.to.width,h/flight.to.height,1))
                    })
                } else {
                    motion.animate(flight.icon,"transform",values:compactScale)
                }
                let opacity = canvas.items[flight.index].artworkOpacity
                if flight.revealed {
                    var alpha = poses.indices.map { i in
                        let clearance = min(rim[i].x-points[i].x,rim[i].y-points[i].y)/compact[i]
                        return reveal[i]*Self.fade(clearance,from:0.47,to:0.72)
                    }
                    // A fast-moving rim can clear an entire cell in one tick.
                    // Ease over the visible portion, never past the rim.
                    if let start = alpha.firstIndex(where:{ $0 > 0 }), let end = alpha.lastIndex(where:{ $0 > 0 }) {
                        let span = min(Double(end-start+1),0.11*Double(poses.count-1)/motion.duration)
                        for i in start...end {
                            let distance = canvas.closingFolder ? end-i+1 : i-start+1
                            alpha[i] = min(alpha[i],Self.fade(Double(distance),from:0,to:span))
                        }
                    }
                    for i in visibility.indices { visibility[i] = min(visibility[i],alpha[i]) }
                    motion.animate(flight.icon,"opacity",values:alpha.map { $0*opacity })
                } else if opacity != 1 {
                    motion.animate(flight.icon,"opacity") { 1+(opacity-1)*$0.image }
                }
            }
            // Let the last visible icon lead its label on both paths.
            let labels = visibility.map { Self.fade($0,from:0.42,to:1) }
            motion.animate(canvas.scroll.layer!,"opacity",values:labels)
            let scale = CGSize(width:labelPitch.width/cell.width,height:labelPitch.height/cell.height)
            motion.transform(canvas.scroll,canvas:canvas,origin:origin,travel:delta) { pose in
                CGSize(width:pose.position+scale.width*(1-pose.position),
                       height:pose.position+scale.height*(1-pose.position))
            }
            var offsets: [String:CGSize] = [:]
            for flight in flights {
                let dx = flight.from.x-firstIcon.midX-(flight.to.midX-origin.x)*scale.width
                let dy = flight.from.y-firstIcon.midY-(flight.to.midY-origin.y)*scale.height
                if abs(dx) > 0.5 || abs(dy) > 0.5 { offsets[flight.id] = CGSize(width:dx,height:dy) }
            }
            if !offsets.isEmpty {
                labelPage = canvas.content
                canvas.content.folderLabels = ShelfFolderLabels(motion:motion,initialScale:scale,offsets:offsets)
            }
        }
        if previewGrid.superlayer != nil {
            // A miniature should never grow past a full-size app while
            // dissolving over a differently packed page.
            let iconSide = ShelfTileGeometry.gridArtworkFrame(cell,category:false).width
            let previewSide = sourceTile.previewFrame(0).width*(1+2*ShelfIconGeometry.outsetFraction)
            let source = previewGrid.frame
            let target = hasSharedIcons ? CGRect(x:frame.maxX-cell.width,y:frame.maxY-cell.height,width:cell.width,height:cell.height) : frame
            let fit = min(target.width/source.width,target.height/source.height,iconSide/previewSide)
            motion.animate(previewGrid,"position") {
                NSValue(point:CGPoint(x:source.midX+(target.midX-source.midX)*$0.position,y:source.midY+(target.midY-source.midY)*$0.position))
            }
            motion.animate(previewGrid,"opacity") { hasSharedIcons ? 1-Self.fade($0.size,from:0,to:0.32) : 1-pageOpacity($0) }
            motion.scale(previewGrid) { 1+(fit-1)*$0.size }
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
                if view === canvas.scroll && hasSharedIcons { continue }
                motion.transform(view,canvas:canvas,origin:center,travel:travel) { pose in
                    let scale = fit+(1-fit)*pose.size
                    return CGSize(width:scale,height:scale)
                }
                motion.animate(layer,"opacity",pageOpacity)
            }
        }
    }

    func handOff(_ id:String,in content:ShelfContentSurface) {
        guard let flight = flights.first(where:{ $0.id == id }), let tile = content.tile(at:flight.index) else { return }
        flight.icon.removeFromSuperlayer()
        tile.setFlyingPreviews(nil)
    }

    func refreshArtwork(_ images:[String:CGImage],source:[CGImage]) {
        // Offscreen anchors have a detached tile outside the retained page.
        if sourceTile.superview == nil { sourceTile.applyArtwork(source) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        func refresh(_ id:String,_ icon:CALayer) {
            guard let image = images[id] else { return }
            icon.backgroundColor = nil
            icon.cornerRadius = 0
            icon.contents = image
        }
        for flight in flights { refresh(flight.id,flight.icon) }
        for (id,icon) in icons { refresh(id,icon) }
        CATransaction.commit()
    }

    func endMotion() {
        labelPage?.folderLabels = nil
        labelPage = nil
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
    static let shape = RoundedRectangle(cornerRadius:14)
    private static let glideKey = "list-selection-glide"
    let surface = ShelfControlPlate(role:.selection)
    private var displayPulse: ShelfDisplayPulse?
    private unowned let canvas: ShelfCanvas
    init(canvas:ShelfCanvas) {
        self.canvas = canvas; surface.layer?.opacity = 0
    }
    private func cancelMotion() {
        displayPulse?.invalidate(); displayPulse = nil
        surface.layer?.removeAnimation(forKey:Self.glideKey)
    }
    private func present(_ rect:CGRect) {
        surface.present(Self.shape.path(in:rect).cgPath,
                        style:canvas.calibratedGlassControls ? .calibratedGlass : .glass)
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
        let sameSize = abs(surface.faceFrame.width-target.width) < 0.5 && abs(surface.faceFrame.height-target.height) < 0.5
        if animated && visible && !ShelfInteractionMotion.reduced && surface.faceFrame != target {
            if sameSize, let layer = surface.layer {
                let tx = (layer.presentation()?.value(forKeyPath:"transform.translation.x") as? CGFloat) ?? 0
                let ty = (layer.presentation()?.value(forKeyPath:"transform.translation.y") as? CGFloat) ?? 0
                let visualOrigin = CGPoint(x:surface.faceFrame.minX+tx,y:surface.faceFrame.minY+ty)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                cancelMotion()
                present(target)
                layer.setValue(CGFloat(0),forKeyPath:"transform.translation.x")
                layer.setValue(CGFloat(0),forKeyPath:"transform.translation.y")
                let dx = visualOrigin.x-target.minX, dy = visualOrigin.y-target.minY
                if abs(dx) > 0.05 || abs(dy) > 0.05 {
                    let steps = 24
                    let eases = (0...steps).map { ShelfReveal.ease(Double($0)/Double(steps)) }
                    let animX = CAKeyframeAnimation(keyPath:"transform.translation.x")
                    animX.values = eases.map { dx*(1-$0) }; animX.calculationMode = .linear
                    let animY = CAKeyframeAnimation(keyPath:"transform.translation.y")
                    animY.values = eases.map { dy*(1-$0) }; animY.calculationMode = .linear
                    let group = CAAnimationGroup()
                    group.animations = [animX,animY]; group.duration = 0.20
                    ShelfMotionRate.configure(group)
                    layer.add(group,forKey:Self.glideKey)
                }
                CATransaction.commit()
            } else {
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
            }
        } else if (displayPulse == nil && surface.layer?.animation(forKey:Self.glideKey) == nil) || !animated { cancelMotion(); present(target) }
        ShelfInteractionMotion.set(surface.layer!,"opacity",Float(1),duration:0.12,animated:animated)
    }
}
