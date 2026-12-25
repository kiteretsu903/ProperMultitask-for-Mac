import AppKit
import CGSPrivate
import SwiftUI

/// Only the two uninterrupted journeys can be replayed. Geometry is in the
/// animation window's local coordinates, including the scroll viewport.
@MainActor final class ShelfScalePlan {
    struct Geometry: Equatable {
        let seed, final, grid: CGRect
        let glass: Bool
        let anchor: CGPoint
    }
    let geometry: Geometry
    let duration: Double
    let to: CGPoint, transform: CATransform3D, surface: CATransform3D, alpha: Float, contour: CGPath
    let movement, shadow, mask, art: CAAnimationGroup
    let plate, liveMask, shadowMask: CAAnimationGroup?
    private let meshValues: [Any], meshTimes: [NSNumber]
    init(_ motion: ShelfRevealMotion, _ geometry: Geometry) {
        self.geometry = geometry
        let samples = motion.poses
        let time = motion.duration
        duration = time
        let origin = geometry.seed
        let target = geometry.final
        let grid = geometry.grid
        let anchor = geometry.anchor
        let position = CGPoint(x: target.minX + anchor.x * target.width, y: target.minY + anchor.y * target.height)
        let frames = samples.map { Projection($0, origin, target) }
        let W = target.width
        let H = target.height
        let launcher = ConcentricCapsule.launcher(height: origin.height)
        let last = frames.count - 1
        func track(_ key: String, _ values: [Any]) -> CAKeyframeAnimation {
            ShelfSpring.track(key, values: values, duration: time)
        }
        func group(_ tracks: [CAAnimation]) -> CAAnimationGroup {
            let g = CAAnimationGroup()
            g.duration = time
            g.animations = tracks
            g.fillMode = .both
            g.isRemovedOnCompletion = false
            ShelfMotionRate.configure(g)
            return g
        }
        let positions = frames.map { NSValue(point: CGPoint(x: $0.cx - W * $0.scale / 2, y: $0.cy - H * $0.scale / 2)) }
        let transforms = frames.indices.map {
            NSValue(caTransform3D: frames[$0].transform(target.size, .zero, positions[$0].pointValue, art: true))
        }
        to = positions[last].pointValue
        transform = transforms[last].caTransform3DValue
        let move: [CAAnimation] = [track("position", positions), track("transform", transforms)]
        movement = group(move)
        alpha = Float(samples[last].size)
        // Keep the material live at full strength in both directions. Only the
        // foreground and cast shadow emerge as the launcher grows.
        let shadowFade = track("opacity", samples.map { ShelfFolderMorph.fade($0.size, from: 0, to: 0.48) })
        var foreground = [track("opacity", samples.map {
            ShelfFolderMorph.fade($0.size * (1 + 0.6 * $0.attachment), from: 0, to: 0.54)
        })]
        // Unroll the panel content from the leading edge while scaling shallowly
        // ahead of the outer silhouette.
        foreground.append(track("transform", frames.map { f in
            let k = f.artScale / f.scale
            var m = CATransform3DMakeScale(k, k, 1)
            m.m41 = (1 - k) * W / 2
            m.m42 = H / 2 + (f.artOriginY - f.h / 2) / f.scale
            return NSValue(caTransform3D: m)
        }))
        art = group(foreground)
        let shapes = samples.map {
            launcher.expanded(toRadius: 18, progress: ShelfFolderMorph.fade($0.size, from: 0, to: 0.60))
        }
        let paths = frames.indices.map { i -> CGPath in
            let f = frames[i]
            let s = f.scale
            let r = CGRect(x: (W * s - f.w) * 0.5, y: (H * s - f.h) * 0.5, width: f.w, height: f.h)
            var undo = CGAffineTransform(scaleX: 1 / s, y: 1 / s)
            return f.bend.outline(shapes[i].path(in: r), r).copy(using: &undo)!
        }
        contour = paths[last]
        shadow = group(move + [shadowFade, track("shadowPath", paths)])
        mask = group(move + [track("path", paths)])
        if geometry.glass {
            shadowMask = group([track("path", paths.map(ShelfReveal.shadowExterior))])
            let projected = frames.map {
                NSValue(caTransform3D: $0.transform(target.size, anchor, position, art: false))
            }
            surface = projected[last].caTransform3DValue
            plate = group([track("transform", projected)])
            let r = CGRect(origin: .zero, size: target.size)
            let curves = frames.indices.map { i -> CGPath in
                let f = frames[i]
                let radius = shapes[i].effectiveRadius
                // Release the native glass shadow before the mask comes off.
                // Size also drives the return trip and interrupted reveals.
                let outset = ShelfReveal.shadowInset * ShelfFolderMorph.fade(samples[i].size, from: 0.70, to: 0.96)
                let rect = r.insetBy(dx: -outset, dy: -outset)
                let size = CGSize(width: radius * W / f.w + outset, height: radius * H / f.h + outset)
                let path = RoundedRectangle(cornerSize: size, style: .continuous).path(in: rect)
                return f.bend.outline(path.cgPath, rect)
            }
            liveMask = group([track("path", curves)])
        } else {
            shadowMask = nil
            surface = CATransform3DIdentity
            plate = nil
            liveMask = nil
        }
        // Keep the complete spring on all planar tracks. Thin mesh samples
        // only where linear interpolation stays within the vertex budget.
        guard !grid.isEmpty, GWMLayerMeshAvailable() else {
            meshValues = []
            meshTimes = []
            return
        }
        let vertices = frames.map { Grid.points($0, grid: grid, panel: target.size) }
        var indices = [0]
        let tolerance = 0.18
        func split(_ a: Int, _ b: Int) {
            var worst = tolerance
            var index = a
            for k in (a + 1)..<b {
                let t = Double(k - a) / Double(b - a)
                let scale = frames[k].artScale * (1 + frames[k].strength)
                for j in vertices[k].indices {
                    let v = vertices[k][j]
                    let p = vertices[a][j]
                    let q = vertices[b][j]
                    let dx = (p.x + (q.x - p.x) * t - v.x) * scale * grid.width
                    let dy = (p.y + (q.y - p.y) * t - v.y) * scale * grid.height
                    let err = max(abs(dx), abs(dy))
                    if err > worst {
                        worst = err
                        index = k
                    }
                }
            }
            if index != a {
                split(a, index)
                split(index, b)
            } else {
                indices.append(b)
            }
        }
        split(0, last)
        let meshes = indices.compactMap {
            GWMCreateLayerMesh(Grid.source, vertices[$0], UInt(Grid.columns), UInt(Grid.rows))
        }
        meshValues = meshes.count == indices.count ? meshes : []
        meshTimes = indices.map { NSNumber(value: Double($0) / Double(last)) }
    }

