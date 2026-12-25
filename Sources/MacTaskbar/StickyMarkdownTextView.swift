import AppKit
import SwiftUI
import TaskbarCore

struct StickyColorPalette: Equatable {
    let keyColor: StickyColor
    let isDark: Bool
    let background: NSColor
    let border: NSColor
    let titleCapsule: NSColor
    let dot: NSColor
    let ink: NSColor
    let syntaxMarker: NSColor
    let codeBackground: NSColor
    let link: NSColor
    let checkboxAccent: NSColor

    static func == (lhs: StickyColorPalette, rhs: StickyColorPalette) -> Bool {
        lhs.keyColor == rhs.keyColor && lhs.isDark == rhs.isDark
    }

    static func palette(for color: StickyColor, dark: Bool) -> StickyColorPalette {
        if dark {
            switch color {
            case .yellow:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.25, green: 0.22, blue: 0.12, alpha: 0.95),
                    border: NSColor(calibratedRed: 0.48, green: 0.41, blue: 0.20, alpha: 0.45),
                    titleCapsule: NSColor(calibratedRed: 0.31, green: 0.27, blue: 0.15, alpha: 0.92),
                    dot: NSColor(calibratedRed: 0.96, green: 0.80, blue: 0.26, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.95, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.85, alpha: 0.42),
                    codeBackground: NSColor(calibratedWhite: 1.0, alpha: 0.10),
                    link: NSColor(calibratedRed: 0.48, green: 0.76, blue: 1.0, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.96, green: 0.80, blue: 0.26, alpha: 1)
                )
            case .cyan:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.11, green: 0.24, blue: 0.26, alpha: 0.95),
                    border: NSColor(calibratedRed: 0.25, green: 0.50, blue: 0.54, alpha: 0.45),
                    titleCapsule: NSColor(calibratedRed: 0.14, green: 0.30, blue: 0.32, alpha: 0.92),
                    dot: NSColor(calibratedRed: 0.32, green: 0.82, blue: 0.88, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.95, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.85, alpha: 0.42),
                    codeBackground: NSColor(calibratedWhite: 1.0, alpha: 0.10),
                    link: NSColor(calibratedRed: 0.52, green: 0.88, blue: 1.0, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.32, green: 0.82, blue: 0.88, alpha: 1)
                )
            case .pink:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.27, green: 0.15, blue: 0.18, alpha: 0.95),
                    border: NSColor(calibratedRed: 0.56, green: 0.30, blue: 0.36, alpha: 0.45),
                    titleCapsule: NSColor(calibratedRed: 0.34, green: 0.19, blue: 0.22, alpha: 0.92),
                    dot: NSColor(calibratedRed: 0.96, green: 0.49, blue: 0.62, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.95, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.85, alpha: 0.42),
                    codeBackground: NSColor(calibratedWhite: 1.0, alpha: 0.10),
                    link: NSColor(calibratedRed: 0.58, green: 0.78, blue: 1.0, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.96, green: 0.49, blue: 0.62, alpha: 1)
                )
            case .blue:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.14, green: 0.19, blue: 0.30, alpha: 0.95),
                    border: NSColor(calibratedRed: 0.30, green: 0.42, blue: 0.64, alpha: 0.45),
                    titleCapsule: NSColor(calibratedRed: 0.18, green: 0.24, blue: 0.37, alpha: 0.92),
                    dot: NSColor(calibratedRed: 0.42, green: 0.64, blue: 1.0, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.95, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.85, alpha: 0.42),
                    codeBackground: NSColor(calibratedWhite: 1.0, alpha: 0.10),
                    link: NSColor(calibratedRed: 0.58, green: 0.82, blue: 1.0, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.42, green: 0.64, blue: 1.0, alpha: 1)
                )
            case .green:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.14, green: 0.24, blue: 0.16, alpha: 0.95),
                    border: NSColor(calibratedRed: 0.28, green: 0.50, blue: 0.34, alpha: 0.45),
                    titleCapsule: NSColor(calibratedRed: 0.18, green: 0.30, blue: 0.20, alpha: 0.92),
                    dot: NSColor(calibratedRed: 0.40, green: 0.84, blue: 0.50, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.95, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.85, alpha: 0.42),
                    codeBackground: NSColor(calibratedWhite: 1.0, alpha: 0.10),
                    link: NSColor(calibratedRed: 0.54, green: 0.80, blue: 1.0, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.40, green: 0.84, blue: 0.50, alpha: 1)
                )
            case .purple:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.22, green: 0.16, blue: 0.29, alpha: 0.95),
                    border: NSColor(calibratedRed: 0.45, green: 0.33, blue: 0.59, alpha: 0.45),
                    titleCapsule: NSColor(calibratedRed: 0.27, green: 0.20, blue: 0.35, alpha: 0.92),
                    dot: NSColor(calibratedRed: 0.74, green: 0.54, blue: 0.98, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.95, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.85, alpha: 0.42),
                    codeBackground: NSColor(calibratedWhite: 1.0, alpha: 0.10),
                    link: NSColor(calibratedRed: 0.58, green: 0.80, blue: 1.0, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.74, green: 0.54, blue: 0.98, alpha: 1)
                )
            }
        } else {
            switch color {
            case .yellow:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 1.00, green: 0.96, blue: 0.66, alpha: 0.97),
                    border: NSColor(calibratedRed: 0.86, green: 0.78, blue: 0.36, alpha: 0.55),
                    titleCapsule: NSColor(calibratedRed: 0.97, green: 0.92, blue: 0.58, alpha: 0.95),
                    dot: NSColor(calibratedRed: 0.94, green: 0.75, blue: 0.18, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.12, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.15, alpha: 0.36),
                    codeBackground: NSColor(calibratedWhite: 0.0, alpha: 0.07),
                    link: NSColor(calibratedRed: 0.05, green: 0.38, blue: 0.84, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.65, green: 0.45, blue: 0.02, alpha: 1)
                )
            case .cyan:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.77, green: 0.96, blue: 0.99, alpha: 0.97),
                    border: NSColor(calibratedRed: 0.46, green: 0.78, blue: 0.84, alpha: 0.55),
                    titleCapsule: NSColor(calibratedRed: 0.69, green: 0.91, blue: 0.95, alpha: 0.95),
                    dot: NSColor(calibratedRed: 0.16, green: 0.69, blue: 0.78, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.12, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.15, alpha: 0.36),
                    codeBackground: NSColor(calibratedWhite: 0.0, alpha: 0.07),
                    link: NSColor(calibratedRed: 0.04, green: 0.36, blue: 0.80, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.05, green: 0.48, blue: 0.58, alpha: 1)
                )
            case .pink:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.99, green: 0.84, blue: 0.86, alpha: 0.97),
                    border: NSColor(calibratedRed: 0.88, green: 0.58, blue: 0.64, alpha: 0.55),
                    titleCapsule: NSColor(calibratedRed: 0.96, green: 0.78, blue: 0.81, alpha: 0.95),
                    dot: NSColor(calibratedRed: 0.91, green: 0.38, blue: 0.52, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.12, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.15, alpha: 0.36),
                    codeBackground: NSColor(calibratedWhite: 0.0, alpha: 0.07),
                    link: NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.82, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.72, green: 0.22, blue: 0.36, alpha: 1)
                )
            case .blue:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.78, green: 0.86, blue: 1.00, alpha: 0.97),
                    border: NSColor(calibratedRed: 0.48, green: 0.62, blue: 0.88, alpha: 0.55),
                    titleCapsule: NSColor(calibratedRed: 0.71, green: 0.80, blue: 0.97, alpha: 0.95),
                    dot: NSColor(calibratedRed: 0.28, green: 0.52, blue: 0.96, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.12, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.15, alpha: 0.36),
                    codeBackground: NSColor(calibratedWhite: 0.0, alpha: 0.07),
                    link: NSColor(calibratedRed: 0.05, green: 0.32, blue: 0.78, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.16, green: 0.38, blue: 0.82, alpha: 1)
                )
            case .green:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.80, green: 0.96, blue: 0.82, alpha: 0.97),
                    border: NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.54, alpha: 0.55),
                    titleCapsule: NSColor(calibratedRed: 0.72, green: 0.91, blue: 0.75, alpha: 0.95),
                    dot: NSColor(calibratedRed: 0.24, green: 0.72, blue: 0.36, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.12, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.15, alpha: 0.36),
                    codeBackground: NSColor(calibratedWhite: 0.0, alpha: 0.07),
                    link: NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.82, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.14, green: 0.52, blue: 0.24, alpha: 1)
                )
            case .purple:
                return .init(
                    keyColor: color, isDark: dark,
                    background: NSColor(calibratedRed: 0.90, green: 0.84, blue: 1.00, alpha: 0.97),
                    border: NSColor(calibratedRed: 0.66, green: 0.54, blue: 0.88, alpha: 0.55),
                    titleCapsule: NSColor(calibratedRed: 0.84, green: 0.77, blue: 0.97, alpha: 0.95),
                    dot: NSColor(calibratedRed: 0.60, green: 0.40, blue: 0.90, alpha: 1),
                    ink: NSColor(calibratedWhite: 0.12, alpha: 0.96),
                    syntaxMarker: NSColor(calibratedWhite: 0.15, alpha: 0.36),
                    codeBackground: NSColor(calibratedWhite: 0.0, alpha: 0.07),
                    link: NSColor(calibratedRed: 0.05, green: 0.35, blue: 0.82, alpha: 1),
                    checkboxAccent: NSColor(calibratedRed: 0.44, green: 0.24, blue: 0.76, alpha: 1)
                )
            }
        }
    }
}

