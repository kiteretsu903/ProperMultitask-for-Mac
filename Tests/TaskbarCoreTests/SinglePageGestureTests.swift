import XCTest
@testable import TaskbarCore

final class SinglePageGestureTests: XCTestCase {
    func testHugeDragAndVelocityStayWithinOnePageInBothDirections() {
        for direction in [-1.0,1.0] {
            var state = ShelfIntent(); state.page = 3; state.target = 3; state.offset = 3
            let token = state.beginGesture(visual: 3)
            state.updateGesture(token,offset: 3+direction*100,pages: 8)
            XCTAssertEqual(state.offset,3+direction)
            state.endGesture(token,velocity: direction*100,cancelled: false,pages: 8)
            XCTAssertEqual(state.target,3+Int(direction))
            state.updateGesture(token,offset: 7,pages: 8)
            XCTAssertEqual(state.offset,3+direction,"Late events cannot reuse an ended gesture")
        }
    }
    func testReleaseVelocityCannotCarrySettlePastTheAdjacentPage() {
        for direction in [-1.0,1.0] {
            var motion = ShelfPageMotion(position: 3+direction*0.95,velocity: direction*6,target: 3+direction,bounds: 2...4)
            for _ in 0..<120 {
                motion.advance(seconds: 1.0/120)
                XCTAssertTrue((2...4).contains(motion.position))
            }
            XCTAssertTrue(motion.settled)
        }
    }
    func testReverseDragCancellationAndEdges() {
        var state = ShelfIntent(); state.page = 3; state.target = 3
        let token = state.beginGesture(visual: 3)
        state.updateGesture(token,offset: 100,pages: 8)
        state.updateGesture(token,offset: -100,pages: 8)
        XCTAssertEqual(state.offset,2)
        state.endGesture(token,velocity: -100,cancelled: true,pages: 8)
        XCTAssertEqual(state.target,3)
        for page in [0,7] {
            state.page = page; state.target = page
            let token = state.beginGesture(visual: Double(page))
            state.updateGesture(token,offset: page == 0 ? -100 : 100,pages: 8)
            state.endGesture(token,velocity: page == 0 ? -100 : 100,cancelled: false,pages: 8)
            XCTAssertEqual(state.target,page)
        }
    }
    func testPageCountShrinkingKeepsGestureBoundsValid() {
        var state = ShelfIntent(); state.page = 6; state.target = 6
        let token = state.beginGesture(visual: 6)
        state.updateGesture(token,offset: 100,pages: 1)
        XCTAssertEqual(state.offset,0)
        XCTAssertEqual(state.gestureBounds(pages: 1),0...0)
        state.endGesture(token,velocity: 100,cancelled: false,pages: 1)
        XCTAssertEqual(state.target,0)
    }
    func testNewGestureDuringSettleStartsFromVisiblePage() {
        var state = ShelfIntent(); state.page = 2; state.target = 3; state.offset = 2.9
        let token = state.beginGesture(visual: state.offset)
        XCTAssertEqual(state.gestureStart,3)
        state.updateGesture(token,offset: 100,pages: 8)
        state.endGesture(token,velocity: 100,cancelled: false,pages: 8)
        XCTAssertEqual(state.target,4)
    }
}
