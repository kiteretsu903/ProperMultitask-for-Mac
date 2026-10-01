import AppKit

/// All autonomous feedback shares an interruptible compositor curve. Pointer
/// positions themselves are set without animation, so the drag never trails.
@MainActor enum ShelfInteractionMotion {
    static let reflowDuration: Double = 0.44
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func set(_ layer: CALayer, _ key: String, _ value: Any, duration: Double = 0.22, animated: Bool = true) {
        let old = layer.presentation()?.value(forKeyPath:key) ?? layer.value(forKeyPath:key)
        let model = layer.value(forKeyPath:key)
        if let a = model as? NSObject, let b = value as? NSObject, a.isEqual(b) {
            if !animated { layer.removeAnimation(forKey:"shelf-"+key) }
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.setValue(value,forKeyPath:key); CATransaction.commit()
        guard animated, let old else { layer.removeAnimation(forKey:"shelf-"+key); return }
        let motion = CABasicAnimation(keyPath:key); motion.fromValue = old; motion.toValue = value
        motion.duration = reduced ? 0.10 : duration
        motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        layer.add(motion,forKey:"shelf-"+key)
    }
    static func transform(x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1) -> NSValue {
        NSValue(caTransform3D:CATransform3DScale(CATransform3DMakeTranslation(x,y,0),scale,scale,1))
    }
}

/// Artwork is separate from its caption and keyboard focus. Each preview has
/// its own layer, so pressing an app inside a large folder affects only that app.
@MainActor final class ShelfTileVisual {
    let root = CALayer()
    let plate = CAShapeLayer()
    private(set) var icons: [CALayer] = []
    private var shades: [CALayer] = []
    private var frames: [CGRect] = []
    private var folder = false
    private var small = false
    private var art = CGRect.zero
    init() { root.addSublayer(plate); root.masksToBounds = false }
    private struct PreviewLayer { let icon: CALayer; let shade: CALayer }
    private var categoryIdentity: String?
    private var iconIDs: [String] = []
    private var retired: [String:PreviewLayer] = [:]
    private var retireWork: DispatchWorkItem?
    private var overflowCenter = CGPoint.zero
    static let previewDuration: Double = 0.30
    private func movePreview(_ layer: CALayer, position: CGPoint, size: CGSize, opacity: Float) {
        let move = CABasicAnimation(keyPath:"position"); move.fromValue = NSValue(point:position); move.toValue = NSValue(point:layer.position)
        let resize = CABasicAnimation(keyPath:"bounds.size"); resize.fromValue = NSValue(size:size); resize.toValue = NSValue(size:layer.bounds.size)
        let fade = CABasicAnimation(keyPath:"opacity"); fade.fromValue = opacity; fade.toValue = layer.opacity
        let group = CAAnimationGroup(); group.animations = ShelfInteractionMotion.reduced ? [fade] : [move,resize,fade]
        group.duration = ShelfInteractionMotion.reduced ? 0.10 : Self.previewDuration
        group.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        layer.add(group,forKey:"shelf-category-preview")
    }
    func configure(tile: ShelfTile, animatePreviewLayout: Bool = false) {
        guard let item = tile.content else { return }
        let reuse = item.category && categoryIdentity == item.id
        let animate = reuse && animatePreviewLayout
        let previous = reuse ? Dictionary(uniqueKeysWithValues:icons.indices.map { (iconIDs[$0],PreviewLayer(icon:icons[$0],shade:shades[$0])) }) : [:]
        let oldOverflow = overflowCenter
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.frame = tile.bounds; root.isHidden = item.presentation == .letterHeader || item.presentation == .letterChoice; folder = item.folder; small = item.size == .small; art = tile.artworkFrame
        plate.path = tile.folderOutline(in:tile.visibleArtworkFrame).copy()
        let dark = tile.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        plate.fillColor = (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? NSColor.controlBackgroundColor : NSColor.white.withAlphaComponent(dark ? 0.16 : 0.43)).cgColor
        plate.strokeColor = NSColor.white.withAlphaComponent(dark ? 0.13 : 0.28).cgColor; plate.lineWidth = 0.5
        tile.updateFolderMaterial()
        plate.opacity = folder && tile.canvas?.rendersLiquidGlass != true ? 1 : 0
        if !reuse {
            retireWork?.cancel(); retireWork = nil
            icons.forEach { $0.removeFromSuperlayer() }; retired.values.forEach { $0.icon.removeFromSuperlayer() }; retired.removeAll()
        }
        icons = []; shades = []; frames = []; iconIDs = []
        categoryIdentity = item.category ? item.id : nil
        let overflow = tile.previewFrame(max(0,item.size.rawValue*item.size.rawValue-1))
        overflowCenter = CGPoint(x:overflow.midX,y:overflow.midY)
        let count = item.folder ? min(item.artwork.count,item.size == .small ? 9 : item.size.rawValue*item.size.rawValue+3) : 1
        for i in 0..<count {
            let id = item.previewIDs.indices.contains(i) ? item.previewIDs[i] : "slot:\(i)"
            let existing = previous[id] ?? retired.removeValue(forKey:id)
            let icon = existing?.icon ?? CALayer(), shade = existing?.shade ?? CALayer()
            let displayed = icon.presentation()
            let startPosition = displayed?.position ?? icon.position, startSize = displayed?.bounds.size ?? icon.bounds.size
            let startOpacity = displayed?.opacity ?? icon.opacity
            let image = item.artwork.indices.contains(i) ? item.artwork[i] : ShelfTileContent.placeholder
            let body: CGRect
            if !folder { body = art }
            else {
                let direct = item.directPreviewCount
                let rect = small || i < direct ? tile.previewFrame(i) : tile.entrancePreviewFrame(i-direct)
                body = rect.insetBy(dx:-rect.width*ShelfIconGeometry.outsetFraction,dy:-rect.height*ShelfIconGeometry.outsetFraction)
            }
            icon.frame = body; icon.contents = image; icon.contentsGravity = .resizeAspect
            icon.backgroundColor = image === ShelfTileContent.placeholder ? NSColor.quaternaryLabelColor.cgColor : nil
            icon.cornerRadius = image === ShelfTileContent.placeholder ? min(body.width,body.height)*0.2 : 0
            icon.opacity = item.available || folder ? 1 : 0.45
            shade.frame = icon.bounds; shade.backgroundColor = NSColor.black.cgColor; shade.opacity = 0
            let mask = shade.mask ?? CALayer()
            mask.frame = shade.bounds; mask.contents = image; mask.contentsGravity = .resizeAspect
            shade.mask = mask; if shade.superlayer == nil { icon.addSublayer(shade) }; root.addSublayer(icon)
            icons.append(icon); shades.append(shade); frames.append(body); iconIDs.append(id)
            if animate {
                movePreview(icon,position:existing == nil ? oldOverflow : startPosition,
                            size:existing == nil ? CGSize(width:body.width*0.55,height:body.height*0.55) : startSize,
                            opacity:existing == nil ? 0 : startOpacity)
            }
        }
        for (id,preview) in previous where !iconIDs.contains(id) {
            if animate {
                let layer = preview.icon, displayed = layer.presentation()
                let position = displayed?.position ?? layer.position, size = displayed?.bounds.size ?? layer.bounds.size
                let opacity = displayed?.opacity ?? layer.opacity
                layer.position = overflowCenter; layer.bounds.size = CGSize(width:size.width*0.55,height:size.height*0.55); layer.opacity = 0
                movePreview(layer,position:position,size:size,opacity:opacity); retired[id] = preview
            } else { preview.icon.removeFromSuperlayer() }
        }
        if !retired.isEmpty {
            retireWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.retired.values.forEach { $0.icon.removeFromSuperlayer() }; self.retired.removeAll(); self.retireWork = nil
            }
            retireWork = work; DispatchQueue.main.asyncAfter(deadline:.now()+Self.previewDuration+0.05,execute:work)
        }
        if folder && !small && !item.category && item.artwork.count <= item.size.rawValue*item.size.rawValue-1 {
            let icon = CALayer(), rect = tile.previewFrame(item.size.rawValue*item.size.rawValue-1)
            icon.frame = rect.insetBy(dx:rect.width*0.28,dy:rect.height*0.28)
            icon.contents = NSImage(systemSymbolName:"square.grid.2x2.fill",accessibilityDescription:nil)?.withSymbolConfiguration(.init(paletteColors:[dark ? NSColor.white.withAlphaComponent(0.7) : NSColor.black.withAlphaComponent(0.7)]))
            root.addSublayer(icon); icons.append(icon); shades.append(CALayer()); frames.append(icon.frame); iconIDs.append("entrance")
        }
        CATransaction.commit()
    }
    func feedback(tile: ShelfTile, animated: Bool = true) {
        guard let item = tile.content else { return }
        let merge = tile.folderTarget && !folder
        tile.updateFolderMaterial()
        ShelfInteractionMotion.set(plate,"opacity",(folder || merge) && tile.canvas?.rendersLiquidGlass != true ? Float(1) : Float(0),animated:animated)
        for i in icons.indices {
            let selected: Bool
            if !folder { selected = tile.pressed }
            else if small { selected = tile.pressed && tile.pressedID == item.id }
            else {
                let direct = item.directPreviewCount
                selected = tile.pressed && (i < direct ? (item.previewIDs.indices.contains(i) && item.previewIDs[i] == tile.pressedID) : tile.pressedID == item.id)
            }
            var scale: CGFloat = selected && !ShelfInteractionMotion.reduced ? 0.96 : 1
            var x: CGFloat = 0, y: CGFloat = 0
            if merge, !ShelfInteractionMotion.reduced {
                let body = tile.visibleArtworkFrame
                let size = body.width*(1-2*0.15-2*0.07)/3
                let center = CGPoint(x:body.minX+body.width*0.15+size/2,y:body.minY+body.height*0.15+size/2)
                scale = size/(frames[i].width*ShelfIconGeometry.bodyFraction)
                x = center.x-frames[i].midX; y = center.y-frames[i].midY
            }
            let hidden = folder && item.previewIDs.indices.contains(i) && item.previewIDs[i] == tile.canvas?.dragLiftID
            ShelfInteractionMotion.set(icons[i],"opacity",Float(hidden ? 0 : (item.available || folder ? 1 : 0.45)),animated:false)
            ShelfInteractionMotion.set(icons[i],"transform",ShelfInteractionMotion.transform(x:x,y:y,scale:scale),duration:selected ? 0.09 : 0.22,animated:animated)
            ShelfInteractionMotion.set(shades[i],"opacity",Float(selected ? 0.16 : 0),duration:0.10,animated:animated)
        }
        let scale: CGFloat = folder && tile.folderTarget && !ShelfInteractionMotion.reduced ? 1.035 : 1
        ShelfInteractionMotion.set(root,"transform",ShelfInteractionMotion.transform(scale:scale),animated:animated)
    }
}

