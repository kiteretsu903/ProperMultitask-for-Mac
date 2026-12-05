import XCTest
import CoreFoundation
@testable import TaskbarCore

final class RectangleGapTests: XCTestCase {
    final class Preferences: RectangleGapPreferences {
        var value = RectangleGapValue()
        var writes = 0
        var failWrite = false
        func read() throws -> RectangleGapValue { value }
        func write(_ value: RectangleGapValue) throws {
            if failWrite { throw CocoaError(.fileWriteUnknown) }
            self.value = value; writes += 1
        }
    }
    final class Journal: RectangleGapJournal {
        var state: RectangleGapState?
        var saves = 0
        var failAt: Int?
        func load() throws -> RectangleGapState? { state }
        func save(_ state: RectangleGapState) throws {
            saves += 1
            if saves == failAt { throw CocoaError(.fileWriteUnknown) }
            self.state = state
        }
    }
    func testFailedBackupNeverWritesExternalPreference() throws {
        for failAt in [1,2] {
            let p = Preferences(), j = Journal(); j.failAt = failAt
            let c = try RectangleGapCoordinator(preferences: p,journal: j)
            XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
            XCTAssertEqual(p.writes,0)
            XCTAssertNil(p.value.data)
        }
    }
}
