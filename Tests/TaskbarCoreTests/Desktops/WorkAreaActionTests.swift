import XCTest
@testable import TaskbarCore

final class WorkAreaActionTests: XCTestCase {
    let id = WindowIdentity(pid: 10,launched: 1,windowID: 2)
    let visible = CGRect(x: -1440,y: 929,width: 1440,height: 900)
    var small: CGRect { CGRect(x: -1340,y: 1100,width: 700,height: 450) }
    func testFillRequiresSizeTransitionAndExpires() {
        var a = WorkAreaActions()
        a.observe(id,frame: visible,visible: visible,now: 0)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 0.5),"Startup overlap grants no correction ownership")
        a.observe(id,frame: small,visible: visible,now: 0.6)
        a.observe(id,frame: visible,visible: visible,now: 1)
        XCTAssertTrue(a.shouldCorrect(id,frame: visible,now: 1.5))
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 3))
        a.consume(id)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 1.5))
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
        let moved = CGRect(x: small.minX,y: visible.maxY-small.height,width: small.width,height: small.height)
        let resized = CGRect(x: -1300,y: visible.maxY-390,width: 610,height: 390)
        for (name,frame) in [("position-only move",moved),("ordinary resize",resized)] {
            var actions = WorkAreaActions()
            actions.observe(id,frame: small,visible: visible,now: 0)
            actions.observe(id,frame: frame,visible: visible,now: 1)
            XCTAssertFalse(actions.shouldCorrect(id,frame: frame,now: 1.5),name)
        }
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
    func testOuterMarginsStaySymmetricWhenCapsuleSpacingDiffers() {
        // Current small/large sizes and outer-margin boundaries; capsule spacing is independent.
        for (scale,gap) in [(0.7,0.0),(0.7,24.0),(1.25,1.0),(1.75,24.0)] {
            let regular = TaskbarSpacing(scale: scale,gap: gap,spacing: 0)
            let wider = TaskbarSpacing(scale: scale,gap: gap,spacing: 16)
            XCTAssertNotEqual(wider.spacing,regular.spacing)
            XCTAssertEqual(wider.barHeight,regular.barHeight)
            XCTAssertEqual(wider.controlY,gap)
            XCTAssertEqual(wider.barHeight-wider.controlY-wider.controlHeight,gap,accuracy: 1e-9)
            XCTAssertEqual(wider.leadingInset,gap)
            XCTAssertEqual(wider.trailingInset,wider.leadingInset)
        }
    }
    func testWorkAreaReservationUsesCurrentSmallestSizeAndOuterMargins() {
        let m = TaskbarSpacing(scale: 0.7,gap: 24,spacing: 16)
        XCTAssertEqual(m.barHeight,70.4,accuracy:1e-9)
        for (insets,expected) in [([0.0,80.0],71.0),([80.0],0.0),([3.0],68.0)] {
            XCTAssertEqual(RectangleGapCoordinator.requiredGap(barHeight: m.barHeight,bottomInsets: insets),expected)
        }
        let display = CGRect(x: 0,y: 0,width: 1440,height: 932)
        let area = WorkArea.available(display: display,systemVisible: display,barHeight: m.barHeight)
        XCTAssertEqual(area.maxY,display.maxY-m.barHeight,accuracy:1e-9)
    }
}
