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

    func testBrowseEdgeEntryAndOriginEligibility() {
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.categories,from:.custom,pages:5),0)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.list,from:.categories,pages:1),0)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.custom,from:.categories,pages:5),4)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.categories,from:.list,pages:3),2)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.categories,from:.list,pages:1),0)

        var edge = ShelfBrowseEdgeTransition(source:.custom,target:.categories)
        edge.update(displacement:0.20)
        XCTAssertEqual(edge.unsignedTravel,0.20,accuracy:0.0001)
        edge.update(displacement:0.14)
        XCTAssertEqual(edge.unsignedTravel,ShelfBrowseMotion.span,accuracy:0.0001)
        edge.update(displacement:0.50)
        let peak = edge.unsignedTravel
        XCTAssertGreaterThan(peak,ShelfBrowseMotion.span)
        edge.update(displacement:-0.05)
        XCTAssertEqual(edge.unsignedTravel,peak-0.05,accuracy:0.0001,"Pullback after overpull must respond 1:1 immediately")

        let settlingOrigin = ShelfBrowseEdgeOrigin(mode:.custom,targetPage:4,pages:5)
        XCTAssertEqual(settlingOrigin.neighbor(for:0.05),.categories)
        XCTAssertNil(settlingOrigin.neighbor(for:-0.05))
        XCTAssertNil(ShelfBrowseEdgeOrigin(mode:.custom,targetPage:0,pages:5).neighbor(for:-0.05))
        XCTAssertEqual(ShelfBrowseEdgeOrigin(mode:.categories,targetPage:0,pages:3).neighbor(for:-0.05),.custom)
    }
}
