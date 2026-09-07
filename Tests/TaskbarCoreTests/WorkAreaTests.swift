import XCTest
@testable import TaskbarCore

final class WorkAreaTests: XCTestCase {
    let display = CGRect(x: -1440, y: 900, width: 1440, height: 932)
    var visible: CGRect { CGRect(x: -1440, y: 929, width: 1440, height: 903) }
    func testMaximizeAndIdempotence() {
        let area = WorkArea.available(display: display, systemVisible: visible, barHeight: 36)
        let target = WorkArea.correction(frame: visible, display: display, available: area)!
        XCTAssertEqual(target, CGRect(x: -1440, y: 929, width: 1440, height: 867))
        XCTAssertNil(WorkArea.correction(frame: target, display: display, available: area))
    }
    func testBottomTileKeepsItsTopEdge() {
        let frame = CGRect(x: -1200, y: 1500, width: 700, height: 320)
        let area = WorkArea.available(display: display, systemVisible: visible, barHeight: 84)
        let target = WorkArea.correction(frame: frame, display: display, available: area)!
        XCTAssertEqual(target.minY, frame.minY)
        XCTAssertEqual(target.width, frame.width)
        XCTAssertEqual(target.minX, frame.minX)
        XCTAssertEqual(target.maxY, display.maxY - 84)
    }
    func testDockInsetIsNotAddedTwice() {
        let dockVisible = CGRect(x: -1440, y: 929, width: 1440, height: 823)
        XCTAssertEqual(WorkArea.available(display: display, systemVisible: dockVisible, barHeight: 36), dockVisible)
        XCTAssertNil(WorkArea.correction(frame: dockVisible, display: display, available: dockVisible))
    }
    func testSpanningAndOffscreenWindowsAreSkipped() {
        let area = WorkArea.available(display: display, systemVisible: visible, barHeight: 36)
        XCTAssertNil(WorkArea.correction(frame: display, display: display, available: area))
        XCTAssertNil(WorkArea.correction(frame: visible.offsetBy(dx: 100, dy: 0), display: display, available: area))
        XCTAssertNil(WorkArea.correction(frame: visible.offsetBy(dx: 0, dy: 100), display: display, available: area))
        XCTAssertNil(WorkArea.correction(frame: .null, display: display, available: area))
    }
    func testConflictStopsAndNormalLaterMaximizeStillWorks() {
        let a = WindowIdentity(pid: 1, launched: 1, windowID: 1)
        let b = WindowIdentity(pid: 2, launched: 1, windowID: 2)
        var attempts = WorkAreaAttempts()
        XCTAssertTrue(attempts.begin(a, now: 0))
        XCTAssertTrue(attempts.begin(a, now: 1))
        XCTAssertFalse(attempts.begin(a, now: 2))
        XCTAssertFalse(attempts.begin(a, now: 100))
        XCTAssertTrue(attempts.begin(b, now: 1))
        XCTAssertTrue(attempts.begin(b, now: 5))
        attempts.rejected(b)
        XCTAssertFalse(attempts.begin(b, now: 100))
        attempts.retain([])
        XCTAssertTrue(attempts.begin(a, now: 101))
    }
    func testStaleCancelledActionsDoNotConsumeRetryBudget() {
        let id = WindowIdentity(pid: 1, launched: 1, windowID: 1)
        var attempts = WorkAreaAttempts()
        for _ in 0..<10 {
            XCTAssertTrue(attempts.begin(id, now: 0))
            attempts.abandoned(id)
        }
        XCTAssertTrue(attempts.paused.isEmpty)
    }
}
