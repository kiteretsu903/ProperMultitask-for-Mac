import Foundation

public struct StickyMarkdownRun: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(level: Int)
        case bold
        case italic
        case strikethrough
        case inlineCode
        case blockquote
        case listItem
        case checkbox(checked: Bool, boxRange: NSRange)
        case link(url: URL)
        case listMarker
        case syntaxMarker
    }

    public let range: NSRange
    public let kind: Kind

    public init(range: NSRange, kind: Kind) {
        self.range = range
        self.kind = kind
    }
}

public struct StickyTextEdit: Equatable, Sendable {
    public let replacementRange: NSRange
    public let replacementText: String
    public let selectedRange: NSRange

    public init(replacementRange: NSRange, replacementText: String, selectedRange: NSRange) {
        self.replacementRange = replacementRange
        self.replacementText = replacementText
        self.selectedRange = selectedRange
    }
}

public enum StickyMarkdown {
    private static let linkPattern = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^\s)]+)\)"#)
    private static let bareURLPattern = try! NSRegularExpression(pattern: #"https?://[^\s<>()\[\]]+"#)
    private static let inlineCodePattern = try! NSRegularExpression(pattern: #"`([^`\n]+)`"#)
    private static let boldPattern = try! NSRegularExpression(pattern: #"(?<!\*)\*\*(?!\*)([^\n]+?)(?<!\*)\*\*(?!\*)"#)
    private static let strikePattern = try! NSRegularExpression(pattern: #"~~([^~\n]+?)~~"#)
    private static let italicPattern = try! NSRegularExpression(pattern: #"(?<!\*)\*(?!\*)([^\*\n]+?)(?<!\*)\*(?!\*)"#)
    private static let underscoreItalicPattern = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])_([^_\n]+?)_(?![A-Za-z0-9_])"#)
    private static let openUnderscorePattern = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])_(?![\s_])"#)
    private static let orderedListPattern = try! NSRegularExpression(pattern: #"^(\d+)\.\s+(.*)$"#)

    public static func checkboxChecked(in source: NSString, lineStart: Int, contentEnd: Int) -> Bool? {
        guard contentEnd - lineStart >= 6,
              source.character(at: lineStart) == 0x2D,
              source.character(at: lineStart + 1) == 0x20,
              source.character(at: lineStart + 2) == 0x5B,
              source.character(at: lineStart + 4) == 0x5D,
              source.character(at: lineStart + 5) == 0x20
        else { return nil }
        switch source.character(at: lineStart + 3) {
        case 0x20:
            return false
        case 0x78, 0x58:
            return true
        default:
            return nil
        }
    }

    public static func parse(_ text: String) -> [StickyMarkdownRun] {
        let source = text as NSString
        return parse(text, in: NSRange(location: 0, length: source.length))
    }

    public static func parse(_ text: String, in targetRange: NSRange) -> [StickyMarkdownRun] {
        let source = text as NSString
        let totalLength = source.length
        guard totalLength > 0 else { return [] }
        let clampedLocation = min(max(0, targetRange.location), totalLength)
        let clampedLength = min(max(0, targetRange.length), totalLength - clampedLocation)
        let expanded = source.lineRange(for: NSRange(location: clampedLocation, length: clampedLength))
        let scanEnd = min(totalLength, NSMaxRange(expanded))
        guard expanded.length > 0, expanded.location < scanEnd else { return [] }

        var runs: [StickyMarkdownRun] = []
        var offset = expanded.location

        while offset < scanEnd {
            var lineStart = 0
            var lineEnd = 0
            var contentEnd = 0
            source.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let lineRange = NSRange(location: lineStart, length: contentEnd - lineStart)
            let lineText = source.substring(with: lineRange)
            var inlineStartOffset = lineStart

            if lineText.hasPrefix("## ") {
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: 3), kind: .syntaxMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .heading(level: 2)))
                inlineStartOffset = lineStart + 3
            } else if lineText.hasPrefix("# ") {
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: 2), kind: .syntaxMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .heading(level: 1)))
                inlineStartOffset = lineStart + 2
            } else if lineText.hasPrefix("> ") {
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: 2), kind: .syntaxMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .blockquote))
                inlineStartOffset = lineStart + 2
            } else if lineText == ">" {
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: 1), kind: .syntaxMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .blockquote))
                inlineStartOffset = lineStart + 1
            } else if let checked = checkboxChecked(in: source, lineStart: lineStart, contentEnd: contentEnd) {
                let boxRange = NSRange(location: lineStart + 2, length: 3)
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: 2), kind: .syntaxMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .listItem))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .checkbox(checked: checked, boxRange: boxRange)))
                if checked && lineRange.length > 6 {
                    runs.append(StickyMarkdownRun(range: NSRange(location: lineStart + 6, length: lineRange.length - 6), kind: .strikethrough))
                }
                inlineStartOffset = lineStart + 6
            } else if lineText.hasPrefix("- ") || lineText.hasPrefix("* ") {
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: 2), kind: .listMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .listItem))
                inlineStartOffset = lineStart + 2
            } else if let m = orderedListPattern.firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length)) {
                let prefixLen = m.range(at: 1).length + 2
                runs.append(StickyMarkdownRun(range: NSRange(location: lineStart, length: prefixLen), kind: .listMarker))
                runs.append(StickyMarkdownRun(range: lineRange, kind: .listItem))
                inlineStartOffset = lineStart + prefixLen
            }

            let inlineRange = NSRange(location: inlineStartOffset, length: max(0, contentEnd - inlineStartOffset))
            if inlineRange.length > 0 {
                parseInline(source: source, range: inlineRange, into: &runs)
            }

            offset = max(lineEnd, offset + 1)
        }

        return runs
    }

    private static func parseInline(source: NSString, range: NSRange, into runs: inout [StickyMarkdownRun]) {
        var protected: [NSRange] = []

        func overlapsProtected(_ candidate: NSRange) -> Bool {
            protected.contains { NSIntersectionRange($0, candidate).length > 0 }
        }

        for match in inlineCodePattern.matches(in: source as String, range: range) {
            let full = match.range
            protected.append(full)
            runs.append(StickyMarkdownRun(range: NSRange(location: full.location, length: 1), kind: .syntaxMarker))
            runs.append(StickyMarkdownRun(range: match.range(at: 1), kind: .inlineCode))
            runs.append(StickyMarkdownRun(range: NSRange(location: NSMaxRange(full) - 1, length: 1), kind: .syntaxMarker))
        }

        for match in linkPattern.matches(in: source as String, range: range) {
            let full = match.range
            guard !overlapsProtected(full) else { continue }
            let labelRange = match.range(at: 1)
            let urlRange = match.range(at: 2)
            let urlString = source.substring(with: urlRange)
            guard let url = URL(string: urlString) else { continue }
            protected.append(full)
            runs.append(StickyMarkdownRun(range: NSRange(location: full.location, length: 1), kind: .syntaxMarker))
            runs.append(StickyMarkdownRun(range: labelRange, kind: .link(url: url)))
            let suffixStart = NSMaxRange(labelRange)
            runs.append(StickyMarkdownRun(range: NSRange(location: suffixStart, length: NSMaxRange(full) - suffixStart), kind: .syntaxMarker))
        }

        var bareURLRanges: [NSRange] = []
        for match in bareURLPattern.matches(in: source as String, range: range) {
            var full = match.range
            var raw = source.substring(with: full)
            while let last = raw.last, [".", ",", ";", ":", "!", "?"].contains(last) {
                raw.removeLast()
                full.length -= 1
            }
            let prefix = source.substring(with: NSRange(location: range.location, length: max(0, full.location - range.location)))
            for marker in ["**", "~~", "*"] where raw.hasSuffix(marker) {
                let openCount = prefix.components(separatedBy: marker).count - 1
                if openCount % 2 == 1 {
                    let markerLen = (marker as NSString).length
                    raw.removeLast(marker.count)
                    full.length -= markerLen
                }
            }
            if raw.hasSuffix("_") && hasUnclosedUnderscoreDelimiter(in: prefix) {
                raw.removeLast(1)
                full.length -= 1
            }
            guard full.length > 0, !overlapsProtected(full), let url = URL(string: raw) else { continue }
            bareURLRanges.append(full)
            runs.append(StickyMarkdownRun(range: full, kind: .link(url: url)))
        }

        func conflictsWithBareURL(full: NSRange, inner: NSRange) -> Bool {
            bareURLRanges.contains { urlRange in
                guard NSIntersectionRange(full, urlRange).length > 0 else { return false }
                let innerCoversURL = inner.location <= urlRange.location && NSMaxRange(inner) >= NSMaxRange(urlRange)
                return !innerCoversURL
            }
        }

        for match in boldPattern.matches(in: source as String, range: range) {
            let full = match.range
            let inner = match.range(at: 1)
            guard !overlapsProtected(full), !conflictsWithBareURL(full: full, inner: inner) else { continue }
            runs.append(StickyMarkdownRun(range: NSRange(location: full.location, length: 2), kind: .syntaxMarker))
            runs.append(StickyMarkdownRun(range: inner, kind: .bold))
            runs.append(StickyMarkdownRun(range: NSRange(location: NSMaxRange(full) - 2, length: 2), kind: .syntaxMarker))
        }

        for match in strikePattern.matches(in: source as String, range: range) {
            let full = match.range
            let inner = match.range(at: 1)
            guard !overlapsProtected(full), !conflictsWithBareURL(full: full, inner: inner) else { continue }
            runs.append(StickyMarkdownRun(range: NSRange(location: full.location, length: 2), kind: .syntaxMarker))
            runs.append(StickyMarkdownRun(range: inner, kind: .strikethrough))
            runs.append(StickyMarkdownRun(range: NSRange(location: NSMaxRange(full) - 2, length: 2), kind: .syntaxMarker))
        }

        for match in italicPattern.matches(in: source as String, range: range) {
            let full = match.range
            let inner = match.range(at: 1)
            guard !overlapsProtected(full), !conflictsWithBareURL(full: full, inner: inner) else { continue }
            runs.append(StickyMarkdownRun(range: NSRange(location: full.location, length: 1), kind: .syntaxMarker))
            runs.append(StickyMarkdownRun(range: inner, kind: .italic))
            runs.append(StickyMarkdownRun(range: NSRange(location: NSMaxRange(full) - 1, length: 1), kind: .syntaxMarker))
        }

        for match in underscoreItalicPattern.matches(in: source as String, range: range) {
            let full = match.range
            let inner = match.range(at: 1)
            guard !overlapsProtected(full), !conflictsWithBareURL(full: full, inner: inner) else { continue }
            runs.append(StickyMarkdownRun(range: NSRange(location: full.location, length: 1), kind: .syntaxMarker))
            runs.append(StickyMarkdownRun(range: inner, kind: .italic))
            runs.append(StickyMarkdownRun(range: NSRange(location: NSMaxRange(full) - 1, length: 1), kind: .syntaxMarker))
        }
    }

    private static func hasUnclosedUnderscoreDelimiter(in prefix: String) -> Bool {
        let nsPrefix = prefix as NSString
        let fullRange = NSRange(location: 0, length: nsPrefix.length)
        var depth = 0
        var lastEnd = 0
        for match in underscoreItalicPattern.matches(in: prefix, range: fullRange) {
            lastEnd = NSMaxRange(match.range)
        }
        let trailing = nsPrefix.substring(from: lastEnd) as NSString
        depth = openUnderscorePattern.numberOfMatches(in: trailing as String, range: NSRange(location: 0, length: trailing.length))
        return depth % 2 == 1
    }

    public static func toggleInlineMarker(_ marker: String, in text: String, selection: NSRange) -> StickyTextEdit {
        if marker == "*", let underscoreUnwrap = unwrapUnderscoreItalicIfRecognized(in: text, selection: selection) {
            return underscoreUnwrap
        }
        if let directUnwrap = unwrapIfPresent(marker, in: text, selection: selection) {
            return directUnwrap
        }
        let source = text as NSString
        let markerLen = (marker as NSString).length
        let clampedLocation = min(max(0, selection.location), source.length)
        let clampedLength = min(max(0, selection.length), source.length - clampedLocation)
        let sel = NSRange(location: clampedLocation, length: clampedLength)

        if sel.length == 0 {
            return StickyTextEdit(
                replacementRange: sel,
                replacementText: marker + marker,
                selectedRange: NSRange(location: sel.location + markerLen, length: 0)
            )
        }
        let selectedText = source.substring(with: sel)
        return StickyTextEdit(
            replacementRange: sel,
            replacementText: marker + selectedText + marker,
            selectedRange: NSRange(location: sel.location + markerLen, length: sel.length)
        )
    }

    private static func unwrapUnderscoreItalicIfRecognized(in text: String, selection: NSRange) -> StickyTextEdit? {
        let source = text as NSString
        let clampedLoc = min(max(0, selection.location), source.length)
        let clampedLen = min(max(0, selection.length), source.length - clampedLoc)
        let sel = NSRange(location: clampedLoc, length: clampedLen)

        let runs = parse(text)
        let matchesItalicSpan = runs.contains { run in
            guard case .italic = run.kind else { return false }
            let innerRange = run.range
            let outerRange = NSRange(location: max(0, innerRange.location - 1), length: innerRange.length + 2)
            guard outerRange.location + outerRange.length <= source.length else { return false }
            guard source.substring(with: NSRange(location: outerRange.location, length: 1)) == "_",
                  source.substring(with: NSRange(location: NSMaxRange(innerRange), length: 1)) == "_" else { return false }
            if sel.length == 0 {
                return sel.location == innerRange.location || sel.location == NSMaxRange(innerRange)
            }
            return NSEqualRanges(sel, innerRange) || NSEqualRanges(sel, outerRange)
        }
        guard matchesItalicSpan else { return nil }
        return unwrapIfPresent("_", in: text, selection: selection)
    }

    private static func unwrapIfPresent(_ marker: String, in text: String, selection: NSRange) -> StickyTextEdit? {
        let source = text as NSString
        let markerLen = (marker as NSString).length
        let clampedLocation = min(max(0, selection.location), source.length)
        let clampedLength = min(max(0, selection.length), source.length - clampedLocation)
        let sel = NSRange(location: clampedLocation, length: clampedLength)

        if sel.length == 0 {
            if sel.location >= markerLen && sel.location + markerLen <= source.length {
                let left = source.substring(with: NSRange(location: sel.location - markerLen, length: markerLen))
                let right = source.substring(with: NSRange(location: sel.location, length: markerLen))
                if left == marker && right == marker {
                    return StickyTextEdit(
                        replacementRange: NSRange(location: sel.location - markerLen, length: markerLen * 2),
                        replacementText: "",
                        selectedRange: NSRange(location: sel.location - markerLen, length: 0)
                    )
                }
            }
            return nil
        }

        let selectedText = source.substring(with: sel)
        if selectedText.hasPrefix(marker) && selectedText.hasSuffix(marker) && (selectedText as NSString).length >= markerLen * 2 {
            let innerRange = NSRange(location: markerLen, length: (selectedText as NSString).length - markerLen * 2)
            let unwrapped = (selectedText as NSString).substring(with: innerRange)
            return StickyTextEdit(
                replacementRange: sel,
                replacementText: unwrapped,
                selectedRange: NSRange(location: sel.location, length: (unwrapped as NSString).length)
            )
        }

        if sel.location >= markerLen && NSMaxRange(sel) + markerLen <= source.length {
            let before = source.substring(with: NSRange(location: sel.location - markerLen, length: markerLen))
            let after = source.substring(with: NSRange(location: NSMaxRange(sel), length: markerLen))
            if before == marker && after == marker {
                let outer = NSRange(location: sel.location - markerLen, length: sel.length + markerLen * 2)
                return StickyTextEdit(
                    replacementRange: outer,
                    replacementText: selectedText,
                    selectedRange: NSRange(location: outer.location, length: sel.length)
                )
            }
        }
        return nil
    }

    public static func toggleCheckbox(atUTF16Index index: Int, in text: String) -> StickyTextEdit? {
        for run in parse(text) {
            if case let .checkbox(checked, boxRange) = run.kind,
               index >= boxRange.location && index < NSMaxRange(boxRange) {
                let replacement = checked ? "[ ]" : "[x]"
                return StickyTextEdit(
                    replacementRange: boxRange,
                    replacementText: replacement,
                    selectedRange: NSRange(location: NSMaxRange(boxRange), length: 0)
                )
            }
        }
        return nil
    }

    public static func handleNewline(in text: String, selection: NSRange) -> StickyTextEdit? {
        guard selection.length == 0 else { return nil }
        let source = text as NSString
        let cursor = min(max(0, selection.location), source.length)
        var lineStart = 0
        var lineEnd = 0
        var contentEnd = 0
        source.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
        let lineRange = NSRange(location: lineStart, length: contentEnd - lineStart)
        let lineText = source.substring(with: lineRange)

        func continueOrClear(prefixLength: Int, nextPrefix: String) -> StickyTextEdit? {
            guard cursor >= lineStart + prefixLength else { return nil }
            let remainder = (lineText as NSString).substring(from: prefixLength)
            if remainder.trimmingCharacters(in: .whitespaces).isEmpty && cursor == contentEnd {
                return StickyTextEdit(
                    replacementRange: lineRange,
                    replacementText: "",
                    selectedRange: NSRange(location: lineStart, length: 0)
                )
            }
            let insertion = "\n" + nextPrefix
            return StickyTextEdit(
                replacementRange: NSRange(location: cursor, length: 0),
                replacementText: insertion,
                selectedRange: NSRange(location: cursor + (insertion as NSString).length, length: 0)
            )
        }

        if checkboxChecked(in: source, lineStart: lineStart, contentEnd: contentEnd) != nil {
            return continueOrClear(prefixLength: 6, nextPrefix: "- [ ] ")
        }
        if lineText.hasPrefix("- ") {
            return continueOrClear(prefixLength: 2, nextPrefix: "- ")
        }
        if lineText.hasPrefix("* ") {
            return continueOrClear(prefixLength: 2, nextPrefix: "* ")
        }
        if lineText.hasPrefix("> ") {
            return continueOrClear(prefixLength: 2, nextPrefix: "> ")
        }
        if let m = orderedListPattern.firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length)),
           let num = Int((lineText as NSString).substring(with: m.range(at: 1))) {
            let (nextNum, overflow) = num.addingReportingOverflow(1)
            guard !overflow else { return nil }
            let prefixLength = m.range(at: 1).length + 2
            return continueOrClear(prefixLength: prefixLength, nextPrefix: "\(nextNum). ")
        }
        return nil
    }
}
