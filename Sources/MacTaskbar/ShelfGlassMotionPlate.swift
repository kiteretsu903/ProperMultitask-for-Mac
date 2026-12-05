import AppKit
import SwiftUI

/// Renders an exterior drop shadow (and optional 0.5pt outer refraction rim)
/// completely outside `shape` via destinationOut interior masking.
struct ShelfExteriorShadow<S: Shape>: View {
    let shape: S
    let opacity: Double
    let radius: CGFloat
    let y: CGFloat
    var outerRimOpacity: Double = 0

    var body: some View {
        ZStack {
            if opacity > 0 {
                shape.fill(Color.black)
                    .shadow(color: Color.black.opacity(opacity), radius: radius, y: y)
                    .overlay {
                        ZStack {
                            shape.fill(Color.black)
                            // Slight stroke clears the antialiased edge seam left by destinationOut.
                            shape.stroke(Color.black, lineWidth: 0.8)
                        }.blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
            if outerRimOpacity > 0 {
                shape.stroke(Color.black.opacity(outerRimOpacity), lineWidth: 1.0)
                    .overlay { shape.fill(Color.black).blendMode(.destinationOut) }
                    .compositingGroup()
            }
        }
    }
}

struct ShelfGlassRimProfile {
    let e: Double
    let se: Double
    let s: Double
    let sw: Double
    let w: Double
    let nw: Double
    let n: Double
    let ne: Double
}

private struct ShelfGlassSpecularRim<S: Shape>: View {
    let shape: S
    let profile: ShelfGlassRimProfile
    let lineWidth: CGFloat

    var body: some View {
        let stops: [Gradient.Stop] = [
            .init(color: .white.opacity(profile.e), location: 0.000),
            .init(color: .white.opacity(profile.se), location: 0.125),
            .init(color: .white.opacity(profile.s), location: 0.250),
            .init(color: .white.opacity(profile.sw), location: 0.375),
            .init(color: .white.opacity(profile.w), location: 0.500),
            .init(color: .white.opacity(profile.nw), location: 0.625),
            .init(color: .white.opacity(profile.n), location: 0.750),
            .init(color: .white.opacity(profile.ne), location: 0.875),
            .init(color: .white.opacity(profile.e), location: 1.000),
        ]
        shape.stroke(AngularGradient(stops: stops, center: .center), lineWidth: lineWidth)
            .clipShape(shape)
    }
}

/// Calibrated SDR substitute for native active `.glassEffect(.regular)` inside the
/// rasterized Genie mesh, matching its luminance, outer hairline and 8-sector
/// active specular rim without duplicating external shadows.
struct ShelfGlassMotionSurface<S: Shape>: View {
    let shape: S
    let opaque: Bool
    let fillWhite: Double
    let fillOpacity: Double
    var outerRimOpacity: Double = 0.08
    var rimProfile: ShelfGlassRimProfile = .init(e: 0, se: 0, s: 0, sw: 0, w: 0, nw: 0, n: 0, ne: 0)
    var rimWidth: CGFloat = 1.5

    var body: some View {
        if opaque {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.stroke(Color.primary.opacity(0.18), lineWidth: 0.5))
        } else {
            ZStack {
                if outerRimOpacity > 0 {
                    ShelfExteriorShadow(
                        shape: shape,
                        opacity: 0,
                        radius: 0,
                        y: 0,
                        outerRimOpacity: outerRimOpacity
                    )
                }
                if fillOpacity > 0 {
                    shape.fill(Color(white: fillWhite).opacity(fillOpacity))
                }
                if rimWidth > 0 {
                    ShelfGlassSpecularRim(
                        shape: shape,
                        profile: rimProfile,
                        lineWidth: rimWidth
                    )
                }
            }
        }
    }

    static func button(shape: S, size: CGSize, dark: Bool, opaque: Bool) -> Self {
        let wide = size.width > size.height * 2
        let rim: ShelfGlassRimProfile = wide
            ? (dark
                ? .init(e: 0.21, se: 0.31, s: 0.34, sw: 0.32, w: 0.25, nw: 0.31, n: 0.34, ne: 0.31)
                : .init(e: 0.42, se: 0.68, s: 0.80, sw: 0.75, w: 0.50, nw: 0.72, n: 0.78, ne: 0.70))
            : (dark
                ? .init(e: 0.05, se: 0.09, s: 0.17, sw: 0.12, w: 0.08, nw: 0.11, n: 0.16, ne: 0.11)
                : .init(e: 0.02, se: 0.08, s: 0.52, sw: 0.28, w: 0.14, nw: 0.34, n: 0.62, ne: 0.26))
        return Self(
            shape: shape,
            opaque: opaque,
            fillWhite: dark ? 0.525 : 0.968,
            fillOpacity: dark ? 0.334 : 0.433,
            outerRimOpacity: 0.11,
            rimProfile: rim,
            rimWidth: wide ? 1.85 : 1.4
        )
    }
}

/// Core Animation compensated opacity crossfade between the SDR motion overlay
/// and the resting native Liquid Glass backing at Genie settlement.
@MainActor enum ShelfGlassHandoff {
    static let duration: TimeInterval = 0.13
    static let animationKey = "shelf-glass-handoff"

    static func crossfade(reveal: CALayer?, conceal: CALayer?, duration: TimeInterval, dark: Bool = false, compensation: Double? = nil) {
        let steps = 16
        let k = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0.99 : (compensation ?? (dark ? 0.18 : 0.52))
        var times: [NSNumber] = []
        var revealValues: [Double] = []
        var concealValues: [Double] = []
        times.reserveCapacity(steps + 1)
        revealValues.reserveCapacity(steps + 1)
        concealValues.reserveCapacity(steps + 1)
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let r = 1 - pow(1 - u, 2)
            // Compensate Porter-Duff Source-Over alpha loss during crossfade.
            let c = (1 - r) / (1 - k * r)
            times.append(NSNumber(value: u))
            revealValues.append(r)
            concealValues.append(c)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let reveal {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = revealValues
            fade.keyTimes = times
            fade.calculationMode = .linear
            fade.duration = duration
            ShelfMotionRate.configure(fade)
            reveal.opacity = 1
            reveal.add(fade, forKey: animationKey)
        }
        if let conceal {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = concealValues
            fade.keyTimes = times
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
