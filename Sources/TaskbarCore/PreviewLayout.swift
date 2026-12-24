import Foundation

/// Equal-height previews with aspect-based widths, wrapped to the display.
public struct PreviewLayout {
    // Nested insets keep the image's sides and bottom equally spaced from the plate.
    public static let chromeInset: Double = 4
    public static let documentInset: Double = 4
    public static let cardInset: Double = 8
    public static let plateCornerRadius: Double = 24
    // Optical balance with the outer plate; fixed across preview sizes.
    public static let imageCornerRadius: Double = 12
    public static var imageInset: Double { chromeInset+documentInset+cardInset }
    // Left 3-dot capsule (70 pt), 8 pt gap, Quit capsule (48 pt), two 12 pt insets, and card padding.
    public static let minimumCardWidth: Double = 166
    public static let defaultHeight: Double = 240
    public static let heightRange = 120.0...320.0
    public static func normalizedHeight(_ value: Double) -> Double {
        guard value.isFinite else { return defaultHeight }
        return (min(heightRange.upperBound,max(heightRange.lowerBound,value))/10).rounded()*10
    }
    public let imageHeight: Double
    public let frames: [CGRect]
    public let size: CGSize

    public init(windowSizes: [CGSize], height: Double, availableWidth: Double, availableHeight: Double) {
        let maxWidth = max(Self.minimumCardWidth,availableWidth-16)
        imageHeight = min(height, max(40, availableHeight-72))
        let cardHeight = imageHeight+56
        var rows: [[CGRect]] = [[]]
        var x = 0.0
        for size in windowSizes {
            let ratio = size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
                ? size.width/size.height : 16.0/9
            let width = min(maxWidth,max(Self.minimumCardWidth,(imageHeight*ratio).rounded()+16))
            if x > 0 && x+width > maxWidth { rows.append([]); x = 0 }
            rows[rows.count-1].append(CGRect(x: x,y: 0,width: width,height: cardHeight))
            x += width+8
        }
        let contentHeight = Double(rows.count)*(cardHeight+8)
        frames = rows.enumerated().flatMap { row,items in
            items.map { $0.offsetBy(dx: Self.documentInset,dy: contentHeight-Double(row+1)*(cardHeight+8)+Self.documentInset) }
        }
        let rightEdge = frames.map(\.maxX).max().map(Double.init) ?? Self.documentInset
        let outerWidth = rightEdge+Self.documentInset+2*Self.chromeInset
        size = CGSize(width:outerWidth,height:contentHeight+2*Self.chromeInset)
    }
}
