import XCTest
@testable import TaskbarCore

final class SinglePageGestureTests: XCTestCase {
    func testHandoffFadesOnlyWhileTheFingerKeepsMovingForward() {
        for sign in [1.0,-1.0] {
            var input = ShelfGestureInput(timestamp:0)
            let first = input.update(dx:-10*sign,dy:0,width:1000,timestamp:0)
            let motion = ShelfPageMotion(position:1,velocity:5*sign,target:1+sign)
            input.continuePaging(from:motion,delta:first,timestamp:0)
            XCTAssertEqual(first,0.01*sign)
            var paused = input
            XCTAssertEqual(paused.update(dx:0,dy:0,width:1000,timestamp:0.008),0)
            XCTAssertEqual(paused.update(dx:-10*sign,dy:0,width:1000,timestamp:0.016),first)
            var reversed = input
            XCTAssertEqual(reversed.update(dx:10*sign,dy:0,width:1000,timestamp:0.008),-first)
            XCTAssertEqual(reversed.update(dx:-10*sign,dy:0,width:1000,timestamp:0.016),first)
            let next = input.update(dx:-10*sign,dy:0,width:1000,timestamp:0.008)
            XCTAssertGreaterThan(abs(next),abs(first))
            XCTAssertLessThan(abs(next),2*abs(first))
            XCTAssertEqual(input.rawPosition,2*first,accuracy:1e-9)
            XCTAssertEqual(input.releaseVelocity(timestamp:0.016),sign*1.25,accuracy:1e-9)
            XCTAssertEqual(input.update(dx:-10*sign,dy:0,width:1000,timestamp:0.1),first)
        }
    }

    func testChainedPagingTracksTheViewportInsteadOfQueuingDestinations() {
        func release(_ start: Double, target: Int, travel: Double, velocity: Double) -> Int {
            var state = ShelfIntent()
            let token = state.beginGesture(visual:start,fromPage:target)
            state.updateGesture(token,offset:start+travel,pages:10)
            state.endGesture(token,velocity:velocity,cancelled:false,pages:10)
            XCTAssertTrue(state.gestureBounds(pages:10).contains(Double(state.target)))
            return state.target
        }
        XCTAssertEqual(release(0.28,target:1,travel:0.2,velocity:2),1)
        XCTAssertEqual(release(0.68,target:1,travel:0.2,velocity:2.5),2)
        XCTAssertEqual(release(0.68,target:1,travel:0.2,velocity:0),1)
        XCTAssertEqual(release(2.8,target:4,travel:-0.25,velocity:-2),2)
        XCTAssertEqual(release(2.2,target:1,travel:0.25,velocity:2),3)
        XCTAssertEqual(release(2.2,target:3,travel:0.01,velocity:0),2)
    }

    func testFirstEventFlickKeepsItsStartAnchorAndDecaysOnPause() {
        var input = ShelfGestureInput(timestamp:0)
        _ = input.update(dx:-40,dy:0,width:1000,timestamp:0)
        _ = input.update(dx:-20,dy:0,width:1000,timestamp:0)
        let velocity = input.releaseVelocity(timestamp:0.02)
        XCTAssertEqual(velocity,3,accuracy:1e-9)
        XCTAssertEqual(ShelfSwipeDecision.step(distance:input.rawPosition,velocity:velocity),1)
        XCTAssertEqual(input.releaseVelocity(timestamp:0.06),1,accuracy:1e-9)
    }

