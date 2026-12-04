import XCTest
@testable import TaskbarCore

final class ShelfBrowseEdgeTests: XCTestCase {
    func testOnlyFreshSettledOutwardInputChoosesAnAdjacentMode() {
        let homeFirst = ShelfBrowseEdgeOrigin(mode:.custom,page:0,pages:3,settled:true)
        let homeLast = ShelfBrowseEdgeOrigin(mode:.custom,page:2,pages:3,settled:true)
        XCTAssertNil(homeFirst.neighbor(for:-0.1),"Home has no previous mode")
        XCTAssertNil(homeFirst.neighbor(for:0.1),"An internal page gesture keeps page ownership")
        XCTAssertEqual(homeLast.neighbor(for:0.1),.categories)
        XCTAssertNil(ShelfBrowseEdgeOrigin(mode:.custom,page:2,pages:3,settled:false).neighbor(for:0.1))
        let categories = ShelfBrowseEdgeOrigin(mode:.categories,page:0,pages:1,settled:true)
        XCTAssertEqual(categories.neighbor(for:-0.1),.custom)
        XCTAssertEqual(categories.neighbor(for:0.1),.list)
        let list = ShelfBrowseEdgeOrigin(mode:.list,page:0,pages:1,settled:true)
        XCTAssertEqual(list.neighbor(for:-0.1),.categories)
        XCTAssertNil(list.neighbor(for:0.1),"List does not wrap to Home")
    }

    func testOneGestureCannotChangeOwnersWhenItReachesAnEdgeOrReverses() {
        var paging = ShelfBrowseGestureOwner(origin:.init(mode:.categories,page:1,pages:3,settled:true))
        XCTAssertEqual(paging.claim(axis:.pending,displacement:0),.pending)
        XCTAssertEqual(paging.claim(axis:.horizontal,displacement:0.1),.pages)
        XCTAssertEqual(paging.claim(axis:.horizontal,displacement:1),.pages)
        var outward = ShelfBrowseGestureOwner(origin:.init(mode:.categories,page:0,pages:1,settled:true))
        XCTAssertEqual(outward.claim(axis:.horizontal,displacement:-0.1),.mode(.custom))
        XCTAssertEqual(outward.claim(axis:.horizontal,displacement:0.5),.mode(.custom))
        var vertical = ShelfBrowseGestureOwner(origin:.init(mode:.list,page:0,pages:1,settled:true))
        XCTAssertEqual(vertical.claim(axis:.vertical,displacement:0),.vertical)
        XCTAssertEqual(vertical.claim(axis:.horizontal,displacement:-0.5),.vertical)
        var blocked = ShelfBrowseGestureOwner(origin:nil)
        XCTAssertEqual(blocked.claim(axis:.horizontal,displacement:0.2),.pages)
    }

    private func transition() -> ShelfBrowseEdgeTransition {
        .init(epoch:7,source:.categories,target:.list,
              sourceBookmark:.init(page:2,focus:"category:A"),
              targetBookmark:.init(page:0,focus:"app:Z",listOffset:820))
    }
    func testPreviewKeepsBookmarksAndCommitsExactlyOnceWithItsOwnEpoch() {
        var value = transition()
        value.update(displacement:0.11)
        XCTAssertEqual(value.progress,0.11/ShelfBrowseMotion.span,accuracy:0.000001)
        XCTAssertEqual(value.sourceBookmark,.init(page:2,focus:"category:A"))
        XCTAssertEqual(value.targetBookmark,.init(page:0,focus:"app:Z",listOffset:820))
        XCTAssertNil(value.finish(epoch:6,velocity:0,cancelled:false))
        XCTAssertFalse(value.finished,"An old completion cannot consume the current session")
        XCTAssertEqual(value.finish(epoch:7,velocity:0,cancelled:false),.list)
        XCTAssertNil(value.finish(epoch:7,velocity:0,cancelled:false))
        value.update(displacement:-1)
        XCTAssertEqual(value.progress,0.11/ShelfBrowseMotion.span,accuracy:0.000001)
    }

    func testPlanarTrackingDiscardsOvershootAndReversesImmediately() {
        for (source,target,direction) in [(ShelfBrowseMode.categories,ShelfBrowseMode.list,1.0),(.categories,.custom,-1.0)] {
            var edge = ShelfBrowseEdgeTransition(epoch:1,source:source,target:target,
                sourceBookmark:.init(page:0,focus:nil),targetBookmark:.init(page:0,focus:nil))
            edge.update(displacement:direction*10)
            XCTAssertEqual(edge.progress,1)
            edge.update(displacement:-direction*0.01)
            XCTAssertEqual(edge.progress,1-0.01/ShelfBrowseMotion.span,accuracy:1e-9)
            edge.update(displacement:-direction*10)
            edge.update(displacement:direction*0.01)
            XCTAssertEqual(edge.progress,0.01/ShelfBrowseMotion.span,accuracy:1e-9)
            let p = edge.progress
            let outgoing = ShelfBrowseMotion.pose(progress:p,incoming:false,reduced:false)
            let incoming = ShelfBrowseMotion.pose(progress:p,incoming:true,reduced:false)
            XCTAssertEqual(outgoing.x*ShelfBrowseMotion.span,0.01,accuracy:1e-9)
            XCTAssertEqual(outgoing.x-incoming.x,1,accuracy:1e-9)
        }
        for p in [0.0,0.25,0.5,0.75,1] {
            let out = ShelfBrowseMotion.pose(progress:p,incoming:false,reduced:true)
            let incoming = ShelfBrowseMotion.pose(progress:p,incoming:true,reduced:true)
            XCTAssertEqual(out.x,0); XCTAssertEqual(incoming.x,0)
            XCTAssertEqual(out.blur,0); XCTAssertEqual(incoming.blur,0)
        }
    }

    func testReversalShortDragCancellationAndFlickUseThePagingReleasePolicy() {
        var pullback = transition(); pullback.update(displacement:0.15); pullback.update(displacement:-0.2)
        XCTAssertEqual(pullback.progress,0)
        XCTAssertNil(pullback.finish(epoch:7,velocity:-2,cancelled:false),"Reversal cannot choose the other adjacent mode")
        var short = transition(); short.update(displacement:0.02)
        XCTAssertNil(short.finish(epoch:7,velocity:0,cancelled:false))
        var flick = transition(); flick.update(displacement:0.025)
        XCTAssertEqual(flick.finish(epoch:7,velocity:2,cancelled:false),.list)
        var reversing = transition(); reversing.update(displacement:0.2)
        XCTAssertNil(reversing.finish(epoch:7,velocity:-1,cancelled:false))
        var cancelled = transition(); cancelled.update(displacement:0.5)
        XCTAssertNil(cancelled.finish(epoch:7,velocity:3,cancelled:true))
    }
}
