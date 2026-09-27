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
    func configure(tile: ShelfTile) {
        guard let item = tile.content else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.frame = tile.bounds; folder = item.folder; small = item.size == .small; art = tile.artworkFrame
        plate.path = tile.folderOutline(in:tile.visibleArtworkFrame).copy()
        let dark = tile.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        plate.fillColor = (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? NSColor.controlBackgroundColor : NSColor.white.withAlphaComponent(dark ? 0.16 : 0.43)).cgColor
        plate.strokeColor = NSColor.white.withAlphaComponent(dark ? 0.13 : 0.28).cgColor; plate.lineWidth = 0.5
        plate.opacity = folder ? 1 : 0
        icons.forEach { $0.removeFromSuperlayer() }; icons = []; shades = []; frames = []
        let count = item.folder ? min(item.artwork.count,item.size == .small ? 9 : item.size.rawValue*item.size.rawValue+3) : 1
        for i in 0..<count {
            let icon = CALayer(), shade = CALayer(), mask = CALayer()
            let image = item.artwork.indices.contains(i) ? item.artwork[i] : ShelfTileContent.placeholder
            let body: CGRect
            if !folder { body = art }
            else {
                let last = item.size.rawValue*item.size.rawValue-1
                let rect = small || i < last ? tile.previewFrame(i) : tile.entrancePreviewFrame(i-last)
                body = rect.insetBy(dx:-rect.width*100/824,dy:-rect.height*100/824)
            }
            icon.frame = body; icon.contents = image; icon.contentsGravity = .resizeAspect
            if image === ShelfTileContent.placeholder {
                icon.backgroundColor = NSColor.quaternaryLabelColor.cgColor; icon.cornerRadius = min(body.width,body.height)*0.2
            }
            icon.opacity = item.available || folder ? 1 : 0.45
            shade.frame = icon.bounds; shade.backgroundColor = NSColor.black.cgColor; shade.opacity = 0
            mask.frame = shade.bounds; mask.contents = image; mask.contentsGravity = .resizeAspect
            shade.mask = mask; icon.addSublayer(shade); root.addSublayer(icon)
            icons.append(icon); shades.append(shade); frames.append(body)
        }
        if folder && !small && item.artwork.count <= item.size.rawValue*item.size.rawValue-1 {
            let icon = CALayer(), rect = tile.previewFrame(item.size.rawValue*item.size.rawValue-1)
            icon.frame = rect.insetBy(dx:rect.width*0.28,dy:rect.height*0.28)
            icon.contents = NSImage(systemSymbolName:"square.grid.2x2.fill",accessibilityDescription:nil)
            root.addSublayer(icon); icons.append(icon); shades.append(CALayer()); frames.append(icon.frame)
        }
        CATransaction.commit()
    }
    func feedback(tile: ShelfTile, animated: Bool = true) {
        guard let item = tile.content else { return }
        let merge = tile.folderTarget && !folder
        ShelfInteractionMotion.set(plate,"opacity",folder || merge ? Float(1) : Float(0),animated:animated)
        for i in icons.indices {
            let selected: Bool
            if !folder { selected = tile.pressed }
            else if small { selected = tile.pressed && tile.pressedID == item.id }
            else {
                let last = item.size.rawValue*item.size.rawValue-1
                selected = tile.pressed && (i < last ? (item.previewIDs.indices.contains(i) && item.previewIDs[i] == tile.pressedID) : tile.pressedID == item.id)
            }
            var scale: CGFloat = selected && !ShelfInteractionMotion.reduced ? 0.96 : 1
            var x: CGFloat = 0, y: CGFloat = 0
            if merge, !ShelfInteractionMotion.reduced {
                let body = tile.visibleArtworkFrame
                let size = body.width*(1-2*0.15-2*0.07)/3
                let center = CGPoint(x:body.minX+body.width*0.15+size/2,y:body.minY+body.height*0.15+size/2)
                scale = size/(frames[i].width*824/1024)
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
