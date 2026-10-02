import XCTest
@testable import TaskbarCore

final class WorkAreaActionTests: XCTestCase {
    let id = WindowIdentity(pid: 10,launched: 1,windowID: 2)
    let visible = CGRect(x: -1440,y: 929,width: 1440,height: 900)
    var small: CGRect { CGRect(x: -1340,y: 1100,width: 700,height: 450) }
    func testExistingOverlappingWindowIsNotAdjustedOnStartup() {
        var actions = WorkAreaActions()
        actions.observe(id,frame: visible,visible: visible,now: 0)
        XCTAssertFalse(actions.shouldCorrect(id,frame: visible,now: 0.5))
    }
    func testFillRequiresSizeTransitionAndExpires() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        a.observe(id,frame: visible,visible: visible,now: 1)
        XCTAssertTrue(a.shouldCorrect(id,frame: visible,now: 1.5))
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 3))
        a.consume(id)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 1.5))
    }
    func testPositionOnlyMoveIntoOverlapIsLeftAlone() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        let bottom = CGRect(x: small.minX,y: visible.maxY-small.height,width: small.width,height: small.height)
        a.observe(id,frame: bottom,visible: visible,now: 1)
        XCTAssertFalse(a.shouldCorrect(id,frame: bottom,now: 1.5))
    }
    func testManualMoveCancelsPendingFillCorrection() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        a.observe(id,frame: visible,visible: visible,now: 1)
        let moved = visible.offsetBy(dx: 0,dy: 10)
        a.observe(id,frame: moved,visible: visible,now: 1.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: moved,now: 1.5))
    }
    func testCancelledCorrectionRemainsEligibleAfterAnUnchangedFreshScan() {
        var actions = WorkAreaActions()
        actions.observe(id,frame: small,visible: visible,now: 0)
        actions.observe(id,frame: visible,visible: visible,now: 1)
        XCTAssertTrue(actions.shouldCorrect(id,frame: visible,now: 1.35))
        // An inventory event cancels the permit before the AX queue writes.
        actions.completeCorrection(id,expected: visible,result: nil)
        actions.observe(id,frame: visible,visible: visible,now: 1.4)
        XCTAssertTrue(actions.shouldCorrect(id,frame: visible,now: 1.75))
        actions.completeCorrection(id,expected: visible,result: true)
        XCTAssertFalse(actions.shouldCorrect(id,frame: visible,now: 1.8))
    }
    func testOldCorrectionCompletionDoesNotConsumeANewerTileAction() {
        var actions = WorkAreaActions()
        actions.observe(id,frame: small,visible: visible,now: 0)
        actions.observe(id,frame: visible,visible: visible,now: 1)
        let half = CGRect(x:visible.minX,y:visible.minY,width:visible.width/2,height:visible.height)
        actions.observe(id,frame: half,visible: visible,now: 1.4)
        actions.completeCorrection(id,expected: visible,result: true)
        XCTAssertTrue(actions.shouldCorrect(id,frame: half,now: 1.75))
        actions.completeCorrection(id,expected: half,result: false)
        XCTAssertFalse(actions.shouldCorrect(id,frame: half,now: 1.8))
    }
    func testNormalResizeIntoOverlapIsNotTiling() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        let resized = CGRect(x: -1300,y: visible.maxY-390,width: 610,height: 390)
        a.observe(id,frame: resized,visible: visible,now: 1)
        XCTAssertFalse(a.shouldCorrect(id,frame: resized,now: 1.5))
    }
    func testDragIsNeverCorrectedWhileHeldButSnapOnReleaseIs() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        a.pointerChanged(down: true)
        a.observe(id,frame: visible,visible: visible,now: 1)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 1.1))
        XCTAssertTrue(a.pointerChanged(down: false))
        a.observe(id,frame: visible,visible: visible,now: 1.2)
        XCTAssertTrue(a.shouldCorrect(id,frame: visible,now: 1.6))
    }
    func testDragOutOfTileAndManualMoveStayWhereReleased() {
        var a = WorkAreaActions()
        a.observe(id,frame: visible,visible: visible,now: 0)
        a.pointerChanged(down: true)
        a.observe(id,frame: small,visible: visible,now: 1)
        a.pointerChanged(down: false)
        a.observe(id,frame: small,visible: visible,now: 1.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: small,now: 1.5))
        a.pointerChanged(down: true)
        let moved = small.offsetBy(dx: 0,dy: 200)
        a.observe(id,frame: moved,visible: visible,now: 2)
        a.pointerChanged(down: false)
        a.observe(id,frame: moved,visible: visible,now: 2.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: moved,now: 2.5))
    }
    func testFullHeightZoomHalvesThirdsQuartersAndMargins() {
        XCTAssertTrue(WorkAreaAction.resemblesTile(visible,visible: visible))
        XCTAssertTrue(WorkAreaAction.resemblesTile(CGRect(x: -1300,y: 929,width: 700,height: 900),visible: visible))
        for divisor in [2.0,3,4] {
            let rect = CGRect(x: visible.maxX-visible.width/divisor,y: visible.maxY-visible.height/divisor,width: visible.width/divisor,height: visible.height/divisor)
            XCTAssertTrue(WorkAreaAction.resemblesTile(rect,visible: visible))
        }
        let area = visible.insetBy(dx: 8,dy: 8)
        let half = CGRect(x: area.maxX-(area.width-8)/2,y: area.maxY-(area.height-8)/2,width: (area.width-8)/2,height: (area.height-8)/2)
        XCTAssertTrue(WorkAreaAction.resemblesTile(half,visible: visible))
        XCTAssertFalse(WorkAreaAction.resemblesTile(visible.offsetBy(dx: 100,dy: 0),visible: visible))
    }
}

