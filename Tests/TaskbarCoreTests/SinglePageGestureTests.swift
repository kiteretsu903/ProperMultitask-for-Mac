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
    func testSuccessiveSwipesAdvanceCommittedPageWhileViewportLagsBehind() {
        for direction in [-1,1] {
            var state = ShelfIntent()
            let visible = 3-Double(direction)*0.6
            state.navigate(to:3,pages:8,visual:visible)
            for destination in [3+direction,3+2*direction] {
                let start = state.offset
                let token = state.beginGesture(visual:start,fromPage:state.target)
                state.updateGesture(token,offset:start+Double(direction)*0.109,pages:8)
                XCTAssertEqual(state.offset,start+Double(direction)*0.109,accuracy:1e-9)
                state.endGesture(token,velocity:0,cancelled:false,pages:8)
                XCTAssertEqual(state.target,destination)
                XCTAssertTrue(state.gestureBounds(pages:8).contains(state.offset))
            }
        }
    }
    func testChainedGestureCancellationAndReversalReturnToCommittedPage() {
        for cancelled in [true,false] {
            var state = ShelfIntent()
            state.navigate(to:1,pages:4,visual:0.6)
            let token = state.beginGesture(visual:state.offset,fromPage:state.target)
            state.updateGesture(token,offset:0.75,pages:4)
            state.endGesture(token,velocity:-1,cancelled:cancelled,pages:4)
            XCTAssertEqual(state.target,1)
        }
    }
    func testReverseSwipeCanCommitEvenWhenViewportReachesScreenEdge() {
        for (target,visible,delta,destination) in [(1,0.03,-0.15,0),(2,2.97,0.15,3)] {
            var state = ShelfIntent()
            state.navigate(to:target,pages:4,visual:visible)
            let token = state.beginGesture(visual:visible,fromPage:state.target)
            state.updateGesture(token,offset:visible+delta,pages:4)
            XCTAssertEqual(state.offset,Double(destination))
            state.endGesture(token,velocity:0,cancelled:false,pages:4)
            XCTAssertEqual(state.target,destination)
        }
    }
    func testPartialPullbackWhileApproachingOutermostPageDoesNotTurnBack() {
        for (target,visible,direction) in [(0,0.5,-1.0),(3,2.5,1.0)] {
            var state = ShelfIntent()
            state.navigate(to:target,pages:4,visual:visible)
            let token = state.beginGesture(visual:visible,fromPage:state.target)
            state.updateGesture(token,offset:visible+direction*0.30,pages:4)
            state.updateGesture(token,offset:visible+direction*0.15,pages:4)
            state.endGesture(token,velocity:0,cancelled:false,pages:4)
            XCTAssertEqual(state.target,target)
        }
    }
}
