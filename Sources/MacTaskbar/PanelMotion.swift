import AppKit

@MainActor private final class PanelMotionHost: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point,from:superview)) ? self : nil
    }
}

/// Keep the native window stationary while its already-laid-out content moves.
/// Finish/cancel restores ordinary AppKit geometry before enabling interaction.
@MainActor final class PanelMotion {
    private weak var panel: NSPanel?
    private let content: NSView
    private let host: NSView
    private let source: NSRect
    private let destination: NSRect
    private let sourceAlpha: CGFloat
    private let destinationAlpha: CGFloat
    private let envelope: NSRect
    private let originalShadow: Bool
    private let originalIgnoresMouse: Bool
    private let originalAutoresizing: NSView.AutoresizingMask
    private var ending: DispatchWorkItem?
    private var finished = false

    init(panel: NSPanel, to destination: NSRect, alpha: CGFloat, duration: TimeInterval,
         timing: CAMediaTimingFunction, completion: @escaping () -> Void) {
        self.panel = panel; content = panel.contentView!
        source = panel.frame; self.destination = destination.integral
        sourceAlpha = panel.alphaValue; destinationAlpha = alpha
        envelope = source.union(self.destination).integral
        originalShadow = panel.hasShadow; originalIgnoresMouse = panel.ignoresMouseEvents
        originalAutoresizing = content.autoresizingMask
        host = PanelMotionHost(frame: NSRect(origin: .zero,size: envelope.size))
        host.wantsLayer = true
        panel.disableScreenUpdatesUntilFlush()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        content.removeFromSuperview(); panel.contentView = host
        panel.setFrame(envelope,display: false)
        content.autoresizingMask = []; content.frame = NSRect(origin: .zero,size: self.destination.size)
        content.wantsLayer = true; host.addSubview(content); content.layoutSubtreeIfNeeded()
        let layer = content.layer!
        layer.anchorPoint = .zero
        let targetPosition = NSPoint(x:self.destination.minX-envelope.minX,y:self.destination.minY-envelope.minY)
        layer.position = targetPosition; layer.transform = CATransform3DIdentity; layer.opacity = Float(alpha)
        let move = CABasicAnimation(keyPath:"position")
        move.fromValue = NSPoint(x:source.minX-envelope.minX,y:source.minY-envelope.minY); move.toValue = targetPosition
        let scale = CABasicAnimation(keyPath:"transform")
        scale.fromValue = NSValue(caTransform3D:CATransform3DMakeScale(source.width/self.destination.width,source.height/self.destination.height,1))
        scale.toValue = NSValue(caTransform3D:CATransform3DIdentity)
        let fade = CABasicAnimation(keyPath:"opacity"); fade.fromValue = sourceAlpha; fade.toValue = alpha
        let group = CAAnimationGroup(); group.animations = [move,scale,fade]
        group.duration = duration; group.timingFunction = timing; group.fillMode = .forwards; group.isRemovedOnCompletion = false
        layer.add(group,forKey:"panel-motion")
        // Native shadow follows the composited content alpha and transform.
        // Keep it enabled during playback instead of popping it back at completion.
        panel.alphaValue = 1
        panel.invalidateShadow()
        CATransaction.commit()
        let end = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            self.restore(frame:self.destination,alpha:self.destinationAlpha); completion()
        }
        ending = end; DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:end)
    }
    var visibleFrame: NSRect {
        guard !finished, let layer = content.layer?.presentation() else { return finished ? (panel?.frame ?? destination) : source }
        return NSRect(x:envelope.minX+layer.position.x,y:envelope.minY+layer.position.y,
                      width:destination.width*layer.transform.m11,height:destination.height*layer.transform.m22)
    }
    var visibleAlpha: CGFloat {
        finished ? (panel?.alphaValue ?? destinationAlpha) :
            (content.layer?.presentation().map { CGFloat($0.opacity) } ?? sourceAlpha)
    }
    func cancel() {
        guard !finished else { return }
        let frame = visibleFrame
        let alpha = visibleAlpha
        restore(frame:frame,alpha:alpha)
    }
    private func restore(frame: NSRect, alpha: CGFloat) {
        guard !finished, let panel else { return }
        finished = true; ending?.cancel(); ending = nil
        panel.disableScreenUpdatesUntilFlush()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        content.layer?.removeAnimation(forKey:"panel-motion")
        content.layer?.transform = CATransform3DIdentity; content.layer?.opacity = 1
        content.removeFromSuperview(); panel.contentView = content
        panel.setFrame(frame,display:false)
        content.frame = NSRect(origin:.zero,size:panel.frame.size)
        content.layer?.anchorPoint = .zero; content.layer?.position = .zero
        content.autoresizingMask = originalAutoresizing
        content.needsLayout = true; content.layoutSubtreeIfNeeded()
        panel.alphaValue = alpha; panel.hasShadow = originalShadow; panel.ignoresMouseEvents = originalIgnoresMouse
        CATransaction.commit(); CATransaction.flush()
    }
}
