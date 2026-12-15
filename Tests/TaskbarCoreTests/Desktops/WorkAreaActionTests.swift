import XCTest
@testable import TaskbarCore

final class WorkAreaActionTests: XCTestCase {
    let id = WindowIdentity(pid: 10,launched: 1,windowID: 2)
    let visible = CGRect(x: -1440,y: 929,width: 1440,height: 900)
    var small: CGRect { CGRect(x: -1340,y: 1100,width: 700,height: 450) }
    func testDragIsNeverCorrectedWhileHeldButSnapOnReleaseIs() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        a.pointerChanged(down: true)
        a.observe(id,frame: visible,visible: visible,now: 1)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 1.1))
        XCTAssertTrue(a.pointerChanged(down: false))
        a.observe(id,frame: visible,visible: visible,now: 1.2)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 1.4))
        XCTAssertTrue(a.shouldCorrect(id,frame: visible,now: 1.6))
        a.pointerChanged(down: true)
        a.observe(id,frame: small,visible: visible,now: 2)
        a.pointerChanged(down: false)
        a.observe(id,frame: small,visible: visible,now: 2.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: small,now: 2.5))
        a.pointerChanged(down: true)
        let moved = small.offsetBy(dx: 0,dy: 200)
        a.observe(id,frame: moved,visible: visible,now: 3)
        a.pointerChanged(down: false)
        a.observe(id,frame: moved,visible: visible,now: 3.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: moved,now: 3.5))
    }

    func testSplitSettlePositionUpdateAndDirectHalfSwitchPreserveTileCandidate() {
        let leftHalf = CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height)
        let rightHalf = CGRect(x: visible.minX + visible.width / 2, y: visible.minY, width: visible.width / 2, height: visible.height)
        let nearLeftHalf = CGRect(x: visible.minX + 12, y: visible.minY, width: visible.width / 2, height: visible.height)

        var actions = WorkAreaActions()
        actions.observe(id, frame: small, visible: visible, now: 0)
        // Initial resize during Left Half animation, followed by final x settle frame.
        actions.observe(id, frame: nearLeftHalf, visible: visible, now: 0.1)
        actions.observe(id, frame: leftHalf, visible: visible, now: 0.2)
        // Unrelated metadata/title scan must not reset readiness or drop candidate.
        actions.observe(id, frame: leftHalf, visible: visible, now: 0.4)
        XCTAssertFalse(actions.shouldCorrect(id, frame: leftHalf, now: 0.5))
        XCTAssertTrue(actions.shouldCorrect(id, frame: leftHalf, now: 0.6))
        XCTAssertNil(actions.nextReadyAt(now: 0.6, futureOnly: true))

        // Direct Left Half -> Right Half switch (same dimensions, only minX changed).
        actions.observe(id, frame: rightHalf, visible: visible, now: 0.7)
        XCTAssertEqual(actions.nextReadyAt(now: 0.7, futureOnly: true) ?? -1, 1.05, accuracy: 1e-6)
        XCTAssertTrue(actions.shouldCorrect(id, frame: rightHalf, now: 1.1))

        // Arbitrary floating window moved to bottom edge must still not trigger.
        let floatAtTop = CGRect(x: visible.minX + 100, y: visible.minY, width: 700, height: 450)
        let floatAtBottom = CGRect(x: visible.minX + 100, y: visible.maxY - 450, width: 700, height: 450)
        actions.observe(id, frame: floatAtTop, visible: visible, now: 2.0)
        actions.observe(id, frame: floatAtBottom, visible: visible, now: 2.1)
        XCTAssertFalse(actions.shouldCorrect(id, frame: floatAtBottom, now: 2.6))
    }

    func testAttemptsAllowDistinctTilesAndUntileCyclesWithoutLockingOutWindow() {
        let fill = visible
        let fillTrimmed = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: visible.height - 46)
        let left = CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height)
        let leftTrimmed = CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height - 46)
        let right = CGRect(x: visible.minX + visible.width / 2, y: visible.minY, width: visible.width / 2, height: visible.height)
        let rightTrimmed = CGRect(x: visible.minX + visible.width / 2, y: visible.minY, width: visible.width / 2, height: visible.height - 46)

        var attempts = WorkAreaAttempts()
        // Rapidly switching across different tile slots within 3 seconds must not lock out the window.
        XCTAssertTrue(attempts.begin(id, expected: fill, target: fillTrimmed, now: 0.0))
        XCTAssertTrue(attempts.begin(id, expected: left, target: leftTrimmed, now: 0.5))
        XCTAssertTrue(attempts.begin(id, expected: right, target: rightTrimmed, now: 1.0))
        XCTAssertTrue(attempts.begin(id, expected: fill, target: fillTrimmed, now: 1.5))

        // Untiling to a floating frame clears bounce history for the same tile.
        attempts.observeFrame(id, frame: small, visible: visible)
        XCTAssertTrue(attempts.begin(id, expected: fill, target: fillTrimmed, now: 1.8))
        attempts.observeFrame(id, frame: small, visible: visible)
        XCTAssertTrue(attempts.begin(id, expected: fill, target: fillTrimmed, now: 2.1))
        XCTAssertFalse(attempts.paused.contains(id))

        // Bouncing back to the same expected frame (even via an intermediate vertical resize frame) pauses it.
        let intermediate = CGRect(x: left.minX, y: left.minY, width: left.width, height: left.height - 20)
        var bouncing = WorkAreaAttempts()
        XCTAssertTrue(bouncing.begin(id, expected: left, target: leftTrimmed, now: 0.0))
        bouncing.observeFrame(id, frame: leftTrimmed, visible: visible)
        bouncing.observeFrame(id, frame: intermediate, visible: visible)
        XCTAssertTrue(bouncing.begin(id, expected: left, target: leftTrimmed, now: 0.4))
        bouncing.observeFrame(id, frame: intermediate, visible: visible)
        bouncing.observeFrame(id, frame: left, visible: visible)
        XCTAssertFalse(bouncing.begin(id, expected: left, target: leftTrimmed, now: 0.8))
        XCTAssertTrue(bouncing.paused.contains(id))
    }
}
