import AppKit
import SwiftUI

/// Renders an exterior drop shadow strictly outside `shape` via destinationOut masking.
struct ShelfExteriorShadow<S: Shape>: View {
    let shape: S
    let opacity: Double
    let radius: CGFloat
    let y: CGFloat

    static func padding(opacity: Double, radius: CGFloat, y: CGFloat) -> CGFloat? {
        guard opacity > 0, opacity.isFinite,
              radius > 0, radius.isFinite,
              y.isFinite else {
            return nil
        }
        let pad = ceil(radius * 2 + abs(y))
        return pad.isFinite ? pad : nil
    }

    var body: some View {
        if let pad = Self.padding(opacity: opacity, radius: radius, y: y) {
            shape.fill(Color.black)
                .shadow(color: Color.black.opacity(opacity), radius: radius, y: y)
                .overlay {
                    ZStack {
                        shape.fill(Color.black)
                        // Slight stroke clears the antialiased edge seam left by destinationOut.
                        shape.stroke(Color.black, lineWidth: 0.8)
                    }.blendMode(.destinationOut)
                }
                .padding(pad)
                .compositingGroup()
                .padding(-pad)
        }
    }
}

enum ShelfGlassVerticalSpan {
    static func normalized(shapeBounds: CGRect, containerSize: CGSize) -> (start: UnitPoint, end: UnitPoint)? {
        guard !shapeBounds.isNull, !shapeBounds.isEmpty,
              shapeBounds.minY.isFinite, shapeBounds.maxY.isFinite,
              containerSize.height > 0, containerSize.height.isFinite else {
            return nil
        }
        return (
            UnitPoint(x: 0.5, y: shapeBounds.minY / containerSize.height),
            UnitPoint(x: 0.5, y: shapeBounds.maxY / containerSize.height)
        )
    }
}

private struct ShelfGlassOuterRim<S: Shape>: View {
    let shape: S
    let top: Double
    let side: Double
    let bottom: Double
    let shapeBounds: CGRect
    let containerSize: CGSize

    var body: some View {
        if top > 0 || side > 0 || bottom > 0,
           let span = ShelfGlassVerticalSpan.normalized(shapeBounds: shapeBounds, containerSize: containerSize) {
            let sideStart = min(0.22, Double(16 / shapeBounds.height))
            let rimGradient = LinearGradient(
                stops: [
                    .init(color: .black.opacity(top), location: 0.00),
                    .init(color: .black.opacity(side), location: sideStart),
                    .init(color: .black.opacity(side), location: 1.0 - sideStart),
                    .init(color: .black.opacity(bottom), location: 1.00),
                ],
                startPoint: span.start,
                endPoint: span.end
            )
            shape.stroke(rimGradient, lineWidth: 1.0)
                .overlay { shape.fill(Color.black).blendMode(.destinationOut) }
                .compositingGroup()
        }
    }
}

struct ShelfGlassBevelProfile {
    let crestTop: Double
    let crestBottom: Double
    let crestWidth: CGFloat
    let bloomTop: Double
    let bloomBottom: Double
    let bloomDepth: CGFloat
}

private struct ShelfGlassSoftBevel<S: Shape>: View {
    let shape: S
    let profile: ShelfGlassBevelProfile
    let shapeBounds: CGRect
    let containerSize: CGSize

    var body: some View {
        if let span = ShelfGlassVerticalSpan.normalized(shapeBounds: shapeBounds, containerSize: containerSize) {
            ZStack {
                if profile.bloomTop > 0 || profile.bloomBottom > 0, profile.bloomDepth > 0 {
                    let d = min(0.28, Double(profile.bloomDepth / shapeBounds.height))
                    let bloom = LinearGradient(
                        stops: [
                            .init(color: .white.opacity(profile.bloomTop), location: 0.00),
                            .init(color: .white.opacity(profile.bloomTop * 0.62), location: d * 0.25),
                            .init(color: .white.opacity(profile.bloomTop * 0.25), location: d * 0.55),
                            .init(color: .clear, location: d),
                            .init(color: .clear, location: 1.0 - d),
                            .init(color: .white.opacity(profile.bloomBottom * 0.25), location: 1.0 - d * 0.55),
                            .init(color: .white.opacity(profile.bloomBottom * 0.62), location: 1.0 - d * 0.25),
                            .init(color: .white.opacity(profile.bloomBottom), location: 1.00),
                        ],
                        startPoint: span.start,
                        endPoint: span.end
                    )
                    shape.fill(bloom)
                }
                if profile.crestWidth > 0, profile.crestTop > 0 || profile.crestBottom > 0 {
                    let roll = min(0.38, Double(28 / shapeBounds.height))
                    let crest = LinearGradient(
                        stops: [
                            .init(color: .white.opacity(profile.crestTop), location: 0.00),
                            .init(color: .white.opacity(profile.crestTop * 0.72), location: roll * (10.0 / 38.0)),
                            .init(color: .white.opacity(profile.crestTop * 0.22), location: roll * (24.0 / 38.0)),
                            .init(color: .clear, location: roll),
                            .init(color: .clear, location: 1.0 - roll),
                            .init(color: .white.opacity(profile.crestBottom * 0.22), location: 1.0 - roll * (24.0 / 38.0)),
                            .init(color: .white.opacity(profile.crestBottom * 0.72), location: 1.0 - roll * (10.0 / 38.0)),
                            .init(color: .white.opacity(profile.crestBottom), location: 1.00),
                        ],
                        startPoint: span.start,
                        endPoint: span.end
                    )
                    shape.stroke(crest, lineWidth: profile.crestWidth)
                        .clipShape(shape)
                }
            }
        }
    }
}

