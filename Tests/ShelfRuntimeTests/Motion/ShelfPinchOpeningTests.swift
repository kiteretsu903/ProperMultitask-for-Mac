import XCTest
@testable import MacTaskbar

final class ShelfPinchOpeningTests: XCTestCase {
    private func points(_ raw: Double, count: Int = 4, outward: Bool = false) -> [ShelfPinchContact] {
        let scale = 1+(outward ? 0.30 : -0.30)*raw
        return Array([(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map {
            ShelfPinchContact(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale)
        }.prefix(count))
    }

    private func release(_ path: [Double], interval: Double = 0.10, outward: Bool = false) -> ShelfPinchSnapshot {
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:points(0),time:0,visible:outward)
        for (index,raw) in path.enumerated() {
            _ = recognizer.receive(device:1,contacts:points(raw,outward:outward),time:Double(index+1)*interval,visible:outward)
        }
        return recognizer.receive(device:1,contacts:points(path.last!,count:3,outward:outward),
                                  time:Double(path.count+1)*interval,visible:outward)
    }

    func testSlowAndFastOpeningConfirmAtTheFullSizeTarget() {
        XCTAssertEqual(ShelfGestureOverpull.fullTravel,0.40)
        XCTAssertEqual(ShelfGestureTiming.animationSpeed,1.47)
        for interval in [0.008,0.10] {
            for raw in [0.40,0.45,0.68] {
                let sample = release([0.12,0.25,raw],interval:interval)
                XCTAssertEqual(sample.phase,.ended); XCTAssertTrue(sample.ownsGesture)
                XCTAssertTrue(sample.releasesVisible,"Full-size input confirms independently of speed or display readiness")
            }
            XCTAssertFalse(release([0.12,0.25,0.39],interval:interval).releasesVisible)
        }
    }

    func testRetreatMarginIsHistoryDependentAndCanBeRearmed() {
        for raw in [0.399,0.36,0.32] {
            XCTAssertTrue(release([0.2,0.4,raw]).releasesVisible)
            XCTAssertFalse(release([0.2,raw]).releasesVisible)
        }
        XCTAssertFalse(release([0.2,0.4,0.319]).releasesVisible)
        XCTAssertFalse(release([0.2,0.4,0.30,0.36]).releasesVisible)
        XCTAssertTrue(release([0.2,0.4,0.30,0.41,0.36]).releasesVisible)
    }

    func testPartialLiftFreezesConfirmationAndNextContactSessionResetsIt() {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        func frame(_ raw: Double, _ time: Double, count: Int = 4) {
            let epoch = source.beginCallback()!
            source.receive(device:1,contacts:points(raw,count:count),time:time,expectedGeneration:epoch)
            source.endCallback()
        }
        frame(0,0); frame(0.4,0.05); frame(0.36,0.08); frame(0.36,0.09,count:3)
        let ended = source.snapshot()
        XCTAssertTrue(ended.releasesVisible)
        frame(0.1,0.10,count:2); XCTAssertEqual(source.snapshot(),ended)
        frame(0,0.11,count:0); frame(0,0.15); frame(0.36,0.20); frame(0.36,0.21,count:3)
        XCTAssertFalse(source.snapshot().releasesVisible)
    }

    func testOutwardCloseKeepsItsExistingDistanceAndVelocityRule() {
        XCTAssertFalse(release([0.2,0.4],interval:0.1,outward:true).commitsOnRelease)
        XCTAssertTrue(release([0.2,0.66],interval:0.1,outward:true).commitsOnRelease)
        XCTAssertTrue(release([0.2,0.4],interval:0.008,outward:true).commitsOnRelease)
    }

    func testDirectSnapshotsDoNotInventUnobservedConfirmation() {
        XCTAssertFalse(ShelfPinchSnapshot(direction:.inward,amount:0.39,velocity:8,phase:.ended).releasesVisible)
        XCTAssertTrue(ShelfPinchSnapshot(direction:.inward,amount:0.4,velocity:0,phase:.ended).releasesVisible)
        XCTAssertTrue(ShelfPinchSnapshot(direction:.inward,amount:0.36,phase:.ended,openingConfirmed:true).releasesVisible)
        XCTAssertFalse(ShelfPinchSnapshot(direction:.inward,amount:0.36,phase:.ended,openingConfirmed:false).releasesVisible)
    }
}
