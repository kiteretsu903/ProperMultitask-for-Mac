import CoreGraphics

/// Pure analytical G2-continuous rounded-rectangle capsule on `[0, 1]^2`.
enum ContinuousCapsule {
    static let nominalRadius: CGFloat = 0.22
    private static let arcInset: CGFloat = 0.232
    private static let transitionAngle: CGFloat = 25 * .pi / 180

    static let cornerDiagonalDepth: CGFloat = arcInset - nominalRadius * sqrt(0.5)

    private struct Cubic {
        let p0: CGPoint
        let p1: CGPoint
        let p2: CGPoint
        let p3: CGPoint
    }

    private static let cornerGeometry: (extent: CGFloat, corners: [[Cubic]]) = {
        let r = nominalRadius
        let c = arcInset
        let alpha = transitionAngle
        let sinA = sin(alpha)
        let cosA = cos(alpha)

        let p3x = c - r * sinA
        let p3y = c - r * cosA
        let tangentLength = p3y / sinA
        let b = 3 * tangentLength * tangentLength / (2 * r * sinA)
        let a = 0.7 * b
        let extent = p3x + tangentLength * cosA + b + a

        let delta = .pi / 2 - 2 * alpha
        let arcHandle = (4.0 / 3.0) * r * tan(delta / 4)

        // Bottom-left corner in CCW Cocoa (y-up) order: (0, extent) -> (extent, 0).
        let bottomLeft = [
            Cubic(
                p0: CGPoint(x: 0, y: extent),
                p1: CGPoint(x: 0, y: extent - a),
                p2: CGPoint(x: 0, y: extent - a - b),
                p3: CGPoint(x: p3y, y: p3x)
            ),
            Cubic(
                p0: CGPoint(x: p3y, y: p3x),
                p1: CGPoint(x: p3y + arcHandle * sinA, y: p3x - arcHandle * cosA),
                p2: CGPoint(x: p3x - arcHandle * cosA, y: p3y + arcHandle * sinA),
                p3: CGPoint(x: p3x, y: p3y)
            ),
            Cubic(
                p0: CGPoint(x: p3x, y: p3y),
                p1: CGPoint(x: extent - a - b, y: 0),
                p2: CGPoint(x: extent - a, y: 0),
                p3: CGPoint(x: extent, y: 0)
            ),
        ]

        func mapCorner(_ transform: (CGPoint) -> CGPoint) -> [Cubic] {
            bottomLeft.map {
                Cubic(p0: transform($0.p0), p1: transform($0.p1), p2: transform($0.p2), p3: transform($0.p3))
            }
        }

        let topRight = mapCorner { CGPoint(x: 1 - $0.x, y: 1 - $0.y) }
        let topLeft = mapCorner { CGPoint(x: $0.y, y: 1 - $0.x) }
        let bottomRight = mapCorner { CGPoint(x: 1 - $0.y, y: $0.x) }
        return (extent, [topRight, topLeft, bottomLeft, bottomRight])
    }()

    static var cornerExtent: CGFloat { cornerGeometry.extent }

    static func path(in rect: CGRect, cornerReferenceSize: CGFloat? = nil) -> CGPath {
        guard rect.width > 0, rect.height > 0 else {
            return CGPath(rect: rect, transform: nil)
        }
        let maxSide = min(rect.width, rect.height)
        let side = min(maxSide, cornerReferenceSize ?? maxSide)
        guard side > 0 else {
            return CGPath(rect: rect, transform: nil)
        }

        func scalePoint(_ u: CGPoint) -> CGPoint {
            let x = u.x > 0.5 ? rect.maxX - side * (1 - u.x) : rect.minX + side * u.x
            let y = u.y > 0.5 ? rect.maxY - side * (1 - u.y) : rect.minY + side * u.y
            return CGPoint(x: x, y: y)
        }

        let corners = cornerGeometry.corners
        let path = CGMutablePath()
        path.move(to: scalePoint(corners[0][0].p0))
        for (index, cubics) in corners.enumerated() {
            if index > 0 {
                path.addLine(to: scalePoint(cubics[0].p0))
            }
            for cubic in cubics {
                path.addCurve(
                    to: scalePoint(cubic.p3),
                    control1: scalePoint(cubic.p1),
                    control2: scalePoint(cubic.p2)
                )
            }
        }
        path.closeSubpath()
        return path
    }
}
