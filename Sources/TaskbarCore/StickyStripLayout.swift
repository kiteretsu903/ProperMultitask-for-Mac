import Foundation
import CoreGraphics

public struct StickyStripLayout: Equatable, Sendable {
    public static let chromeInset: CGFloat = 12
    public static let cardSpacing: CGFloat = 10
    public static let titleBarHeight: CGFloat = 30
    public static let titleSpacing: CGFloat = 6
    public static let addButtonWidth: CGFloat = 46
    public static let emptyCardWidth: CGFloat = 220
    public static let emptyCardHeight: CGFloat = 148
    public static let screenMargin: CGFloat = 8
    public static let anchorGap: CGFloat = 8

    public let plateSize: CGSize
    public let contentWidth: CGFloat
    public let totalCardHeight: CGFloat
    public let cardBodyHeight: CGFloat
    public let needsHorizontalScroll: Bool

    public init(noteCount: Int, cardSize: StickyCardSize, availableWidth: CGFloat, availableHeight: CGFloat) {
        let maxPlateWidth = max(Self.emptyCardWidth + Self.chromeInset * 2, availableWidth)
        let maxPlateHeight = max(Self.emptyCardHeight + Self.chromeInset * 2, availableHeight)

        if noteCount <= 0 {
            totalCardHeight = Self.emptyCardHeight
            cardBodyHeight = cardSize.cardHeight
            contentWidth = Self.emptyCardWidth
            let w = min(maxPlateWidth, contentWidth + Self.chromeInset * 2)
            let h = min(maxPlateHeight, totalCardHeight + Self.chromeInset * 2)
            plateSize = CGSize(width: w, height: h)
            needsHorizontalScroll = false
        } else {
            let fullCardHeight = Self.titleBarHeight + Self.titleSpacing + cardSize.cardHeight
            let cardsWidth = CGFloat(noteCount) * cardSize.cardWidth + CGFloat(noteCount) * Self.cardSpacing + Self.addButtonWidth
            totalCardHeight = min(fullCardHeight, max(180, maxPlateHeight - Self.chromeInset * 2))
            cardBodyHeight = max(120, totalCardHeight - Self.titleBarHeight - Self.titleSpacing)
            contentWidth = cardsWidth
            let desiredWidth = cardsWidth + Self.chromeInset * 2
            let w = min(maxPlateWidth, desiredWidth)
            let h = min(maxPlateHeight, totalCardHeight + Self.chromeInset * 2)
            plateSize = CGSize(width: w, height: h)
            needsHorizontalScroll = desiredWidth > maxPlateWidth + 0.5
        }
    }

    public static func plateFrame(noteCount: Int, cardSize: StickyCardSize, anchor: CGRect,
                                  screenFrame: CGRect, visibleFrame: CGRect) -> (frame: CGRect, layout: StickyStripLayout) {
        let availableWidth = max(260, screenFrame.width - screenMargin * 2)
        let availableHeight = max(200, visibleFrame.height - 80)
        let layout = StickyStripLayout(noteCount: noteCount, cardSize: cardSize,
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
