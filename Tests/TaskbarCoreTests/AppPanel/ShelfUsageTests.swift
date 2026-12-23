import Foundation
import TaskbarCore
import XCTest

final class ShelfUsageTests: XCTestCase {
    private let day: TimeInterval = 24 * 60 * 60

    func testRecordDebounceCooldownAndValidation() {
        var history = ShelfUsageHistory()
        let t0: TimeInterval = 1_700_000_000

        XCTAssertFalse(history.record(appID: "", at: t0))
        XCTAssertFalse(history.record(appID: "com.example.a", at: .nan))
        XCTAssertFalse(history.record(appID: "com.example.a", at: .infinity))
        XCTAssertFalse(history.record(appID: "com.example.a", at: t0, weight: 0))
        XCTAssertFalse(history.record(appID: "com.example.a", at: t0, weight: -1))
        XCTAssertFalse(history.record(appID: "com.example.a", at: t0, weight: .nan))
        XCTAssertTrue(history.entries.isEmpty)

        XCTAssertTrue(history.record(appID: "com.example.a", at: t0))
        XCTAssertEqual(history.entries["com.example.a"], ShelfUsageRecord(score: 1, lastUsed: t0))

        // Repeated activations inside the debounce window are ignored.
        XCTAssertFalse(history.record(appID: "com.example.a", at: t0))
        XCTAssertFalse(history.record(appID: "com.example.a", at: t0 + ShelfUsageHistory.debounceInterval - 0.01))
        XCTAssertEqual(history.entries["com.example.a"], ShelfUsageRecord(score: 1, lastUsed: t0))

        // Different app is not blocked by another app's cooldown.
        XCTAssertTrue(history.record(appID: "com.example.b", at: t0 + 1, weight: 2))
        XCTAssertEqual(history.entries["com.example.b"], ShelfUsageRecord(score: 2, lastUsed: t0 + 1))

        // Exact cooldown boundary records with decayed prior score.
        let t1 = t0 + ShelfUsageHistory.debounceInterval
        XCTAssertTrue(history.record(appID: "com.example.a", at: t1))
        let expectedScore = ShelfUsageHistory.decayFactor(elapsed: ShelfUsageHistory.debounceInterval) + 1
        XCTAssertEqual(history.entries["com.example.a"]?.score ?? 0, expectedScore, accuracy: 1e-12)
        XCTAssertEqual(history.entries["com.example.a"]?.lastUsed, t1)

        // Clock moving backwards still accumulates without moving lastUsed backwards.
        let beforeBackward = history.entries["com.example.a"]!
        XCTAssertTrue(history.record(appID: "com.example.a", at: t1 - 5, weight: 0.5))
        XCTAssertEqual(history.entries["com.example.a"]?.score ?? 0, beforeBackward.score + 0.5, accuracy: 1e-12)
        XCTAssertEqual(history.entries["com.example.a"]?.lastUsed, t1)
    }

    func testSevenDayHalfLifeDecayAndOrdering() {
        XCTAssertEqual(ShelfUsageHistory.decayFactor(elapsed: -100), 1, accuracy: 1e-12)
        XCTAssertEqual(ShelfUsageHistory.decayFactor(elapsed: 0), 1, accuracy: 1e-12)
        XCTAssertEqual(ShelfUsageHistory.decayFactor(elapsed: ShelfUsageHistory.halfLife), 0.5, accuracy: 1e-12)
        XCTAssertEqual(ShelfUsageHistory.decayFactor(elapsed: ShelfUsageHistory.halfLife * 2), 0.25, accuracy: 1e-12)
        XCTAssertEqual(ShelfUsageHistory.decayFactor(elapsed: .nan), 0)

        var history = ShelfUsageHistory()
        let t0: TimeInterval = 1_700_000_000
        let eligible: Set<String> = ["old-heavy", "recent-light"]

        // Old app had 3.0 score on day 0.
        XCTAssertTrue(history.record(appID: "old-heavy", at: t0, weight: 3))
        // After 14 days (two half-lives), old-heavy decays to 0.75 while recent-light gets 1.0.
        let day14 = t0 + 14 * day
        XCTAssertTrue(history.record(appID: "recent-light", at: day14, weight: 1))
        XCTAssertEqual(history.topAppIDs(among: eligible, at: day14), ["recent-light", "old-heavy"])

        // Half a week earlier (day 7), old-heavy was 1.5, beating a single launch of recent-light.
        var earlier = ShelfUsageHistory()
        earlier.record(appID: "old-heavy", at: t0, weight: 3)
        let day7 = t0 + 7 * day
        earlier.record(appID: "recent-light", at: day7, weight: 1)
        XCTAssertEqual(earlier.topAppIDs(among: eligible, at: day7), ["old-heavy", "recent-light"])
    }

