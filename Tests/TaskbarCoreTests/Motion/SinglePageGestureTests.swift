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

    func testProgrammaticNavigateCancelledEndAndDuplicateEndInvalidateActiveGestureToken() {
        // Programmatic navigate invalidates an active gesture token.
        var navState = ShelfIntent(); navState.page = 1; navState.target = 1; navState.offset = 1
        let navToken = navState.beginGesture(visual: 1)
        navState.updateGesture(navToken, offset: 1.4, pages: 8)
        navState.navigate(to: 5, pages: 8, visual: 5)
        navState.updateGesture(navToken, offset: 0.2, pages: 8)
        XCTAssertEqual(navState.offset, 5)
        XCTAssertEqual(navState.target, 5)

        // Duplicate late endGesture is ignored.
        var dupState = ShelfIntent(); dupState.page = 2; dupState.target = 2; dupState.offset = 2
        let dupToken = dupState.beginGesture(visual: 2)
        dupState.updateGesture(dupToken, offset: 2.6, pages: 8)
        dupState.endGesture(dupToken, velocity: 2.0, cancelled: false, pages: 8)
        let settledTarget = dupState.target
        let epochAfterEnd = dupState.navigationEpoch
        dupState.endGesture(dupToken, velocity: -5.0, cancelled: false, pages: 8)
        XCTAssertEqual(dupState.target, settledTarget)
        XCTAssertEqual(dupState.navigationEpoch, epochAfterEnd)

        // Cancelled endGesture blocks trailing updates.
        var cancelState = ShelfIntent(); cancelState.page = 4; cancelState.target = 4; cancelState.offset = 4
        let cancelToken = cancelState.beginGesture(visual: 4)
        cancelState.updateGesture(cancelToken, offset: 4.5, pages: 8)
        cancelState.endGesture(cancelToken, velocity: 2.0, cancelled: true, pages: 8)
        let settledOffset = cancelState.offset
        XCTAssertEqual(cancelState.target, 4)
        cancelState.updateGesture(cancelToken, offset: 5.0, pages: 8)
        XCTAssertEqual(cancelState.offset, settledOffset)
    }
}
