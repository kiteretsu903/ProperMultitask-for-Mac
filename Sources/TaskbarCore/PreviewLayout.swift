import Foundation

/// Equal-height previews with aspect-based widths. Starts as a single horizontal row
/// that shrinks uniformly down to 100 pt before automatically wrapping to two balanced rows
/// (when height fits) and scrolling horizontally thereafter.
public struct PreviewLayout {
    // Nested insets keep the image's sides and bottom equally spaced from the plate.
    public static let chromeInset: Double = 4
    public static let documentInset: Double = 4
    public static let cardInset: Double = 8
    public static let cardSpacing: Double = 8
    public static let plateCornerRadius: Double = 24
    // Optical balance with the outer plate; fixed across preview sizes.
    public static let imageCornerRadius: Double = 12
    public static var imageInset: Double { chromeInset+documentInset+cardInset }
    // Left 3-dot capsule (70 pt), 8 pt gap, Quit capsule (48 pt), two 12 pt insets, and card padding.
    public static let minimumCardWidth: Double = 166
    public static let automaticMinimumHeight: Double = 100
    public static let defaultHeight: Double = 240
    public static let heightRange = 120.0...320.0
    public static func normalizedHeight(_ value: Double) -> Double {
        guard value.isFinite else { return defaultHeight }
        return (min(heightRange.upperBound,max(heightRange.lowerBound,value))/10).rounded()*10
    }
    public let imageHeight: Double
    public let frames: [CGRect]
    public let rowCount: Int
    public let documentSize: CGSize
    public let size: CGSize
    public var overflowsHorizontally: Bool {
        documentSize.width > size.width - 2 * Self.chromeInset + 0.5
    }

    public init(windowSizes: [CGSize], height: Double, availableWidth: Double, availableHeight: Double) {
        let outerInset = 2 * (Self.chromeInset + Self.documentInset)
        let maxRowWidth = max(Self.minimumCardWidth, availableWidth - outerInset)
        let maxImageHeight = min(height, max(40, availableHeight - 72))
        let floorHeight = min(maxImageHeight, Self.automaticMinimumHeight)
        let ratios = windowSizes.map { size -> Double in
            size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
                ? size.width / size.height : 16.0 / 9
        }
        func cardWidth(ratio: Double, at imageHeight: Double) -> Double {
            min(maxRowWidth, max(Self.minimumCardWidth, (imageHeight * ratio).rounded() + 2 * Self.cardInset))
        }
        func rowWidth(_ widths: ArraySlice<Double>) -> Double {
            guard !widths.isEmpty else { return 0 }
            return widths.reduce(0, +) + Double(widths.count - 1) * Self.cardSpacing
        }
        func singleRowWidth(at imageHeight: Double) -> Double {
            guard !ratios.isEmpty else { return 0 }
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
            let twoRowOuterHeight = 2 * (floorHeight + 56 + Self.cardSpacing) + 2 * Self.chromeInset
            if widthsAtFloor.count > 1 && twoRowOuterHeight <= availableHeight {
                var bestSplit = 1
                var bestMax = Double.infinity
                var bestDiff = Double.infinity
                var bestTopGeqBottom = false
                for split in 1..<widthsAtFloor.count {
                    let top = rowWidth(widthsAtFloor[..<split])
                    let bottom = rowWidth(widthsAtFloor[split...])
                    let candidateMax = max(top, bottom)
                    let candidateDiff = abs(top - bottom)
                    let topGeqBottom = top >= bottom
                    if candidateMax < bestMax - 0.5 ||
                        (abs(candidateMax - bestMax) <= 0.5 && (candidateDiff < bestDiff - 0.5 ||
                            (abs(candidateDiff - bestDiff) <= 0.5 && topGeqBottom && !bestTopGeqBottom))) {
                        bestSplit = split
                        bestMax = candidateMax
                        bestDiff = candidateDiff
                        bestTopGeqBottom = topGeqBottom
                    }
                }
                rowWidths = [Array(widthsAtFloor[..<bestSplit]), Array(widthsAtFloor[bestSplit...])]
            } else {
                rowWidths = [widthsAtFloor]
            }
        }

        imageHeight = resolvedHeight
        rowCount = rowWidths.count
        let cardHeight = resolvedHeight + 56
        let contentHeight = rowWidths.isEmpty ? 2 * Self.documentInset : Double(rowWidths.count) * (cardHeight + Self.cardSpacing)
        var builtFrames: [CGRect] = []
        builtFrames.reserveCapacity(windowSizes.count)
        for (rowIndex, widths) in rowWidths.enumerated() {
            var x = Self.documentInset
            let y = contentHeight - Double(rowIndex + 1) * (cardHeight + Self.cardSpacing) + Self.documentInset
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
        let clampedOuterHeight = min(contentHeight + 2 * Self.chromeInset, max(cardHeight + 2 * Self.documentInset + 2 * Self.chromeInset, availableHeight))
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