    func testSpotlightSeedingProtectsLocalUsageAndBoundedInfluence() {
        var history = ShelfUsageHistory()
        let now: TimeInterval = 1_700_000_000

        // Invalid and uninformative Spotlight metadata is rejected.
        XCTAssertFalse(history.seed(appID: "", useCount: 10, lastUsed: now, at: now))
        XCTAssertFalse(history.seed(appID: "empty", useCount: 0, lastUsed: nil, at: now))
        XCTAssertFalse(history.seed(appID: "nan-date", useCount: 0, lastUsed: .nan, at: now))
        XCTAssertFalse(history.seed(appID: "nan-now", useCount: 10, lastUsed: now, at: .nan))
        XCTAssertFalse(history.seed(appID: "ancient", useCount: 50, lastUsed: now - 200 * day, at: now))

        // Existing local record is never overwritten by seeding.
        XCTAssertTrue(history.record(appID: "local", at: now - 60, weight: 1.5))
        let originalLocal = history.entries["local"]
        XCTAssertFalse(history.seed(appID: "local", useCount: 5000, lastUsed: now, at: now))
        XCTAssertEqual(history.entries["local"], originalLocal)

        // Future Spotlight timestamp clamps to now.
        XCTAssertTrue(history.seed(appID: "future", useCount: 0, lastUsed: now + 500, at: now))
        XCTAssertEqual(history.entries["future"], ShelfUsageRecord(score: 1, lastUsed: now))

        // Use count without lastUsed seeds at now without the recency bonus.
        XCTAssertTrue(history.seed(appID: "count-only", useCount: 10, lastUsed: nil, at: now))
        XCTAssertEqual(history.entries["count-only"]?.lastUsed, now)
        XCTAssertEqual(history.entries["count-only"]?.score ?? 0, log1p(10) * 2.0, accuracy: 1e-12)

        // Historical Spotlight seed decays only once at query/record time (never double-discounted).
        // 2 uses 7 days ago -> base = log1p(2)*2 + 1 ≈ 3.197; single half-life decay ≈ 1.599 > 1.0 fresh launch.
        XCTAssertTrue(history.seed(appID: "week-old", useCount: 2, lastUsed: now - 7 * day, at: now))
        XCTAssertTrue(history.record(appID: "single-fresh", at: now, weight: 1))
        XCTAssertEqual(
            history.topAppIDs(among: ["week-old", "single-fresh"], at: now),
            ["week-old", "single-fresh"]
        )
        let expectedSeededAfterRecord = (log1p(2) * 2.0 + 1.0) * 0.5 + 1.0
        XCTAssertTrue(history.record(appID: "week-old", at: now, weight: 1))
        XCTAssertEqual(history.entries["week-old"]?.score ?? 0, expectedSeededAfterRecord, accuracy: 1e-12)
        XCTAssertEqual(history.entries["week-old"]?.lastUsed, now)

        // 5000 uses from 30 days ago cannot beat a fresh launch today.
        XCTAssertTrue(history.seed(appID: "old-giant", useCount: 5000, lastUsed: now - 30 * day, at: now))
        XCTAssertTrue(history.record(appID: "fresh-today", at: now))
        XCTAssertEqual(
            history.topAppIDs(among: ["old-giant", "fresh-today"], at: now),
            ["fresh-today", "old-giant"]
        )

        // Even 5000 uses seeded as active today decays below an app used daily over two weeks.
        var ongoing = ShelfUsageHistory()
        XCTAssertTrue(ongoing.seed(appID: "seeded-giant", useCount: 5000, lastUsed: now, at: now))
        for offset in 0...14 {
            XCTAssertTrue(ongoing.record(appID: "daily-habit", at: now + Double(offset) * day))
        }
        XCTAssertEqual(
            ongoing.topAppIDs(among: ["seeded-giant", "daily-habit"], at: now + 14 * day),
            ["daily-habit", "seeded-giant"]
        )
    }