    func testBurstAndCoalescedInputPreserveDistanceAndUseLastTurn() {
        var input = ShelfGestureInput(timestamp:0)
        XCTAssertEqual(input.update(dx:-2,dy:0,width:1000,timestamp:0.001),0)
        XCTAssertEqual(input.update(dx:-198,dy:0,width:1000,timestamp:0.01),0.2)
        XCTAssertEqual(input.update(dx:-100,dy:0,width:1000,timestamp:0.01),0.1)
        XCTAssertEqual(input.rawPosition,0.3,accuracy:1e-9)
        XCTAssertEqual(input.releaseVelocity(timestamp:0.02),ShelfGestureInput.maximumPagesPerSecond)
        _ = input.update(dx:1,dy:0,width:1000,timestamp:0.03)
        XCTAssertEqual(input.releaseVelocity(timestamp:0.03),ShelfGestureInput.maximumPagesPerSecond)
        _ = input.update(dx:29,dy:0,width:1000,timestamp:0.04)
        XCTAssertEqual(input.releaseVelocity(timestamp:0.04),-1,accuracy:1e-9)
        XCTAssertEqual(input.releaseVelocity(timestamp:0.13),0)
    }

    func testOuterPullSaturatesReversesAndHandsOffExcess() {
        for sign in [-1.0,1.0] {
            var bounce = ShelfOuterEdgeBounce(direction:sign)
            bounce.update(displacement:sign*10)
            let peak = bounce.offset
            XCTAssertLessThan(peak,ShelfOuterEdgeBounce.maxOffset)
            bounce.update(displacement:-sign*0.01)
            XCTAssertLessThan(bounce.offset,peak)
            var resumed = ShelfOuterEdgeBounce(direction:sign,initialOffset:bounce.offset)
            XCTAssertEqual(resumed.offset,bounce.offset,accuracy:1e-9)
            let motion = resumed.releaseMotion(rawVelocity:-sign*4)
            let timeline = ShelfPageTimeline(motion:motion,maximumOffset:ShelfOuterEdgeBounce.maxOffset)
            let positions = timeline.states.map { $0.position*sign }
            XCTAssertGreaterThan(timeline.motion(at:0).position*sign,0)
            XCTAssertTrue(zip(positions,positions.dropFirst()).allSatisfy { $0 >= $1 })
            XCTAssertEqual(positions.last,0)
            let half = bounce.offset/2
            XCTAssertEqual(resumed.update(displacement:-sign*half),0)
            XCTAssertEqual(resumed.offset,half,accuracy:1e-9)
            XCTAssertEqual(resumed.update(displacement:-sign*(half+0.1)),-sign*0.1,accuracy:1e-9)
            XCTAssertEqual(bounce.update(displacement:-sign*0.37),-sign*0.1,accuracy:1e-9)
            XCTAssertEqual(bounce.offset,0)
        }
    }