@MainActor final class StickyEditorScrollView: NSScrollView {
    private enum ScrollTarget { case undecided, inner, outer }
    var onOuterVerticalScroll: (() -> Void)?
    private(set) var isScrollerRevealedForSession = false
    private var scrollTarget: ScrollTarget = .undecided

    private var canScrollVertically: Bool {
        (documentView?.bounds.height ?? 0) - contentView.bounds.height > 1
    }

    override func tile() {
        super.tile()
        let targetAlpha: CGFloat = isScrollerRevealedForSession ? 1 : 0
        if verticalScroller?.alphaValue != targetAlpha {
            verticalScroller?.alphaValue = targetAlpha
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if !isScrollerRevealedForSession,
           let scroller = verticalScroller,
           let hit,
           (hit === scroller || hit.isDescendant(of: scroller)) {
            let localPoint = convert(point, from: superview)
            return contentView.hitTest(contentView.convert(localPoint, from: self))
        }
        return hit
    }

    override func flashScrollers() {
        // Suppress unprompted AppKit order-in and relayout flashes; active scrolls reveal explicitly.
    }

    func resetVerticalScroller() {
        isScrollerRevealedForSession = false
        if verticalScroller?.alphaValue != 0 {
            verticalScroller?.alphaValue = 0
        }
    }

    private func revealVerticalScrollerForActiveScroll(shouldFlash: Bool) {
        guard canScrollVertically else { return }
        if scrollerStyle != .overlay {
            scrollerStyle = .overlay
        }
        let firstReveal = !isScrollerRevealedForSession
        isScrollerRevealedForSession = true
        if verticalScroller?.alphaValue != 1 {
            verticalScroller?.alphaValue = 1
        }
        if firstReveal || shouldFlash {
            reflectScrolledClipView(contentView)
            super.flashScrollers()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            resetVerticalScroller()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .mayBegin {
            scrollTarget = .undecided
            return
        }

        let isDiscreteMouse = event.phase.isEmpty && event.momentumPhase.isEmpty
        if isDiscreteMouse {
            let target = resolveScrollTarget(for: event)
            scrollTarget = .undecided
            if target == .outer {
                if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
                    onOuterVerticalScroll?()
                }
                nextResponder?.scrollWheel(with: event)
            } else {
                revealVerticalScrollerForActiveScroll(shouldFlash: true)
                super.scrollWheel(with: event)
            }
            return
        }

        if event.phase == .began ||
            (scrollTarget == .undecided &&
                ((!event.phase.isEmpty && event.phase != .cancelled && event.phase != .ended) ||
                    event.momentumPhase == .began)) {
            scrollTarget = resolveScrollTarget(for: event)
        }

        let target = scrollTarget
        if event.phase == .cancelled || event.momentumPhase == .ended || event.momentumPhase == .cancelled {
            scrollTarget = .undecided
        }

        guard target != .undecided else { return }
        if target == .outer {
            if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
                onOuterVerticalScroll?()
            }
            nextResponder?.scrollWheel(with: event)
        } else {
            revealVerticalScrollerForActiveScroll(shouldFlash: event.phase == .began || event.momentumPhase == .began)
            super.scrollWheel(with: event)
        }
    }

