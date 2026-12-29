import Foundation
import CoreGraphics

public struct StickyStripLayout: Equatable, Sendable {
    public static let chromeInset: CGFloat = 12
    public static let cardCornerRadius: CGFloat = 12
    public static let cardSpacing: CGFloat = 10
    public static let rowSpacing: CGFloat = 12
    public static let titleBarHeight: CGFloat = 30
    public static let titleSpacing: CGFloat = 6
    public static let topBarHeight: CGFloat = 26
    public static let topBarSpacing: CGFloat = 6
    public static let addButtonWidth: CGFloat = 46
    public static let emptyCardWidth: CGFloat = 220
    public static let emptyCardHeight: CGFloat = 148
    public static let screenMargin: CGFloat = 8
    public static let anchorGap: CGFloat = 8
    public static let cardHeightRange: ClosedRange<CGFloat> = 180...640

    public let columns: Int
    public let rowCount: Int
    public let cardBodyHeight: CGFloat
    public let rowHeight: CGFloat
    public let documentSize: CGSize
    public let plateSize: CGSize
    public let needsVerticalScroll: Bool
    public let addButtonOnNewRow: Bool
    private let dragDistanceToScrollLimit: CGFloat

    public func cardHeight(afterDraggingBy distance: CGFloat) -> CGFloat {
        // Below the limit all rows share the drag. Beyond it each card tracks the pointer 1:1.
        let panelTravel = min(distance, dragDistanceToScrollLimit) - min(0, dragDistanceToScrollLimit)
        let scrolledTravel = distance - panelTravel
        return cardBodyHeight + panelTravel / CGFloat(rowCount) + scrolledTravel
    }