/// Calibrated SDR substitute for native active `.glassEffect(.regular)` inside the
/// rasterized Genie mesh, matching its luminance, vertical-weighted outer hairline,
/// soft inner top/bottom glass bloom, surface-normal specular crest, and calibrated
/// exterior elevation shadow (matching the native Glass drop shadow hidden during
/// Genie) without duplicating persistent shadows or introducing inner/backdrop blur filters.
struct ShelfGlassMotionSurface<S: Shape>: View {
    let shape: S
    let opaque: Bool
    let fillWhite: Double
    let fillOpacity: Double
    let shapeBounds: CGRect
    let containerSize: CGSize
    var outerRimTop: Double = 0
    var outerRimSide: Double = 0
    var outerRimBottom: Double = 0
    var shadowOpacity: Double = 0
    var shadowRadius: CGFloat = 0
    var shadowY: CGFloat = 0
    var bevel: ShelfGlassBevelProfile = .init(crestTop: 0, crestBottom: 0, crestWidth: 0, bloomTop: 0, bloomBottom: 0, bloomDepth: 0)

    var body: some View {
        if opaque {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.stroke(Color.primary.opacity(0.18), lineWidth: 0.5))
        } else {
            ZStack {
                if ShelfGlassVerticalSpan.normalized(shapeBounds: shapeBounds, containerSize: containerSize) != nil,
                   ShelfExteriorShadow<S>.padding(opacity: shadowOpacity, radius: shadowRadius, y: shadowY) != nil {
                    ShelfExteriorShadow(
                        shape: shape,
                        opacity: shadowOpacity,
                        radius: shadowRadius,
                        y: shadowY
                    )
                }
                if outerRimTop > 0 || outerRimSide > 0 || outerRimBottom > 0 {
                    ShelfGlassOuterRim(
                        shape: shape,
                        top: outerRimTop,
                        side: outerRimSide,
                        bottom: outerRimBottom,
                        shapeBounds: shapeBounds,
                        containerSize: containerSize
                    )
                }
                if fillOpacity > 0 {
                    shape.fill(Color(white: fillWhite).opacity(fillOpacity))
                }
                ShelfGlassSoftBevel(
                    shape: shape,
                    profile: bevel,
                    shapeBounds: shapeBounds,
                    containerSize: containerSize
                )
            }
        }
    }

    static func button(shape: S, shapeBounds: CGRect, containerSize: CGSize, dark: Bool, opaque: Bool) -> Self {
        let wide = shapeBounds.width > shapeBounds.height * 2
        let bevel: ShelfGlassBevelProfile = wide
            ? (dark
                ? .init(crestTop: 0.165, crestBottom: 0.175, crestWidth: 1.85, bloomTop: 0.068, bloomBottom: 0.072, bloomDepth: 6.5)
                : .init(crestTop: 0.39, crestBottom: 0.41, crestWidth: 1.9, bloomTop: 0.135, bloomBottom: 0.145, bloomDepth: 6.5))
            : (dark
                ? .init(crestTop: 0.15, crestBottom: 0.14, crestWidth: 1.8, bloomTop: 0.055, bloomBottom: 0.055, bloomDepth: 6.0)
                : .init(crestTop: 0.42, crestBottom: 0.36, crestWidth: 1.8, bloomTop: 0.11, bloomBottom: 0.10, bloomDepth: 6.0))
        return Self(
            shape: shape,
            opaque: opaque,
            fillWhite: dark ? 0.525 : 0.968,
            fillOpacity: dark ? 0.334 : 0.433,
            shapeBounds: shapeBounds,
            containerSize: containerSize,
            outerRimTop: dark ? 0.00 : 0.10,
            outerRimSide: dark ? 0.28 : 0.28,
            outerRimBottom: dark ? 0.00 : 0.13,
            shadowOpacity: dark ? 0.024 : 0.022,
            shadowRadius: 6.5,
            shadowY: 4.0,
            bevel: bevel
        )
    }
}