final class TaskbarSpacingTests: XCTestCase {
    func testWiderCapsuleSpacingKeepsOuterMarginsAndReservation() {
        for scale in [0.875,1,1.125,1.25,1.5,1.75] {
            let compact = TaskbarSpacing(scale: scale,gap: 3)
            let floating = TaskbarSpacing(scale: scale,gap: 3,spacing: 8)
            XCTAssertEqual(floating.barHeight,compact.barHeight)
            XCTAssertEqual(floating.controlHeight,compact.controlHeight)
            XCTAssertEqual(floating.controlY,3)
            XCTAssertEqual(floating.leadingInset,3)
            XCTAssertEqual(floating.rescueInset-floating.controlHeight,3)
            XCTAssertEqual(floating.trailingSpace(hasRescue: true),3+floating.rescueInset+8)
            XCTAssertEqual(floating.trailingSpace(hasRescue: false),6)
        }
    }
    func testSharedCapsuleInsetsAreEqualAtEverySize() {
        for scale in [0.875,1,1.125,1.25,1.5,1.75] {
            for gap in [0.0,TaskbarSpacing.defaultGap,4,8,16,24] {
                let m = TaskbarSpacing(scale: scale,gap: gap)
                XCTAssertEqual(m.controlY,gap)
                XCTAssertEqual(m.barHeight-m.controlY-m.controlHeight,gap)
                XCTAssertEqual(m.leadingInset,gap)
                XCTAssertEqual(m.rescueInset-m.controlHeight,gap)
                XCTAssertEqual(m.spacing,gap)
            }
        }
    }
    func testSharedReservationEndsAtBarBoundary() {
        let m = TaskbarSpacing(scale: 0.875,gap: 24)
        XCTAssertEqual(m.barHeight,76)
        XCTAssertEqual(RectangleGapCoordinator.requiredGap(barHeight: m.barHeight,bottomInsets: [0]),76)
        let display = CGRect(x: 0,y: 0,width: 1440,height: 932)
        let area = WorkArea.available(display: display,systemVisible: display,barHeight: m.barHeight)
        XCTAssertEqual(area.maxY,display.maxY-m.barHeight)
    }
}
