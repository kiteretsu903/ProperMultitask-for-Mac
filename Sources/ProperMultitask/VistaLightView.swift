import AppKit

/// A moving reflection below button content or a stationary halo over the orb.
/// Only the light layers animate. Neither the controls nor the live glass move.
@MainActor final class VistaLightView: NSView {
    private let bloom = CAGradientLayer()
    private let core = CAGradientLayer()
    private let ambient: CAGradientLayer?
    private let reflection: CAGradientLayer?
    private var pointer: CGPoint?
    private var pressed = false
    private var fixedHover = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(orb: Bool, origin: Bool) {
        ambient = origin ? CAGradientLayer() : nil
        reflection = orb ? CAGradientLayer() : nil
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = !orb
        if !orb { layer?.mask = CAShapeLayer() }
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        for light in [ambient, bloom, core].compactMap({ $0 }) {
            light.type = .radial
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 1)
            light.opacity = 0
            layer?.addSublayer(light)
        }
        let blue = NSColor(srgbRed: 0.14, green: 0.68, blue: 1, alpha: 1)
        if let reflection {
            // Spread the outer light across the rim and keep the brightest reflection inside.
            let ice = NSColor(srgbRed: 0.68, green: 0.96, blue: 1, alpha: 1)
            bloom.colors = [0, 0.04, 0.56, 0.28, 0].map { blue.withAlphaComponent($0).cgColor }
            bloom.locations = [0, 0.48, 0.66, 0.8, 1]
            core.colors = [0.04, 0.08, 0.28, 0].map { ice.withAlphaComponent($0).cgColor }
            core.locations = [0, 0.59, 0.83, 1]
            reflection.type = .radial
            reflection.startPoint = core.startPoint
            reflection.endPoint = core.endPoint
            reflection.colors = [0.50, 0.18, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            reflection.opacity = 0
            core.addSublayer(reflection)
        } else if let ambient {
            let cerulean = NSColor(srgbRed: 0.14, green: 0.48, blue: 0.92, alpha: 1)
            ambient.colors = [0.46, 0.24, 0].map { cerulean.withAlphaComponent($0).cgColor }
            let aqua = NSColor(srgbRed: 0.22, green: 0.78, blue: 1, alpha: 1)
            bloom.colors = [0.76, 0.44, 0.14, 0].map { aqua.withAlphaComponent($0).cgColor }
            bloom.locations = [0, 0.28, 0.62, 1]
            let ice = NSColor(srgbRed: 0.84, green: 0.98, blue: 1, alpha: 1)
            core.colors = [0.92, 0.48, 0].map { ice.withAlphaComponent($0).cgColor }
        } else {
            let aqua = NSColor(srgbRed: 0.34, green: 0.86, blue: 1, alpha: 1)
            let cerulean = NSColor(srgbRed: 0.16, green: 0.60, blue: 0.98, alpha: 1)
            let deep = NSColor(srgbRed: 0.12, green: 0.44, blue: 0.88, alpha: 1)
            bloom.colors = [aqua.withAlphaComponent(0.64).cgColor, cerulean.withAlphaComponent(0.36).cgColor,
                            deep.withAlphaComponent(0.14).cgColor, deep.withAlphaComponent(0).cgColor]
            bloom.locations = [0, 0.30, 0.62, 1]
            let ice = NSColor(srgbRed: 0.84, green: 0.98, blue: 1, alpha: 1)
            core.colors = [0.90, 0.42, 0].map { ice.withAlphaComponent($0).cgColor }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ value: TaskbarControlPresentation, moved: Bool, fileDrag: Bool) {
        let size = value.geometry.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Keep the moving light inside the dark rim, including at the ends of a button.
        let inset: CGFloat = value.isOrb ? 0 : 1
        frame = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        pressed = value.pressed
        if let reflection {
            let diameter = value.style.orbDiameter
            let center = CGPoint(x: size.width / 2, y: diameter / 2)
            core.position = center
            bloom.position = center
            core.bounds.size = CGSize(width: diameter, height: diameter)
            reflection.frame = CGRect(x: diameter * 0.16, y: diameter * 0.075,
                                      width: diameter * 0.64, height: diameter * 0.30)
            bloom.bounds.size = CGSize(width: diameter * 1.44, height: diameter * 1.44)
            let lit = !pressed && !value.selected && value.hovered
            let duration = pressed ? 0.065 : lit ? 0.2 : 0.24
            transition(
                core, to: pressed ? 0 : lit ? 1 : value.selected ? 0.52 : 0,
                duration: lit ? 0.10 : duration)
            transition(bloom, to: lit ? 1 : 0, duration: duration)
            transition(reflection, to: lit ? 1 : 0, duration: duration)
            let scale: CGFloat = lit ? 1 : 0.8
            if bloom.transform.m11 != scale {
                let from = (bloom.presentation() ?? bloom).transform.m11
                bloom.transform = CATransform3DMakeScale(scale, scale, 1)
                animate(bloom, "transform.scale", from: from, to: scale, duration: duration)
            }
        } else {
            let h = size.height
            if let mask = layer?.mask as? CAShapeLayer {
                mask.frame = bounds
                mask.path = value.geometry.contour.inset(by: inset).path(in: bounds)
            }
            if let ambient {
                ambient.bounds.size = CGSize(width: min(2 * size.width, 10 * h), height: h * 1.55)
                bloom.bounds.size = CGSize(width: min(1.2 * size.width, 5.4 * h), height: h * 1.18)
                core.bounds.size = CGSize(width: min(size.width, 4.4 * h), height: h * 0.085)
            } else {
                bloom.bounds.size = CGSize(width: min(1.3 * (size.width + h), 7.15 * h), height: h * 2.1)
                core.bounds.size = CGSize(width: min(1.3 * size.width, 6 * h), height: h * 0.11)
            }
            // Reserve the bottom edge of pinned icons for the running indicator.
            core.isHidden = value.geometry.title.isEmpty || value.showsRunningIndicator
            let tracking = PointerLight.enabled(value.style) && !fileDrag
            fixedHover = value.hovered && !tracking
            reflect(at: moved || !tracking ? nil : pointer, animated: !moved)
        }
    }

    func reflect(at point: CGPoint?, animated: Bool = true) {
        guard reflection == nil else { return }
        if animated && point == nil && pointer == nil && !fixedHover && bloom.opacity == 0 { return }
        pointer = point
        let lit = !pressed && (point != nil || fixedHover)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if lit {
            let local = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : point
            let x = (local?.x ?? frame.midX) - frame.minX
            let y = (local?.y ?? frame.midY) - frame.minY
            bloom.position = CGPoint(x: x, y: bounds.maxY * 1.18 - y * 0.16)
            ambient?.position = CGPoint(x: (x + bounds.midX) / 2, y: bounds.maxY * 1.13)
            core.position = CGPoint(x: x, y: bounds.maxY - 0.75)
        }
        let duration = !animated ? 0 : pressed ? 0.06 : lit ? 0.09 : 0.13
        transition(bloom, to: lit ? 1 : 0, duration: duration)
        if let ambient { transition(ambient, to: lit ? 1 : 0, duration: duration) }
        transition(core, to: lit ? 1 : 0, duration: duration)
    }

    private func transition(_ light: CALayer, to opacity: Float, duration: CFTimeInterval) {
        guard light.opacity != opacity || duration == 0 else { return }
        let from = (light.presentation() ?? light).opacity
        light.opacity = opacity
        animate(light, "opacity", from: from, to: opacity, duration: duration)
    }

    private func animate<T: BinaryFloatingPoint>(
        _ light: CALayer, _ key: String, from: T, to: T, duration: CFTimeInterval
    ) {
        guard duration > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            light.removeAnimation(forKey: key)
            return
        }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = Double(from)
        animation.toValue = Double(to)
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ShelfMotionRate.configure(animation)
        light.add(animation, forKey: key)
    }
}
