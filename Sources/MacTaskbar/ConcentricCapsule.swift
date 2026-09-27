import AppKit

/// Offset the reference icon outline by its visible padding. A filled path plus
/// a centered opaque stroke produces its outward parallel curve; the inward
/// half of the stroke is absorbed by the fill. No circular-radius fitting.
enum ConcentricCapsule {
    static let paddedArtworkFraction: CGFloat = 0.8 * 824 / 1024

    static func geometry(in rect: CGRect, artworkFraction: CGFloat) -> (path: CGPath, padding: CGFloat) {
        let padding = min(rect.width,rect.height) * (1-min(1,max(0.01,artworkFraction))) / 2
        return (TemplateCapsule.path(in: rect.insetBy(dx: padding,dy: padding)),padding)
    }

    static func draw(in rect: CGRect, artworkFraction: CGFloat, context: CGContext) {
        let shape = geometry(in: rect,artworkFraction: artworkFraction)
        context.saveGState()
        context.addPath(shape.path)
        context.setFillColor(NSColor.white.cgColor)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(shape.padding * 2)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        // A zero-width Core Graphics stroke is a hairline, not an empty stroke.
        context.drawPath(using: shape.padding > 0 ? .fillStroke : .fill)
        context.restoreGState()
    }

    static func mask(in rect: CGRect, artworkFraction: CGFloat) -> CAShapeLayer {
        let shape = geometry(in: rect,artworkFraction: artworkFraction)
        let layer = CAShapeLayer()
        layer.path = shape.path
        layer.fillColor = NSColor.white.cgColor
        layer.strokeColor = shape.padding > 0 ? NSColor.white.cgColor : nil
        layer.lineWidth = shape.padding * 2
        layer.lineJoin = .round; layer.lineCap = .round
        return layer
    }
}