    func playGrid(on layer: CALayer) {
        guard !meshValues.isEmpty else { return }
        // A failed private mesh operation leaves the shared perspective intact.
        _ = GWMAnimateLayerMesh(layer, meshValues, meshTimes, duration, Self.gridKey)
    }
    static let gridKey = "shelf-scale-grid"
}

private struct Projection {
    // Fit vs the two existing normalized coordinates, never wall-clock time.
    static let pull: [(Double, Double)] = [
        (0, 0), (0.05, 0.004), (0.23, 0.069), (0.41, 0.168), (0.60, 0.247), (0.64, 0.244),
        (0.722, 0.216), (0.788, 0.184), (0.839, 0.154), (0.88, 0.125), (0.911, 0.099), (0.934, 0.080), (0.952, 0.062),
        (0.974, 0.038), (0.99, 0.017), (1, 0),
    ]
    static let tilt: [(Double, Double)] = [
        (0, 0), (0.045, 0.035), (0.23, 0.173), (0.31, 0.182), (0.412, 0.165), (0.527, 0.147), (0.628, 0.123),
        (0.712, 0.103), (0.779, 0.082), (0.832, 0.066), (0.873, 0.052), (0.905, 0.04), (0.928, 0.032), (0.96, 0.019),
        (0.98, 0.011), (1, 0),
    ]
    static func curve(_ pts: [(Double, Double)], _ x: Double) -> Double {
        if x <= 0 || x >= 1 { return 0 }
        let j = pts.firstIndex(where: { $0.0 >= x })!
        let i = j - 1
        let (l, a) = pts[i]
        let (r, b) = pts[j]
        let h = r - l
        let u = (x - l) / h
        func slope(_ n: Int) -> Double {
            if n == 0 || n + 1 == pts.count { return (b - a) / h }
            let (q, v) = pts[n - 1]
            let (m, g) = pts[n]
            let (s, t) = pts[n + 1]
            let f = (g - v) / (m - q)
            let z = (t - g) / (s - m)
            return f * z > 0 ? 2 * f * z / (f + z) : 0
        }
        return a + (b - a) * u * u * (3 - 2 * u) + h * u * (1 - u) * ((1 - u) * slope(i) - u * slope(j))
    }
    let cx, cy, w, h, strength, lean, scale, artScale, artOriginY: Double
    let bend: Bend
    init(_ pose: ShelfSpring.Pose, _ seed: CGRect, _ final: CGRect) {
        let p = pose.position
        let s = pose.size
        let free = 1 - pose.attachment
        let spread = s * (1 - 0.60 * pose.attachment)
        w = seed.width + (final.width - seed.width) * spread
        h = seed.height + (final.height - seed.height) * s
        // A square or icon-only launcher can be taller than the uniform artwork.
        scale = max(w / final.width, h / final.height)
        let clamped = min(1, max(0, s))
        let side = max(-1, min(1, (final.midX - seed.midX) / max(1, (final.width - seed.width) / 2)))
        let rawTilt = Self.curve(Self.tilt, spread) * (1 - pose.attachment * pose.attachment)
        // Keep 3D depth focused on launch flight and flatten smoothly before landing.
        strength = rawTilt * 0.68 * (1 - 0.45 * ShelfFolderMorph.fade(clamped, from: 0.55, to: 0.95))
        // Compensate content scale for top-edge foreshortening so icons rise from
        // behind the glass plane up to 1.0x without lunging past full size.
        let baseArt = 0.82 + 0.18 * (1 - (1 - clamped) * (1 - clamped))
        artScale = baseArt / (1 + strength)
        cx = seed.midX + (final.midX - seed.midX) * p * free
        // Grow away from the taskbar before releasing the edge nearest it.
        // Interpolate centers so plate, mask and uniform artwork travel together.
        let release = ShelfFolderMorph.fade(p, from: 0, to: 0.60)
        let travel = s + (p - s) * release + Self.curve(Self.pull, p)
        let pinned = (final.midY < seed.midY ? -0.5 : 0.5) * (h - seed.height)
        cy = seed.midY + pinned * pose.attachment + (final.midY - seed.midY) * travel * free
        if final.midY <= seed.midY {
            artOriginY = 0
        } else {
            // Bottom-pinned unroll for a top-edge launcher; keep canvas top
            // comfortably in front of the perspective vanishing plane.
            let floorY = strength > 0 ? 0.5 * h * (1 - 0.75 / strength) : -.infinity
            artOriginY = max(h - final.height * artScale, floorY)
        }
        lean = side * w * strength * 0.25
        let gain = min(1, strength / 0.11) * min(1, s / 0.30)
        bend = Bend(depth: gain, side: side)
    }
    // Perspective homography of an off-axis plane. Local coordinates measured
    // from the layer anchor. Move the projected center to (cx,cy).
    func transform(_ extent: CGSize, _ anchor: CGPoint, _ position: CGPoint, art: Bool) -> CATransform3D {
        let sx = art ? scale : w / extent.width
        let sy = art ? scale : h / extent.height
        let x0 = (anchor.x - 0.5) * extent.width * sx
        let y0 = (anchor.y - 0.5) * extent.height * sy
        let u = 2 * sy / h
        let v = 2 * y0 / h
        let a = 1 - strength * strength
        let inv = 1 / (1 + strength * v)
        let tx = cx - position.x
        let ty = cy - position.y
        var m = CATransform3DIdentity
        m.m11 = a * sx * inv
        m.m21 = (strength * tx - lean) * u * inv
        m.m22 = (strength * ty + h / 2) * u * inv
        m.m24 = strength * u * inv
        m.m41 = tx + (a * x0 - lean * (strength + v)) * inv
        m.m42 = ty + (h / 2) * (strength + v) * inv
        return m
    }
}
private struct Bend {
    let depth: Double, side: Double
    func dx(_ x: Double, _ y: Double) -> Double {
        0.017 * depth * 4 * y * (1 - y) * (0.5 - x - 0.5 * side)
    }
    // Two curved vertical edges, zero displacement at the four ends.
    func outline(_ source: CGPath, _ rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        func pin(_ p: CGPoint) -> CGPoint {
            let x = (p.x - rect.minX) / rect.width
            let y = (p.y - rect.minY) / rect.height
            return CGPoint(x: p.x + dx(x, y) * rect.width, y: p.y)
        }
        var prev = CGPoint.zero
        var first = CGPoint.zero
        source.applyWithBlock { ptr in
            let e = ptr.pointee
            let a = e.points
            switch e.type {
            case .moveToPoint:
                prev = a[0]
                first = prev
                path.move(to: pin(prev))
            case .addLineToPoint, .closeSubpath:
                let next = e.type == .closeSubpath ? first : a[0]
                // Always emit a cubic, even on collapsed edges. CA interpolates
                // corresponding path elements, including the implicit closing side.
                let p0 = pin(prev)
                let p1 = pin(next)
                let mid = pin(CGPoint(x: (prev.x + next.x) / 2, y: (prev.y + next.y) / 2))
                let d = 4 * (mid.x - (p0.x + p1.x) / 2) / 3
                path.addCurve(
                    to: p1, control1: CGPoint(x: p0.x + (p1.x - p0.x) / 3 + d, y: p0.y + (p1.y - p0.y) / 3),
                    control2: CGPoint(x: p1.x - (p1.x - p0.x) / 3 + d, y: p1.y - (p1.y - p0.y) / 3))
                prev = next
                if e.type == .closeSubpath { path.closeSubpath() }
            case .addCurveToPoint:
                prev = a[2]
                path.addCurve(to: pin(prev), control1: pin(a[0]), control2: pin(a[1]))
            case .addQuadCurveToPoint:
                prev = a[1]
                path.addQuadCurve(to: pin(prev), control: pin(a[0]))
            default: path.closeSubpath()
            }
        }
        return path
    }
}
private enum Grid {
    static let rows = 25, columns = 5
    static let source: [CGPoint] = (0..<rows).flatMap { r in
        (0..<columns).map { c in CGPoint(x: Double(c) / Double(columns - 1), y: Double(r) / Double(rows - 1)) }
    }
    static func points(_ p: Projection, grid: CGRect, panel: CGSize) -> [CGPoint] {
        source.map { point -> CGPoint in
            let y = point.y
            let x = point.x
            let bell = 4 * y * (1 - y)
            let dv = p.bend.depth * 0.022 * bell * bell
            let v = min(1, max(0, (p.artOriginY + (grid.minY + (y + dv) * grid.height) * p.artScale) / p.h))
            return CGPoint(
                x: x + p.bend.dx(0.5 + (grid.minX + x * grid.width - panel.width / 2) * p.artScale / p.w, v) * p.w
                    / (grid.width * p.artScale), y: y + dv)
        }
    }
}
