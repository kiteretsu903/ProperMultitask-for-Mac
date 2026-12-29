import Foundation

/// Equal-height previews with aspect-based widths. Starts as a single horizontal row
/// that shrinks uniformly down to 100 pt before automatically wrapping to two balanced rows
/// (when height fits) and scrolling horizontally thereafter.
public struct PreviewLayout {
    // Nested insets keep the image's sides and bottom equally spaced from the plate.
    public static let chromeInset: Double = 4
    public static let selectionInset: Double = 5
    private static let documentInset = selectionInset - chromeInset
    public static let cardInset: Double = 6
    public static let titlePadding: Double = 7
    public static let titleIconSize: Double = 20
    public static let cardSpacing: Double = 8
    // Left 3-dot capsule (70 pt), 8 pt gap, Quit capsule (48 pt), two 12 pt insets, and card padding.
    public static let minimumCardWidth = 150 + 2 * cardInset
    public static let automaticMinimumHeight: Double = 100
    public static let defaultHeight: Double = 240
    public static let heightRange = 120.0...320.0
    public static func normalizedHeight(_ value: Double) -> Double {
        guard value.isFinite else { return defaultHeight }
        return (min(heightRange.upperBound,max(heightRange.lowerBound,value))/10).rounded()*10
    }
    public let imageHeight: Double
    public let frames: [CGRect]
    public let documentSize: CGSize
    public let size: CGSize

    public init(windowSizes: [CGSize], height: Double, availableWidth: Double, availableHeight: Double) {
        let outerInset = 2 * Self.selectionInset
        let maxRowWidth = max(Self.minimumCardWidth, availableWidth - outerInset)
        let cardChrome = Self.cardInset + Self.titleIconSize + 2 * Self.titlePadding
        let maxImageHeight = min(height, max(40, availableHeight - outerInset - cardChrome))
        let floorHeight = min(maxImageHeight, Self.automaticMinimumHeight)
        let ratios = windowSizes.map { size -> Double in
            size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
                ? size.width / size.height : 16.0 / 9
        }
        func cardWidth(ratio: Double, at imageHeight: Double) -> Double {
            min(maxRowWidth, max(Self.minimumCardWidth, (imageHeight * ratio).rounded() + 2 * Self.cardInset))
        }
        func singleRowWidth(at imageHeight: Double) -> Double {
            let sum = ratios.reduce(0.0) { $0 + cardWidth(ratio: $1, at: imageHeight) }
            return sum + Double(ratios.count - 1) * Self.cardSpacing
        }

        let resolvedHeight: Double
        let rowWidths: [[Double]]
        if ratios.isEmpty {
            resolvedHeight = maxImageHeight
            rowWidths = []
        } else if singleRowWidth(at: maxImageHeight) <= maxRowWidth {
            resolvedHeight = maxImageHeight
            rowWidths = [ratios.map { cardWidth(ratio: $0, at: maxImageHeight) }]
        } else if singleRowWidth(at: floorHeight) <= maxRowWidth {
            var best = floorHeight
            var low = Int(floorHeight.rounded(.up))
            var high = Int(maxImageHeight.rounded(.down))
            while low <= high {
                let mid = (low + high) / 2
                if singleRowWidth(at: Double(mid)) <= maxRowWidth {
                    best = Double(mid)
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            resolvedHeight = best
            rowWidths = [ratios.map { cardWidth(ratio: $0, at: best) }]
        } else {
            resolvedHeight = floorHeight
            let widthsAtFloor = ratios.map { cardWidth(ratio: $0, at: floorHeight) }
            let twoRowOuterHeight = 2 * (floorHeight + cardChrome) + Self.cardSpacing + outerInset
            if widthsAtFloor.count > 1 && twoRowOuterHeight <= availableHeight {
                // The sum of both row widths is fixed. Prefer the wider top row on a tie.
                let total = widthsAtFloor.reduce(0, +) + Double(widthsAtFloor.count - 2) * Self.cardSpacing
                var top = 0.0
                var bestSplit = 1
                var bestDiff = Double.infinity
                for split in 1..<widthsAtFloor.count {
                    top += widthsAtFloor[split - 1]
                    let diff = abs(2 * top - total)
                    if diff > bestDiff + 0.5 { break }
                    bestSplit = split
                    bestDiff = diff
                    top += Self.cardSpacing
                }
                rowWidths = [Array(widthsAtFloor[..<bestSplit]), Array(widthsAtFloor[bestSplit...])]
            } else {
                rowWidths = [widthsAtFloor]
            }
        }

        imageHeight = resolvedHeight
        let cardHeight = resolvedHeight + cardChrome
        let contentHeight = 2 * Self.documentInset + Double(rowWidths.count) * cardHeight
            + Double(max(0, rowWidths.count - 1)) * Self.cardSpacing
        var builtFrames: [CGRect] = []
        builtFrames.reserveCapacity(windowSizes.count)
        for (rowIndex, widths) in rowWidths.enumerated() {
            var x = Self.documentInset
            let y = contentHeight - Self.documentInset - cardHeight - Double(rowIndex) * (cardHeight + Self.cardSpacing)
            for width in widths {
                builtFrames.append(CGRect(x: x, y: y, width: width, height: cardHeight))
                x += width + Self.cardSpacing
            }
        }
        frames = builtFrames
        let rightEdge = builtFrames.map(\.maxX).max().map(Double.init) ?? Self.documentInset
        let documentWidth = rightEdge + Self.documentInset
        documentSize = CGSize(width: documentWidth, height: contentHeight)
        let clampedOuterWidth = min(documentWidth + 2 * Self.chromeInset, max(Self.minimumCardWidth + outerInset, availableWidth))
        let clampedOuterHeight = min(contentHeight + 2 * Self.chromeInset, max(cardHeight + outerInset, availableHeight))
        size = CGSize(width: clampedOuterWidth, height: clampedOuterHeight)
    }

    public func initialScrollX(focusedIndex: Int?) -> CGFloat {
        let viewportWidth = size.width - 2 * CGFloat(Self.chromeInset)
        let maxScrollX = max(0, documentSize.width - viewportWidth)
        guard maxScrollX > 0.5, let focusedIndex, frames.indices.contains(focusedIndex) else { return 0 }
        let centered = (frames[focusedIndex].midX - viewportWidth / 2).rounded()
        return min(maxScrollX, max(0, centered))
    }
}
