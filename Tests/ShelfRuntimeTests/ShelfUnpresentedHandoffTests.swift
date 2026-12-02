import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfUnpresentedHandoffTests: XCTestCase {
    func testTerminalRefreshPreservesActualPoseAndOnlyUpdatesInputTarget() {
        for raw in [0.89,1,1.127,1.47,3] {
            for speed in [-3.0,0,8] {
                var playback = ShelfGesturePlayback(visibility:0)
                playback.trackInward(rawAmount:0.215,origin:0,velocity:5,limit:0.1,initializeHidden:true)
                playback.refreshUnpresentedInwardTarget(rawAmount:raw,origin:0,velocity:speed,limit:0.1,opacityOrigin:0)
                let goal = ShelfGestureOverpull.progress(rawAmount:raw,origin:0,limit:0.1)
                XCTAssertEqual(playback.progress,0)
                XCTAssertEqual(playback.velocity,0)
                XCTAssertEqual(playback.requestedPose,goal)
                XCTAssertEqual(playback.visibility,0)
                let v = playback.velocity
                playback.settle(to:1,velocity:8,paceVelocity:8,reduced:false)
                XCTAssertEqual(playback.progress,0)
                XCTAssertLessThanOrEqual(abs(playback.velocity),abs(v)+1e-8)
                XCTAssertLessThanOrEqual(playback.velocity,0)
                var finished = false
                for _ in 0..<240 {
                    finished = playback.advance(seconds:1.0/120)
                    XCTAssertLessThanOrEqual(playback.progress,max(1,goal)+1e-8)
                    if finished { break }
                }
                XCTAssertTrue(finished); XCTAssertEqual(playback.progress,1)
            }
        }
    }

    @MainActor private func portal(_ dir: URL) async throws -> ShelfPortal {
        _ = NSApplication.shared
        let p = ShelfPortal(directory:dir,proof:true,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        p.configure(.init(),alignment:.center,animation:.scale,style:TaskbarStyle(renderingMode:.normal)); p.start()
        return p
    }
    @MainActor private func waitForRest(_ p: ShelfPortal) async throws {
        for _ in 0..<400 {
            if !p.presentationAnimating { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        XCTAssertFalse(p.presentationAnimating,"Timed out waiting for paced return")
    }
    private func sample(_ token: UInt, _ raw: Double, phase: ShelfPinchSnapshot.Phase = .tracking) -> ShelfPinchSnapshot {
        .init(token:token,direction:.inward,ownsGesture:true,amount:min(1,raw),phase:phase,
              rawAmount:raw,rawVelocity:8,inputTime:raw,receivedTime:ProcessInfo.processInfo.systemUptime)
    }

    @MainActor func testPreparedTerminalUpdatesTargetWithoutSkippingAppearanceAndIsConsumedOnce() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.normal)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        for delay in [0.0,0.26] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let p = try await portal(dir); var settled = 0, reads = 0
            p.onGestureSettled = { _ in settled += 1 }
            let terminal = sample(1,1.127,phase:.ended)
            XCTAssertTrue(p.trackGesture(sample(1,0.215),at:anchor,on:screen,style:style,latestSample:{
                reads += 1; Thread.sleep(forTimeInterval:delay); return terminal
            }))
            let goal = ShelfGestureOverpull.progress(rawAmount:1.127,origin:0,limit:0.1)
            XCTAssertEqual(p.animationDiagnostics["gestureProgress"] as? Double ?? 0,0,accuracy:1e-12)
            XCTAssertEqual(p.animationDiagnostics["gestureRequested"] as? Double ?? 0,goal,accuracy:1e-12)
            XCTAssertEqual(p.animationDiagnostics["gestureHasPresented"] as? Bool,false)
            XCTAssertEqual(p.panel?.alphaValue,0); XCTAssertEqual(settled,0); XCTAssertEqual(reads,1)
            XCTAssertTrue(p.trackGesture(sample(1,0.3),at:anchor,on:screen,style:style))
            XCTAssertEqual(p.animationDiagnostics["gestureProgress"] as? Double ?? 0,0,accuracy:1e-12)
            XCTAssertTrue(p.trackGesture(terminal,at:anchor,on:screen,style:style))
            XCTAssertEqual(p.animationDiagnostics["gestureProgress"] as? Double ?? 0,0,accuracy:1e-12)
            XCTAssertEqual(p.animationDiagnostics["gestureVelocity"] as? Double,0)
            try await Task.sleep(for:.milliseconds(45))
            let host = try XCTUnwrap(p.panel?.contentView as? ShelfRevealHost)
            XCTAssertGreaterThan(host.softShadow.affineTransform().a,0.85)
            XCTAssertLessThan(host.softShadow.affineTransform().a,1)
            XCTAssertGreaterThan(p.panel?.alphaValue ?? 0,0)
            XCTAssertLessThan(p.panel?.alphaValue ?? 1,1)
            try await waitForRest(p)
            XCTAssertEqual(settled,1); XCTAssertFalse(p.presentationAnimating)
            XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
            try await p.stop()
        }
    }

    @MainActor func testVisibleReleaseAndReverseNeverRebaseToTheInputTarget() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.normal)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        let p = try await portal(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertTrue(p.trackGesture(sample(1,1),at:anchor,on:screen,style:style))
        try await Task.sleep(for:.milliseconds(120))
        XCTAssertEqual(p.animationDiagnostics["gestureHasPresented"] as? Bool,true)
        let q = p.animationDiagnostics["gestureProgress"] as? Double
        let v = p.animationDiagnostics["gestureVelocity"] as? Double
        XCTAssertTrue(p.trackGesture(sample(1,1.3,phase:.ended),at:anchor,on:screen,style:style))
        XCTAssertEqual(p.animationDiagnostics["gestureProgress"] as? Double,q)
        XCTAssertLessThanOrEqual(abs(p.animationDiagnostics["gestureVelocity"] as? Double ?? 0),abs(v ?? 0)+1e-8)
        XCTAssertTrue(p.trackGesture(.init(token:2,direction:.outward,ownsGesture:true,amount:1,phase:.ended),at:anchor,on:screen,style:style))
        let inherited = p.animationDiagnostics["gestureProgress"] as? Double
        XCTAssertTrue(p.trackGesture(sample(3,2),at:anchor,on:screen,style:style))
        XCTAssertEqual(p.animationDiagnostics["gestureHasPresented"] as? Bool,true)
        XCTAssertEqual(p.animationDiagnostics["gestureProgress"] as? Double,inherited)
        XCTAssertTrue(p.trackGesture(sample(3,2,phase:.ended),at:anchor,on:screen,style:style))
        try await waitForRest(p); try await p.stop()
    }

    @MainActor func testInvalidPreparationRefreshClosesWithoutVisibleContent() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.normal)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        for invalid in [nil,sample(1,1,phase:.cancelled),sample(2,1),sample(1,0.1,phase:.ended)] as [ShelfPinchSnapshot?] {
            let p = try await portal(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            var settled = 0; p.onGestureSettled = { _ in settled += 1 }
            XCTAssertTrue(p.trackGesture(sample(1,0.215),at:anchor,on:screen,style:style,latestSample:{ invalid }))
            for _ in 0..<150 {
                XCTAssertEqual(p.panel?.alphaValue,0,"An unavailable or invalid preparation must never become visible")
                if !p.presentationAnimating { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertFalse(p.intent.wantsVisible); XCTAssertFalse(p.panel?.isVisible == true)
            XCTAssertEqual(settled,1)
            try await p.stop()
        }
    }
}