    func testSinglePageSpringSettlesMonotonically() {
        let singleOmega = ShelfPageMotion.pagingOmega(forSpan:1)
        XCTAssertEqual(singleOmega,ShelfPageMotion.pagingBaseOmega,accuracy:1e-9)
        XCTAssertEqual(ShelfPageMotion.pagingOmega(forSpan:0.25),ShelfPageMotion.pagingBaseOmega,accuracy:1e-9)
        let twoPageOmega = ShelfPageMotion.pagingOmega(forSpan:2)
        let fourPageOmega = ShelfPageMotion.pagingOmega(forSpan:4)
        let distantOmega = ShelfPageMotion.pagingOmega(forSpan:12)
        XCTAssertLessThan(twoPageOmega,singleOmega)
        XCTAssertLessThan(fourPageOmega,twoPageOmega)
        XCTAssertEqual(distantOmega,ShelfPageMotion.pagingMinimumOmega,accuracy:1e-9)

        let timeline = ShelfPageTimeline(motion:ShelfPageMotion(position:0,target:1,omega:singleOmega),maximumOffset:1)
        XCTAssertLessThan(timeline.motion(at:0.05).position,1.0/3)
        XCTAssertLessThan(timeline.duration,0.70)
        let positions = timeline.states.map(\.position)
        XCTAssertTrue(zip(positions,positions.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertEqual(positions.last,1)

        let multiTimeline = ShelfPageTimeline(motion:ShelfPageMotion(position:0,target:4,omega:fourPageOmega),maximumOffset:4)
        let multiPositions = multiTimeline.states.map(\.position)
        XCTAssertTrue(zip(multiPositions,multiPositions.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertEqual(multiPositions.last,4)
    }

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
        edge.update(displacement:0.40)
        XCTAssertEqual(edge.unsignedTravel,0.40,accuracy:0.0001)
        edge.update(displacement:0.60)
        XCTAssertEqual(edge.unsignedTravel,ShelfBrowseMotion.span,accuracy:0.0001)
        edge.update(displacement:0.50)
        XCTAssertEqual(edge.unsignedTravel,ShelfBrowseMotion.span,accuracy:0.0001)
        edge.update(displacement:-0.05)
        XCTAssertEqual(edge.unsignedTravel,ShelfBrowseMotion.span-0.05,accuracy:0.0001,"Pullback from full travel must respond 1:1 immediately")

        for step in 0...10 {
            let p = Double(step)/10
            let outPose = ShelfBrowseMotion.pose(progress:p,incoming:false,reduced:false)
            let inPose = ShelfBrowseMotion.pose(progress:p,incoming:true,reduced:false)
            XCTAssertEqual(outPose.x-inPose.x,1,accuracy:1e-9,"Outgoing and incoming scenes maintain full unit separation")
            XCTAssertTrue((ShelfBrowseMotion.recessionScale...1).contains(outPose.scale))
            XCTAssertTrue((ShelfBrowseMotion.recessionScale...1).contains(inPose.scale))
            XCTAssertTrue((ShelfBrowseMotion.edgeOpacity...1).contains(outPose.opacity))
            XCTAssertTrue((ShelfBrowseMotion.edgeOpacity...1).contains(inPose.opacity))
            XCTAssertTrue((0...1).contains(outPose.tilt))
            XCTAssertTrue((0...1).contains(inPose.tilt))
            let reducedIn = ShelfBrowseMotion.pose(progress:p,incoming:true,reduced:true)
            XCTAssertEqual(reducedIn.x,0)
            XCTAssertEqual(reducedIn.scale,1)
            XCTAssertEqual(reducedIn.tilt,0)
        }
        XCTAssertEqual(ShelfBrowseMotion.pose(progress:0,incoming:false,reduced:false).tilt,0)
        XCTAssertEqual(ShelfBrowseMotion.pose(progress:1,incoming:true,reduced:false).tilt,0)
        XCTAssertEqual(ShelfBrowseMotion.chromeOpacity(progress:0,incoming:true),0)
        XCTAssertEqual(ShelfBrowseMotion.chromeOpacity(progress:1,incoming:true),1)
        XCTAssertEqual(ShelfBrowseMotion.chromeOpacity(progress:1,incoming:false),0)

        let releaseSpring = ShelfPageTimeline(
            motion:ShelfPageMotion(position:0.15,velocity:ShelfBrowseMotion.maximumReleaseVelocity,target:ShelfBrowseMotion.span,
                                   bounds:0...ShelfBrowseMotion.span,omega:ShelfBrowseMotion.springOmega),
            maximumOffset:ShelfBrowseMotion.span
        )
        let releasePositions = releaseSpring.states.map(\.position)
        XCTAssertTrue(zip(releasePositions,releasePositions.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertEqual(releasePositions.last,ShelfBrowseMotion.span)

        var forwardTaken = ShelfBrowseEdgeTransition(source:.custom,target:.categories,travel:0.7)
        forwardTaken.update(displacement:-0.05)
        XCTAssertEqual(forwardTaken.finish(velocity:0),.categories)
        forwardTaken.update(displacement:-0.20)
        XCTAssertNil(forwardTaken.finish(velocity:-1.0))

        var backwardTaken = ShelfBrowseEdgeTransition(source:.categories,target:.custom,travel:0.7)
        backwardTaken.update(displacement:0.25)
        XCTAssertNil(backwardTaken.finish(velocity:1.0))
        var backwardCommit = ShelfBrowseEdgeTransition(source:.categories,target:.custom,travel:0.7)
        backwardCommit.update(displacement:-0.25)
        XCTAssertEqual(backwardCommit.finish(velocity:-1.0),.custom)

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
