import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfGestureMotionTests: XCTestCase {
    func testAbandonedPinchAcceleratesUntilScaleAndOpacityFinishTogether() {
        for reversing in [false,true] {
            var playback = ShelfGesturePlayback(visibility:0,progress:0,velocity:0,direction:.inward,reduced:false,limit:0.1)
            playback.track(amount:0.3)
            playback.beginFreshInwardDisplay()
            let hidden = playback.progress
            let step = 1.0/120
            for _ in 0..<14 { _ = playback.advance(seconds:step) }
            if reversing {
                playback.track(amount:0.15)
                _ = playback.advance(seconds:step)
                XCTAssertLessThan(playback.velocity,0)
            }
            let incoming = playback.velocity
            playback.settle(to:0,velocity:0,paceVelocity:0,releaseMotion:nil)
            if reversing { XCTAssertEqual(playback.velocity,incoming,accuracy:1e-8) }
            let start = playback.progress, alpha = playback.visibility
            var previous = 0.0, frames = 0
            for _ in 0..<120 {
                let before = playback.progress
                if playback.advance(seconds:step) { break }
                let travel = before-playback.progress
                XCTAssertGreaterThan(travel,previous)
                XCTAssertEqual(playback.visibility/alpha,
                               (playback.progress-hidden)/(start-hidden),accuracy:1e-8)
                previous = travel
                frames += 1
            }
            XCTAssertGreaterThan(frames,2)
            XCTAssertEqual(playback.visibility,0)
            XCTAssertEqual(playback.progress,hidden)
        }
    }

    @MainActor func testRealPortalReversalReleaseCancelAndExternalInterruption() async throws {
        _=NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            let portal=ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            let style=TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor=NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
            func pose(_ token:UInt,_ direction:ShelfPinchDirection,_ amount:Double,_ phase:ShelfPinchSnapshot.Phase = .tracking, velocity:Double = 0) {
                portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:amount,velocity:velocity,phase:phase),at:anchor,on:screen,style:style)
            }
            pose(1,.inward,0.35)
            var panel=try XCTUnwrap(portal.panel)
            let host=try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            let frame=panel.frame
            XCTAssertTrue(portal.presentationAnimating); XCTAssertTrue(portal.presentationDefersInventory); XCTAssertTrue(host.isTrackingGesture)
            XCTAssertLessThan(panel.alphaValue,0.35,"The first tracking sample cannot jump to its requested pose")
            XCTAssertNil(host.hitTest(NSPoint(x:200,y:200)))
            pose(1,.inward,0.75); pose(1,.inward,0.25)
            XCTAssertEqual(panel.frame,frame)
            pose(1,.inward,0.25,.ended); try await Task.sleep(for:.milliseconds(320))
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.intent.wantsVisible)
            XCTAssertFalse(host.isTrackingGesture); XCTAssertFalse(portal.presentationAnimating); XCTAssertFalse(portal.presentationDefersInventory)
            pose(2,.inward,0.48); panel=try XCTUnwrap(portal.panel)
            pose(2,.inward,0.48,.ended,velocity:2.4)
            let deadline = CACurrentMediaTime()+1.5
            while host.isTrackingGesture && CACurrentMediaTime() < deadline {
                try await Task.sleep(for:.milliseconds(10))
            }
            XCTAssertTrue(portal.intent.wantsVisible); XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(host.isTrackingGesture); XCTAssertNil(host.glassDeparture)
            XCTAssertEqual(panel.alphaValue,1)
            XCTAssertEqual(portal.canvas?.layer?.opacity,1)
            XCTAssertTrue(portal.canvas?.search.activeEditor != nil,"Committed opening is ready to search")
            pose(3,.outward,0.8); pose(3,.outward,0.25); pose(3,.outward,0.25,.ended)
            try await Task.sleep(for:.milliseconds(320)); XCTAssertTrue(portal.intent.wantsVisible)
            pose(4,.outward,0.48); pose(4,.outward,0.48,.ended,velocity:2.4)
            try await Task.sleep(for:.milliseconds(420)); XCTAssertFalse(panel.isVisible)
            pose(5,.inward,0.55); portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.presentationAnimating); XCTAssertFalse(portal.presentationDefersInventory); XCTAssertFalse(host.isTrackingGesture)
            try await portal.stop()
        }
    }

    func testAnalyticalFollowerMatchesStepHalvingAcrossFreeSaturatedAndBoundedRegimes() {
        var coarse = ShelfGesturePlayback(visibility: 0, progress: 0, velocity: 0, direction: .inward, reduced: false, limit: 0.1)
        var fine = coarse
        coarse.track(amount: 0.45); coarse.beginFreshInwardDisplay()
        fine.track(amount: 0.45); fine.beginFreshInwardDisplay()
        let hidden = coarse.progress

        let dtCoarse = 1.0 / 60.0
        let dtFine = 1.0 / 120.0
        for step in 0..<24 {
            _ = coarse.advance(seconds: dtCoarse)
            _ = fine.advance(seconds: dtFine)
            _ = fine.advance(seconds: dtFine)
            XCTAssertEqual(coarse.progress, fine.progress, accuracy: 1e-5, "step \(step)")
            XCTAssertEqual(coarse.visibility, fine.visibility, accuracy: 1e-5, "step \(step)")
            XCTAssertEqual(coarse.velocity, fine.velocity, accuracy: 1e-4, "step \(step)")
        }

        // Reverse under bounded velocity and settle to hidden baseline.
        coarse.settle(to: 0, velocity: 0, paceVelocity: 0, releaseMotion: nil)
        fine.settle(to: 0, velocity: 0, paceVelocity: 0, releaseMotion: nil)
        for _ in 0..<90 {
            let doneCoarse = coarse.advance(seconds: dtCoarse)
            _ = fine.advance(seconds: dtFine)
            let doneFine = fine.advance(seconds: dtFine)
            XCTAssertEqual(coarse.progress, fine.progress, accuracy: 1e-5)
            XCTAssertGreaterThanOrEqual(coarse.progress, hidden - 1e-9)
            if doneCoarse && doneFine { break }
        }
        XCTAssertEqual(coarse.progress, hidden, accuracy: 1e-9)
        XCTAssertEqual(coarse.visibility, 0, accuracy: 1e-9)
    }

}