/// A slow-changing, periodic envelope avoids a rigid alternating metronome.
/// The compositor plays the track; no per-frame main-thread timer is needed.
@MainActor enum ShelfEditingMotion {
    static let loopKey = "shelf-edit-jiggle"
    static let transitionKey = "shelf-edit-settle"
    static func track(id: String) -> CAAnimationGroup {
        let seed = id.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        let phase = Double(seed % 997) / 997 * 2 * Double.pi
        let duration = 3.1 + Double((seed >> 10) % 101) / 160
        let amplitude = 0.0225 + Double((seed >> 18) % 101) / 16_667
        let count = 120
        var rotations = [Double](), xs = [Double](), ys = [Double]()
        for i in 0...count {
            let t = Double(i) / Double(count) * 2 * Double.pi
            let envelope = 0.8 + 0.2 * sin(t + phase)
            rotations.append(amplitude * envelope * (sin(9*t + phase) + 0.13*sin(17*t - phase)))
            xs.append(0.33 * sin(7*t + phase))
            ys.append(0.24 * sin(11*t - phase))
        }
        func motion(_ key: String, _ values: [Double]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values; animation.calculationMode = .linear; animation.duration = duration
            return animation
        }
        let group = CAAnimationGroup()
        group.animations = [motion("transform.rotation.z",rotations),motion("transform.translation.x",xs),motion("transform.translation.y",ys)]
        group.duration = duration; group.repeatCount = .infinity
        return group
    }
    static func update(_ layer: CALayer, id: String, active: Bool, reduced: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, animated: Bool = true) {
        if active && !reduced {
            guard layer.animation(forKey:loopKey)?.value(forKey:"shelfIdentity") as? String != id else { return }
            let group = track(id:id)
            group.setValue(id,forKey:"shelfIdentity")
            let current = layer.presentation()?.transform ?? layer.transform
            layer.removeAnimation(forKey:transitionKey)
            if animated, let tracks = group.animations as? [CAKeyframeAnimation] {
                let angle = (tracks[0].values?.first as? Double) ?? 0
                let x = (tracks[1].values?.first as? Double) ?? 0
                let y = (tracks[2].values?.first as? Double) ?? 0
                let start = CATransform3DRotate(CATransform3DMakeTranslation(x,y,0),angle,0,0,1)
                let enter = CABasicAnimation(keyPath:"transform")
                enter.fromValue = NSValue(caTransform3D:current); enter.toValue = NSValue(caTransform3D:start)
                enter.duration = 0.14; enter.timingFunction = CAMediaTimingFunction(name:.easeOut)
                layer.add(enter,forKey:transitionKey)
                group.beginTime = layer.convertTime(CACurrentMediaTime(),from:nil) + enter.duration
            }
            layer.add(group,forKey:loopKey)
        } else {
            let looping = layer.animation(forKey:loopKey) != nil
            let wasMoving = looping || layer.animation(forKey:transitionKey) != nil
            guard wasMoving, looping || !animated || reduced else { return }
            let current = layer.presentation()?.transform ?? layer.transform
            layer.removeAnimation(forKey:loopKey); layer.removeAnimation(forKey:transitionKey)
            CATransaction.begin(); CATransaction.setDisableActions(true); layer.transform = CATransform3DIdentity; CATransaction.commit()
            if wasMoving && animated && !reduced {
                let settle = CABasicAnimation(keyPath:"transform")
                settle.fromValue = NSValue(caTransform3D:current); settle.toValue = NSValue(caTransform3D:CATransform3DIdentity)
                settle.duration = 0.18; settle.timingFunction = CAMediaTimingFunction(name:.easeOut)
                layer.add(settle,forKey:transitionKey)
            }
        }
    }
}
