import XCTest
@testable import TaskbarCore

final class FullscreenRevealTests: XCTestCase {
    func testStationaryEdgeDwellAndCancelBeforeDelay() {
        var s = FullscreenReveal()
        XCTAssertFalse(s.update(autoHide: true,atEdge: false,interacting: false,now: 0,delay: 0.6))
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 1,delay: 0.6))
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 1.5,delay: 0.6))
        XCTAssertFalse(s.update(autoHide: true,atEdge: false,interacting: false,now: 1.55,delay: 0.6))
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 2,delay: 0.6))
        XCTAssertTrue(s.update(autoHide: true,atEdge: true,interacting: false,now: 2.61,delay: 0.6))
    }
    func testPreviewAndBarInteractionKeepRevealedAndLeaveGraceCancels() {
        var s = FullscreenReveal()
        s.update(autoHide: true,atEdge: true,interacting: false,now: 0,delay: 0)
        XCTAssertTrue(s.update(autoHide: true,atEdge: true,interacting: false,now: 0.01,delay: 0))
        XCTAssertTrue(s.update(autoHide: true,atEdge: false,interacting: true,now: 5,delay: 0))
        XCTAssertTrue(s.update(autoHide: true,atEdge: false,interacting: false,now: 6,delay: 0))
        XCTAssertTrue(s.update(autoHide: true,atEdge: false,interacting: true,now: 6.2,delay: 0))
        XCTAssertTrue(s.update(autoHide: true,atEdge: false,interacting: false,now: 7,delay: 0))
        XCTAssertFalse(s.update(autoHide: true,atEdge: false,interacting: false,now: 7.31,delay: 0))
    }
    func testCustomDelayAndResetWhenFullscreenEnds() {
        var s = FullscreenReveal()
        s.update(autoHide: true,atEdge: true,interacting: false,now: 0,delay: 2)
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 1.9,delay: 2))
        XCTAssertTrue(s.update(autoHide: true,atEdge: true,interacting: false,now: 2.1,delay: 2))
        XCTAssertFalse(s.update(autoHide: false,atEdge: true,interacting: true,now: 3,delay: 2))
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 4,delay: 2))
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 4.5,delay: 2))
    }
    func testDisplaysHaveIndependentDwell() {
        var first = FullscreenReveal(), second = FullscreenReveal()
        first.update(autoHide: true,atEdge: true,interacting: false,now: 0,delay: 0.6)
        second.update(autoHide: true,atEdge: false,interacting: false,now: 0,delay: 0.6)
        XCTAssertTrue(first.update(autoHide: true,atEdge: true,interacting: false,now: 1,delay: 0.6))
        XCTAssertFalse(second.update(autoHide: true,atEdge: false,interacting: false,now: 1,delay: 0.6))
    }
    func testChangedDelayRestartsPendingDwell() {
        var s = FullscreenReveal()
        s.update(autoHide: true,atEdge: true,interacting: false,now: 0,delay: 2)
        s.resetDwell()
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 1,delay: 0.3))
        XCTAssertTrue(s.update(autoHide: true,atEdge: true,interacting: false,now: 1.31,delay: 0.3))
    }
    func testBoundsAndInvalidPreferences() {
        XCTAssertEqual(FullscreenReveal.boundedDelay(-1),0)
        XCTAssertEqual(FullscreenReveal.boundedDelay(8),3)
        XCTAssertEqual(FullscreenReveal.boundedDelay(.nan),0)
        XCTAssertEqual(FullscreenReveal.boundedDelay(.infinity),0)
    }
    func testZeroDelayRevealsOnFirstEdgeObservation() {
        var state = FullscreenReveal()
        XCTAssertEqual(FullscreenReveal.defaultDelay,0)
        XCTAssertTrue(state.update(autoHide: true,atEdge: true,interacting: false,now: 0,delay: 0))
    }
    func testEnablingDesktopAutoHideKeepsBarOpenDuringInteraction() {
        var state = FullscreenReveal()
        XCTAssertTrue(state.update(autoHide: true,atEdge: false,interacting: true,
                                   keepVisibleOnActivation: true,now: 0,delay: 1))
        XCTAssertTrue(state.update(autoHide: true,atEdge: false,interacting: false,now: 1,delay: 1))
        XCTAssertFalse(state.update(autoHide: true,atEdge: false,interacting: false,now: 1.31,delay: 1))
        XCTAssertFalse(state.update(autoHide: true,atEdge: true,interacting: false,now: 2,delay: 1))
        XCTAssertTrue(state.update(autoHide: true,atEdge: true,interacting: false,now: 3.01,delay: 1))
        XCTAssertFalse(state.update(autoHide: false,atEdge: false,interacting: false,now: 4,delay: 1))
    }
    func testSwipeRespondsImmediatelyAndSettlesWithoutOvershoot() {
        XCTAssertGreaterThan(FullscreenSwipe.eased(0.1),0.2)
        XCTAssertGreaterThan(FullscreenSwipe.eased(0.75),0.95)
        XCTAssertLessThan(1-FullscreenSwipe.eased(0.99),0.00002)
        for revealing in [true,false] {
            XCTAssertEqual(FullscreenSwipe.eased(-1,revealing: revealing),0)
            XCTAssertEqual(FullscreenSwipe.eased(2,revealing: revealing),1)
            let values = (0...100).map { FullscreenSwipe.eased(Double($0)/100,revealing: revealing) }
            XCTAssertEqual(values,values.sorted())
        }
        XCTAssertLessThan(FullscreenSwipe.eased(0.25,revealing: false),0.05)
        XCTAssertLessThan(FullscreenSwipe.eased(0.01,revealing: false),0.00002)
    }
}
