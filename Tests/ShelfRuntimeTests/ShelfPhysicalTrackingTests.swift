import AppKit
import SwiftUI
import XCTest
@testable import MacTaskbar

final class ShelfPhysicalTrackingTests: XCTestCase {
    @MainActor private func waitForRest(_ portal: ShelfPortal) async throws {
        for _ in 0..<400 {
            if !portal.presentationAnimating { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        XCTAssertFalse(portal.presentationAnimating,"Timed out waiting for paced return")
    }

    func testDailyStageReachesThreePercentAndForcefulStageKeepsTenPercentForEverySize() {
        for width in [760.0,1000,1200,1440] {
            for height in [570.0,720,1000] {
                let limit = ShelfGestureOverpull.limit(frame:CGRect(x:0,y:0,width:width,height:height))
                XCTAssertEqual(limit,0.10)
                func stretch(_ raw: Double) -> Double {
                    ShelfGestureOverpull.offset(progress:ShelfGestureOverpull.progress(rawAmount:raw,origin:0,limit:limit),limit:limit)
                }
                XCTAssertEqual(stretch(ShelfGestureOverpull.fullTravel+0.28),0.03,accuracy:1e-12)
                XCTAssertGreaterThan(stretch(ShelfGestureOverpull.fullTravel+0.2),0.01)
                XCTAssertLessThan(stretch(ShelfGestureOverpull.fullTravel+0.2),0.03)
                XCTAssertGreaterThan(stretch(ShelfGestureOverpull.fullTravel+0.6),0.03)
                XCTAssertLessThan(stretch(ShelfGestureOverpull.fullTravel+0.6),0.033,"Extra travel must first meet the resistance shoulder")
                XCTAssertGreaterThan(stretch(ShelfGestureOverpull.fullTravel+2.4),0.09)
                XCTAssertLessThan(stretch(ShelfGestureOverpull.fullTravel+2.4),0.10)
                XCTAssertEqual(stretch(30),0.10,accuracy:1e-12)
            }
        }
    }

    func testDailyShoulderIsContinuousAndNoticeablyMoreResistantWithoutADeadZone() {
        let full = ShelfGestureOverpull.fullTravel, step = 0.0000001
        for limit in [0.025,0.07,0.1,0.125] {
            let shoulder = full+0.28*ShelfGestureOverpull.dailyTarget(limit:limit)/0.03
            for raw in [full,shoulder] {
                let left = ShelfGestureOverpull.derivative(rawAmount:raw-step,origin:0,limit:limit)
                let right = ShelfGestureOverpull.derivative(rawAmount:raw+step,origin:0,limit:limit)
                XCTAssertEqual(left,right,accuracy:0.0001)
                let q = ShelfGestureOverpull.progress(rawAmount:raw,origin:0,limit:limit)
                XCTAssertEqual(ShelfGestureOverpull.progress(rawAmount:raw+step,origin:0,limit:limit),q,accuracy:0.000001)
            }
            let shoulderRate = ShelfGestureOverpull.derivative(rawAmount:shoulder,origin:0,limit:limit)
            XCTAssertGreaterThan(shoulderRate,0)
            XCTAssertLessThan(shoulderRate,1/full/10)
            for origin in [0.0,0.5,1] {
                var previous = origin
                for index in 0...1000 {
                    let raw = Double(index)/200
                    let q = ShelfGestureOverpull.progress(rawAmount:raw,origin:origin,limit:limit)
                    XCTAssertGreaterThanOrEqual(q,previous-1e-12)
                    XCTAssertLessThanOrEqual(q,1+limit/0.08+1e-12)
                    XCTAssertGreaterThanOrEqual(ShelfGestureOverpull.derivative(rawAmount:raw,origin:origin,limit:limit),0)
                    previous = q
                }
            }
        }
    }

    func testFullSizeEntryRetainsRevealSlopeAndDisplayedMomentum() {
        let full = ShelfGestureOverpull.fullTravel, step = 0.00000001
        for origin in [0.0,0.4,1] {
            let right = ShelfGestureOverpull.derivative(rawAmount:full+step,origin:origin,limit:0.1)
            XCTAssertEqual(right,(1-origin)/full,accuracy:0.00001)
        }
        var playback = ShelfGesturePlayback(visibility:0)
        playback.trackInward(rawAmount:full-step,origin:0,velocity:1,limit:0.1)
        _ = playback.advance(seconds:1.0/120)
        let position = playback.progress, velocity = playback.velocity
        playback.trackInward(rawAmount:full+step,origin:0,velocity:1,limit:0.1)
        XCTAssertEqual(playback.progress,position)
        XCTAssertEqual(playback.velocity,velocity)
    }

    private func points(_ amount: Double, count: Int = 4) -> [ShelfPinchContact] {
        let scale = 1-0.30*amount
        return Array([(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map {
            ShelfPinchContact(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale)
        }.prefix(count))
    }

    func testRawVelocitySurvivesCommitSaturationAndFreezesAtFirstLift() throws {
        var recognizer = ShelfPinchRecognizer()
        for index in 0...24 {
            let time = Double(index)/120
            let state = recognizer.receive(device:1,contacts:points(time*8),time:time,visible:false)
            if index > 18 {
                XCTAssertEqual(state.amount,1)
                XCTAssertGreaterThan(try XCTUnwrap(state.rawVelocity),7.8)
            }
        }
        let last = recognizer.snapshot
        let ended = recognizer.receive(device:1,contacts:points(0.3,count:3),time:0.21,visible:false)
        XCTAssertEqual(ended.phase,.ended)
        XCTAssertEqual(ended.rawAmount,last.rawAmount)
        XCTAssertEqual(ended.rawVelocity,last.rawVelocity)
        XCTAssertEqual(ended.inputTime,last.inputTime)
        XCTAssertEqual(recognizer.receive(device:1,contacts:points(0,count:2),time:0.25,visible:false),ended)
    }

    func testRawVelocityExpiresDuringAHoldAndKeepsReversalSignAboveOne() throws {
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:points(0),time:0,visible:false)
        _ = recognizer.receive(device:1,contacts:points(1.5),time:0.03,visible:false)
        XCTAssertEqual(recognizer.releaseSnapshot(at:0.15).rawVelocity,0)
        let reversed = recognizer.receive(device:1,contacts:points(1.1),time:0.16,visible:false)
        XCTAssertEqual(reversed.amount,1)
        XCTAssertLessThan(try XCTUnwrap(reversed.rawVelocity),0)
        XCTAssertEqual(reversed.velocity,0)
    }

    func testIdleDeviceTailCannotRefreshARealInputReceiptAndTerminalHasItsOwnTime() throws {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        func frame(_ device: UInt, _ amount: Double, _ time: Double, _ count: Int) throws {
            let epoch = try XCTUnwrap(source.beginCallback()); defer { source.endCallback() }
            source.receive(device:device,contacts:points(amount,count:count),time:time,expectedGeneration:epoch)
        }
        try frame(1,0,0,4); try frame(1,1.1,0.03,4)
        var tracked = source.snapshot()
        tracked.trigger = nil // The legacy trigger is deliberately one-shot.
        XCTAssertNotNil(tracked.receivedTime)
        try frame(2,0,0.05,0)
        XCTAssertEqual(source.snapshot(),tracked,"An ignored empty device is not a new physical sample")
        try frame(1,0.2,0.08,3)
        let terminal = source.snapshot()
        XCTAssertEqual(terminal.receivedTime,tracked.receivedTime)
        XCTAssertNotNil(terminal.terminalReceivedTime)
        XCTAssertGreaterThanOrEqual(terminal.terminalReceivedTime ?? 0,tracked.receivedTime ?? 1)
        try frame(1,0,0.10,2)
        XCTAssertEqual(source.snapshot(),terminal)
    }

    func testResistanceDerivativeMatchesEffectiveScaleIncludingSaturationAndTakeover() {
        for origin in [0.0,0.4,1] {
            for limit in [0.025,0.07,0.1,0.125] {
                for raw in [0.1,0.6,0.72,0.85,1,1.4,3,30] {
                    let delta = 0.0000001
                    let numerical = (ShelfGestureOverpull.progress(rawAmount:raw+delta,origin:origin,limit:limit)
                        - ShelfGestureOverpull.progress(rawAmount:raw-delta,origin:origin,limit:limit))/(2*delta)
                    XCTAssertEqual(ShelfGestureOverpull.derivative(rawAmount:raw,origin:origin,limit:limit),numerical,accuracy:0.00002)
                }
            }
        }
    }

    func testHiddenReleaseRetainsTheInputTargetForCatchUp() {
        for raw in [0.84,0.98,1.14,1.27,1.38] {
            var playback = ShelfGesturePlayback(visibility:0)
            playback.trackInward(rawAmount:raw,origin:0,velocity:0,limit:0.1,initializeHidden:true)
            XCTAssertEqual(playback.visibility,0)
            XCTAssertEqual(playback.progress,0)
            XCTAssertGreaterThan(playback.requestedPose,1)
            let initial = playback.progress
            playback.settle(to:1,velocity:8,paceVelocity:8,reduced:false)
            XCTAssertEqual(playback.progress,initial)
            XCTAssertEqual(playback.velocity,0,"Input pace must never replace displayed momentum")
            XCTAssertEqual(playback.releasePath,"openingMomentum")
            for _ in 0..<5 { _ = playback.advance(seconds:1.0/120) }
            XCTAssertLessThan(playback.visibility,(5.0/120)*ShelfGesturePlayback.maximumDisplayedTrackingRate)
            XCTAssertGreaterThan(playback.visibility,0)
            XCTAssertLessThan(playback.progress,1)
            for _ in 0..<180 { _ = playback.advance(seconds:1.0/120) }
            XCTAssertEqual(playback.visibility,1); XCTAssertEqual(playback.progress,1); XCTAssertEqual(playback.velocity,0)
        }
    }

    func testHiddenTrackingAndOpeningConfirmationShareTheFullSizeBoundary() {
        for raw in [0.399,0.4,0.401] {
            XCTAssertEqual(ShelfPinchSnapshot(direction:.inward,amount:raw,velocity:8,phase:.ended).commitsOnRelease,raw >= 0.4)
            var p = ShelfGesturePlayback(visibility:0)
            p.trackInward(rawAmount:raw,origin:0,velocity:8,limit:0.1,initializeHidden:true)
            XCTAssertEqual(p.progress,0); XCTAssertEqual(p.visibility,0)
            for _ in 0..<60 {
                _ = p.advance(seconds:1.0/120)
                XCTAssertEqual(p.visibility,min(1,p.progress),accuracy:1e-12)
            }
            if raw < 0.4 { XCTAssertLessThan(p.progress,1) }
            else if raw == 0.4 { XCTAssertEqual(p.progress,1) }
            else { XCTAssertGreaterThan(p.progress,1) }
        }
    }

    func testHiddenCommittedAppearanceUsesTheSamePaceAcrossCommitThreshold() {
        var referenceAlpha: Double?
        for raw in [0.2,0.349,0.399] {
            XCTAssertFalse(ShelfPinchSnapshot(direction:.inward,amount:raw,velocity:0,phase:.ended).commitsOnRelease)
        }
        XCTAssertTrue(ShelfPinchSnapshot(direction:.inward,amount:0.4,velocity:0,phase:.ended).commitsOnRelease)
        for raw in [0.4,0.401,0.649,0.65,0.651] {
            let speed = raw < 0.65 ? 2.0 : 0
            XCTAssertTrue(ShelfPinchSnapshot(direction:.inward,amount:raw,velocity:speed,phase:.ended).commitsOnRelease)
            var playback = ShelfGesturePlayback(visibility:0)
            playback.trackInward(rawAmount:raw,origin:0,velocity:speed,limit:0.1,initializeHidden:true)
            playback.settle(to:1,velocity:speed,paceVelocity:0,reduced:false)
            for _ in 0..<6 { _ = playback.advance(seconds:1.0/120) }
            XCTAssertLessThan(playback.visibility,(6.0/120)*ShelfGesturePlayback.maximumDisplayedTrackingRate)
            XCTAssertGreaterThan(playback.visibility,0)
            XCTAssertLessThan(playback.progress,1)
            XCTAssertGreaterThanOrEqual(playback.progress,ShelfGesturePlayback.freshStartProgress)
            if let referenceAlpha { XCTAssertEqual(playback.visibility,referenceAlpha,accuracy:1e-12) }
            else { referenceAlpha = playback.visibility }
        }
    }

    func testFailedOutwardGestureReturnsMonotonicallyWithoutAnOpeningSpring() {
        var playback = ShelfGesturePlayback(visibility:0.8,progress:0.8,velocity:-5)
        playback.track(visibility:0.8,velocity:-5)
        playback.settle(to:1,velocity:0,paceVelocity:0,reduced:false)
        XCTAssertEqual(playback.releasePath,"monotonic")
        XCTAssertEqual(playback.monotonicVelocityResets,1)
        for _ in 0..<60 {
            let q = playback.progress
            _ = playback.advance(seconds:1.0/120)
            XCTAssertGreaterThanOrEqual(playback.progress,q)
            XCTAssertLessThanOrEqual(playback.progress,1)
        }
        XCTAssertEqual(playback.progress,1)
    }

    func testAlphaTrackingUsesItsOwnOriginWhenGeometryIsAtIdentity() {
        var playback = ShelfGesturePlayback(visibility:0.3,progress:1,velocity:0)
        playback.track(visibility:0.9,velocity:-2,alpha:0.27)
        for _ in 0..<6 { _ = playback.advance(seconds:1.0/120) }
        XCTAssertLessThan(playback.visibility,0.3)
        XCTAssertEqual(playback.visibility,0.27,accuracy:0.001)
    }

    func testLiveRampLagRemainsBelowTwoFramesAndHoldingSettlesWithoutBacklog() {
        for hz in [60.0,120] {
            var playback = ShelfGesturePlayback(visibility:0)
            let step = 1/hz, rawSpeed = 1.5 // Keep the ramp below the display-speed ceiling.
            for index in 1...Int(hz/2) {
                let raw = Double(index)*step*rawSpeed
                playback.trackInward(rawAmount:raw,origin:0,velocity:rawSpeed,limit:0.1)
                _ = playback.advance(seconds:step)
                let target = ShelfGestureOverpull.progress(rawAmount:raw,origin:0,limit:0.1)
                let twoFramesEarlier = ShelfGestureOverpull.progress(rawAmount:max(0,raw-2*step*rawSpeed),origin:0,limit:0.1)
                XCTAssertGreaterThanOrEqual(playback.progress,twoFramesEarlier-0.000001,
                                            "Compare lag in input frames, including the actual stretch gain")
                XCTAssertLessThanOrEqual(playback.progress,target+0.000001)
            }
            playback.trackInward(rawAmount:30,origin:0,velocity:8,limit:0.1)
            for _ in 0..<Int(hz) { _ = playback.advance(seconds:step) }
            XCTAssertEqual(playback.overpull,0.1,accuracy:0.000001)
            playback.trackInward(rawAmount:0.9,origin:0,velocity:-8,limit:0.1)
            let saturated = playback.progress
            _ = playback.advance(seconds:step)
            XCTAssertLessThan(playback.progress,saturated)
            for _ in 0..<Int(hz/4) { _ = playback.advance(seconds:step) }
            XCTAssertEqual(playback.progress,ShelfGestureOverpull.progress(rawAmount:0.9,origin:0,limit:0.1),accuracy:0.000001)
        }
    }

    func testBothStretchStagesRetainTheNormalTrackingSpeedCeiling() {
        for hz in [60.0,120] {
            for initial in [0.0,0.5,0.75] {
                var playback = ShelfGesturePlayback(visibility:initial,progress:initial,velocity:0)
                playback.trackInward(rawAmount:3,origin:0,velocity:8,limit:0.1)
                _ = playback.advance(seconds:1/hz)
                XCTAssertLessThanOrEqual(playback.progress-initial,ShelfGesturePlayback.maximumDisplayedTrackingRate/hz)
                XCTAssertLessThan(playback.progress,1,"A stretched target must not bypass the reveal speed limit")
            }
            var daily = ShelfGesturePlayback(visibility:1,progress:1.1,velocity:0)
            daily.trackInward(rawAmount:2.6,origin:0,velocity:8,limit:0.1)
            _ = daily.advance(seconds:1/hz)
            XCTAssertLessThanOrEqual(daily.progress-1.1,ShelfGesturePlayback.maximumDisplayedTrackingRate/hz,
                                     "The former first-stage speed boost must be removed")
            var deep = ShelfGesturePlayback(visibility:1,progress:2,velocity:0)
            deep.trackInward(rawAmount:30,origin:0,velocity:8,limit:0.125)
            _ = deep.advance(seconds:1/hz)
            XCTAssertLessThanOrEqual(deep.progress-2,ShelfGesturePlayback.maximumDisplayedTrackingRate/hz,
                                     "Motion wholly beyond the daily landmark keeps its previous speed ceiling")
        }
    }

    func testReleaseUsesDisplayedVelocityEvenWhenInputReversesOrStops() {
        for inputSpeed in [-8.0,0,8] {
            var playback = ShelfGesturePlayback(visibility:0)
            playback.trackInward(rawAmount:1.1,origin:0,velocity:8,limit:0.1)
            _ = playback.advance(seconds:1.0/120)
            let q = playback.progress, speed = playback.velocity
            playback.trackInward(rawAmount:1.099,origin:0,velocity:inputSpeed,limit:0.1)
            playback.settle(to:1,velocity:inputSpeed,paceVelocity:8,reduced:false)
            XCTAssertEqual(playback.progress,q)
            let boundedEntry = playback.velocity
            XCTAssertLessThanOrEqual(abs(boundedEntry),min(abs(speed),ShelfGesturePlayback.maximumDisplayedTrackingRate)+1e-8)
            _ = playback.advance(seconds:0.000001)
            XCTAssertEqual((playback.progress-q)/0.000001,boundedEntry,accuracy:0.01)
        }
    }

    func testSpringGridStaysWithinOriginalEnvelopeAndPreservesUnboundedEntryVelocity() {
        for limit in [0.025,0.07,0.1,0.125] {
            let upper = 1+limit/0.08
            for q in [0.0,0.5,0.99,1,1+limit/0.16,upper-0.000001,upper] {
                for speed in [-5.0,-3.75,-1,0,3,8,20] {
                    let spring = ShelfGestureSpring(progress:q,velocity:speed,limit:limit)
                    for index in 0...360 {
                        let value = spring.progress(at:Double(index)/1000)
                        XCTAssertTrue(value.isFinite)
                        XCTAssertLessThanOrEqual(value,upper+1e-8,"q=\(q) v=\(speed) L=\(limit)")
                    }
                    if !spring.velocityWasBounded {
                        XCTAssertEqual(spring.speed(at:0),speed,accuracy:1e-9)
                        XCTAssertEqual((spring.progress(at:0.000001)-q)/0.000001,speed,accuracy:0.002)
                    }
                }
            }
        }
    }

    func testPacedReturnLimitsVisibleMotionRatherThanOnlyDelayingRest() {
        for offset in [0.01,0.03,0.07,0.1] {
            let q = 1+offset/0.08
            let value = ShelfGestureSpring(progress:q,velocity:0,limit:0.1)
            XCTAssertEqual(value.progress(at:0),q,accuracy:1e-12)
            XCTAssertGreaterThan(abs(value.progress(at:0.09)-1),0.05*abs(q-1))
            XCTAssertEqual(value.progress(at:value.duration),1)
            XCTAssertEqual(value.speed(at:value.duration),0)
        }
    }

    func testOpaqueReturnTakeoverCarriesGeometryAndAlphaWithoutAJump() {
        var opening = ShelfGesturePlayback(visibility:1,overpull:0.07)
        opening.settle(to:1,velocity:0,reduced:false)
        // Sample the same canonical return phase at every playback speed.
        for _ in 0..<28 { _ = opening.advance(seconds:1/(120*ShelfGestureTiming.animationSpeed)) }
        XCTAssertNotEqual(opening.progress,1); XCTAssertLessThan(opening.velocity,0)
        XCTAssertEqual(opening.visibility,1)
        var closing = ShelfGesturePlayback(visibility:opening.visibility,progress:opening.progress,velocity:opening.velocity)
        let q = closing.progress, speed = closing.velocity, alpha = closing.visibility
        closing.track(visibility:q*0.9,velocity:-8)
        XCTAssertEqual(closing.progress,q); XCTAssertEqual(closing.velocity,speed); XCTAssertEqual(closing.visibility,alpha)
        _ = closing.advance(seconds:0.000001)
        XCTAssertEqual((closing.progress-q)/0.000001,speed,accuracy:0.01)
        XCTAssertGreaterThan(closing.visibility,0.999)
    }

    func testReducedAndCancelledReleaseNeverAcquireAnElasticTail() {
        for (target,reduced) in [(0.0,false),(1.0,true),(0.0,true)] {
            var playback = ShelfGesturePlayback(visibility:0.5,overpull:0.01)
            playback.trackInward(rawAmount:1.4,origin:0.5,velocity:8,limit:0.1)
            playback.settle(to:target,velocity:8,reduced:reduced)
            XCTAssertEqual(playback.releasePath,reduced ? "reduced" : "monotonic")
            var finished = false
            for index in 0..<100 {
                finished = playback.advance(seconds:index%2 == 0 ? 1.0/120 : 1.0/60)
                XCTAssertTrue(playback.progress.isFinite); XCTAssertTrue((0...1).contains(playback.visibility))
                if finished { break }
            }
            XCTAssertTrue(finished); XCTAssertEqual(playback.visibility,target)
            XCTAssertEqual(playback.progress,reduced ? 1 : target)
        }
    }

    func testClosingAStretchedPoseRetainsTheNormalFullCloseDuration() {
        var playback = ShelfGesturePlayback(visibility:1,progress:2.2,velocity:0)
        playback.track(visibility:0,velocity:0)
        playback.settle(to:0,velocity:0,reduced:false)
        var elapsed = 0.0, finished = false
        while !finished && elapsed < 0.5 {
            finished = playback.advance(seconds:1.0/120); elapsed += 1.0/120
        }
        XCTAssertTrue(finished); XCTAssertLessThanOrEqual(elapsed,0.31*(ShelfGestureTiming.fullTravelReference/0.1))
        XCTAssertEqual(playback.progress,0); XCTAssertEqual(playback.visibility,0)
    }

    @MainActor func testNativeOutwardTrackingUsesSlowerRateAndKeepsFadeCoupled() async throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let trace = directory.appendingPathComponent("callbacks.jsonl")
            try JSONSerialization.data(withJSONObject:["output":trace.path]).write(
                to:directory.appendingPathComponent("gesture-callback-trace.json"))
            let portal = ShelfPortal(directory:directory,proof:true,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
            portal.toggle(at:anchor,on:screen,style:style)
            try await waitForRest(portal)
            let panel = try XCTUnwrap(portal.panel)
            func send(_ token: UInt, _ amount: Double, ended: Bool = false) {
                XCTAssertTrue(portal.trackGesture(.init(token:token,direction:.outward,ownsGesture:true,
                    amount:amount,velocity:ended ? 8 : 0,phase:ended ? .ended : .tracking),
                    at:anchor,on:screen,style:style))
            }
            send(1,1)
            for _ in 0..<400 {
                if portal.animationDiagnostics["gestureProgress"] as? Double ?? 1 < 0.7 { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertLessThan(portal.animationDiagnostics["gestureProgress"] as? Double ?? 1,0.7)
            XCTAssertNil(portal.canvas?.layer?.filters)
            send(1,1,ended:true)
            try await waitForRest(portal)
            XCTAssertFalse(panel.isVisible)

            portal.toggle(at:anchor,on:screen,style:style)
            try await waitForRest(portal)
            let returnPanel = try XCTUnwrap(portal.panel)
            let returnHost = try XCTUnwrap(returnPanel.contentView as? ShelfRevealHost)
            send(2,0.2)
            for _ in 0..<400 {
                if portal.animationDiagnostics["gestureProgress"] as? Double ?? 1 < 0.9 { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertLessThan(returnPanel.alphaValue,0.9)
            // A short outward gesture returns to opaque rest on its own clock.
            XCTAssertTrue(portal.trackGesture(.init(token:2,direction:.outward,ownsGesture:true,
                amount:0.2,velocity:0,phase:.ended),at:anchor,on:screen,style:style))
            try await waitForRest(portal)
            XCTAssertTrue(returnPanel.isVisible)
            XCTAssertEqual(returnPanel.alphaValue,1)
            XCTAssertTrue(returnHost.softShadow.affineTransform().isIdentity)
            try await portal.stop()
            try Data().write(to:directory.appendingPathComponent("STOP"))
            var text = ""
            for _ in 0..<400 {
                text = try String(contentsOf:trace)
                if text.contains("gestureTraceStopped") { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertTrue(text.contains("gestureTraceStopped"))
            let rows = try text.split(separator:"\n").map {
                try XCTUnwrap(JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any])
            }.filter { $0["event"] as? String == "gestureDisplaySubmitted" && $0["token"] as? Int == 1 }
            let tracking = rows.filter { $0["releaseTarget"] as? Double == -1 }
            let speeds = try tracking.map { abs(try XCTUnwrap($0["v"] as? Double)) }
            XCTAssertGreaterThan(try XCTUnwrap(speeds.max()),12)
            XCTAssertLessThanOrEqual(try XCTUnwrap(speeds.max()),12.5+1e-8)
            for row in rows {
                let progress = try XCTUnwrap(row["q"] as? Double)
                XCTAssertEqual(try XCTUnwrap(row["windowAlpha"] as? Double),progress,accuracy:1e-8)
                XCTAssertEqual(try XCTUnwrap(row["layerScale"] as? Double),0.92+0.08*progress,accuracy:1e-8)
            }
        }
    }

    @MainActor func testNativeLateFirstPoseAndDeferredCloseUseLatestAuthorizedInput() async throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Stretch requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.screens.first {
            CGDisplayIsBuiltin(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0) != 0
        } ?? NSScreen.main)
        for glass in [false,true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let trace=directory.appendingPathComponent("callbacks.jsonl")
            try JSONSerialization.data(withJSONObject:["output":trace.path]).write(
                to:directory.appendingPathComponent("gesture-callback-trace.json"))
            let portal = ShelfPortal(directory:directory,proof:true,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
            func send(_ token: UInt, _ direction: ShelfPinchDirection, _ raw: Double,
                      phase: ShelfPinchSnapshot.Phase = .ended) {
                XCTAssertTrue(portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,
                    amount:min(1,raw),velocity:0,phase:phase,releasePaceVelocity:8,rawAmount:raw,rawVelocity:0),
                    at:anchor,on:screen,style:style))
            }
            XCTAssertFalse(portal.trackGesture(.init(token:100,direction:.inward,ownsGesture:false,amount:1,rawAmount:1.3),
                                               at:anchor,on:screen,style:style))
            XCTAssertNil(portal.panel)
            send(1,.inward,0.84)
            let panel = try XCTUnwrap(portal.panel), host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            XCTAssertEqual(panel.alphaValue,0)
            XCTAssertEqual(host.softShadow.affineTransform().a,0.92,accuracy:1e-8)
            try await waitForRest(portal)
            XCTAssertFalse(portal.presentationAnimating); XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
            XCTAssertEqual(panel.alphaValue,1)
            XCTAssertNotNil(portal.canvas?.search.currentEditor())

            portal.dismiss(.escape)
            try await Task.sleep(for:.milliseconds(20))
            let transform = host.softShadow.affineTransform()
            send(2,.inward,0.9,phase:.tracking)
            XCTAssertFalse(portal.intent.wantsVisible)
            XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,true)
            XCTAssertEqual(host.softShadow.affineTransform(),transform,"Do not reset the ongoing close")
            send(2,.inward,1.3)
            for _ in 0..<150 {
                if portal.animationDiagnostics["gestureActive"] as? Bool == true { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertTrue(portal.intent.wantsVisible)
            XCTAssertEqual(portal.animationDiagnostics["gestureRequested"] as? Double ?? 0,ShelfGestureOverpull.progress(rawAmount:1.3,origin:0,limit:0.1))
            XCTAssertEqual(portal.animationDiagnostics["gestureReleasePath"] as? String,"openingMomentum",
                           "The latest queued terminal commits one momentum-driven opening")
            try await waitForRest(portal)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertEqual(portal.panel?.alphaValue,1)
            XCTAssertNotNil(portal.canvas?.search.currentEditor())

            portal.dismiss(.escape)
            send(3,.inward,1.4,phase:.tracking)
            XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,true)
            portal.cancelGesture(3)
            try await Task.sleep(for:.milliseconds(650))
            XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.panel?.isVisible == true)
            XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,false)
            try await portal.stop()
            try Data().write(to:directory.appendingPathComponent("STOP"))
            try await Task.sleep(for:.milliseconds(80))
            let rows=try String(contentsOf:trace).split(separator:"\n").map {
                try JSONSerialization.jsonObject(with:Data($0.utf8)) as! [String:Any]
            }.filter { $0["event"] as? String == "gestureDisplaySubmitted" && $0["token"] as? UInt == 1 }
            let first=try XCTUnwrap(rows.first { ($0["windowAlpha"] as? Double ?? 0) > 0 })
            let step=min(try XCTUnwrap(first["step"] as? Double),1.0/30)
            let rate=ShelfGesturePlayback.maximumDisplayedTrackingRate
            XCTAssertGreaterThan(try XCTUnwrap(first["windowAlpha"] as? Double),0)
            XCTAssertLessThanOrEqual(try XCTUnwrap(first["windowAlpha"] as? Double),rate*step+1e-8)
            XCTAssertGreaterThan(try XCTUnwrap(first["layerScale"] as? Double),0.85)
            XCTAssertLessThan(try XCTUnwrap(first["layerScale"] as? Double),1)
            XCTAssertLessThanOrEqual(try XCTUnwrap(first["q"] as? Double)-XCTUnwrap(first["qBefore"] as? Double),
                                     rate*min(step,1.0/120)+1e-8)
            var previousAlpha=0.0
            for row in rows {
                let alpha=try XCTUnwrap(row["windowAlpha"] as? Double)
                let frameStep=min(try XCTUnwrap(row["step"] as? Double),1.0/30)
                XCTAssertGreaterThanOrEqual(alpha,previousAlpha-1e-8)
                XCTAssertLessThanOrEqual(alpha-previousAlpha,rate*frameStep+1e-8)
                previousAlpha=alpha
            }
            XCTAssertEqual(rows.last?["finished"] as? Bool,true)
            XCTAssertEqual(previousAlpha,1)
        }
    }

    @MainActor func testNeverVisibleRejectedReleaseDoesNotCaptureKeyboardOrAnimate() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        var retired: [UInt] = []; portal.onGestureSettled = { retired.append($0) }
        XCTAssertTrue(portal.trackGesture(.init(token:1,direction:.inward,ownsGesture:true,amount:0.2,phase:.ended,rawAmount:0.2),
                                          at:anchor,on:screen,style:.init()))
        XCTAssertNil(portal.panel); XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.presentationAnimating)
        XCTAssertEqual(retired,[1])
        XCTAssertTrue(portal.trackGesture(.init(token:2,direction:.inward,ownsGesture:true,amount:0.2,rawAmount:0.2),
                                          at:anchor,on:screen,style:.init()))
        XCTAssertEqual(portal.panel?.alphaValue,0)
        XCTAssertTrue(portal.trackGesture(.init(token:2,direction:.inward,ownsGesture:true,amount:0.2,phase:.ended,rawAmount:0.2),
                                          at:anchor,on:screen,style:.init()))
        XCTAssertFalse(portal.presentationAnimating); XCTAssertFalse(portal.panel?.isVisible == true)
        XCTAssertFalse(portal.panel?.isKeyWindow == true)
        try await portal.stop()
    }

