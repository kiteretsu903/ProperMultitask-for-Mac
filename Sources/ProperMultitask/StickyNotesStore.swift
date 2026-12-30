import Foundation
import TaskbarCore

struct StickyNotesSnapshot: Sendable, Equatable {
    let document: StickyNotesDocument
    let revision: UInt64
    let loadError: String?
}

/// Persist Stickies atomically while preserving unreadable files untouched on disk.
actor StickyNotesStore {
    private let url: URL
    private var document = StickyNotesDocument()
    private var revision: UInt64 = 0
    private var loaded = false
    private var loadError: String?

    init(url: URL) {
        self.url = url
    }

    private func readFile() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func writeFile(_ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func load(retry: Bool = false) -> StickyNotesSnapshot {
        if !loaded || (retry && loadError != nil) {
            do {
                let next = try readFile().map { try StickyNotesDocument.decode($0) } ?? StickyNotesDocument()
                document = next
                loadError = nil
            } catch {
                loadError = L10n.fmt("Could not read the stickies file. The original file was kept. %@", error.localizedDescription)
            }
            loaded = true
        }
        return snapshot
    }

    private var snapshot: StickyNotesSnapshot {
        StickyNotesSnapshot(document: document, revision: revision, loadError: loadError)
    }

    func save(_ next: StickyNotesDocument) throws -> StickyNotesSnapshot {
        _ = load()
        if let loadError {
            throw StickyNotesDataError.invalid(loadError)
        }
        try next.validate()
        if next != document {
            let data = try next.encode()
            try writeFile(data)
            document = next
            revision &+= 1
        }
        return snapshot
    }

    func replaceFromImport(_ next: StickyNotesDocument) throws -> StickyNotesSnapshot {
        _ = load()
        try next.validate()
        let data = try next.encode()
        try writeFile(data)
        document = next
        loadError = nil
        revision &+= 1
        return snapshot
    }
}
