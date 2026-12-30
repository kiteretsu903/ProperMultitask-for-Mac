import AppKit
import QuartzCore

/// Live visible glass plate geometry (excluding outer shadow padding) and composited opacity
/// used to morph seamlessly between hover popovers (Window Previews, Stickies, Clipboard, Running Apps).
struct HoverPopoverPose: Equatable {
    let plateFrame: NSRect
    let alpha: CGFloat

    func windowFrame(shadowInset: CGFloat) -> NSRect {
        plateFrame.insetBy(dx: -shadowInset, dy: -shadowInset)
    }

    private func windowFrame(plateInsets: NSEdgeInsets) -> NSRect {
        NSRect(
            x: plateFrame.minX - plateInsets.left,
            y: plateFrame.minY - plateInsets.bottom,
            width: plateFrame.width + plateInsets.left + plateInsets.right,
            height: plateFrame.height + plateInsets.bottom + plateInsets.top
        )
    }

    /// Source window frame for `PanelMotion` so an incoming panel's glass plate
    /// (positioned at `plateInsets` inside `targetWindowFrame`) aligns pixel-for-pixel
    /// with `plateFrame` at t = 0 even when source and destination sizes differ.
    func motionSourceWindowFrame(
        forTargetWindowFrame targetWindowFrame: NSRect,
        plateInsets: NSEdgeInsets
    ) -> NSRect {
        let targetPlateWidth = targetWindowFrame.width - plateInsets.left - plateInsets.right
        let targetPlateHeight = targetWindowFrame.height - plateInsets.bottom - plateInsets.top
        guard targetPlateWidth > 1, targetPlateHeight > 1,
              plateFrame.width > 1, plateFrame.height > 1 else {
            return windowFrame(plateInsets: plateInsets)
        }
        let sx = plateFrame.width / targetPlateWidth
        let sy = plateFrame.height / targetPlateHeight
        return NSRect(
            x: plateFrame.minX - plateInsets.left * sx,
            y: plateFrame.minY - plateInsets.bottom * sy,
            width: targetWindowFrame.width * sx,
            height: targetWindowFrame.height * sy
        )
    }

    func motionSourceWindowFrame(forTargetWindowFrame targetWindowFrame: NSRect, shadowInset: CGFloat) -> NSRect {
        motionSourceWindowFrame(
            forTargetWindowFrame: targetWindowFrame,
            plateInsets: NSEdgeInsets(top: shadowInset, left: shadowInset, bottom: shadowInset, right: shadowInset)
        )
    }

    /// Extract the live on-screen glass plate rect from a window's visual frame,
    /// accounting for non-uniform scale while `PanelMotion` animates toward `restingWindowFrame`.
    static func livePlateFrame(
        visualWindowFrame: NSRect,
        restingWindowFrame: NSRect,
        plateInsets: NSEdgeInsets
    ) -> NSRect {
        let restingWidth = max(1, restingWindowFrame.width)
        let restingHeight = max(1, restingWindowFrame.height)
        let sx = visualWindowFrame.width / restingWidth
        let sy = visualWindowFrame.height / restingHeight
        let restingPlateWidth = max(0, restingWindowFrame.width - plateInsets.left - plateInsets.right)
        let restingPlateHeight = max(0, restingWindowFrame.height - plateInsets.bottom - plateInsets.top)
        return NSRect(
            x: visualWindowFrame.minX + plateInsets.left * sx,
            y: visualWindowFrame.minY + plateInsets.bottom * sy,
            width: restingPlateWidth * sx,
            height: restingPlateHeight * sy
        )
    }

    static func livePlateFrame(
        visualWindowFrame: NSRect,
        restingWindowFrame: NSRect,
        shadowInset: CGFloat
    ) -> NSRect {
        livePlateFrame(
            visualWindowFrame: visualWindowFrame,
            restingWindowFrame: restingWindowFrame,
            plateInsets: NSEdgeInsets(top: shadowInset, left: shadowInset, bottom: shadowInset, right: shadowInset)
        )
    }
}