    func testRemovePruneAndTopAppIDsFilteringLimitAndTieBreakers() {
        var history = ShelfUsageHistory()
        let now: TimeInterval = 1_700_000_000

        // Construct bit-for-bit equal decayed scores at `now` with distinct lastUsed timestamps:
        // `aaa-older-tie` decays to `decayFactor(day)` while `zzz-newer-tie` and `mmm-newer-tie` have that exact score at `now`.
        let tiedDecayedScore = ShelfUsageHistory.decayFactor(elapsed: day)
        history.entries["aaa-older-tie"] = ShelfUsageRecord(score: 1.0, lastUsed: now - day)
        history.entries["zzz-newer-tie"] = ShelfUsageRecord(score: tiedDecayedScore, lastUsed: now)
        history.entries["mmm-newer-tie"] = ShelfUsageRecord(score: tiedDecayedScore, lastUsed: now)
        history.entries["highest"] = ShelfUsageRecord(score: 5.0, lastUsed: now - 60)
        history.entries["ineligible"] = ShelfUsageRecord(score: 100.0, lastUsed: now)
        history.entries["expired"] = ShelfUsageRecord(score: 0.0001, lastUsed: now)

        let eligible: Set<String> = ["aaa-older-tie", "zzz-newer-tie", "mmm-newer-tie", "highest", "expired"]
        XCTAssertEqual(
            history.topAppIDs(among: eligible, limit: 3, at: now),
            ["highest", "mmm-newer-tie", "zzz-newer-tie"]
        )
        XCTAssertEqual(
            history.topAppIDs(among: eligible, limit: 10, at: now),
            ["highest", "mmm-newer-tie", "zzz-newer-tie", "aaa-older-tie"]
        )
        XCTAssertEqual(history.topAppIDs(among: eligible, limit: 0, at: now), [])
        XCTAssertEqual(history.topAppIDs(among: eligible, limit: 6, at: .nan), [])

        // Default limit caps results at defaultLimit (6).
        var capped = ShelfUsageHistory()
        var manyEligible = Set<String>()
        for index in 1...8 {
            let appID = "app.\(index)"
            manyEligible.insert(appID)
            capped.record(appID: appID, at: now, weight: Double(index))
        }
        XCTAssertEqual(
            capped.topAppIDs(among: manyEligible, at: now),
            ["app.8", "app.7", "app.6", "app.5", "app.4", "app.3"]
        )

        XCTAssertTrue(history.remove(appID: "ineligible"))
        XCTAssertFalse(history.remove(appID: "ineligible"))

        XCTAssertFalse(history.prune(keeping: Set(history.entries.keys)))
        XCTAssertTrue(history.prune(keeping: ["highest", "mmm-newer-tie"]))
        XCTAssertEqual(Set(history.entries.keys), ["highest", "mmm-newer-tie"])
    }

    func testLoadAndSaveDistinguishMissingFileFromCorruptOrInvalidPayload() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShelfUsageTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let nestedURL = root.appendingPathComponent("nested/usage.json")
        // Missing file (including missing parent directories) returns nil.
        XCTAssertNil(try ShelfUsageHistory.load(from: nestedURL))

        var history = ShelfUsageHistory()
        let now: TimeInterval = 1_700_000_000
        history.record(appID: "com.apple.Safari", at: now - 120)
        history.seed(appID: "com.apple.Terminal", useCount: 42, lastUsed: now - day, at: now)

        try history.save(to: nestedURL)
        let loaded = try ShelfUsageHistory.load(from: nestedURL)
        XCTAssertEqual(loaded, history)

        // Corrupt JSON throws instead of returning nil.
        try Data("{not json".utf8).write(to: nestedURL, options: .atomic)
        XCTAssertThrowsError(try ShelfUsageHistory.load(from: nestedURL))

        // Valid JSON missing required entries dictionary throws.
        try Data("{}".utf8).write(to: nestedURL, options: .atomic)
        XCTAssertThrowsError(try ShelfUsageHistory.load(from: nestedURL))

        // Semantically invalid entries (empty key, zero score, negative score) throw.
        let invalidPayloads = [
            #"{"entries":{"":{"score":1.0,"lastUsed":100.0}}}"#,
            #"{"entries":{"com.example.zero":{"score":0.0,"lastUsed":100.0}}}"#,
            #"{"entries":{"com.example.neg":{"score":-2.5,"lastUsed":100.0}}}"#,
        ]
        for payload in invalidPayloads {
            try Data(payload.utf8).write(to: nestedURL, options: .atomic)
            XCTAssertThrowsError(try ShelfUsageHistory.load(from: nestedURL))
        }

        // Non-missing IO error (attempting to load a directory) throws instead of returning nil.
        XCTAssertThrowsError(try ShelfUsageHistory.load(from: root))

        // Saving invalid in-memory state is rejected before writing.
        let bad = ShelfUsageHistory(entries: ["com.example.bad": ShelfUsageRecord(score: 0, lastUsed: now)])
        XCTAssertThrowsError(try bad.save(to: nestedURL))
    }
}
