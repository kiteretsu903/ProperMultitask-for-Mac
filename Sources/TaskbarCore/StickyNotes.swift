import Foundation
import CoreGraphics

public enum StickyColor: String, Codable, CaseIterable, Sendable {
    case yellow, cyan, pink, blue, green, purple

    public var displayName: String {
        switch self {
        case .yellow: return "Yellow"
        case .cyan: return "Cyan"
        case .pink: return "Pink"
        case .blue: return "Blue"
        case .green: return "Green"
        case .purple: return "Purple"
        }
    }
}

public enum StickyCardSize: String, Codable, CaseIterable, Sendable {
    case compact, standard, large

    public var title: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .large: return "Large"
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

public struct StickyNote: Identifiable, Equatable, Codable, Sendable {
    public static let fontSizeRange: ClosedRange<Double> = 10...24

    public let id: UUID
    public var content: String
    public var color: StickyColor
    public var fontSize: Double?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), content: String = "", color: StickyColor = .yellow,
                fontSize: Double? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.content = content
        self.color = color
        self.fontSize = fontSize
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

    public var derivedTitle: String {
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return "New Sticky"
        }
        var line = String(first).trimmingCharacters(in: .whitespaces)
        line = stripLeadingBlockPrefix(line)
        line = stripInlineMarkdown(line)
        line = line.trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? "New Sticky" : line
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
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^\s)]+)\)"#) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = linkRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
        if let underscoreRegex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])_([^_\n]+?)_(?![A-Za-z0-9_])"#) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = underscoreRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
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
            throw StickyNotesDataError.invalid("Unsupported stickies version \(version).")
        }
        var seen = Set<UUID>()
        for note in notes {
            guard seen.insert(note.id).inserted else {
                throw StickyNotesDataError.invalid("Stickies file contains duplicate note IDs.")
            }
            if let fs = note.fontSize, (!fs.isFinite || !StickyNote.fontSizeRange.contains(fs)) {
                throw StickyNotesDataError.invalid("Stickies file contains an invalid font size.")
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
        switch mode {
        case .replace:
            return ImportResult(
                document: StickyNotesDocument(version: Self.currentVersion, notes: incoming.notes),
                addedCount: incoming.notes.count,
                skippedDuplicates: 0
            )
        case .merge:
            var existingIDs = Set(notes.map(\.id))
            var merged = notes
            var added = 0
            var skipped = 0
            for note in incoming.notes {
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
