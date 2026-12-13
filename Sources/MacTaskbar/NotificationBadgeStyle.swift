import AppKit
import SwiftUI

enum NotificationBadgeStyle {
    /// Flat coral-red matching native macOS Dock notification badges.
    static func fill(dark: Bool) -> Color {
        dark
            ? Color(red: 240.0 / 255.0, green: 78.0 / 255.0, blue: 69.0 / 255.0)
            : Color(red: 249.0 / 255.0, green: 71.0 / 255.0, blue: 61.0 / 255.0)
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
}
