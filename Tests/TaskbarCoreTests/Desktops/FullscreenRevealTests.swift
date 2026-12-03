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
        XCTAssertTrue(s.update(autoHide: true,atEdge: true,interacting: false,now: 0,delay: 0))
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
        s.resetDwell()
        XCTAssertFalse(s.update(autoHide: true,atEdge: true,interacting: false,now: 5,delay: 0.3))
        XCTAssertTrue(s.update(autoHide: true,atEdge: true,interacting: false,now: 5.31,delay: 0.3))
        for (input,expected) in [(-1.0,0.0),(8,3),(.nan,0),(.infinity,0)] {
            XCTAssertEqual(FullscreenReveal.boundedDelay(input),expected)
        }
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
}