enum HoverPopoverMotion {
    static let anchorGap: CGFloat = 8
    static let travel: CGFloat = 4
    static let openDuration: TimeInterval = 0.20
    static let closeDuration: TimeInterval = 0.16
    static let openTiming = CAMediaTimingFunction(controlPoints: 1.0 / 3, 1, 2.0 / 3, 1)
    static let closeTiming = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1.0 / 3)
    static let openCurve: PanelMotionCurve = .timing(duration: openDuration, function: openTiming)
    static let closeCurve: PanelMotionCurve = .timing(duration: closeDuration, function: closeTiming)
    static let contentFadeKey = "hover-popover-handoff-content-fade"
    static let contentFadeFromOpacity: Float = 0.2
    static let contentFadeDuration: TimeInterval = 0.12

    /// Adaptive spring curve for cross-popover and preview-switch handoffs.
    /// Small size changes stay crisp (0.19s, 0.04 bounce), while large geometry jumps
    /// lengthen and damp smoothly (up to 0.30s, 0.0 bounce) to prevent visual whiplash.
    static func handoffCurve(from sourcePlate: NSRect, to targetPlate: NSRect) -> PanelMotionCurve {
        let sw = max(1, sourcePlate.width)
        let sh = max(1, sourcePlate.height)
        let tw = max(1, targetPlate.width)
        let th = max(1, targetPlate.height)
        let ratio = max(max(tw / sw, sw / tw), max(th / sh, sh / th))
        let t = min(1, max(0, (ratio - 1.3) / 1.4))
        let perceptualDuration = 0.19 + 0.11 * Double(t)
        let bounce = 0.04 * (1 - t)
        let fadeDuration = 0.18 + 0.04 * Double(t)
        return .spring(
            perceptualDuration: perceptualDuration,
            bounce: bounce,
            fadeDuration: fadeDuration
        )
    }

    /// Corridor bridging the vertical gap between a taskbar anchor button and its hover popover plate.
    static func hoverBridgeRect(plateFrame: NSRect, anchorRect: NSRect) -> NSRect {
        guard !plateFrame.isEmpty, !anchorRect.isEmpty,
              plateFrame.minY >= anchorRect.minY,
              plateFrame.maxY > anchorRect.maxY else {
            return .zero
        }
        let minX = min(anchorRect.minX, plateFrame.minX)
        let maxX = max(anchorRect.maxX, plateFrame.maxX)
        let lowY = min(anchorRect.maxY, plateFrame.minY) - 1
        let highY = max(anchorRect.maxY, plateFrame.minY) + 1
        return NSRect(x: minX, y: lowY, width: max(0, maxX - minX), height: max(0, highY - lowY))
    }

    static func containsHoverPoint(_ point: NSPoint, plateFrame: NSRect, anchorRect: NSRect) -> Bool {
        plateFrame.contains(point) || hoverBridgeRect(plateFrame: plateFrame, anchorRect: anchorRect).contains(point)
    }

    @MainActor static func animatePresentation(on layer: CALayer?, fromOpacity: Float, fromY: CGFloat, opening: Bool) {
        guard let layer else { return }
        let duration = opening ? openDuration : closeDuration
        let timing = opening ? openTiming : closeTiming
        let toOpacity: Float = opening ? 1 : 0
        let toY: CGFloat = opening ? 0 : -travel
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "stickies-opacity")
        layer.removeAnimation(forKey: "stickies-translation-y")
        layer.opacity = toOpacity
        layer.transform = CATransform3DMakeTranslation(0, toY, 0)
        CATransaction.commit()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = fromOpacity
        opacityAnim.toValue = toOpacity
        opacityAnim.duration = duration
        opacityAnim.timingFunction = timing
        opacityAnim.fillMode = .both
        opacityAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(opacityAnim)
        layer.add(opacityAnim, forKey: "stickies-opacity")

        if abs(fromY - toY) > 0.01 {
            let moveAnim = CABasicAnimation(keyPath: "transform.translation.y")
            moveAnim.fromValue = fromY
            moveAnim.toValue = toY
            moveAnim.duration = duration
            moveAnim.timingFunction = timing
            moveAnim.fillMode = .both
            moveAnim.isRemovedOnCompletion = true
            ShelfMotionRate.configure(moveAnim)
            layer.add(moveAnim, forKey: "stickies-translation-y")
        }
    }

    @MainActor static func animateContentHandoffFadeIn(on layer: CALayer?) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: contentFadeKey)
        layer.opacity = 1
        CATransaction.commit()

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = contentFadeFromOpacity
        fade.toValue = Float(1)
        fade.duration = contentFadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.fillMode = .both
        fade.isRemovedOnCompletion = true
        ShelfMotionRate.configure(fade)
        layer.add(fade, forKey: contentFadeKey)
    }

    @MainActor static func clearContentHandoffFade(on layer: CALayer?) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: contentFadeKey)
        layer.opacity = 1
        CATransaction.commit()
    }
}