    private func resolveScrollTarget(for event: NSEvent) -> ScrollTarget {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.15 {
            return .outer
        }
        let clipHeight = contentView.bounds.height
        let docHeight = documentView?.bounds.height ?? 0
        let maxScrollY = max(0, docHeight - clipHeight)
        guard maxScrollY > 1 else { return .outer }

        let currentY = contentView.bounds.origin.y
        if currentY <= 0.5 && event.scrollingDeltaY > 0 { return .outer }
        if currentY >= maxScrollY - 0.5 && event.scrollingDeltaY < 0 { return .outer }
        return .inner
    }
}

final class StickyLayoutManagerDelegate: NSObject, NSLayoutManagerDelegate {
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard let storage = layoutManager.textStorage, storage.length > 0 else { return 0 }
        var mutableProps: UnsafeMutablePointer<NSLayoutManager.GlyphProperty>?
        for i in 0..<glyphRange.length {
            let charIndex = charIndexes[i]
            guard charIndex >= 0, charIndex < storage.length else { continue }
            if storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: charIndex, effectiveRange: nil) as? Bool == true {
                if mutableProps == nil {
                    mutableProps = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: glyphRange.length)
                    mutableProps?.initialize(from: props, count: glyphRange.length)
                }
                mutableProps?[i] = .null
            }
        }
        guard let mutableProps else { return 0 }
        defer {
            mutableProps.deinitialize(count: glyphRange.length)
            mutableProps.deallocate()
        }
        layoutManager.setGlyphs(glyphs, properties: mutableProps, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }
}

@MainActor final class StickyMarkdownTextView: NSTextView, NSTextStorageDelegate {
    nonisolated static let linkAttributeKey = NSAttributedString.Key("StickyMarkdownLinkURL")
    nonisolated static let hiddenSyntaxAttributeKey = NSAttributedString.Key("StickyMarkdownHiddenSyntax")
    nonisolated static let blockquoteAttributeKey = NSAttributedString.Key("StickyMarkdownBlockquote")
    nonisolated static let checkboxAttributeKey = NSAttributedString.Key("StickyMarkdownCheckbox")

    private(set) var palette = StickyColorPalette.palette(for: .yellow, dark: false)
    private(set) var baseFontSize: CGFloat = 13

    func updateStyle(palette newPalette: StickyColorPalette, fontSize newFontSize: CGFloat, force: Bool = false) {
        let changed = force || palette != newPalette || abs(baseFontSize - newFontSize) > 0.05
        palette = newPalette
        baseFontSize = newFontSize
        insertionPointColor = newPalette.ink
        if changed {
            forceFullRestyle = true
            applyMarkdownStyling()
        }
    }
    var isLockedOpen = false
    var onContentChanged: ((String) -> Void)?
    var onRequestEditFocus: (() -> Void)?
    var onCreateNew: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onAdjustFontSize: ((Double) -> Void)?
    var onResetFontSize: (() -> Void)?
    var onOpenSearch: (() -> Void)?
    var onCloseFloating: (() -> Void)?
    var onEditingChanged: ((Bool) -> Void)?

    private struct HiddenSpan: Hashable {
        let location: Int
        let length: Int

        init(_ range: NSRange) {
            location = range.location
            length = range.length
        }

        var nsRange: NSRange { NSRange(location: location, length: length) }
    }

    private struct CachedTypography {
        let fontSize: CGFloat
        let baseFont: NSFont
        let h1Font: NSFont
        let h2Font: NSFont
        let codeFont: NSFont
        let checkboxFont: NSFont
        let baseParagraph: NSParagraphStyle
        let quoteParagraph: NSParagraphStyle
        let listParagraph: NSParagraphStyle

        init(fontSize: CGFloat) {
            self.fontSize = fontSize
            self.baseFont = NSFont.systemFont(ofSize: fontSize, weight: .regular)
            self.h1Font = NSFont.systemFont(ofSize: fontSize * 1.28, weight: .bold)
            self.h2Font = NSFont.systemFont(ofSize: fontSize * 1.14, weight: .bold)
            self.codeFont = NSFont.monospacedSystemFont(ofSize: max(10, fontSize - 1), weight: .regular)
            self.checkboxFont = NSFont.monospacedSystemFont(ofSize: max(10, fontSize - 0.5), weight: .semibold)

            let base = NSMutableParagraphStyle()
            base.lineSpacing = 2.5
            base.paragraphSpacing = 3
            self.baseParagraph = base

            let quote = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            quote.firstLineHeadIndent = 14
            quote.headIndent = 14
            self.quoteParagraph = quote

            let list = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            list.headIndent = 14
            self.listParagraph = list
        }
    }

