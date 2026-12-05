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
}
