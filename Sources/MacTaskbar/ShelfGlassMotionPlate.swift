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
            if outerRimOpacity > 0 {
                shape.stroke(Color.black.opacity(outerRimOpacity), lineWidth: 1.0)
                    .overlay { shape.fill(Color.black).blendMode(.destinationOut) }
                    .compositingGroup()
            }
        }
    }
}

private struct ShelfGlassBevelEdge<S: Shape>: View {
    let shape: S
    let opacity: Double
    let direction: CGFloat

    var body: some View {
        ZStack {
            shape.fill(Color.white)
            // Stepped vertical destinationOut cutouts replicate a vertical-lit
            // glass bevel without 2D blur leaking onto vertical left/right sides.
            shape.fill(Color.black.opacity(0.68))
                .offset(y: direction * 1.0)
                .blendMode(.destinationOut)
            shape.fill(Color.black.opacity(0.55))
                .offset(y: direction * 2.2)
                .blendMode(.destinationOut)
            shape.fill(Color.black)
                .offset(y: direction * 3.8)
                .blendMode(.destinationOut)
        }
        .compositingGroup()
        .opacity(opacity)
        .clipShape(shape)
    }
}

/// Calibrated SDR substitute for native `.glassEffect(.regular)` inside the
/// rasterized Genie mesh, matching its drop shadow, outer hairline and
/// vertically-lit inner specular bevel edges.
struct ShelfGlassMotionSurface<S: Shape>: View {
    let shape: S
    let dark: Bool
    let opaque: Bool
    let fillOpacity: Double
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    var body: some View {
        if opaque {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.stroke(Color.primary.opacity(0.18), lineWidth: 0.5))
        } else {
            ZStack {
                ShelfExteriorShadow(
                    shape: shape,
                    opacity: shadowOpacity,
                    radius: shadowRadius,
                    y: shadowY,
                    outerRimOpacity: 0.24
                )
                shape.fill(Color.white.opacity(fillOpacity))
                ShelfGlassBevelEdge(shape: shape, opacity: dark ? 0.22 : 0.28, direction: 1)
                ShelfGlassBevelEdge(shape: shape, opacity: dark ? 0.16 : 0.28, direction: -1)
            }
        }
    }
}

/// Core Animation constant-sum opacity crossfade between the SDR motion overlay
/// and the resting native Liquid Glass backing at Genie settlement.
@MainActor enum ShelfGlassHandoff {
    static let duration: TimeInterval = 0.13
    static let animationKey = "shelf-glass-handoff"

    static func crossfade(reveal: CALayer?, conceal: CALayer?, duration: TimeInterval) {
        let timing = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let reveal {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.timingFunction = timing
            ShelfMotionRate.configure(fade)
            reveal.opacity = 1
            reveal.add(fade, forKey: animationKey)
        }
        if let conceal {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = timing
            ShelfMotionRate.configure(fade)
            conceal.opacity = 0
            conceal.add(fade, forKey: animationKey)
        }
        CATransaction.commit()
    }

    static func cancel(layers: [CALayer?]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers {
            guard let layer else { continue }
            layer.removeAnimation(forKey: animationKey)
            layer.opacity = 1
        }
        CATransaction.commit()
    }
}

/// Coordinates generation-guarded Core Animation crossfade cancellation and cleanup.
@MainActor final class ShelfGlassHandoffController {
    private var generation: UInt64 = 0
    private var cleanup: DispatchWorkItem?
    var active: Bool { cleanup != nil }

    func cancel(layers: [CALayer?]) {
        generation &+= 1
        cleanup?.cancel()
        cleanup = nil
        ShelfGlassHandoff.cancel(layers: layers)
    }

    func schedule(after duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.cleanup = nil
                completion()
            }
        }
        cleanup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
