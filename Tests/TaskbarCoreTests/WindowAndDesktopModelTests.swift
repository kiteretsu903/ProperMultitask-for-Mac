import CoreGraphics
import Foundation
import XCTest
@testable import TaskbarCore

final class WindowAndDesktopModelTests: XCTestCase {
    private final class MockRectPrefs: RectangleGapPreferences {
        let mainScreenOnly = false
        var value = RectangleGapValue(), writes = 0
        func read() throws -> RectangleGapValue { value }
        func write(_ value: RectangleGapValue) throws { self.value = value; writes += 1 }
    }

    private final class MockRectJournal: RectangleGapJournal {
        var state: RectangleGapState?, saves = 0, failAt: Int?
        func load() throws -> RectangleGapState? { state }
        func save(_ state: RectangleGapState) throws {
            saves += 1
            if saves == failAt { throw CocoaError(.fileWriteUnknown) }
            self.state = state
        }
    }

    private func touchFrame(_ count: Int, x: Double, time: Double) -> WindowTouchFrame {
        WindowTouchFrame(timestamp: time, touches: (0..<count).map { WindowTouchContact(identifier: $0, position: .init(x: x, y: 0.5), velocity: .init(x: 2, y: 0)) })
    }

    func testSwipeNeedsFreshContactsAfterCancellation() {
        var swipe = WindowSwipeRecognizer()
        XCTAssertNil(swipe.process(touchFrame(3, x: 0.2, time: 1.0)))
        XCTAssertEqual(swipe.process(touchFrame(3, x: 0.5, time: 1.1))?.direction, .right)
        XCTAssertNil(swipe.process(touchFrame(4, x: 0.9, time: 1.2)))
        _ = swipe.process(touchFrame(0, x: 0, time: 1.35))
        _ = swipe.process(touchFrame(4, x: 0.2, time: 1.36))
        XCTAssertNil(swipe.process(touchFrame(4, x: 0.5, time: 1.39)))
        _ = swipe.process(touchFrame(0, x: 0, time: 1.8))
        _ = swipe.process(touchFrame(4, x: 0.2, time: 1.9))
        XCTAssertEqual(swipe.process(touchFrame(4, x: 0.6, time: 2.0))?.fingers, 4)

        var cancelled = WindowSwipeRecognizer()
        _ = cancelled.process(touchFrame(3, x: 0.2, time: 1.0))
        _ = cancelled.process(touchFrame(3, x: 0.25, time: 1.03))
        cancelled.cancelUntilLift()
        XCTAssertNil(cancelled.process(touchFrame(3, x: 0.55, time: 1.06)))
        _ = cancelled.process(touchFrame(0, x: 0, time: 1.1))
        XCTAssertFalse(cancelled.rejected)
    }