    private var isApplyingStyling = false
    private var forceFullRestyle = true
    private var activeLineRange: NSRange?
    private var lastStyledText = ""
    private var previousHiddenSpans: Set<HiddenSpan> = []
    private var cachedRuns: [StickyMarkdownRun] = []
    private var hasInteractiveSpans = false
    private var pendingEditRange: NSRange?
    private var pendingEditDelta = 0
    private var cachedTypography: CachedTypography?
    private var pointerTrackingArea: NSTrackingArea?
    private var cursorTrackingArea: NSTrackingArea?
    private var pointerInside = false
    private let noteUndoManager = UndoManager()

    override var undoManager: UndoManager? {
        allowsUndo ? noteUndoManager : nil
    }

    private func typography() -> CachedTypography {
        if let cachedTypography, abs(cachedTypography.fontSize - baseFontSize) <= 0.05 {
            return cachedTypography
        }
        let created = CachedTypography(fontSize: baseFontSize)
        cachedTypography = created
        return created
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        let cursorArea = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea)
        addTrackingArea(cursorArea)
        pointerTrackingArea = pointerArea
        cursorTrackingArea = cursorArea
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard visibleRect.width > 0, visibleRect.height > 0 else { return }
        addCursorRect(visibleRect, cursor: .iBeam)
    }

    func desiredCursor(at localPoint: NSPoint, modifierFlags: NSEvent.ModifierFlags) -> NSCursor {
        guard visibleRect.contains(localPoint) else { return .arrow }
        guard hasInteractiveSpans, let layoutManager, let textContainer else { return .iBeam }
        let containerPoint = NSPoint(x: localPoint.x - textContainerOrigin.x, y: localPoint.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let index = layoutManager.characterIndex(for: containerPoint, in: textContainer, fractionOfDistanceBetweenInsertionPoints: &fraction)
        let len = (string as NSString).length
        guard index < len else { return .iBeam }
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
        guard glyphRect.insetBy(dx: -4, dy: -3).contains(containerPoint) else { return .iBeam }
        if let storage = textStorage,
           storage.attribute(Self.checkboxAttributeKey, at: index, effectiveRange: nil) as? Bool == true {
            return .pointingHand
        }
        if let storage = textStorage,
           storage.attribute(Self.linkAttributeKey, at: index, effectiveRange: nil) is URL,
           (!isLockedOpen || modifierFlags.contains(.command)) {
            return .pointingHand
        }
        return .iBeam
    }

    private var shouldIgnoreHoverCursor: Bool {
        NSEvent.pressedMouseButtons != 0 && window?.firstResponder !== self
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !shouldIgnoreHoverCursor else { return }
        let local = convert(event.locationInWindow, from: nil)
        pointerInside = visibleRect.contains(local)
        desiredCursor(at: local, modifierFlags: event.modifierFlags).set()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !shouldIgnoreHoverCursor else { return }
        let local = convert(event.locationInWindow, from: nil)
        pointerInside = visibleRect.contains(local)
        if pointerInside {
            desiredCursor(at: local, modifierFlags: event.modifierFlags).set()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !shouldIgnoreHoverCursor else { return }
        let local = convert(event.locationInWindow, from: nil)
        pointerInside = visibleRect.contains(local)
        if pointerInside {
            desiredCursor(at: local, modifierFlags: event.modifierFlags).set()
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard pointerInside, let window else { return }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let local = convert(windowPoint, from: nil)
        pointerInside = visibleRect.contains(local)
        desiredCursor(at: local, modifierFlags: event.modifierFlags).set()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerInside = false
        guard !shouldIgnoreHoverCursor else { return }
        NSCursor.arrow.set()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && pointerInside {
            pointerInside = false
            NSCursor.arrow.set()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onEditingChanged?(true)
        }
        if ok && !hasMarkedText() {
            if activeLineRange != currentActiveLineRange() {
                applyMarkdownStyling()
            }
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            onEditingChanged?(false)
        }
        if ok && !hasMarkedText() && activeLineRange != nil {
            applyMarkdownStyling(forceInactive: true)
        }
        return ok
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelectingFlag)
        guard !stillSelectingFlag, !isApplyingStyling, !hasMarkedText() else { return }
        if activeLineRange != currentActiveLineRange() {
            applyMarkdownStyling()
        }
    }

    private func currentActiveLineRange() -> NSRange? {
        guard let window, window.firstResponder === self else { return nil }
        let source = string as NSString
        let sel = selectedRange()
        let clampedLoc = min(max(0, sel.location), source.length)
        let clampedLen = min(max(0, sel.length), source.length - clampedLoc)
        return source.lineRange(for: NSRange(location: clampedLoc, length: clampedLen))
    }

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    override func didChangeText() {
        ensureTextStorageDelegate()
        super.didChangeText()
        if !hasMarkedText() {
            applyMarkdownStyling()
        } else {
            forceFullRestyle = true
        }
        onContentChanged?(string)
    }

    override func unmarkText() {
        super.unmarkText()
        forceFullRestyle = true
        applyMarkdownStyling()
    }

    func updateExternalText(_ text: String) {
        ensureTextStorageDelegate()
        guard string != text, !hasMarkedText() else { return }
        let selected = selectedRange()
        breakUndoCoalescing()
        string = text
        noteUndoManager.removeAllActions()
        let maxLen = (text as NSString).length
        let clampedLoc = min(selected.location, maxLen)
        let clampedLen = min(selected.length, maxLen - clampedLoc)
        setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        forceFullRestyle = true
        applyMarkdownStyling()
    }

    private func ensureTextStorageDelegate() {
        if let storage = textStorage, storage.delegate !== self {
            storage.delegate = self
            forceFullRestyle = true
        }
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            guard !isApplyingStyling else { return }
            if pendingEditRange != nil || hasMarkedText() {
                forceFullRestyle = true
                pendingEditRange = nil
                pendingEditDelta = 0
            } else {
                pendingEditRange = editedRange
                pendingEditDelta = delta
            }
        }
    }

    private static func isInteractive(_ kind: StickyMarkdownRun.Kind) -> Bool {
        switch kind {
        case .checkbox, .link: return true
        default: return false
        }
    }

    private static func applyRunStyling(_ runs: [StickyMarkdownRun], to storage: NSTextStorage, totalLength: Int,
                                        typo: CachedTypography, palette: StickyColorPalette,
                                        activeLineRange: NSRange?, outHiddenSpans: inout Set<HiddenSpan>) {
        let baseFont = typo.baseFont
        for run in runs where run.range.location + run.range.length <= totalLength {
            switch run.kind {
            case .heading(let level):
                let headingFont = level == 1 ? typo.h1Font : typo.h2Font
                storage.addAttribute(.font, value: headingFont, range: run.range)
            case .blockquote:
                storage.addAttributes([
                    .paragraphStyle: typo.quoteParagraph,
                    .foregroundColor: palette.ink.withAlphaComponent(0.78),
                    Self.blockquoteAttributeKey: true,
                ], range: run.range)
            case .listItem:
                storage.addAttribute(.paragraphStyle, value: typo.listParagraph, range: run.range)
            case .checkbox(let checked, let boxRange):
                if boxRange.location + boxRange.length <= totalLength {
                    storage.addAttributes([
                        .font: typo.checkboxFont,
                        .foregroundColor: checked ? palette.checkboxAccent : palette.ink.withAlphaComponent(0.75),
                        Self.checkboxAttributeKey: true,
                    ], range: boxRange)
                }
            default:
                break
            }
        }

        for run in runs where run.range.location + run.range.length <= totalLength {
            switch run.kind {
            case .bold:
                storage.enumerateAttribute(.font, in: run.range) { value, subrange, _ in
                    let current = (value as? NSFont) ?? baseFont
                    let bolded = NSFontManager.shared.convert(current, toHaveTrait: .boldFontMask)
                    storage.addAttribute(.font, value: bolded, range: subrange)
                }
            case .italic:
                storage.enumerateAttribute(.font, in: run.range) { value, subrange, _ in
                    let current = (value as? NSFont) ?? baseFont
                    let italicized = NSFontManager.shared.convert(current, toHaveTrait: .italicFontMask)
                    storage.addAttribute(.font, value: italicized, range: subrange)
                }
            case .strikethrough:
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: palette.ink.withAlphaComponent(0.60),
                ], range: run.range)
            case .inlineCode:
                storage.addAttributes([
                    .font: typo.codeFont,
                    .backgroundColor: palette.codeBackground,
                ], range: run.range)
            case .link(let url):
                storage.addAttributes([
                    .foregroundColor: palette.link,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    Self.linkAttributeKey: url,
                ], range: run.range)
            default:
                break
            }
        }

        for run in runs where run.range.location + run.range.length <= totalLength {
            switch run.kind {
            case .listMarker:
                storage.addAttribute(.foregroundColor, value: palette.syntaxMarker, range: run.range)
            case .syntaxMarker:
                let reveal = activeLineRange.map { NSIntersectionRange($0, run.range).length > 0 } ?? false
                if reveal {
                    storage.addAttribute(.foregroundColor, value: palette.syntaxMarker, range: run.range)
                } else {
                    outHiddenSpans.insert(HiddenSpan(run.range))
                    storage.addAttributes([
                        .foregroundColor: NSColor.clear,
                        Self.hiddenSyntaxAttributeKey: true,
                    ], range: run.range)
                }
            default:
                break
            }
        }
    }

    func applyMarkdownStyling(forceInactive: Bool = false) {
        ensureTextStorageDelegate()
        guard !isApplyingStyling, !hasMarkedText(), let storage = textStorage else { return }
        isApplyingStyling = true
        defer { isApplyingStyling = false }

        let totalRange = NSRange(location: 0, length: storage.length)
        let typo = typography()
        let baseFont = typo.baseFont
        let baseParagraph = typo.baseParagraph

        typingAttributes = [
            .font: baseFont,
            .foregroundColor: palette.ink,
            .paragraphStyle: baseParagraph,
        ]

        let textChanged = lastStyledText != string
        lastStyledText = string
        let editRange = pendingEditRange
        let editDelta = pendingEditDelta
        pendingEditRange = nil
        pendingEditDelta = 0

        guard totalRange.length > 0 else {
            cachedRuns = []
            hasInteractiveSpans = false
            previousHiddenSpans = []
            forceFullRestyle = false
            activeLineRange = nil
            return
        }

        let selected = selectedRange()
        let previousActiveLine = activeLineRange
        let nextActiveLine = forceInactive ? nil : currentActiveLineRange()
        activeLineRange = nextActiveLine

        if !textChanged && editRange == nil && !forceFullRestyle {
            guard previousActiveLine != nextActiveLine else { return }
            let changedSpans: Set<HiddenSpan> = {
                var newHidden = previousHiddenSpans
                storage.beginEditing()
                for run in cachedRuns where run.kind == .syntaxMarker && run.range.location + run.range.length <= totalRange.length {
                    let nearOld = previousActiveLine.map { NSIntersectionRange($0, run.range).length > 0 } ?? false
                    let nearNew = nextActiveLine.map { NSIntersectionRange($0, run.range).length > 0 } ?? false
                    guard nearOld || nearNew else { continue }
                    let span = HiddenSpan(run.range)
                    let reveal = nearNew
                    if reveal {
                        newHidden.remove(span)
                        storage.removeAttribute(Self.hiddenSyntaxAttributeKey, range: run.range)
                        storage.addAttribute(.foregroundColor, value: palette.syntaxMarker, range: run.range)
                    } else {
                        newHidden.insert(span)
                        storage.addAttributes([
                            .foregroundColor: NSColor.clear,
                            Self.hiddenSyntaxAttributeKey: true,
                        ], range: run.range)
                    }
                }
                storage.endEditing()
                let diff = previousHiddenSpans.symmetricDifference(newHidden)
                previousHiddenSpans = newHidden
                return diff
            }()
            if !changedSpans.isEmpty {
                for span in changedSpans {
                    let intersected = NSIntersectionRange(span.nsRange, totalRange)
                    guard intersected.length > 0 else { continue }
                    layoutManager?.invalidateGlyphs(forCharacterRange: intersected, changeInLength: 0, actualCharacterRange: nil)
                    layoutManager?.invalidateLayout(forCharacterRange: intersected, actualCharacterRange: nil)
                }
                needsDisplay = true
            }
            if selectedRange() != selected { setSelectedRange(selected) }
            return
        }

        if (textChanged || editRange != nil) && !forceFullRestyle, let edited = editRange {
            let nsString = string as NSString
            let probeStart = min(max(0, edited.location), nsString.length)
            let probeLen = min(edited.length + 1, max(0, nsString.length - probeStart))
            let dirtyRange = nsString.lineRange(for: NSRange(location: probeStart, length: probeLen))
            let dirtyEndPost = NSMaxRange(dirtyRange)
            let oldDirtyEnd = max(edited.location, dirtyEndPost - editDelta)
            let shiftedOldActive = previousActiveLine.map { oldActive -> NSRange in
                if oldActive.location >= oldDirtyEnd {
                    return NSRange(location: max(0, oldActive.location + editDelta), length: oldActive.length)
                }
                return oldActive
            }

            var updatedRuns: [StickyMarkdownRun] = []
            updatedRuns.reserveCapacity(cachedRuns.count + 8)
            var updatedHidden: Set<HiddenSpan> = []
            for run in cachedRuns {
                let rEnd = NSMaxRange(run.range)
                if rEnd <= dirtyRange.location {
                    updatedRuns.append(run)
                } else if run.range.location >= oldDirtyEnd {
                    let shifted = NSRange(location: max(0, run.range.location + editDelta), length: run.range.length)
                    updatedRuns.append(StickyMarkdownRun(range: shifted, kind: run.kind))
                }
            }
            var oldHiddenInDirty: Set<HiddenSpan> = []
            for span in previousHiddenSpans {
                let sEnd = span.location + span.length
                if sEnd <= dirtyRange.location {
                    updatedHidden.insert(span)
                } else if span.location >= oldDirtyEnd {
                    updatedHidden.insert(HiddenSpan(NSRange(location: max(0, span.location + editDelta), length: span.length)))
                } else {
                    let clampedLoc = min(span.location, totalRange.length)
                    let clampedLen = min(span.length, totalRange.length - clampedLoc)
                    if clampedLen > 0 { oldHiddenInDirty.insert(HiddenSpan(NSRange(location: clampedLoc, length: clampedLen))) }
                }
            }

            let localRuns = StickyMarkdown.parse(string, in: dirtyRange)
            var localHidden: Set<HiddenSpan> = []
            storage.beginEditing()
            if dirtyRange.length > 0 {
                storage.setAttributes([
                    .font: baseFont,
                    .foregroundColor: palette.ink,
                    .paragraphStyle: baseParagraph,
                ], range: dirtyRange)
                Self.applyRunStyling(localRuns, to: storage, totalLength: totalRange.length,
                                     typo: typo, palette: palette, activeLineRange: nextActiveLine,
                                     outHiddenSpans: &localHidden)
                // During insertion TextKit can lay out the reset fonts before lazy fallback runs.
                storage.fixFontAttribute(in: dirtyRange)
            }
            var activeToggleDiff: Set<HiddenSpan> = []
            for run in updatedRuns where run.kind == .syntaxMarker && run.range.location + run.range.length <= totalRange.length {
                let nearOld = shiftedOldActive.map { NSIntersectionRange($0, run.range).length > 0 } ?? false
                let nearNew = nextActiveLine.map { NSIntersectionRange($0, run.range).length > 0 } ?? false
                guard nearOld || nearNew else { continue }
                let span = HiddenSpan(run.range)
                if nearNew {
                    if updatedHidden.remove(span) != nil { activeToggleDiff.insert(span) }
                    storage.removeAttribute(Self.hiddenSyntaxAttributeKey, range: run.range)
                    storage.addAttribute(.foregroundColor, value: palette.syntaxMarker, range: run.range)
                } else {
                    if updatedHidden.insert(span).inserted { activeToggleDiff.insert(span) }
                    storage.addAttributes([
                        .foregroundColor: NSColor.clear,
                        Self.hiddenSyntaxAttributeKey: true,
                    ], range: run.range)
                }
            }
            storage.endEditing()

            updatedRuns.append(contentsOf: localRuns)
            updatedRuns.sort {
                $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length < $1.range.length
            }
            cachedRuns = updatedRuns
            hasInteractiveSpans = updatedRuns.contains { Self.isInteractive($0.kind) }
            let diffInDirty = oldHiddenInDirty.symmetricDifference(localHidden)
            let changedSpans = diffInDirty.union(activeToggleDiff)
            previousHiddenSpans = updatedHidden.union(localHidden)
            if !changedSpans.isEmpty {
                for span in changedSpans {
                    let intersected = NSIntersectionRange(span.nsRange, totalRange)
                    guard intersected.length > 0 else { continue }
                    layoutManager?.invalidateGlyphs(forCharacterRange: intersected, changeInLength: 0, actualCharacterRange: nil)
                    layoutManager?.invalidateLayout(forCharacterRange: intersected, actualCharacterRange: nil)
                }
                needsDisplay = true
            }
            if selectedRange() != selected { setSelectedRange(selected) }
            return
        }

        forceFullRestyle = false
        storage.beginEditing()
        storage.setAttributes([
            .font: baseFont,
            .foregroundColor: palette.ink,
            .paragraphStyle: baseParagraph,
        ], range: totalRange)

        let runs = StickyMarkdown.parse(string)
        cachedRuns = runs
        hasInteractiveSpans = runs.contains { Self.isInteractive($0.kind) }
        var newHiddenSpans: Set<HiddenSpan> = []
        Self.applyRunStyling(runs, to: storage, totalLength: totalRange.length,
                             typo: typo, palette: palette, activeLineRange: nextActiveLine,
                             outHiddenSpans: &newHiddenSpans)
        // Committing marked text takes the full restyle path.
        storage.fixFontAttribute(in: totalRange)
        storage.endEditing()
        if textChanged || newHiddenSpans != previousHiddenSpans {
            let changedSpans = textChanged
                ? previousHiddenSpans.union(newHiddenSpans)
                : previousHiddenSpans.symmetricDifference(newHiddenSpans)
            previousHiddenSpans = newHiddenSpans
            for span in changedSpans {
                let intersected = NSIntersectionRange(span.nsRange, totalRange)
                guard intersected.length > 0 else { continue }
                layoutManager?.invalidateGlyphs(forCharacterRange: intersected, changeInLength: 0, actualCharacterRange: nil)
                layoutManager?.invalidateLayout(forCharacterRange: intersected, actualCharacterRange: nil)
            }
            needsDisplay = true
        }
        if selectedRange() != selected {
            setSelectedRange(selected)
        }
    }

    func blockquoteBarRects(in rect: NSRect) -> [NSRect] {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return [] }
        let totalGlyphs = layoutManager.numberOfGlyphs
        guard totalGlyphs > 0 else { return [] }

        let origin = textContainerOrigin
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        guard visibleGlyphRange.length > 0 else { return [] }

        let source = storage.string as NSString
        func isBlockquoteLine(atGlyph glyphIndex: Int) -> Bool {
            guard glyphIndex >= 0, glyphIndex < totalGlyphs else { return false }
            let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
            guard charIndex < storage.length else { return false }
            let lineStart = source.lineRange(for: NSRange(location: charIndex, length: 0)).location
            guard lineStart < storage.length else { return false }
            return storage.attribute(Self.blockquoteAttributeKey, at: lineStart, effectiveRange: nil) as? Bool == true
        }

        var startRange = NSRange()
        _ = layoutManager.lineFragmentRect(forGlyphAt: visibleGlyphRange.location, effectiveRange: &startRange)
        var startGlyph = startRange.location
        while startGlyph > 0 && isBlockquoteLine(atGlyph: startGlyph) {
            var prevRange = NSRange()
            _ = layoutManager.lineFragmentRect(forGlyphAt: startGlyph - 1, effectiveRange: &prevRange)
            guard prevRange.location < startGlyph, isBlockquoteLine(atGlyph: prevRange.location) else { break }
            startGlyph = prevRange.location
        }

        let endVisibleGlyph = NSMaxRange(visibleGlyphRange)
        var bars: [NSRect] = []
        var blockMinY: CGFloat?
        var blockMaxY: CGFloat?

        func flushBlock() {
            guard let minY = blockMinY, let maxY = blockMaxY else { return }
            bars.append(NSRect(x: origin.x + 5, y: origin.y + minY + 2, width: 2.5, height: max(4, (maxY - minY) - 4)))
            blockMinY = nil
            blockMaxY = nil
        }

        var glyphIndex = startGlyph
        while glyphIndex < totalGlyphs {
            if glyphIndex >= endVisibleGlyph && blockMinY == nil { break }
            var lineGlyphRange = NSRange()
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphRange)
            let checkGlyph = lineGlyphRange.length > 0 ? lineGlyphRange.location : glyphIndex
            if isBlockquoteLine(atGlyph: checkGlyph) {
                blockMinY = min(blockMinY ?? lineRect.minY, lineRect.minY)
                blockMaxY = max(blockMaxY ?? lineRect.maxY, lineRect.maxY)
            } else {
                flushBlock()
            }
            glyphIndex = max(NSMaxRange(lineGlyphRange), glyphIndex + 1)
        }
        flushBlock()
        return bars
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let bars = blockquoteBarRects(in: rect)
        guard !bars.isEmpty else { return }
        palette.ink.withAlphaComponent(0.28).setFill()
        for barRect in bars {
            NSBezierPath(roundedRect: barRect, xRadius: 1.25, yRadius: 1.25).fill()
        }
    }

    private func applyTextEdit(_ edit: StickyTextEdit) {
        guard shouldChangeText(in: edit.replacementRange, replacementString: edit.replacementText) else { return }
        textStorage?.replaceCharacters(in: edit.replacementRange, with: edit.replacementText)
        didChangeText()
        setSelectedRange(edit.selectedRange)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if mods == [.command] {
            switch key {
            case "b":
                applyTextEdit(StickyMarkdown.toggleInlineMarker("**", in: string, selection: selectedRange()))
                return true
            case "i":
                applyTextEdit(StickyMarkdown.toggleInlineMarker("*", in: string, selection: selectedRange()))
                return true
            case "e":
                applyTextEdit(StickyMarkdown.toggleInlineMarker("`", in: string, selection: selectedRange()))
                return true
            case "n":
                onCreateNew?()
                return true
            case "f":
                if let onOpenSearch {
                    onOpenSearch()
                    return true
                }
            case "w":
                if let onCloseFloating {
                    onCloseFloating()
                    return true
                }
            case "=", "+":
                onAdjustFontSize?(1)
                return true
            case "-":
                onAdjustFontSize?(-1)
                return true
            case "0":
                onResetFontSize?()
                return true
            default:
                break
            }
        } else if mods == [.command, .shift], key == "+" || key == "=" {
            onAdjustFontSize?(1)
            return true
        } else if mods == [.command, .shift], key == "x" {
            applyTextEdit(StickyMarkdown.toggleInlineMarker("~~", in: string, selection: selectedRange()))
            return true
        }

        if super.performKeyEquivalent(with: event) { return true }

        // Ensure standard edit shortcuts keep working inside an accessory NSPanel.
        if mods == [.command] {
            switch key {
            case "z":
                undoManager?.undo()
                return true
            case "x":
                cut(nil)
                return true
            case "c":
                copy(nil)
                return true
            case "v":
                paste(nil)
                return true
            case "a":
                selectAll(nil)
                return true
            default:
                break
            }
        } else if mods == [.command, .shift], key == "z" {
            undoManager?.redo()
            return true
        }
        return false
    }

    override func doCommand(by selector: Selector) {
        if selector == #selector(NSResponder.insertNewline(_:)), !hasMarkedText(),
           let edit = StickyMarkdown.handleNewline(in: string, selection: selectedRange()) {
            applyTextEdit(edit)
            return
        }
        if selector == #selector(NSResponder.cancelOperation(_:)), !hasMarkedText() {
            onDismiss?()
            return
        }
        super.doCommand(by: selector)
    }

    override func mouseDown(with event: NSEvent) {
        let wasLocked = isLockedOpen
        onRequestEditFocus?()

        let point = convert(event.locationInWindow, from: nil)
        if let layoutManager, let textContainer {
            let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            var fraction: CGFloat = 0
            let index = layoutManager.characterIndex(for: containerPoint, in: textContainer, fractionOfDistanceBetweenInsertionPoints: &fraction)
            let len = (string as NSString).length
            if index < len {
                let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
                let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
                if glyphRect.insetBy(dx: -4, dy: -3).contains(containerPoint) {
                    if let checkboxEdit = StickyMarkdown.toggleCheckbox(atUTF16Index: index, in: string) {
                        applyTextEdit(checkboxEdit)
                        return
                    }
                    if let storage = textStorage,
                       let url = storage.attribute(Self.linkAttributeKey, at: index, effectiveRange: nil) as? URL,
                       (!wasLocked || event.modifierFlags.contains(.command)) {
                        NSWorkspace.shared.open(url)
                        return
                    }
                }
            }
        }

        super.mouseDown(with: event)
        desiredCursor(at: convert(event.locationInWindow, from: nil), modifierFlags: event.modifierFlags).set()
    }
}

