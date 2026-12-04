import Foundation
import Darwin

/// Calls are serialized by the actor; a returned sequence has crossed the rename/sync boundary.
public actor ShelfSnapshotWriter {
    public enum Stage: Sendable { case backup, temporary, replacement, directorySync }
    public struct Loaded: Sendable { public let layout: ShelfArrangement; public let error: String? }
    private let url: URL
    private let fail: @Sendable (Stage) throws -> Void
    private var existingVerified = false
    private var loadFailed = false
    private var pending: (UInt64,ShelfArrangement)?
    public private(set) var durableSequence: UInt64 = 0
    public init(url: URL, fail: @escaping @Sendable (Stage) throws -> Void = { _ in }) { self.url = url; self.fail = fail }
    public func load() -> Loaded {
        do {
            guard FileManager.default.fileExists(atPath: url.path) else {
                existingVerified = true; loadFailed = false
                return Loaded(layout: .init(),error: nil)
            }
            let layout = try JSONDecoder().decode(ShelfArrangement.self,from: Data(contentsOf: url)); try layout.validate()
            existingVerified = true; loadFailed = false
            return Loaded(layout: layout,error: nil)
        } catch {
            loadFailed = true
            return Loaded(layout: .init(),error: "Layout recovery required: \(error.localizedDescription) Organization is disabled; the file is untouched.")
        }
    }
    @discardableResult public func save(_ layout: ShelfArrangement, sequence: UInt64) throws -> UInt64 {
        guard sequence > durableSequence else { return durableSequence }
        if loadFailed {
            throw NSError(domain: NSCocoaErrorDomain,code: NSFileWriteNoPermissionError,
                          userInfo: [NSLocalizedDescriptionKey: "Existing layout file could not be loaded; refusing to overwrite it."])
        }
        pending = (sequence,layout)
        try layout.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let data = try encoder.encode(layout)
        let fm = FileManager.default, directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory,withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let previous = try Data(contentsOf: url)
            if !existingVerified {
                do {
                    let decoded = try JSONDecoder().decode(ShelfArrangement.self,from: previous); try decoded.validate()
                    existingVerified = true
                } catch {
                    loadFailed = true
                    throw error
                }
            }
            try fail(.backup)
            let backupTemp = directory.appendingPathComponent(".shelf-backup-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: backupTemp) }
            try durableFile(previous,to: backupTemp)
            try replace(backupTemp,with: directory.appendingPathComponent("launcher-layout.last-good.json"))
            try syncDirectory(directory)
        }
        let temporary = directory.appendingPathComponent(".shelf-save-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        try fail(.temporary); try durableFile(data,to: temporary)
        try fail(.replacement); try replace(temporary,with: url)
        try fail(.directorySync); try syncDirectory(directory)
        existingVerified = true
        durableSequence = sequence; pending = nil
        return sequence
    }
    @discardableResult public func retry() throws -> UInt64 {
        guard let (sequence,layout) = pending else { return durableSequence }
        return try save(layout,sequence: sequence)
    }
    private func durableFile(_ data: Data, to destination: URL) throws {
        let fd = Darwin.open(destination.path,O_WRONLY | O_CREAT | O_EXCL,0o600)
        guard fd >= 0 else { throw posix() }
        defer { Darwin.close(fd) }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd,raw.baseAddress!.advanced(by: offset),raw.count-offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw posix() }; offset += count
            }
        }
        guard fsync(fd) == 0 else { throw posix() }
    }
    private func replace(_ source: URL, with destination: URL) throws {
        guard Darwin.rename(source.path,destination.path) == 0 else { throw posix() }
    }
    private func syncDirectory(_ directory: URL) throws {
        let fd = Darwin.open(directory.path,O_RDONLY)
        guard fd >= 0 else { throw posix() }; defer { Darwin.close(fd) }
        if fsync(fd) != 0 && errno != EINVAL && errno != ENOTSUP { throw posix() }
    }
    private func posix() -> Error { NSError(domain: NSPOSIXErrorDomain,code: Int(errno)) }
}
