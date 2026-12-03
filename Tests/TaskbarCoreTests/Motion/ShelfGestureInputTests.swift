import XCTest
@testable import TaskbarCore

final class ShelfGestureInputTests: XCTestCase {
    func testHorizontalLockPreservesAllStartupDisplacement() {
        for width in [712.0,1000.0,1392.0] {
            var input = ShelfGestureInput(timestamp: 1)
            var displacement = 0.0
            for step in 1...10 { displacement += input.update(dx: -1,dy: 0.1,width: width,timestamp: 1+Double(step)/120) }
            XCTAssertEqual(input.axis,.horizontal)
            XCTAssertEqual(displacement,10/width,accuracy: 1e-10)
        }
        var immediate = ShelfGestureInput(timestamp: 0)
        XCTAssertEqual(immediate.update(dx: -2.2,dy: 0.1,width: 1000,timestamp: 0.01),0.0022,accuracy: 1e-9)
        XCTAssertEqual(immediate.axis,.horizontal)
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
    func testBoundaryBrakingPreservesIncomingVelocityAndApproachesWithoutClamp() {
        for direction in [-1.0,1.0] {
            var motion = ShelfPageMotion(position: 3+direction*0.98,velocity: direction*6,target: 3+direction,bounds: 2...4)
            XCTAssertEqual(motion.velocity,direction*6)
            motion.advance(seconds: 1.0/120)
            XCTAssertTrue((2...4).contains(motion.position))
            XCTAssertGreaterThan(abs(motion.position-motion.target),0)
            XCTAssertGreaterThan(motion.velocity*direction,0)
            XCTAssertLessThan(abs(motion.velocity),6)
            for _ in 0..<119 {
                motion.advance(seconds: 1.0/120)
                XCTAssertTrue((2...4).contains(motion.position))
            }
            XCTAssertTrue(motion.settled)
        }
    }
    func testIndexMatchesActiveMembershipAndIgnoresOrphans() throws {
        var tree = ShelfArrangement(root: ["a","folder:one","b"],folders: [
            "folder:one":.init(name: "One",apps: ["c","missing"]),
            "folder:orphan":.init(name: "Orphan",apps: ["a","z"])])
        let cases: [(ShelfArrangement.Change?,[String:String],[String:Int])] = [
            (nil,["c":"folder:one","missing":"folder:one"],["a":0,"folder:one":1,"b":2]),
            (.rename("folder:one","Renamed"),["c":"folder:one","missing":"folder:one"],["a":0,"folder:one":1,"b":2]),
            (.move("c",folder: nil,index: 0),["missing":"folder:one"],["c":0,"a":1,"folder:one":2,"b":3]),
            (.dissolve("folder:one"),[:],["c":0,"a":1,"missing":2,"b":3])
        ]
        for (change,parents,positions) in cases {
            if let change { try tree.apply(change) }
            let index = ShelfArrangementIndex(tree)
            XCTAssertEqual(index.parents,parents)
            XCTAssertEqual(index.rootPositions,positions)
        }
    }
}
