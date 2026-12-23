import Foundation

public struct ShelfUsageRecord: Codable, Equatable, Sendable {
    public var score: Double
    public var lastUsed: TimeInterval

    public init(score: Double, lastUsed: TimeInterval) {
        self.score = score
        self.lastUsed = lastUsed
    }
}

public struct ShelfUsageHistory: Codable, Equatable, Sendable {
    public static let halfLife: TimeInterval = 7 * 24 * 60 * 60
    public static let debounceInterval: TimeInterval = 10
    public static let defaultLimit = 6
    private static let minimumActiveScore = 0.0001

    public var entries: [String: ShelfUsageRecord]

    public init(entries: [String: ShelfUsageRecord] = [:]) {
        self.entries = entries
    }

    public static func decayFactor(elapsed: TimeInterval) -> Double {
        guard !elapsed.isNaN else { return 0 }
        return elapsed <= 0 ? 1 : exp(-log(2.0) * elapsed / halfLife)
    }

    @discardableResult
    public mutating func record(appID: String, at timestamp: TimeInterval, weight: Double = 1) -> Bool {
        guard !appID.isEmpty, timestamp.isFinite, weight.isFinite, weight > 0 else { return false }
        if let existing = entries[appID] {
            if timestamp >= existing.lastUsed && timestamp - existing.lastUsed < Self.debounceInterval {
                return false
            }
            let decayed = existing.score * Self.decayFactor(elapsed: max(0, timestamp - existing.lastUsed))
            let updatedScore = decayed + weight
            guard updatedScore.isFinite, updatedScore > 0 else { return false }
            entries[appID] = ShelfUsageRecord(score: updatedScore, lastUsed: max(existing.lastUsed, timestamp))
        } else {
            entries[appID] = ShelfUsageRecord(score: weight, lastUsed: timestamp)
        }
        return true
    }

    @discardableResult
    public mutating func seed(appID: String, useCount: Int, lastUsed: TimeInterval?, at now: TimeInterval) -> Bool {
        guard !appID.isEmpty, entries[appID] == nil, now.isFinite else { return false }
        let clampedLastUsed = lastUsed.flatMap { $0.isFinite ? min($0, now) : nil }
        guard useCount > 0 || clampedLastUsed != nil else { return false }
        let effectiveLast = clampedLastUsed ?? now
        let base = log1p(Double(max(0, useCount))) * 2.0 + (clampedLastUsed != nil ? 1.0 : 0.0)
        let decayed = base * Self.decayFactor(elapsed: max(0, now - effectiveLast))
        guard base.isFinite, decayed.isFinite, decayed > Self.minimumActiveScore else { return false }
        // Store the undiscounted base anchored at `effectiveLast` so `topAppIDs` and `record` decay the elapsed interval once.
        entries[appID] = ShelfUsageRecord(score: base, lastUsed: effectiveLast)
        return true
    }

    @discardableResult
    public mutating func remove(appID: String) -> Bool {
        entries.removeValue(forKey: appID) != nil
    }

    @discardableResult
    public mutating func prune(keeping validIDs: Set<String>) -> Bool {
        let beforeCount = entries.count
        entries = entries.filter { validIDs.contains($0.key) }
        return entries.count != beforeCount
    }

    public func topAppIDs(among eligibleIDs: Set<String>, limit: Int = Self.defaultLimit, at now: TimeInterval) -> [String] {
        guard limit > 0, now.isFinite, !eligibleIDs.isEmpty else { return [] }
        let ranked: [(appID: String, score: Double, lastUsed: TimeInterval)] = entries.compactMap { appID, record in
            guard eligibleIDs.contains(appID),
                  record.score.isFinite,
                  record.lastUsed.isFinite else { return nil }
            let decayed = record.score * Self.decayFactor(elapsed: max(0, now - record.lastUsed))
            guard decayed.isFinite, decayed > Self.minimumActiveScore else { return nil }
            return (appID, decayed, record.lastUsed)
        }
        return ranked.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
            return lhs.appID < rhs.appID
        }
        .prefix(limit)
        .map(\.appID)
    }

    public static func load(from url: URL) throws -> Self? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        let history = try JSONDecoder().decode(Self.self, from: data)
        try history.validate()
        return history
    }

    public func save(to url: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func validate() throws {
        for (appID, record) in entries {
            guard !appID.isEmpty,
                  record.score.isFinite,
                  record.score > 0,
                  record.lastUsed.isFinite else {
                throw ShelfDataError.invalid("Invalid shelf usage entry. The original file was kept.")
            }
        }
    }
}
