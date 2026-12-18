import AppKit

/// A moving reflection below button content or a stationary halo over the orb.
/// Only the light layers animate. Neither the controls nor the live glass move.
@MainActor final class VistaLightView: NSView {
    private let bloom = CAGradientLayer()
    private let core = CAGradientLayer()
    private let orb: Bool
    private var pointer: CGPoint?
    private var pressed = false
    private var fixedHover = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(orb: Bool) {
        self.orb = orb
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = !orb
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        for light in [bloom, core] {
            light.type = .radial
            light.startPoint = CGPoint(x: 0.5, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 1)
            light.opacity = 0
            layer?.addSublayer(light)
        }
        let blue = NSColor(srgbRed: 0.12, green: 0.69, blue: 1, alpha: 1)
        let ice = NSColor(srgbRed: 0.70, green: 0.96, blue: 1, alpha: 1)
        if orb {
            bloom.colors = [0, 0, 0.86, 0.40, 0].map { blue.withAlphaComponent($0).cgColor }
            bloom.locations = [0, 0.60, 0.69, 0.78, 1]
            core.colors = [0.04, 0.12, 0.45, 0.12, 0].map { ice.withAlphaComponent($0).cgColor }
            core.locations = [0, 0.53, 0.83, 0.95, 1]
        } else {
            bloom.colors = [0.64, 0.32, 0].map { blue.withAlphaComponent($0).cgColor }
            core.colors = [0.92, 0.35, 0].map { ice.withAlphaComponent($0).cgColor }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ value: TaskbarControlPresentation, moved: Bool, fileDrag: Bool) {
        let size = value.geometry.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frame = CGRect(origin: .zero, size: size)
        pressed = value.pressed
        if orb {
            let diameter = value.style.orbDiameter
            let center = CGPoint(x: size.width / 2, y: diameter / 2)
            core.position = center
            bloom.position = center
            core.bounds.size = CGSize(width: diameter, height: diameter)
            bloom.bounds.size = CGSize(width: diameter * 1.44, height: diameter * 1.44)
            let lit = !pressed && !value.selected && value.hovered
            let duration = pressed ? 0.065 : lit ? 0.2 : 0.24
            transition(
                core, to: pressed ? 0 : lit ? 1 : value.selected ? 0.52 : 0,
                duration: lit ? 0.10 : duration)
            transition(bloom, to: lit ? 1 : 0, duration: duration)
            let scale: CGFloat = lit ? 1 : 0.8
            if bloom.transform.m11 != scale {
                let from = (bloom.presentation() ?? bloom).transform.m11
                bloom.transform = CATransform3DMakeScale(scale, scale, 1)
                animate(bloom, "transform.scale", from: from, to: scale, duration: duration)
            }
        } else {
            let h = size.height
            layer?.masksToBounds = true
            layer?.cornerRadius = h * 3 / 26
            bloom.bounds.size = CGSize(width: min(size.width + h, 5.5 * h), height: h * 1.75)
            core.bounds.size = CGSize(width: min(size.width, 3 * h), height: h * 0.64)
            let tracking = PointerLight.enabled(value.style) && !fileDrag
            fixedHover = value.hovered && !tracking
            reflect(at: moved || !tracking ? nil : pointer, animated: !moved)
        }
    }

    func reflect(at point: CGPoint?, animated: Bool = true) {
        guard !orb else { return }
        if animated && point == nil && pointer == nil && !fixedHover && bloom.opacity == 0 { return }
        pointer = point
        let lit = !pressed && (point != nil || fixedHover)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if lit {
            let local = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : point
            let x = local?.x ?? bounds.midX
            let y = local?.y ?? bounds.midY
            bloom.position = CGPoint(x: x, y: bounds.maxY * 1.18 - y * 0.16)
            core.position = CGPoint(x: x, y: bounds.maxY * 1.04)
        }
        let duration = !animated ? 0 : pressed ? 0.06 : lit ? 0.12 : 0.19
        transition(bloom, to: lit ? 1 : 0, duration: duration)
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
        light.add(animation, forKey: key)
    }
}
