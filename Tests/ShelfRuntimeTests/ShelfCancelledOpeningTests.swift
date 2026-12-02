import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfCancelledOpeningTests: XCTestCase {
    private func opening(raw: Double, frames: Int, rate: Double = ShelfGestureTiming.animationSpeed) -> ShelfGesturePlayback {
        var p = ShelfGesturePlayback(visibility:0,animationSpeed:rate)
        p.trackInward(rawAmount:raw,origin:0,velocity:0.3,limit:0.1,initializeHidden:true)
        p.beginFreshInwardDisplay()
        for _ in 0..<frames { _ = p.advance(seconds:1.0/120) }
        return p
    }

    func testNearFullSlowCancellationStaysVisibleWhileItShrinks() {
        var p = opening(raw:0.3277175204933923,frames:90)
        let q = p.progress, alpha = p.visibility
        XCTAssertGreaterThan(0.92+0.08*q,0.98)
        let geometry = ShelfGestureSettle(from:q,target:p.hiddenPose,velocity:p.velocity/ShelfGestureTiming.animationSpeed,
                                         paceVelocity:0,reduced:false,distanceScale:max(1,q))
        let fadeDuration = max(geometry.duration,2*alpha/ShelfGesturePlayback.maximumTrackingRate)
        p.settle(to:0,velocity:0.3,paceVelocity:0,reduced:false)
        XCTAssertEqual(p.progress,q); XCTAssertEqual(p.visibility,alpha)
        for _ in 0..<6 { _ = p.advance(seconds:1.0/120) }
        XCTAssertGreaterThan(p.visibility,alpha*0.75,"A nearly full panel must still visibly retreat at50ms")
        XCTAssertLessThan(p.progress,q)
        XCTAssertGreaterThan(p.progress,p.hiddenPose)
        for _ in 0..<6 { _ = p.advance(seconds:1.0/120) }
        let time = 0.1*ShelfGestureTiming.animationSpeed/fadeDuration
        XCTAssertEqual(p.visibility/alpha,1-time*time,accuracy:1e-8,
                       "Cancellation fades by elapsed time, without inheriting geometric deceleration")
    }

    func testCancellationPreservesGeometryAndFadesMonotonicallyAtTheExistingRate() {
        for raw in [0.12,0.3277,0.399] {
            for frames in [0,1,12,90] {
                for pace in [-8.0,0,8] {
                    for hz in [30.0,60,120] {
                        var p = opening(raw:raw,frames:frames)
                        let from = p.progress, alpha = p.visibility, hidden = p.hiddenPose
                        let geometry = ShelfGestureSettle(from:from,target:hidden,velocity:p.velocity/ShelfGestureTiming.animationSpeed,
                            paceVelocity:pace,reduced:false,distanceScale:max(1,from))
                        let fadeDuration=max(geometry.duration,2*alpha/ShelfGesturePlayback.maximumTrackingRate)
                        p.settle(to:0,velocity:0.3,paceVelocity:pace,reduced:false)
                        XCTAssertEqual(p.progress,from); XCTAssertEqual(p.visibility,alpha)
                        var done = false
                        for frame in 1...Int(2*hz) {
                            let previous = p.visibility
                            done = p.advance(seconds:1/hz)
                            XCTAssertEqual(p.progress,geometry.visibility(at:Double(frame)/hz*ShelfGestureTiming.animationSpeed),accuracy:1e-11)
                            XCTAssertTrue(p.visibility.isFinite)
                            let t=fadeDuration > 0 ? min(1,Double(frame)/hz*ShelfGestureTiming.animationSpeed/fadeDuration) : 1
                            XCTAssertEqual(p.visibility,alpha*(1-t*t),accuracy:1e-10)
                            XCTAssertLessThanOrEqual(p.visibility,previous+1e-12)
                            XCTAssertLessThanOrEqual(previous-p.visibility,ShelfGesturePlayback.maximumDisplayedTrackingRate/hz+1e-8)
                            if from-hidden > 1e-7 {
                                let remaining = max(0,min(1,(p.progress-hidden)/(from-hidden)))
                                XCTAssertGreaterThanOrEqual(p.visibility,alpha*remaining-1e-10,
                                                            "Do not disappear before the geometry has visibly returned")
                            }
                            if done { break }
                        }
                        XCTAssertTrue(done); XCTAssertEqual(p.progress,hidden); XCTAssertEqual(p.visibility,0)
                    }
                }
            }
        }
    }

    func testQuadraticFadeAcceleratesThroughItsLastVisibleInterval() {
        var p=opening(raw:0.3277,frames:90)
        let alpha=p.visibility
        let geometry=ShelfGestureSettle(from:p.progress,target:p.hiddenPose,
            velocity:p.velocity/ShelfGestureTiming.animationSpeed,paceVelocity:0,reduced:false,
            distanceScale:max(1,p.progress))
        let realDuration=max(geometry.duration,2*alpha/ShelfGesturePlayback.maximumTrackingRate)/ShelfGestureTiming.animationSpeed
        p.settle(to:0,velocity:0,paceVelocity:0,reduced:false)
        var previous=alpha,previousDrop=0.0
        for index in 1...8 {
            var remaining=realDuration/8
            while remaining > 1e-12 {
                let dt=min(remaining,1.0/2400)
                _=p.advance(seconds:dt);remaining-=dt
            }
            let t=Double(index)/8
            XCTAssertEqual(p.visibility/alpha,1-t*t,accuracy:1e-8)
            let drop=previous-p.visibility
            XCTAssertGreaterThan(drop,previousDrop)
            previousDrop=drop;previous=p.visibility
            if index == 4 { XCTAssertEqual(p.visibility/alpha,0.75,accuracy:1e-8) }
        }
        XCTAssertEqual(p.visibility,0,accuracy:1e-8)
    }

    func testEarlyConfirmedOpacityWithSmallGeometryCannotFlashAway() {
        var p = ShelfGesturePlayback(visibility:0)
        p.trackInward(rawAmount:0.36,origin:0,velocity:8,limit:0.1,initializeHidden:true)
        let history = ShelfPinchTrackingHistory(confirmedAt:1,samples:[
            .init(time:0.99,rawAmount:0.36),.init(time:1.08,rawAmount:0.36)])
        XCTAssertNotNil(p.advanceToFirstDisplay(history,through:1.10,limit:0.1))
        XCTAssertGreaterThan(p.visibility,0.8)
        XCTAssertLessThan(0.92+0.08*p.progress,0.87)
        let prepared=p
        for pace in [-8.0,8] {
            var p=prepared
            p.settle(to:0,velocity:pace,paceVelocity:pace,reduced:false)
            var done = false
            for _ in 0..<240 {
                let before = p.visibility
                done = p.advance(seconds:1.0/120)
                XCTAssertLessThanOrEqual(p.visibility,before+1e-12)
                XCTAssertLessThanOrEqual(before-p.visibility,ShelfGesturePlayback.maximumDisplayedTrackingRate/120+1e-8)
                if done { break }
            }
            XCTAssertTrue(done); XCTAssertEqual(p.visibility,0)
        }
    }

    func testReverseTakeoverBeginsAtTheCancellationDisplayPose() {
        var p = opening(raw:0.3277,frames:90)
        p.settle(to:0,velocity:0,paceVelocity:0,reduced:false)
        for _ in 0..<12 { _ = p.advance(seconds:1.0/120) }
        let q=p.progress, v=p.velocity, alpha=p.visibility
        XCTAssertGreaterThan(alpha,0.3)
        var reverse = ShelfGesturePlayback(visibility:alpha,progress:q,velocity:v)
        reverse.trackInward(rawAmount:0,origin:q,velocity:0,limit:0.1,opacityOrigin:alpha)
        XCTAssertEqual(reverse.progress,q); XCTAssertEqual(reverse.visibility,alpha); XCTAssertEqual(reverse.velocity,v)
        reverse.trackInward(rawAmount:0.5,origin:q,velocity:8,limit:0.1,opacityOrigin:alpha)
        reverse.settle(to:1,velocity:8,reduced:false)
        for _ in 0..<240 { if reverse.advance(seconds:1.0/120) { break } }
        XCTAssertEqual(reverse.visibility,1); XCTAssertEqual(reverse.progress,1)
    }

    func testZeroGeometryAndReduceMotionStillFinish() {
        var invisible=opening(raw:0.1,frames:0)
        invisible.settle(to:0,velocity:0,reduced:false)
        XCTAssertTrue(invisible.advance(seconds:1.0/120)); XCTAssertEqual(invisible.visibility,0)
        var reduced=opening(raw:0.3277,frames:90)
        reduced.settle(to:0,velocity:0,reduced:true)
        XCTAssertEqual(reduced.progress,1)
        for _ in 0..<240 { if reduced.advance(seconds:1.0/120) { break } }
        XCTAssertEqual(reduced.visibility,0); XCTAssertEqual(reduced.progress,1)
    }
    @MainActor func testNativeCancelledOpeningCanBeReopenedWithoutAnOpacityJump() async throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Native scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:dir) }
            let portal = ShelfPortal(directory:dir,proof:true,usesGenie:false,
                catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
            let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
            func pose(_ token: UInt, _ direction: ShelfPinchDirection, _ raw: Double, _ phase: ShelfPinchSnapshot.Phase = .tracking) -> Bool {
                portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:raw,
                    velocity:0,phase:phase,rawAmount:raw),at:anchor,on:screen,style:style)
            }
            XCTAssertTrue(pose(1,.inward,0.3277))
            try await Task.sleep(for:.milliseconds(450))
            let panel=try XCTUnwrap(portal.panel),host=try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            XCTAssertTrue(pose(1,.inward,0.3277,.ended))
            try await Task.sleep(for:.milliseconds(60))
            XCTAssertTrue(panel.isVisible); XCTAssertTrue(portal.presentationAnimating)
            XCTAssertGreaterThan(panel.alphaValue,0.4,"The cancelled panel remains visibly attached to its shrinking surface")
            let transform=host.softShadow.affineTransform(),alpha=panel.alphaValue
            XCTAssertTrue(pose(2,.inward,0.5))
            XCTAssertEqual(host.softShadow.affineTransform(),transform)
            XCTAssertEqual(panel.alphaValue,alpha)
            XCTAssertTrue(pose(2,.inward,0.5,.ended))
            for _ in 0..<400 {
                if !portal.presentationAnimating { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertFalse(portal.presentationAnimating); XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(portal.intent.wantsVisible); XCTAssertEqual(panel.alphaValue,1)
            try await portal.stop()
        }
    }

}
