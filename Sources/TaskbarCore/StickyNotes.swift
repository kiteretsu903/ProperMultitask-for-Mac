import Foundation
import CoreGraphics

public enum StickyColor: String, Codable, CaseIterable, Sendable {
    case yellow, cyan, pink, blue, green, purple

    public var displayName: String {
        switch self {
        case .yellow: return L10n.tr("Yellow")
        case .cyan: return L10n.tr("Cyan")
        case .pink: return L10n.tr("Pink")
        case .blue: return L10n.tr("Blue")
        case .green: return L10n.tr("Green")
        case .purple: return L10n.tr("Purple")
        }
    }
}

public enum StickyCardSize: String, Codable, CaseIterable, Sendable {
    case compact, standard, large

    public var title: String {
        switch self {
        case .compact: return L10n.tr("Compact")
        case .standard: return L10n.tr("Standard")
        case .large: return L10n.tr("Large")
        }
    }

    public var cardWidth: CGFloat {
        switch self {
        case .compact: return 216
        case .standard: return 248
        case .large: return 286
        }
    }

    public var cardHeight: CGFloat {
        switch self {
        case .compact: return 256
        case .standard: return 304
        case .large: return 360
        }
    }

    public var fontSize: CGFloat {
        switch self {
        case .compact: return 12.0
        case .standard: return 13.0
        case .large: return 14.5
        }
    }
}

public struct StickyTodoProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int

    public init(completed: Int, total: Int) {
        self.completed = completed
        self.total = total
    }

    public var isComplete: Bool { total > 0 && completed == total }
    public var badgeText: String { "\(completed)/\(total)" }
}

public struct StickyWindowFrame: Equatable, Codable, Sendable {
    public static let minWidth: CGFloat = 220
    public static let minHeight: CGFloat = 180
    public static let maxWidth: CGFloat = 720
    public static let maxHeight: CGFloat = 760

    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    public var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
            && width >= Double(Self.minWidth) && width <= Double(Self.maxWidth)
            && height >= Double(Self.minHeight) && height <= Double(Self.maxHeight)
    }
}

