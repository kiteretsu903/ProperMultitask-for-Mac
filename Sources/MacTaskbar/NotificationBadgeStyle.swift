import AppKit
import SwiftUI

enum NotificationBadgeStyle {
    /// Flat coral-red matching native macOS Dock notification badges.
    static func fill(dark: Bool) -> Color {
        dark
            ? Color(red: 240.0 / 255.0, green: 78.0 / 255.0, blue: 69.0 / 255.0)
            : Color(red: 249.0 / 255.0, green: 71.0 / 255.0, blue: 61.0 / 255.0)
    }

    /// Calibrated warm orange for the Action Center header badge.
    static func actionFill(dark: Bool) -> Color {
        dark
            ? Color(red: 245.0 / 255.0, green: 134.0 / 255.0, blue: 24.0 / 255.0)
            : Color(red: 226.0 / 255.0, green: 108.0 / 255.0, blue: 12.0 / 255.0)
    }

    /// Subtle diffuse shadow for corner badges overlapping icons or toolbar buttons.
    static let cornerShadowColor = Color.black.opacity(0.16)
    static let cornerShadowRadius: CGFloat = 3
    static let cornerShadowY: CGFloat = 1.5

    /// Light micro-elevation shadow for badges seated inside taskbar capsules.
    static let inlineShadowColor = Color.black.opacity(0.14)
    static let inlineShadowRadius: CGFloat = 1.5
    static let inlineShadowY: CGFloat = 0.5

    /// Shifts monospaced digits so cap-height center aligns with capsule center.
    static func verticalOffset(fontSize: CGFloat, weight: NSFont.Weight = .medium) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
        return -(font.ascender + font.descender - font.capHeight) / 2
    }

    static func roundedHalfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    static let shelfBadgeHeight: CGFloat = 20
    static let shelfBadgeFontSize: CGFloat = 11

    static func shelfBadgeSize(for text: String) -> CGSize {
        guard text.count > 1 else {
            return CGSize(width: shelfBadgeHeight, height: shelfBadgeHeight)
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: shelfBadgeFontSize, weight: .medium)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        let width = roundedHalfPoint(max(shelfBadgeHeight, ceil(textWidth) + 12))
        return CGSize(width: width, height: shelfBadgeHeight)
    }

    static func shelfGridBadgeFrame(for text: String, tileSize: CGSize, artworkFrame: CGRect) -> CGRect {
        let size = shelfBadgeSize(for: text)
        let centerX = roundedHalfPoint(min(tileSize.width - size.width / 2, artworkFrame.maxX - 4))
        let centerY = roundedHalfPoint(max(size.height / 2, artworkFrame.minY + 4))
        return CGRect(
            x: roundedHalfPoint(centerX - size.width / 2),
            y: roundedHalfPoint(centerY - size.height / 2),
            width: size.width,
            height: size.height
        )
    }

    static func shelfGridBadgePath(for text: String, tileSize: CGSize, artworkFrame: CGRect) -> (frame: CGRect, path: CGPath) {
        let frame = shelfGridBadgeFrame(for: text, tileSize: tileSize, artworkFrame: artworkFrame)
        let path = CGPath(roundedRect: frame, cornerWidth: frame.height / 2, cornerHeight: frame.height / 2, transform: nil)
        return (frame, path)
    }

    static let snapshotShadowPad: CGFloat = 6

    @MainActor
    static func renderShelfBadgeImage(text: String, dark: Bool, scale: CGFloat) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let renderer = ImageRenderer(
            content: ShelfNotificationBadgeView(text: text)
                .padding(snapshotShadowPad)
                .environment(\.colorScheme, dark ? .dark : .light)
        )
        renderer.scale = scale
        return renderer.cgImage
    }
}