    @MainActor func testReduceMotionNotificationIsLatchedAndReverseTokensReadTheNewPreference() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        var reduced = false
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]),
                                 gestureReduceMotion:{ reduced })
        let style = TaskbarStyle(renderingMode:.liquidGlass)
        portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        func send(_ token: UInt, _ direction: ShelfPinchDirection, _ amount: Double, ended: Bool = false) {
            XCTAssertTrue(portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:min(1,amount),
                phase:ended ? .ended : .tracking,releasePaceVelocity:8,rawAmount:amount,rawVelocity:0),
                at:anchor,on:screen,style:style))
        }
        send(1,.inward,1.3)
        let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
        try await Task.sleep(for:.milliseconds(60))
        let pose = host.softShadow.affineTransform()
        reduced = true
        NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        XCTAssertTrue(portal.presentationAnimating); XCTAssertEqual(host.softShadow.affineTransform(),pose)
        send(1,.inward,1.3,ended:true)
        let openingAlpha = portal.panel?.alphaValue ?? 0
        send(2,.outward,0.2)
        XCTAssertTrue(host.softShadow.affineTransform().isIdentity,"The next physical token observes Reduce Motion")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(portal.panel?.alphaValue ?? 0,0.8*openingAlpha,accuracy:0.01)
        send(2,.outward,1,ended:true)
        try await Task.sleep(for:.milliseconds(350))
        send(3,.inward,1,ended:true)
        try await Task.sleep(for:.milliseconds(350))
        send(4,.outward,0.7)
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(portal.panel?.alphaValue ?? 0,0.3,accuracy:0.01)
        reduced = false
        NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        XCTAssertTrue(portal.presentationAnimating)
        send(4,.outward,1,ended:true)
        let inheritedAlpha = portal.panel?.alphaValue ?? 0
        send(5,.inward,0.1)
        XCTAssertEqual(portal.panel?.alphaValue,inheritedAlpha)
        try await Task.sleep(for:.milliseconds(60))
        let targetAlpha = inheritedAlpha+(1-inheritedAlpha)*(0.1/ShelfGestureOverpull.fullTravel)
        XCTAssertEqual(portal.panel?.alphaValue ?? 0,targetAlpha,accuracy:0.01)
        XCTAssertLessThan(targetAlpha,1)
        send(5,.inward,1.2,ended:true)
        try await waitForRest(portal)
        XCTAssertFalse(portal.presentationAnimating); XCTAssertEqual(portal.panel?.alphaValue,1)
        try await portal.stop()
    }

    @MainActor func testDeferredOpeningRejectsOldTerminalsExpiresAndCancelsOnStyleChange() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        let normal = TaskbarStyle(renderingMode:.normal), glass = TaskbarStyle(renderingMode:.liquidGlass)
        portal.configure(.init(),alignment:.center,animation:.scale,style:normal); portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        var retired: [UInt] = []; portal.onGestureSettled = { retired.append($0) }
        func send(_ token: UInt, received: Double, ended: Double, style: TaskbarStyle = .init()) {
            XCTAssertTrue(portal.trackGesture(.init(token:token,direction:.inward,ownsGesture:true,amount:1,
                phase:.ended,rawAmount:1.3,rawVelocity:0,receivedTime:received,terminalReceivedTime:ended),
                at:anchor,on:screen,style:style))
        }
        portal.showProof(on:screen,anchor:anchor,style:normal)
        try await Task.sleep(for:.milliseconds(450))
        portal.dismiss(.escape)
        let now = ProcessInfo.processInfo.systemUptime
        send(1,received:now-2,ended:now-1,style:normal)
        XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,false)
        XCTAssertEqual(retired,[1])
        send(2,received:now-2,ended:now-0.70,style:normal)
        XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,true)
        try await Task.sleep(for:.milliseconds(90))
        XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,false)
        XCTAssertTrue(retired.contains(2),"Expiry retires a token before ordinary close completion")
        try await Task.sleep(for:.milliseconds(500))
        XCTAssertFalse(portal.intent.wantsVisible)
        portal.showProof(on:screen,anchor:anchor,style:normal)
        try await Task.sleep(for:.milliseconds(450))
        portal.dismiss(.escape)
        let fresh = ProcessInfo.processInfo.systemUptime
        send(3,received:fresh-5,ended:fresh,style:normal)
        XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,true,
                       "A fresh terminal has its own receipt, independent of an old held pose")
        portal.configure(.init(),alignment:.center,animation:.scale,style:glass)
        XCTAssertEqual(portal.animationDiagnostics["gestureDeferred"] as? Bool,false)
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertFalse(portal.intent.wantsVisible)
        XCTAssertTrue(portal.canvas?.usesLiquidGlass == true)
        try await portal.stop()
    }
}
