import AppKit
import SwiftUI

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

/// Shared SwiftUI page presentation and explicit local motion values. Macro
/// playback owns public page carriers; framework child layers remain private.
@MainActor final class ShelfTileVisual {
    let state = ShelfTileFaceState()
    let motion = ShelfTileMotionState()
    private var retireWork: DispatchWorkItem?
    var face: ShelfTileFace? { state.face }
    var previews: [ShelfPreview] { face?.previews ?? [] }
    private(set) var plateOutline = CGPath(rect:.zero,transform:nil)
    private(set) var plateFillColor = NSColor.clear.cgColor
    private(set) var plateStrokeColor = NSColor.clear.cgColor
    var normalPlateVisible: Bool { face.map { $0.plateVisible && !$0.glass } ?? false }
    static let previewDuration: Double = 0.30
    func configure(tile:ShelfTile, animatePreviewLayout:Bool = false) { update(tile:tile,animateLayout:animatePreviewLayout) }
    func setReflow(_ offset:CGSize, animated:Bool) { motion.setOffset(offset,animated:animated) }
    func setOpacity(_ opacity:Double, animated:Bool = false) { motion.setOpacity(opacity,animated:animated) }
    func setArtworkHidden(_ hidden:Bool) { motion.setArtworkHidden(hidden) }
    func setEditing(_ editing:Bool, animated:Bool = true) { motion.setEditing(editing,animated:animated) }
    func feedback(tile:ShelfTile, animated:Bool = true) { update(tile:tile,animated:animated) }
    private func update(tile:ShelfTile, animated:Bool = true, animateLayout:Bool = false) {
        guard let item = tile.content else { return }
        motion.configureIdentity(item.id)
        let value = ShelfTileFace(item:item,size:tile.bounds.size,pressed:tile.pressed,pressedID:tile.pressedID,
                                  folderTarget:tile.folderTarget,concealedPreview:item.folder ? tile.canvas?.dragLiftID : nil,
                                  focus:tile.chosen && tile.canvas?.keyboardFocusVisible == true && !tile.morphArtworkHidden,
                                  glass:tile.canvas?.rendersLiquidGlass == true,reduced:ShelfInteractionMotion.reduced)
        plateOutline = tile.folderOutline(in:tile.visibleArtworkFrame)
        tile.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = tile.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let style = ShelfFolderPlateStyle(dark:dark)
            plateFillColor = style.fill.cgColor; plateStrokeColor = style.stroke.cgColor
        }
        present(value,animateLayout:animateLayout,animated:animated)
    }
    func present(_ presentation:ShelfTileFace, animateLayout:Bool, animated:Bool = true) {
        let changedIdentity = state.face?.item.id != presentation.item.id
        var value = presentation
        if let previous = state.face, previous.item.id == value.item.id {
            let ids = Set(value.previews.map(\.id))
            value.insertionOrigin = previous.insertionOrigin
            value.retiredPreviews = previous.retiredPreviews.filter { !ids.contains($0.id) }
            if animateLayout {
                let source = previous.geometry.previewFrame(previous.item.size.previewCapacity-1)
                let target = value.geometry.previewFrame(value.item.size.previewCapacity-1)
                value.insertionOrigin = CGPoint(x:source.midX,y:source.midY)
                value.retiredPreviews = previous.displayedPreviews.filter { !ids.contains($0.id) }.map { preview in
                    var retired = preview; retired.retiring = true
                    if !value.reduced {
                        let scale: CGFloat = preview.retiring ? 1 : 0.55
                        retired = ShelfPreview(id:preview.id,image:preview.image,
                            frame:CGRect(x:target.midX-preview.frame.width*scale/2,y:target.midY-preview.frame.height*scale/2,
                                         width:preview.frame.width*scale,height:preview.frame.height*scale),
                            target:preview.target,entrance:preview.entrance,retiring:true)
                    }
                    return retired
                }
            }
        }
        motion.setFolderScale(Double(value.folderScale),animated:animated && !value.reduced && !changedIdentity)
        guard state.face?.matches(value) != true else { return }
        var transaction = Transaction()
        if animateLayout { transaction.animation = .timingCurve(0.2,0.8,0.2,1,duration:value.reduced ? 0.10 : Self.previewDuration) }
        transaction.disablesAnimations = !animated
        withTransaction(transaction) { state.face = value }
        state.faceChanged?()
        if animateLayout || changedIdentity {
            retireWork?.cancel(); retireWork = nil
            if !value.retiredPreviews.isEmpty {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, var face = self.state.face else { return }
                    face.retiredPreviews = []
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { self.state.face = face }
                    self.retireWork = nil
                }
                retireWork = work
                DispatchQueue.main.asyncAfter(deadline:.now()+(value.reduced ? 0.10 : Self.previewDuration)+0.05,execute:work)
            }
        }
    }
    func artworkImage(scale:CGFloat, appearance:NSAppearance) -> CGImage? {
        guard let face else { return nil }
        let renderer = ImageRenderer(content:ShelfTileArtworkContent(face:face,dragSurrogate:true)
            .environment(\.colorScheme,appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .dark : .light))
        renderer.scale = scale
        let rect = face.geometry.artworkFrame
        return renderer.cgImage?.cropping(to:CGRect(x:rect.minX*scale,y:rect.minY*scale,width:rect.width*scale,height:rect.height*scale))
    }
}

/// The same seeded periodic envelope feeds the shared SwiftUI page planes.
/// It is prepared on state changes, never by a per-frame catalogue/layout pass.
@MainActor enum ShelfEditingMotion {
    struct Pose: Sendable, Equatable {
        var rotation:Double; var x:Double; var y:Double
        static let zero = Pose(rotation:0,x:0,y:0)
        func interpolated(to target:Self, progress:Double) -> Self {
            Pose(rotation:rotation+(target.rotation-rotation)*progress,x:x+(target.x-x)*progress,y:y+(target.y-y)*progress)
        }
    }
    struct Profile {
        let samples: [Pose]
        let duration: Double
        var first: Pose { samples[0] }
        var step: Double { duration/Double(samples.count-1) }
    }
    static func profile(id:String) -> Profile {
        let seed = id.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        let phase = Double(seed % 997)/997*2*Double.pi
        let duration = 3.1+Double((seed >> 10) % 101)/160
        let amplitude = 0.0225+Double((seed >> 18) % 101)/16_667
        let samples = (0...120).map { index -> Pose in
            let t = Double(index)/120*2*Double.pi
            let envelope = 0.8+0.2*sin(t+phase)
            return Pose(rotation:amplitude*envelope*(sin(9*t+phase)+0.13*sin(17*t-phase)),
                        x:0.33*sin(7*t+phase),y:0.24*sin(11*t-phase))
        }
        return Profile(samples:samples,duration:duration)
    }
}
