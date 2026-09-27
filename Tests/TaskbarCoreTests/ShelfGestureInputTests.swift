import XCTest
@testable import TaskbarCore

final class ShelfGestureInputTests: XCTestCase {
    func testHorizontalLockPreservesAllStartupDisplacement() {
        var input = ShelfGestureInput(timestamp: 1)
        var displacement = 0.0
        for step in 1...10 { displacement += input.update(dx: -1,dy: 0.1,width: 1000,timestamp: 1+Double(step)/120) }
        XCTAssertEqual(input.axis,.horizontal)
        XCTAssertEqual(displacement,0.01,accuracy: 1e-10)
    }
    func testSmallVerticalNoiseDoesNotPermanentlyRejectHorizontalIntent() {
        var input = ShelfGestureInput(timestamp: 1)
        _ = input.update(dx: 1,dy: 2,width: 1000,timestamp: 1.01)
        XCTAssertEqual(input.axis,.pending)
        XCTAssertEqual(input.update(dx: -8,dy: 0,width: 1000,timestamp: 1.02),0.007,accuracy: 1e-10)
        XCTAssertEqual(input.axis,.horizontal)
    }
    func testVerticalAndAmbiguousDiagonalYieldWithoutPaging() {
        for delta in [(1.0,6.0),(3.0,3.0)] {
            var input = ShelfGestureInput(timestamp: 0)
            for index in 1...20 {
                XCTAssertEqual(input.update(dx: delta.0,dy: delta.1,width: 1000,timestamp: Double(index)/100),0)
            }
            XCTAssertEqual(input.axis,.vertical)
        }
    }
    func testVelocityIsIndependentOfSamplingRateAndDeliveryBacklog() {
        for rate in [60.0,120.0,240.0] {
            // Delivery may be delayed/batched; only original event times enter this API.
            var input = ShelfGestureInput(timestamp: 0)
            for step in 1...Int(rate/5) {
                _ = input.update(dx: -1000/rate,dy: 0,width: 1000,timestamp: Double(step)/rate)
            }
            XCTAssertEqual(input.releaseVelocity(timestamp: 0.2),1,accuracy: 1e-8)
        }
    }
    func testPauseDuplicateAndInvalidTimesDoNotInventFlick() {
        var input = ShelfGestureInput(timestamp: 1)
        _ = input.update(dx: -30,dy: 0,width: 1000,timestamp: 1.01)
        XCTAssertEqual(input.releaseVelocity(timestamp: 1.2),0)
        var duplicate = ShelfGestureInput(timestamp: 1)
        _ = duplicate.update(dx: -100,dy: 0,width: 1000,timestamp: 1)
        XCTAssertEqual(duplicate.releaseVelocity(timestamp: 1),0)
        XCTAssertEqual(duplicate.releaseVelocity(timestamp: .nan),0)
        XCTAssertEqual(duplicate.releaseVelocity(timestamp: 0.9),0)
    }
    func testFastPullbackCancelsOnEitherSideWithoutCrossingOrigin() {
        for direction in [-1.0,1.0] {
            for velocity in [0.59,0.8,3.0] {
                var state = ShelfIntent()
                let token = state.beginGesture(visual: 3)
                state.updateGesture(token,offset: 3+direction*0.45,pages: 8)
                state.endGesture(token,velocity: -direction*velocity,cancelled: false,pages: 8)
                XCTAssertEqual(state.target,3)
            }
        }
    }
    func testShortFlickCommitsButTinyJitterDoesNot() {
        for direction in [-1.0,1.0] {
            for (distance,expected) in [(0.01,3),(0.08,3+Int(direction)),(0.4,3+Int(direction))] {
                var state = ShelfIntent()
                let token = state.beginGesture(visual: 3)
                state.updateGesture(token,offset: 3+direction*distance,pages: 8)
                state.endGesture(token,velocity: direction*2,cancelled: false,pages: 8)
                XCTAssertEqual(state.target,expected)
            }
        }
    }
    func testLongFrameConsumesActualElapsedTime() {
        var one = ShelfPageMotion(position: 0,target: 1), many = one
        one.advance(seconds: 0.25)
        for _ in 0..<30 { many.advance(seconds: 1.0/120) }
        XCTAssertEqual(one.position,many.position,accuracy: 1e-10)
        XCTAssertEqual(one.velocity,many.velocity,accuracy: 1e-10)
        one.advance(seconds: .nan)
        XCTAssertTrue(one.position.isFinite)
    }
    func testBoundaryBrakingPreservesIncomingVelocityAndApproachesWithoutClamp() {
        for direction in [-1.0,1.0] {
            var motion = ShelfPageMotion(position: 3+direction*0.98,velocity: direction*6,target: 3+direction,bounds: 2...4)
            XCTAssertEqual(motion.velocity,direction*6)
            motion.advance(seconds: 1.0/120)
            XCTAssertTrue((2...4).contains(motion.position))
            XCTAssertGreaterThan(abs(motion.position-motion.target),0)
            XCTAssertGreaterThan(motion.velocity*direction,0)
            XCTAssertLessThan(abs(motion.velocity),6)
            for _ in 0..<60 { motion.advance(seconds: 1.0/120) }
            XCTAssertTrue(motion.settled)
        }
    }
    func testIndexMatchesActiveMembershipAndIgnoresOrphans() throws {
        var tree = ShelfArrangement(root: ["a","folder:one","b"],folders: [
            "folder:one":.init(name: "One",apps: ["c","missing"]),
            "folder:orphan":.init(name: "Orphan",apps: ["a","z"])])
        for change in [ShelfArrangement.Change.rename("folder:one","Renamed"),.move("c",folder: nil,index: 0),.dissolve("folder:one")] {
            let index = ShelfArrangementIndex(tree)
            for id in ["a","b","c","missing","z"] { XCTAssertEqual(index.parents[id],tree.parent(of: id)) }
            for (position,id) in tree.root.enumerated() { XCTAssertEqual(index.rootPositions[id],position) }
            try tree.apply(change)
        }
    }
    func testNormalizedQueryPreservesUnicodeRanking() {
        let keys = ["Café","ＡＢＣ","浏览器"].map(ShelfSearch.normalize)
        for query in ["CAFÉ","ab","览",""] {
            XCTAssertEqual(ShelfSearch.rank(query: query,keys: keys),ShelfSearch.rank(normalizedQuery: ShelfSearch.normalize(query),keys: keys))
        }
    }
}
