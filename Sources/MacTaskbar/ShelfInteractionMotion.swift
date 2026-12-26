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
        ShelfMotionRate.configure(motion)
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
    var face: ShelfTileFace? { state.face }
    func configure(tile:ShelfTile) { update(tile:tile) }
    func setReflow(_ offset:CGSize, animated:Bool) { motion.setOffset(offset,animated:animated) }
    func setOpacity(_ opacity:Double, animated:Bool = false) { motion.setOpacity(opacity,animated:animated) }
    func setEditing(_ editing:Bool, animated:Bool = true) { motion.setEditing(editing,animated:animated) }
    func feedback(tile:ShelfTile, animated:Bool = true) { update(tile:tile,animated:animated) }
    private func update(tile:ShelfTile, animated:Bool = true) {
        guard let item = tile.content else { return }
        motion.configureIdentity(item.id)
        let value = ShelfTileFace(item:item,size:tile.bounds.size,pressed:tile.pressed,pressedID:tile.pressedID,
                                  folderTarget:tile.folderTarget,concealedPreview:item.folder ? tile.canvas?.dragLiftID : nil,
                                  focus:tile.chosen && tile.canvas?.keyboardFocusVisible == true && !tile.inFolderFlight,
                                  glass:tile.canvas?.rendersLiquidGlass == true,reduced:ShelfInteractionMotion.reduced)
        present(value,animated:animated)
    }
    func present(_ presentation:ShelfTileFace, animated:Bool = true) {
        let changedIdentity = state.face?.item.id != presentation.item.id
        motion.setFolderScale(Double(presentation.folderScale),animated:animated && !presentation.reduced && !changedIdentity)
        guard state.face?.matches(presentation) != true else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        if animated, !presentation.reduced, !changedIdentity, let previous = state.face?.item,
           previous.presentation == presentation.item.presentation,
           (previous.notificationBadge == nil) != (presentation.item.notificationBadge == nil) {
            transaction.animation = .easeOut(duration:presentation.item.notificationBadge == nil ? 0.10 : 0.12)
        }
        withTransaction(transaction) { state.face = presentation }
        state.faceChanged?()
    }
    func artworkImage(scale:CGFloat, appearance:NSAppearance, dragSurrogate:Bool = true, includePlate:Bool = true) -> CGImage? {
        guard let face else { return nil }
        let renderer = ImageRenderer(content:ShelfTileArtworkContent(face:face,dragSurrogate:dragSurrogate,includePlate:includePlate)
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
