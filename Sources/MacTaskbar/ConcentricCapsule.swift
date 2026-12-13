import AppKit

/// Offset the reference icon outline by its visible padding. A filled path plus
/// a centered opaque stroke produces its outward parallel curve; the inward
/// half of the stroke is absorbed by the fill. No circular-radius fitting.
enum ConcentricCapsule {
    static let paddedArtworkFraction: CGFloat = 0.8 * 824 / 1024

    static func geometry(in rect: CGRect, artworkFraction: CGFloat = paddedArtworkFraction) -> (path: CGPath, padding: CGFloat) {
        let padding = min(rect.width,rect.height) * (1-artworkFraction) / 2
        return (TemplateCapsule.path(in: rect.insetBy(dx: padding,dy: padding)),padding)
    }

}