    public static func clampedCardHeight(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return cardHeightRange.lowerBound }
        return min(cardHeightRange.upperBound, max(cardHeightRange.lowerBound, value))
    }

    public static func normalizedCustomCardHeight(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return Double(clampedCardHeight(CGFloat(value)))
    }

    public init(noteCount: Int, cardSize: StickyCardSize, customCardHeight: CGFloat? = nil,
                availableWidth: CGFloat, availableHeight: CGFloat) {
        let safeWidth = availableWidth.isFinite ? max(Self.emptyCardWidth + Self.chromeInset * 2, availableWidth) : 4096
        let safeHeight = availableHeight.isFinite ? max(Self.emptyCardHeight + Self.chromeInset * 2, availableHeight) : 2048
        let maxContentWidth = max(Self.emptyCardWidth, safeWidth - Self.chromeInset * 2)
        let maxContentHeight = max(Self.emptyCardHeight, safeHeight - Self.chromeInset * 2)

        if noteCount <= 0 {
            columns = 1
            rowCount = 1
            cardBodyHeight = Self.clampedCardHeight(customCardHeight ?? cardSize.cardHeight)
            rowHeight = Self.emptyCardHeight
            documentSize = CGSize(width: Self.emptyCardWidth, height: Self.emptyCardHeight)
            let w = min(safeWidth, Self.emptyCardWidth + Self.chromeInset * 2)
            let h = min(safeHeight, Self.emptyCardHeight + Self.chromeInset * 2)
            plateSize = CGSize(width: w, height: h)
            needsVerticalScroll = false
            addButtonOnNewRow = false
            dragDistanceToScrollLimit = 0
        } else {
            let maxBodyForViewport = max(120, maxContentHeight - Self.topBarHeight - Self.topBarSpacing - Self.titleBarHeight - Self.titleSpacing)
            let requestedBody = Self.clampedCardHeight(customCardHeight ?? cardSize.cardHeight)
            cardBodyHeight = min(requestedBody, maxBodyForViewport)
            rowHeight = Self.titleBarHeight + Self.titleSpacing + cardBodyHeight

            let cardW = cardSize.cardWidth
            let rawCols = min(max(1, floor((maxContentWidth + Self.cardSpacing) / (cardW + Self.cardSpacing))), Double(max(1, noteCount)))
            let cols = max(1, Int(rawCols))
            columns = cols

            let fullRows = noteCount / cols
            let remainder = noteCount % cols
            let lastRowCardCount = remainder == 0 ? cols : remainder
            let lastRowCardsWidth = CGFloat(lastRowCardCount) * cardW + CGFloat(max(0, lastRowCardCount - 1)) * Self.cardSpacing
            let fitsAddOnLastRow = lastRowCardsWidth + Self.cardSpacing + Self.addButtonWidth <= maxContentWidth + 0.5

            let totalRows: Int
            let contentW: CGFloat
            if remainder == 0 {
                if fitsAddOnLastRow {
                    addButtonOnNewRow = false
                    totalRows = fullRows
                    contentW = lastRowCardsWidth + Self.cardSpacing + Self.addButtonWidth
                } else {
                    addButtonOnNewRow = true
                    totalRows = fullRows + 1
                    contentW = lastRowCardsWidth
                }
            } else if fullRows == 0 {
                addButtonOnNewRow = !fitsAddOnLastRow
                totalRows = fitsAddOnLastRow ? 1 : 2
                contentW = fitsAddOnLastRow ? (lastRowCardsWidth + Self.cardSpacing + Self.addButtonWidth) : lastRowCardsWidth
            } else {
                addButtonOnNewRow = !fitsAddOnLastRow
                totalRows = fullRows + 1 + (fitsAddOnLastRow ? 0 : 1)
                let fullRowWidth = CGFloat(cols) * cardW + CGFloat(max(0, cols - 1)) * Self.cardSpacing
                let lastRowWithAdd = fitsAddOnLastRow ? (lastRowCardsWidth + Self.cardSpacing + Self.addButtonWidth) : lastRowCardsWidth
                contentW = max(fullRowWidth, lastRowWithAdd)
            }

            rowCount = totalRows
            let gridHeight = CGFloat(totalRows) * rowHeight + CGFloat(max(0, totalRows - 1)) * Self.rowSpacing
            documentSize = CGSize(width: min(maxContentWidth, contentW), height: gridHeight)

            let desiredHeight = Self.topBarHeight + Self.topBarSpacing + gridHeight + Self.chromeInset * 2
            let w = min(safeWidth, documentSize.width + Self.chromeInset * 2)
            let h = min(safeHeight, desiredHeight)
            plateSize = CGSize(width: w, height: h)
            needsVerticalScroll = desiredHeight > safeHeight + 0.5
            let remainingHeight = safeHeight - desiredHeight
            dragDistanceToScrollLimit = remainingHeight >= 0 ? remainingHeight : remainingHeight / CGFloat(totalRows)
        }
    }

    public static func plateFrame(noteCount: Int, cardSize: StickyCardSize, customCardHeight: CGFloat? = nil,
                                  anchor: CGRect, screenFrame: CGRect, visibleFrame: CGRect) -> (frame: CGRect, layout: StickyStripLayout) {
        let availableWidth = max(260, screenFrame.width - screenMargin * 2)
        let availableHeight = max(220, visibleFrame.height - 80)
        let layout = StickyStripLayout(noteCount: noteCount, cardSize: cardSize,
                                       customCardHeight: customCardHeight,
                                       availableWidth: availableWidth, availableHeight: availableHeight)
        let width = layout.plateSize.width
        let height = layout.plateSize.height
        let minX = screenFrame.minX + screenMargin
        let maxX = max(minX, screenFrame.maxX - width - screenMargin)
        let originX = min(max(anchor.midX - width / 2, minX), maxX).rounded()
        let maxY = max(screenFrame.minY + screenMargin, screenFrame.maxY - height - screenMargin)
        let originY = min(anchor.maxY + anchorGap, maxY).rounded()
        return (CGRect(x: originX, y: originY, width: width, height: height), layout)
    }
}
