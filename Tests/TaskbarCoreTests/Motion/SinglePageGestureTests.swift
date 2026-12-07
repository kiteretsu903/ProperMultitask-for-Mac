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

    func testBrowseEdgeTopologyPoseOverpullAndOriginEligibility() {
        XCTAssertNil(ShelfBrowseMode.custom.neighbor(step:-1))
        XCTAssertEqual(ShelfBrowseMode.custom.neighbor(step:1),.categories)
        XCTAssertEqual(ShelfBrowseMode.categories.neighbor(step:-1),.custom)
        XCTAssertEqual(ShelfBrowseMode.categories.neighbor(step:1),.list)
        XCTAssertEqual(ShelfBrowseMode.list.neighbor(step:-1),.categories)
        XCTAssertNil(ShelfBrowseMode.list.neighbor(step:1))

        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.categories,from:.custom,pages:5),0)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.list,from:.categories,pages:1),0)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.custom,from:.categories,pages:5),4)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.categories,from:.list,pages:3),2)
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering:.categories,from:.list,pages:1),0)

        let earlyIn = ShelfBrowseMotion.pose(progress:0.05,incoming:true,reduced:false)
        let earlyOut = ShelfBrowseMotion.pose(progress:0.05,incoming:false,reduced:false)
        XCTAssertGreaterThan(earlyIn.opacity,0,"Incoming page should begin fading in immediately without a dead zone")
        XCTAssertLessThan(earlyOut.opacity,1,"Outgoing page should begin fading out immediately")
        XCTAssertGreaterThan(earlyOut.blur,0)

        let overProgress = 1.0+0.04/ShelfBrowseMotion.span
        let overIn = ShelfBrowseMotion.pose(progress:overProgress,incoming:true,reduced:false)
        let overOut = ShelfBrowseMotion.pose(progress:overProgress,incoming:false,reduced:false)
        XCTAssertEqual(overIn.opacity,1,accuracy:0.0001)
        XCTAssertEqual(overIn.blur,0,accuracy:0.0001)
        XCTAssertGreaterThan(overIn.x,0)
        XCTAssertEqual(overOut.opacity,0,accuracy:0.0001)
        XCTAssertGreaterThan(overOut.x,1)

        let reducedIn = ShelfBrowseMotion.pose(progress:0.5,incoming:true,reduced:true)
        XCTAssertEqual(reducedIn.x,0)
        XCTAssertEqual(reducedIn.blur,0)
        XCTAssertGreaterThan(reducedIn.opacity,0)

        var edge = ShelfBrowseEdgeTransition(epoch:1,source:.custom,target:.categories,
                                             sourceBookmark:.init(page:3,focus:nil),targetBookmark:.init(page:0,focus:nil))
        edge.update(displacement:0.20)
        XCTAssertEqual(edge.unsignedTravel,0.20,accuracy:0.0001)
        edge.update(displacement:0.14)
        XCTAssertEqual(edge.unsignedTravel,ShelfBrowseMotion.span,accuracy:0.0001)
        edge.update(displacement:0.50)
        XCTAssertGreaterThan(edge.unsignedTravel,ShelfBrowseMotion.span)
        XCTAssertLessThanOrEqual(edge.unsignedTravel,ShelfBrowseMotion.span+ShelfBrowseMotion.maxOverpull+0.0001)
        let peak = edge.unsignedTravel
        edge.update(displacement:-0.05)
        XCTAssertEqual(edge.unsignedTravel,peak-0.05,accuracy:0.0001,"Pullback after overpull must respond 1:1 immediately")

        let settlingOrigin = ShelfBrowseEdgeOrigin(mode:.custom,targetPage:4,pages:5)
        XCTAssertEqual(settlingOrigin.neighbor(for:0.05),.categories)
        XCTAssertNil(settlingOrigin.neighbor(for:-0.05))
        XCTAssertNil(ShelfBrowseEdgeOrigin(mode:.custom,targetPage:0,pages:5).neighbor(for:-0.05))
        XCTAssertEqual(ShelfBrowseEdgeOrigin(mode:.categories,targetPage:0,pages:3).neighbor(for:-0.05),.custom)
    }
}