@MainActor struct StickyEditorRepresentable: NSViewRepresentable {
    let noteID: UUID
    let content: String
    let color: StickyColor
    let dark: Bool
    let fontSize: CGFloat
    let isLockedOpen: Bool
    let focusToken: UUID?
    let onContentChanged: (String) -> Void
    let onRequestEditFocus: () -> Void
    let onCreateNew: () -> Void
    let onDismiss: () -> Void
    let onAdjustFontSize: (Double) -> Void
    let onResetFontSize: () -> Void
    var onOpenSearch: (() -> Void)? = nil
    var onCloseFloating: (() -> Void)? = nil
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onOuterVerticalScroll: (() -> Void)? = nil
    let onFocusConsumed: (UUID) -> Void

    final class Coordinator: NSObject {
        var noteID: UUID
        var lastFocusToken: UUID?
        let layoutDelegate = StickyLayoutManagerDelegate()

        init(noteID: UUID) {
            self.noteID = noteID
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(noteID: noteID)
    }

    func makeNSView(context: Context) -> StickyEditorScrollView {
        let scrollView = StickyEditorScrollView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.onOuterVerticalScroll = onOuterVerticalScroll
        scrollView.resetVerticalScroller()

        let textView = StickyMarkdownTextView()
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.setAccessibilityIdentifier("sticky-editor-\(noteID.uuidString)")
        textView.layoutManager?.delegate = context.coordinator.layoutDelegate

        scrollView.documentView = textView
        configure(textView, context: context, isInitial: true)
        return scrollView
    }

