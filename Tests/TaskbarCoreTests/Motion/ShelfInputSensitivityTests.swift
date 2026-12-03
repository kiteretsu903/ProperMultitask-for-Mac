import XCTest
@testable import TaskbarCore
final class ShelfInputSensitivityTests: XCTestCase {
    func testShortIntentionalFlickAndSlowPullRespondButJitterDoesNot() {
        let cases: [(distance: Double,speed: Double,commit: Bool)] = [
            (0.017,2,false),(0.019,2,true),
            (0.097,0,false),(0.098,0,true),(0.025,0,false),
            (0.45,-0.34,true),(0.45,-0.35,false),(0.45,-3,false)
        ]
        for direction in [-1.0,1.0] {
            for (distance,speed,commit) in cases {
                var intent = ShelfIntent(); let token = intent.beginGesture(visual: 2,fromPage: 2)
                intent.updateGesture(token,offset: 2+distance*direction,pages: 5)
                intent.endGesture(token,velocity: speed*direction,cancelled: false,pages: 5)
                XCTAssertEqual(intent.target,2+(commit ? Int(direction) : 0),"distance=\(distance), speed=\(speed), direction=\(direction)")
            }
        }
    }
    func testSwipeCarryDecaysAndStopsOnReversal() throws {
        for direction in [-1.0,1.0] {
            let motion = ShelfPageMotion(position:2,velocity:direction*3,target:2+direction)
            XCTAssertNil(ShelfSwipeCarry(motion:motion,firstDelta:-direction*0.004,timestamp:1))
            var carry = try XCTUnwrap(ShelfSwipeCarry(motion:motion,firstDelta:direction*0.004,timestamp:1))
            let first = carry.advance(delta:direction*0.004,timestamp:1.01)
            let second = carry.advance(delta:direction*0.004,timestamp:1.02)
            XCTAssertGreaterThan(first*direction,second*direction)
            XCTAssertGreaterThan(second*direction,0)
            XCTAssertEqual(carry.advance(delta:-direction*0.004,timestamp:1.03),0)
            XCTAssertEqual(carry.advance(delta:direction*0.004,timestamp:1.04),0)
        }
    }
    func testVisualCarryDoesNotCountTowardThePagingThreshold() {
        var intent = ShelfIntent()
        let token = intent.beginGesture(visual:0.5,fromPage:1)
        intent.updateGesture(token,offset:0.59,pages:4,visualCarry:0.12)
        XCTAssertEqual(intent.offset,0.71,accuracy:1e-9)
        intent.endGesture(token,velocity:0,cancelled:false,pages:4)
        XCTAssertEqual(intent.target,1)
    }
    func testEveryWheelNotchAdvancesEvenDuringRapidBurst() {
        var wheel = ShelfWheelInput()
        XCTAssertEqual(wheel.update(dx:0,dy:-1,timestamp:1),1)
        for n in 1...20 { XCTAssertEqual(wheel.update(dx:0,dy:-1,timestamp:1+Double(n)*0.01),1) }
        XCTAssertEqual(wheel.update(dx:0,dy:-1,timestamp:1.29),1)
        XCTAssertEqual(wheel.update(dx:0,dy:1,timestamp:1.30),-1)
        XCTAssertEqual(wheel.update(dx:1,dy:0,timestamp:1.31),-1)
        XCTAssertNil(wheel.update(dx:0,dy:0,timestamp:3))
        XCTAssertNil(wheel.update(dx:0,dy:.nan,timestamp:4))
    }
}
