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

    private struct BadgeImageKey: Hashable {
        let text: String
        let dark: Bool
        let scaleKey: Int
    }
    @MainActor private static var badgeImageCache: [BadgeImageKey: CGImage] = [:]
    @MainActor private static var badgeImageOrder: [BadgeImageKey] = []

    @MainActor
    static func renderShelfBadgeImage(text: String, dark: Bool, scale: CGFloat) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let key = BadgeImageKey(text: text, dark: dark, scaleKey: Int((scale * 100).rounded()))
        if let cached = badgeImageCache[key] { return cached }
        let renderer = ImageRenderer(
            content: ShelfNotificationBadgeView(text: text)
                .padding(snapshotShadowPad)
                .environment(\.colorScheme, dark ? .dark : .light)
        )
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        if badgeImageCache.count >= 128, let oldest = badgeImageOrder.first {
            badgeImageOrder.removeFirst()
            badgeImageCache.removeValue(forKey: oldest)
        }
        badgeImageCache[key] = image
        badgeImageOrder.append(key)
        return image
    }
}

// Center the visible outlines as a group, keeping the monospaced advances between digits.
struct BadgeText: View {
    let text: String
    let fontSize: CGFloat
    var weight: NSFont.Weight = .medium

    private struct LayoutKey: Hashable {
        let text: String
        let fontSizeKey: Int
        let weightRaw: CGFloat
    }
    private final class CachedLayout: @unchecked Sendable {
        let path: Path
        let transform: CGAffineTransform
        let width: CGFloat
        let height: CGFloat
        init(path: Path, transform: CGAffineTransform, width: CGFloat, height: CGFloat) {
            self.path = path; self.transform = transform; self.width = width; self.height = height
        }
    }
    private static let layoutLock = NSLock()
    private static nonisolated(unsafe) var layoutCache: [LayoutKey: CachedLayout] = [:]
    private static nonisolated(unsafe) var layoutOrder: [LayoutKey] = []

    private func cachedLayout() -> CachedLayout? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let key = LayoutKey(text: text, fontSizeKey: Int((fontSize * 100).rounded()), weightRaw: weight.rawValue)
        if let cached = Self.layoutLock.withLock({ Self.layoutCache[key] }) {
            return cached
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize:fontSize,weight:weight)
        guard let ink = Self.digitOutlines(text:text,font:font) else { return nil }
        let bounds = ink.boundingBoxOfPath
        let width = ceil((text as NSString).size(withAttributes:[.font:font]).width)
        let height = ceil(bounds.height)
        // Keep the ends of uneven strings such as 1118 inside the text frame.
        let room = max(0,(width-bounds.width)/2)
        let shift = min(room,max(-room,bounds.midX-Self.horizontalCentroid(ink)))
        let transform = CGAffineTransform(a:1,b:0,c:0,d:-1,tx:width/2-bounds.midX+shift,ty:height/2+bounds.midY)
        let entry = CachedLayout(path: Path(ink), transform: transform, width: width, height: height)
        Self.layoutLock.withLock {
            if Self.layoutCache[key] == nil {
                if Self.layoutCache.count >= 128, let oldest = Self.layoutOrder.first {
                    Self.layoutOrder.removeFirst()
                    Self.layoutCache.removeValue(forKey: oldest)
                }
                Self.layoutCache[key] = entry
                Self.layoutOrder.append(key)
            }
        }
        return entry
    }

    var body: some View {
        let font = NSFont.monospacedDigitSystemFont(ofSize:fontSize,weight:weight)
        ViewThatFits(in:.horizontal) {
            if let layout = cachedLayout() {
                layout.path
                    .applying(layout.transform)
                    .fill()
                    .frame(width:layout.width,height:layout.height)
                    .accessibilityLabel(text)
            }
            Text(text).font(Font(font)).lineLimit(1).truncationMode(.tail)
        }
    }

    // Signed polygon areas subtract the counters in digits such as 6 and 8.
    // Flatten only for measurement. The original curves are drawn unchanged.
    private static func horizontalCentroid(_ path: CGPath) -> CGFloat {
        var start = CGPoint.zero, previous = CGPoint.zero
        var twiceArea: CGFloat = 0, moment: CGFloat = 0
        path.flattened(threshold:0.01).applyWithBlock { pointer in
            let element = pointer.pointee
            let next: CGPoint
            switch element.type {
            case .moveToPoint:
                start = element.points[0]
                previous = start
                return
            case .addLineToPoint: next = element.points[0]
            case .closeSubpath: next = start
            default: return
            }
            let cross = previous.x*next.y - next.x*previous.y
            twiceArea += cross
            moment += (previous.x+next.x)*cross
            previous = next
        }
        return twiceArea == 0 ? path.boundingBoxOfPath.midX : moment/(3*twiceArea)
    }

    private static func digitOutlines(text: String, font: NSFont) -> CGPath? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            for i in 0..<CTRunGetGlyphCount(run) {
                let range = CFRange(location:i,length:1)
                var glyph = CGGlyph()
                var position = CGPoint.zero
                CTRunGetGlyphs(run,range,&glyph)
                CTRunGetPositions(run,range,&position)
                guard let outline = CTFontCreatePathForGlyph(font,glyph,nil) else { return nil }
                path.addPath(outline,transform:CGAffineTransform(translationX:position.x,y:position.y))
            }
        }
        return path
    }
}
