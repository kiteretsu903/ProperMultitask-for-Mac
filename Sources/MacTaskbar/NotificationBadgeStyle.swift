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

// Center the visible outlines as a group, keeping the monospaced advances between digits.
struct BadgeText: View {
    let text: String
    let fontSize: CGFloat
    var weight: NSFont.Weight = .medium

    var body: some View {
        let font = NSFont.monospacedDigitSystemFont(ofSize:fontSize,weight:weight)
        ViewThatFits(in:.horizontal) {
            if let ink = digitOutlines(font:font) {
                let bounds = ink.boundingBoxOfPath
                let width = ceil((text as NSString).size(withAttributes:[.font:font]).width)
                let height = ceil(bounds.height)
                // Keep the ends of uneven strings such as 1118 inside the text frame.
                let room = max(0,(width-bounds.width)/2)
                let shift = min(room,max(-room,bounds.midX-horizontalCentroid(ink)))
                Path(ink)
                    .applying(CGAffineTransform(a:1,b:0,c:0,d:-1,tx:width/2-bounds.midX+shift,ty:height/2+bounds.midY))
                    .fill()
                    .frame(width:width,height:height)
                    .accessibilityLabel(text)
            }
            Text(text).font(Font(font)).lineLimit(1).truncationMode(.tail)
        }
    }

    // Signed polygon areas subtract the counters in digits such as 6 and 8.
    // Flatten only for measurement. The original curves are drawn unchanged.
    private func horizontalCentroid(_ path: CGPath) -> CGFloat {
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

    private func digitOutlines(font: NSFont) -> CGPath? {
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