public struct StickyNote: Identifiable, Equatable, Codable, Sendable {
    public static let fontSizeRange: ClosedRange<Double> = 10...24
    private static let linkTitleRegex = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^\s)]+)\)"#)
    private static let underscoreTitleRegex = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])_([^_\n]+?)_(?![A-Za-z0-9_])"#)

    public let id: UUID
    public var content: String
    public var color: StickyColor
    public var fontSize: Double?
    public var floatingFrame: StickyWindowFrame?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), content: String = "", color: StickyColor = .yellow,
                fontSize: Double? = nil, floatingFrame: StickyWindowFrame? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.content = content
        self.color = color
        self.fontSize = fontSize
        self.floatingFrame = floatingFrame
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func resolvedFontSize(defaultSize: CGFloat) -> CGFloat {
        guard let fontSize, fontSize.isFinite else { return defaultSize }
        return CGFloat(min(Self.fontSizeRange.upperBound, max(Self.fontSizeRange.lowerBound, fontSize)))
    }

    public var isEmpty: Bool {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var todoProgress: StickyTodoProgress? {
        let source = content as NSString
        let totalLength = source.length
        guard totalLength > 0 else { return nil }
        var completed = 0
        var total = 0
        var offset = 0
        while offset < totalLength {
            var lineStart = 0
            var lineEnd = 0
            var contentEnd = 0
            source.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            if let checked = StickyMarkdown.checkboxChecked(in: source, lineStart: lineStart, contentEnd: contentEnd) {
                total += 1
                if checked {
                    completed += 1
                }
            }
            offset = max(lineEnd, offset + 1)
        }
        return total > 0 ? StickyTodoProgress(completed: completed, total: total) : nil
    }

    public func matchesSearch(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return content.localizedCaseInsensitiveContains(trimmed)
            || derivedTitle.localizedCaseInsensitiveContains(trimmed)
    }

    public var derivedTitle: String {
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return L10n.tr("New Sticky")
        }
        var line = String(first).trimmingCharacters(in: .whitespaces)
        line = stripLeadingBlockPrefix(line)
        line = stripInlineMarkdown(line)
        line = line.trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? L10n.tr("New Sticky") : line
    }

    private func stripLeadingBlockPrefix(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("## ") { text.removeFirst(3) }
        else if text.hasPrefix("# ") { text.removeFirst(2) }
        else if text.hasPrefix("> ") { text.removeFirst(2) }
        else if text.hasPrefix("- [ ] ") || text.hasPrefix("- [x] ") || text.hasPrefix("- [X] ") { text.removeFirst(6) }
        else if text.hasPrefix("- ") || text.hasPrefix("* ") { text.removeFirst(2) }
        else if let range = text.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private func stripInlineMarkdown(_ raw: String) -> String {
        var text = raw
        let linkRange = NSRange(location: 0, length: (text as NSString).length)
        text = Self.linkTitleRegex.stringByReplacingMatches(in: text, range: linkRange, withTemplate: "$1")
        let underscoreRange = NSRange(location: 0, length: (text as NSString).length)
        text = Self.underscoreTitleRegex.stringByReplacingMatches(in: text, range: underscoreRange, withTemplate: "$1")
        for marker in ["**", "~~", "`", "*"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        return text
    }
}

public enum StickyNotesDataError: LocalizedError, Equatable, Sendable {
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

public struct StickyNotesDocument: Equatable, Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var notes: [StickyNote]

    public init(version: Int = Self.currentVersion, notes: [StickyNote] = []) {
        self.version = version
        self.notes = notes
    }

    public func validate() throws {
        guard version == Self.currentVersion else {
            throw StickyNotesDataError.invalid(L10n.fmt("Unsupported stickies version %lld.", version))
        }
        var seen = Set<UUID>()
        for note in notes {
            guard seen.insert(note.id).inserted else {
                throw StickyNotesDataError.invalid(L10n.tr("Stickies file contains duplicate note IDs."))
            }
            if let fs = note.fontSize, (!fs.isFinite || !StickyNote.fontSizeRange.contains(fs)) {
                throw StickyNotesDataError.invalid(L10n.tr("Stickies file contains an invalid font size."))
            }
            if let frame = note.floatingFrame, !frame.isValid {
                throw StickyNotesDataError.invalid(L10n.tr("Stickies file contains an invalid floating window frame."))
            }
        }
    }

    public enum ImportMode: Sendable {
        case merge, replace
    }

    public struct ImportResult: Equatable, Sendable {
        public let document: StickyNotesDocument
        public let addedCount: Int
        public let skippedDuplicates: Int
    }

    public func importing(_ incoming: StickyNotesDocument, mode: ImportMode) -> ImportResult {
        let normalizedIncoming = incoming.notes.map { note in
            var copy = note
            copy.floatingFrame = nil
            return copy
        }
        switch mode {
        case .replace:
            return ImportResult(
                document: StickyNotesDocument(version: Self.currentVersion, notes: normalizedIncoming),
                addedCount: normalizedIncoming.count,
                skippedDuplicates: 0
            )
        case .merge:
            var existingIDs = Set(notes.map(\.id))
            var merged = notes
            var added = 0
            var skipped = 0
            for note in normalizedIncoming {
                if existingIDs.insert(note.id).inserted {
                    merged.append(note)
                    added += 1
                } else {
                    skipped += 1
                }
            }
            return ImportResult(
                document: StickyNotesDocument(version: Self.currentVersion, notes: merged),
                addedCount: added,
                skippedDuplicates: skipped
            )
        }
    }

    public static func decode(_ data: Data) throws -> StickyNotesDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(StickyNotesDocument.self, from: data)
        try document.validate()
        return document
    }

    public func encode() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