    func testScrollLeakBlocksSwipeUntilLiftAndStaleCommitIsRejected() {
        var gate = WindowScrollGate()
        gate.setAllowedFingerCounts([4]); gate.setEnabled(true)
        gate.observeContactCount(2, now: 0.0)
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .active, now: 0.01))
        gate.observeContactCount(4, now: 0.02); gate.observeMotion(eligible: true, committed: true)
        XCTAssertFalse(gate.canAuthorizeAction)
        gate.observeContactCount(0, now: 0.04); gate.observeContactCount(4, now: 0.05)
        gate.observeMotion(eligible: true, committed: false)
        let rev = gate.revision
        XCTAssertTrue(gate.canAuthorizeAction)
        gate.observeContactCount(0, now: 0.06)
        XCTAssertTrue(gate.commitAction(revision: rev, now: 0.07))
        XCTAssertFalse(gate.commitAction(revision: rev &- 1, now: 0.08))
        XCTAssertTrue(gate.shouldSuppressScroll(phase: .momentumEnded, now: 0.09))
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .none, now: 0.10))
    }

    func testNavigationInvalidatesInFlightGesture() {
        var intent = ShelfIntent(); intent.page = 3; intent.target = 3; intent.offset = 3
        let token = intent.beginGesture(visual: 3)
        intent.updateGesture(token, offset: 103, pages: 8)
        XCTAssertEqual(intent.offset, 4)
        intent.endGesture(token, velocity: 100, cancelled: false, pages: 8)
        XCTAssertEqual(intent.target, 4)
        let epoch = intent.navigationEpoch
        intent.endGesture(token, velocity: -5, cancelled: false, pages: 8)
        XCTAssertEqual(intent.navigationEpoch, epoch)

        let navToken = intent.beginGesture(visual: 4)
        intent.navigate(to: 1, pages: 8, visual: 1)
        intent.updateGesture(navToken, offset: 6, pages: 8)
        XCTAssertEqual(intent.offset, 1)
    }

    @MainActor func testRectangleGapBackupAndExternalEditAdoption() throws {
        let failPrefs = MockRectPrefs(), failJournal = MockRectJournal(); failJournal.failAt = 1
        let failCoord = try RectangleGapCoordinator(preferences: failPrefs, journal: failJournal)
        XCTAssertThrowsError(try failCoord.enable(requiredGap: 46, processToken: "p"))
        XCTAssertEqual(failPrefs.writes, 0)

        let p = MockRectPrefs(), j = MockRectJournal(); p.value = try RectangleGapValue(number: 25)
        let c = try RectangleGapCoordinator(preferences: p, journal: j)
        try c.enable(requiredGap: 34, processToken: "p1")
        XCTAssertEqual(p.value.number, 34)
        // Taskbar off or auto-hide actively sets Rectangle bottom gap to 0 while retaining the 25 pt backup.
        try c.reconcile(requiredGap: 0, processToken: "p1")
        XCTAssertEqual(p.value.number, 0)
        XCTAssertEqual(c.state?.original.number, 25)
        XCTAssertEqual(c.state?.restartToken, "p1")
        // External edit while at 0 pt triggers conflict and is preserved on disable or adopted on reapply.
        p.value = try RectangleGapValue(number: 16)
        XCTAssertThrowsError(try c.reconcile(requiredGap: 0, processToken: "p1"))
        try c.reapply(requiredGap: 34, processToken: "p1")
        XCTAssertEqual(c.state?.original.number, 16)
        XCTAssertEqual(c.state?.restartBaseline?.number, 25)
        XCTAssertThrowsError(try c.reapply(requiredGap: .nan, processToken: "p1"))
        try c.reconcile(requiredGap: 0, processToken: "p1")
        XCTAssertEqual(p.value.number, 0)
        XCTAssertFalse(try c.disable(processToken: "p1"))
        XCTAssertEqual(p.value.number, 16); XCTAssertEqual(c.state?.restartToken, "p1")
    }

    func testWorkAreaActionsSettleTileSwitchAndBounceAttempts() {
        let id = WindowIdentity(pid: 10, launched: 1, windowID: 2)
        let visible = CGRect(x: -1440, y: 929, width: 1440, height: 900)
        let small = CGRect(x: -1340, y: 1100, width: 700, height: 450)
        let left = CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height)
        let right = CGRect(x: visible.minX + visible.width / 2, y: visible.minY, width: visible.width / 2, height: visible.height)

        var actions = WorkAreaActions()
        actions.observe(id, frame: small, visible: visible, now: 0)
        actions.pointerChanged(down: true, dragged: false)
        XCTAssertFalse(actions.pointerChanged(down: false, dragged: false))
        actions.pointerChanged(down: true, dragged: false); actions.observe(id, frame: visible, visible: visible, now: 1)
        XCTAssertFalse(actions.shouldCorrect(id, frame: visible, now: 1.1))
        XCTAssertTrue(actions.pointerChanged(down: false, dragged: false))
        actions.observe(id, frame: visible, visible: visible, now: 1.2)
        XCTAssertFalse(actions.shouldCorrect(id, frame: visible, now: 1.4))
        actions.pointerChanged(down: true, dragged: false)
        actions.observe(id, frame: visible, visible: visible, now: 1.5)
        XCTAssertFalse(actions.shouldCorrect(id, frame: visible, now: 1.6))
        XCTAssertTrue(actions.pointerChanged(down: false, dragged: false))
        XCTAssertTrue(actions.shouldCorrect(id, frame: visible, now: 1.6))

        actions.observe(id, frame: left, visible: visible, now: 2.0)
        actions.observe(id, frame: right, visible: visible, now: 2.1)
        XCTAssertTrue(actions.shouldCorrect(id, frame: right, now: 2.5))

        let leftTrim = CGRect(x: left.minX, y: left.minY, width: left.width, height: left.height - 46)

        var bouncing = WorkAreaAttempts()
        let mid = CGRect(x: left.minX, y: left.minY, width: left.width, height: left.height - 20)
        XCTAssertTrue(bouncing.begin(id, expected: left, target: leftTrim, now: 0))
        bouncing.observeFrame(id, frame: mid, visible: visible)
        XCTAssertTrue(bouncing.begin(id, expected: left, target: leftTrim, now: 0.4))
        bouncing.observeFrame(id, frame: left, visible: visible)
        XCTAssertFalse(bouncing.begin(id, expected: left, target: leftTrim, now: 0.8))
        XCTAssertTrue(bouncing.paused.contains(id))
    }
}