    func updateNSView(_ scrollView: StickyEditorScrollView, context: Context) {
        scrollView.onOuterVerticalScroll = onOuterVerticalScroll
        guard let textView = scrollView.documentView as? StickyMarkdownTextView else { return }
        configure(textView, context: context, isInitial: false)
    }

    private func configure(_ textView: StickyMarkdownTextView, context: Context, isInitial: Bool) {
        let palette = StickyColorPalette.palette(for: color, dark: dark)
        textView.isLockedOpen = isLockedOpen
        textView.onContentChanged = onContentChanged
        textView.onRequestEditFocus = onRequestEditFocus
        textView.onCreateNew = onCreateNew
        textView.onDismiss = onDismiss
        textView.onAdjustFontSize = onAdjustFontSize
        textView.onResetFontSize = onResetFontSize
        textView.onOpenSearch = onOpenSearch
        textView.onCloseFloating = onCloseFloating
        textView.onEditingChanged = onEditingChanged

        let textReplaced: Bool
        if isInitial || context.coordinator.noteID != noteID {
            context.coordinator.noteID = noteID
            textView.string = content
            textView.undoManager?.removeAllActions()
            textReplaced = true
        } else if textView.string != content && !textView.hasMarkedText() {
            textView.updateExternalText(content)
            textReplaced = true
        } else {
            textReplaced = false
        }

        textView.updateStyle(palette: palette, fontSize: fontSize, force: textReplaced)

        if let focusToken, context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                guard let window = textView.window else { return }
                if !window.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
                window.makeFirstResponder(textView)
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
                onFocusConsumed(focusToken)
            }
        }
    }
}
