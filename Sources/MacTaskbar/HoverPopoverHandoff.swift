import AppKit
import QuartzCore

/// Live visible glass plate geometry (excluding outer shadow padding) and composited opacity
/// used to morph seamlessly between hover popovers (Window Previews, Stickies, Running Apps).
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
    static let handoffCurve: PanelMotionCurve = .spring(perceptualDuration: 0.19, bounce: 0.04, fadeDuration: 0.18)
    static let openCurve: PanelMotionCurve = .timing(duration: 0.20, function: CAMediaTimingFunction(controlPoints: 1.0 / 3, 1, 2.0 / 3, 1))
    static let closeCurve: PanelMotionCurve = .timing(duration: 0.16, function: CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1.0 / 3))
}