/// Core Animation compensated opacity crossfade between the SDR motion overlay
/// and the resting native Liquid Glass backing at Genie settlement.
@MainActor enum ShelfGlassHandoff {
    static let duration: TimeInterval = 0.22
    static let animationKey = "shelf-glass-handoff"

    struct Curve {
        let times: [NSNumber]
        let revealValues: [Double]?
        let concealValues: [Double]
    }

    nonisolated static func curve(dark: Bool, opaque: Bool) -> Curve {
        let steps = 16
        let k = dark ? 0.34 : 0.54
        var times: [NSNumber] = []
        var revealValues: [Double] = []
        var concealValues: [Double] = []
        times.reserveCapacity(steps + 1)
        revealValues.reserveCapacity(steps + 1)
        concealValues.reserveCapacity(steps + 1)
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            // C1-smooth S-curve removes the sharp onset/end velocity break.
            let r = 0.5 * (1 - cos(.pi * u))
            times.append(NSNumber(value: u))
            if opaque {
                // Under Reduce Transparency both layers are opaque and conceal sits above
                // reveal, so keep reveal at 1 and dissolve conceal smoothly along 1 - r.
                concealValues.append(1 - r)
            } else {
                // Compensate Porter-Duff Source-Over alpha loss during crossfade.
                let c = (1 - r) / (1 - k * r)
                revealValues.append(r)
                concealValues.append(c)
            }
        }
        return Curve(times: times, revealValues: opaque ? nil : revealValues, concealValues: concealValues)
    }

    static func crossfade(reveal: CALayer?, conceal: CALayer?, duration: TimeInterval, dark: Bool = false) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let sampled = curve(dark: dark, opaque: opaque)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let reveal {
            reveal.opacity = 1
            if let revealValues = sampled.revealValues {
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = revealValues
                fade.keyTimes = sampled.times
                fade.calculationMode = .linear
                fade.duration = duration
                ShelfMotionRate.configure(fade)
                reveal.add(fade, forKey: animationKey)
            } else {
                reveal.removeAnimation(forKey: animationKey)
            }
        }
        if let conceal {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = sampled.concealValues
            fade.keyTimes = sampled.times
            fade.calculationMode = .linear
            fade.duration = duration
            ShelfMotionRate.configure(fade)
            conceal.opacity = 0
            conceal.add(fade, forKey: animationKey)
        }
        CATransaction.commit()
    }

    static func finish(reveal: [CALayer?], conceal: [CALayer?], cleanup: () -> Void = {}) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cleanup()
        for layer in reveal {
            guard let layer else { continue }
            layer.removeAnimation(forKey: animationKey)
            layer.opacity = 1
        }
        for layer in conceal {
            guard let layer else { continue }
            layer.removeAnimation(forKey: animationKey)
            layer.opacity = 0
        }
        CATransaction.commit()
    }
}

/// Coordinates generation-guarded Core Animation crossfade cancellation and cleanup.
@MainActor final class ShelfGlassHandoffController {
    private var generation: UInt64 = 0
    private var cleanup: DispatchWorkItem?
    var active: Bool { cleanup != nil }

    func cancel(reveal: [CALayer?], conceal: [CALayer?], cleanup: () -> Void = {}) {
        generation &+= 1
        self.cleanup?.cancel()
        self.cleanup = nil
        ShelfGlassHandoff.finish(reveal: reveal, conceal: conceal, cleanup: cleanup)
    }

    func schedule(after duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        generation &+= 1
        self.cleanup?.cancel()
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.cleanup = nil
                completion()
            }
        }
        self.cleanup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

/// Animates Core Animation hover highlights for App Panel header controls.
@MainActor enum ShelfHeaderHover {
    static let animationKey = "shelf-header-hover"
    static let enterDuration: TimeInterval = 0.09
    static let exitDuration: TimeInterval = 0.15

    static func setOpacity(_ target: Float, on layer: CALayer, animated: Bool) {
        let current = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: animationKey)
        layer.opacity = target
        if animated, !ShelfInteractionMotion.reduced, abs(current - target) > 0.001 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = current
            fade.toValue = target
            fade.duration = target > current ? enterDuration : exitDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ShelfMotionRate.configure(fade)
            layer.add(fade, forKey: animationKey)
        }
        CATransaction.commit()
    }
}
