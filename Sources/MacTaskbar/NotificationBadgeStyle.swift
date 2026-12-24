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

// Center numeric outlines inside the badge frame without child-frame rounding bias:
// single digits follow SF Pro's untracked tabular sidebearings, multi-digit strings
// balance by horizontal ink centroid, and vertical placement aligns to capHeight/2
// with a slight downward optical adjustment for top-heavy "7".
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
        let anchor: CGPoint
        let width: CGFloat
        let height: CGFloat
        init(path: Path, anchor: CGPoint, width: CGFloat, height: CGFloat) {
            self.path = path; self.anchor = anchor; self.width = width; self.height = height
        }
    }
    private struct GlyphShape: Shape {
        let path: Path
        let anchor: CGPoint
        func path(in rect: CGRect) -> Path {
            path.applying(CGAffineTransform(
                a:1,b:0,c:0,d:-1,
                tx:rect.midX-anchor.x,
                ty:rect.midY+anchor.y
            ))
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
        guard let (ink, advance) = Self.digitOutlines(text:text,font:font) else { return nil }
        let bounds = ink.boundingBoxOfPath
        let width = ceil(advance)
        let height = ceil(bounds.height)
        let isAllSevens = text.utf8.allSatisfy { $0 == 55 }
        let centroid = (text.count > 1 || isAllSevens) ? Self.centroid(ink) : .zero
        let anchorX: CGFloat
        if text.count == 1 {
            // Match SF Pro's untracked tabular cell center (measured from symmetric "0")
            // so single digits keep native optical sidebearings without trailing tracking.
            anchorX = text == "0"
                ? bounds.midX
                : (Self.digitOutlines(text:"0",font:font)?.path.boundingBoxOfPath.midX ?? advance/2)
        } else {
            // Keep the ends of uneven strings such as 1118 inside the text frame.
            let room = max(0,(width-bounds.width)/2)
            let shift = min(room,max(-room,bounds.midX-centroid.x))
            anchorX = bounds.midX - shift
        }
        let capMidY = font.capHeight / 2
        let anchorY = isAllSevens ? capMidY + (centroid.y - capMidY) * 0.25 : capMidY
        let entry = CachedLayout(path: Path(ink), anchor: CGPoint(x:anchorX,y:anchorY), width: width, height: height)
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
                GlyphShape(path: layout.path, anchor: layout.anchor)
                    .fill()
                    .frame(
                        minWidth: layout.width, idealWidth: layout.width, maxWidth: .infinity,
                        minHeight: layout.height, idealHeight: layout.height, maxHeight: .infinity
                    )
                    .accessibilityLabel(text)
            }
            Text(text).font(Font(font)).lineLimit(1).truncationMode(.tail)
        }
    }

    // Signed polygon areas subtract the counters in digits such as 6 and 8.
    // Flatten only for measurement. The original curves are drawn unchanged.
    private static func centroid(_ path: CGPath) -> CGPoint {
        var start = CGPoint.zero, previous = CGPoint.zero
        var twiceArea: CGFloat = 0, momentX: CGFloat = 0, momentY: CGFloat = 0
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
            momentX += (previous.x+next.x)*cross
            momentY += (previous.y+next.y)*cross
            previous = next
        }
        guard twiceArea != 0 else {
            let bounds = path.boundingBoxOfPath
            return CGPoint(x:bounds.midX,y:bounds.midY)
        }
        return CGPoint(x:momentX/(3*twiceArea),y:momentY/(3*twiceArea))
    }

    private static func digitOutlines(text: String, font: NSFont) -> (path: CGPath, advance: CGFloat)? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:font]))
        let advance = CGFloat(CTLineGetTypographicBounds(line,nil,nil,nil))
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
        return (path, advance)
    }
}
