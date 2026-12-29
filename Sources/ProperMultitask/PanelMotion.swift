import AppKit
import QuartzCore
import struct SwiftUI.Spring

@MainActor private final class PanelMotionHost: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point,from:superview)) ? self : nil
    }
}

enum PanelMotionCurve {
    case timing(duration: TimeInterval, function: CAMediaTimingFunction)
    case spring(perceptualDuration: TimeInterval, bounce: CGFloat, fadeDuration: TimeInterval)
}

/// Keep the native window stationary while its already-laid-out content moves.
/// Finish/cancel restores ordinary AppKit geometry before enabling interaction.
@MainActor final class PanelMotion {
    private static let animationKeys = [
        "panel-motion-position",
        "panel-motion-transform",
        "panel-motion-opacity"
    ]
    private weak var panel: NSPanel?
    private let content: NSView
    private let host: NSView
    private let source: NSRect
    let destination: NSRect
    private let sourceAlpha: CGFloat
    private let destinationAlpha: CGFloat
    private let envelope: NSRect
    private let originalShadow: Bool
    private let originalIgnoresMouse: Bool
    private let originalAutoresizing: NSView.AutoresizingMask
    private var ending: DispatchWorkItem?
    private var finished = false

    init(panel: NSPanel, to destination: NSRect, alpha: CGFloat, curve: PanelMotionCurve,
         from: (frame: NSRect, alpha: CGFloat)? = nil, content replacementContent: NSView? = nil,
         completion: @escaping () -> Void) {
        self.panel = panel
        let activeContent = replacementContent ?? panel.contentView!
        content = activeContent
        source = from?.frame ?? panel.frame
        self.destination = destination.integral
        sourceAlpha = from?.alpha ?? panel.alphaValue
        destinationAlpha = alpha
        envelope = source.union(self.destination).integral
        originalShadow = panel.hasShadow; originalIgnoresMouse = panel.ignoresMouseEvents
        originalAutoresizing = activeContent.autoresizingMask
        host = PanelMotionHost(frame: NSRect(origin: .zero,size: envelope.size))
        host.wantsLayer = true
        panel.disableScreenUpdatesUntilFlush()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if replacementContent == nil { activeContent.removeFromSuperview() }
        panel.contentView = host
        panel.setFrame(envelope,display: false)
        activeContent.autoresizingMask = []; activeContent.frame = NSRect(origin: .zero,size: self.destination.size)
        activeContent.wantsLayer = true; host.addSubview(activeContent); activeContent.layoutSubtreeIfNeeded()
        let layer = activeContent.layer!
        layer.anchorPoint = .zero
        let startPosition = NSPoint(x:source.minX-envelope.minX,y:source.minY-envelope.minY)
        let targetPosition = NSPoint(x:self.destination.minX-envelope.minX,y:self.destination.minY-envelope.minY)
        let startTransform = CATransform3DMakeScale(
            source.width/max(1,self.destination.width),
            source.height/max(1,self.destination.height),1)
        layer.position = targetPosition; layer.transform = CATransform3DIdentity; layer.opacity = Float(alpha)
        let completionDelay: TimeInterval
        switch curve {
        case .timing(let duration, let function):
            let move = CABasicAnimation(keyPath:"position")
            move.fromValue = startPosition; move.toValue = targetPosition
            move.duration = duration; move.timingFunction = function
            move.fillMode = .forwards; move.isRemovedOnCompletion = false
            ShelfMotionRate.configure(move)
            let scale = CABasicAnimation(keyPath:"transform")
            scale.fromValue = NSValue(caTransform3D:startTransform); scale.toValue = NSValue(caTransform3D:CATransform3DIdentity)
            scale.duration = duration; scale.timingFunction = function
            scale.fillMode = .forwards; scale.isRemovedOnCompletion = false
            ShelfMotionRate.configure(scale)
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = sourceAlpha; fade.toValue = alpha
            fade.duration = duration; fade.timingFunction = function
            fade.fillMode = .forwards; fade.isRemovedOnCompletion = false
            ShelfMotionRate.configure(fade)
            layer.add(move,forKey:"panel-motion-position")
            layer.add(scale,forKey:"panel-motion-transform")
            layer.add(fade,forKey:"panel-motion-opacity")
            completionDelay = duration
        case .spring(let perceptualDuration, let bounce, let fadeDuration):
            let move = CASpringAnimation(perceptualDuration:perceptualDuration,bounce:bounce)
            move.keyPath = "position"
            move.fromValue = startPosition; move.toValue = targetPosition
            move.duration = move.settlingDuration
            move.fillMode = .forwards; move.isRemovedOnCompletion = false
            ShelfMotionRate.configure(move)
            let scale = CASpringAnimation(perceptualDuration:perceptualDuration,bounce:bounce)
            scale.keyPath = "transform"
            scale.fromValue = NSValue(caTransform3D:startTransform); scale.toValue = NSValue(caTransform3D:CATransform3DIdentity)
            scale.duration = scale.settlingDuration
            scale.fillMode = .forwards; scale.isRemovedOnCompletion = false
            ShelfMotionRate.configure(scale)
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = sourceAlpha; fade.toValue = alpha
            fade.duration = fadeDuration; fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
            fade.fillMode = .forwards; fade.isRemovedOnCompletion = false
            ShelfMotionRate.configure(fade)
            let start = layer.convertTime(CACurrentMediaTime(), from: nil)
            move.beginTime = start
            scale.beginTime = start
            fade.beginTime = start
            layer.add(move,forKey:"panel-motion-position")
            layer.add(scale,forKey:"panel-motion-transform")
            layer.add(fade,forKey:"panel-motion-opacity")
            completionDelay = max(move.settlingDuration,max(scale.settlingDuration,fadeDuration))
        }
        // Native shadow follows the composited content alpha and transform.
        // Keep it enabled during playback instead of popping it back at completion.
        panel.alphaValue = 1
        panel.invalidateShadow()
        CATransaction.commit()
        let end = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            self.settle(); completion()
        }
        ending = end; DispatchQueue.main.asyncAfter(deadline:.now()+completionDelay,execute:end)
    }
    var visibleFrame: NSRect {
        guard !finished, let layer = content.layer?.presentation() else { return finished ? (panel?.frame ?? destination) : source }
        return NSRect(x:envelope.minX+layer.position.x,y:envelope.minY+layer.position.y,
                      width:destination.width*layer.transform.m11,height:destination.height*layer.transform.m22)
    }
    /// A new window takes over on the next display update. The presentation
    /// layer still reports the last composited frame, which can be far behind
    /// on a wide resize. Continue the outgoing spring on its own layer clock.
    var handoffFrame: NSRect {
        guard !finished, let layer = content.layer, let screen = panel?.screen,
              let move = layer.animation(forKey: "panel-motion-position") as? CASpringAnimation else {
            return visibleFrame
        }
        let spring = Spring(mass: move.mass, stiffness: move.stiffness, damping: move.damping)
        let time = layer.convertTime(CACurrentMediaTime() + screen.minimumRefreshInterval, from: nil) - move.beginTime
        return spring.value(fromValue: source, toValue: destination, initialVelocity: .zero, time: time)
    }
    var visibleAlpha: CGFloat {
        finished ? (panel?.alphaValue ?? destinationAlpha) :
            (content.layer?.presentation().map { CGFloat($0.opacity) } ?? sourceAlpha)
    }
    /// Sample current pose and detach timers/animations without flushing or laying out outgoing views.
    func interrupt() -> (frame: NSRect, alpha: CGFloat) {
        let frame = visibleFrame
        let alpha = visibleAlpha
        finished = true
        ending?.cancel(); ending = nil
        if let layer = content.layer {
            Self.animationKeys.forEach { layer.removeAnimation(forKey:$0) }
        }
        return (frame,alpha)
    }
    /// Keep the live transform on the stationary host for the outgoing fade.
    /// Restoring the window here would reflow the content at an intermediate size.
    func freeze() {
        let pose = interrupt()
        guard let layer = content.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = NSPoint(x: pose.frame.minX - envelope.minX, y: pose.frame.minY - envelope.minY)
        layer.transform = CATransform3DMakeScale(pose.frame.width / destination.width, pose.frame.height / destination.height, 1)
        layer.opacity = Float(pose.alpha)
        CATransaction.commit()
    }
    func settle() {
        restore(frame: destination, alpha: destinationAlpha)
    }
    func cancel() {
        guard !finished else { return }
        let frame = visibleFrame
        let alpha = visibleAlpha
        restore(frame:frame,alpha:alpha)
    }
    private func restore(frame: NSRect, alpha: CGFloat) {
        finished = true; ending?.cancel(); ending = nil
        guard let panel else { return }
        panel.disableScreenUpdatesUntilFlush()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let layer = content.layer {
            Self.animationKeys.forEach { layer.removeAnimation(forKey:$0) }
            layer.transform = CATransform3DIdentity; layer.opacity = 1
        }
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
