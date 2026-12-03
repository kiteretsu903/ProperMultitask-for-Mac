import AppKit
import XCTest
import ScreenCaptureKit
import TaskbarCore
@testable import MacTaskbar

final class ShelfGestureMotionTests: XCTestCase {
    func points(_ scale:Double) -> [ShelfPinchContact] {
        [(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map { .init(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale) }
    }
    private func anchoredHand(_ scale:Double) -> [ShelfPinchContact] {
        let thumb=(x:0.36,y:0.32)
        return [(thumb.x,thumb.y),(0.47,0.64),(0.57,0.65),(0.66,0.60)].enumerated().map {
            .init(id:$0.offset,x:thumb.x+($0.element.0-thumb.x)*scale,y:thumb.y+($0.element.1-thumb.y)*scale)
        }
    }
    func testReversalTracksSpreadWithoutGivingUpOwnedDirection() {
        var r=ShelfPinchRecognizer()
        _=r.receive(device:1,contacts:points(1),time:0,visible:false)
        let forward=r.receive(device:1,contacts:points(0.77),time:0.03,visible:false)
        let reversed=r.receive(device:1,contacts:points(0.94),time:0.06,visible:true)
        XCTAssertTrue(reversed.ownsGesture); XCTAssertEqual(reversed.direction,.inward)
        XCTAssertLessThan(reversed.amount,forward.amount); XCTAssertLessThan(reversed.velocity,0)
        XCTAssertEqual(r.receive(device:1,contacts:points(0.65),time:0.09,visible:true).direction,.inward)
    }
    func testFirstLiftFreezesCurrentReleaseStateAndStaleSpeedExpires() {
        for releaseTime in [0.04,0.20] {
            var r=ShelfPinchRecognizer()
            _=r.receive(device:1,contacts:points(1),time:0,visible:false)
            _=r.receive(device:1,contacts:points(0.95),time:0.01,visible:false)
            let motion=r.receive(device:1,contacts:points(0.85),time:0.03,visible:false)
            XCTAssertTrue(motion.ownsGesture); XCTAssertGreaterThan(motion.velocity,1.6)
            let ended=r.receive(device:1,contacts:Array(points(0.85).prefix(3)),time:releaseTime,visible:false)
            XCTAssertEqual(ended.phase,.ended); XCTAssertTrue(ended.ownsGesture); XCTAssertFalse(r.isBlocked)
            XCTAssertTrue(ended.releasesVisible,"Confirmed inward release does not depend on a still-fresh flick")
            XCTAssertEqual(ended.amount,0.5,accuracy:0.001)
            XCTAssertEqual(r.receive(device:1,contacts:Array(points(0.85).prefix(2)),time:releaseTime+0.2,visible:false),ended,"Freeze first release velocity across remaining lift frames")
            if releaseTime > 0.1 { XCTAssertEqual(ended.velocity,0) } else { XCTAssertGreaterThan(ended.velocity,1.6) }
        }
    }
    func testFirmInwardPinchKeepsTrackingAsTheCenterMoves() {
        let squeezed=points(0.5).map { ShelfPinchContact(id:$0.id,x:$0.x+0.10,y:$0.y) }
        for hasIntermediateFrame in [false,true] {
            var recognizer=ShelfPinchRecognizer()
            _=recognizer.receive(device:1,contacts:points(1),time:0,visible:false)
            if hasIntermediateFrame {
                let inward=recognizer.receive(device:1,contacts:points(0.75),time:0.01,visible:false)
                XCTAssertGreaterThan(inward.amount,0.65)
            }
            let terminalPose=recognizer.receive(device:1,contacts:squeezed,time:0.02,visible:false)
            XCTAssertEqual(terminalPose.direction,.inward)
            XCTAssertEqual(terminalPose.amount,1)
            let released=recognizer.receive(device:1,contacts:Array(squeezed.prefix(3)),time:0.03,visible:false)
            XCTAssertEqual(released.phase,.ended)
            XCTAssertEqual(released.amount,1)
        }
    }
    func testFirmOutwardPinchKeepsTrackingAsTheCenterMoves() {
        let expanded=points(1.5).map { ShelfPinchContact(id:$0.id,x:$0.x+0.10,y:$0.y) }
        for hasIntermediateFrame in [false,true] {
            var recognizer=ShelfPinchRecognizer()
            _=recognizer.receive(device:1,contacts:points(1),time:0,visible:true)
            if hasIntermediateFrame {
                let outward=recognizer.receive(device:1,contacts:points(1.25),time:0.01,visible:true)
                XCTAssertGreaterThan(outward.amount,ShelfPinchSnapshot.commitAmount)
            }
            let pose=recognizer.receive(device:1,contacts:expanded,time:0.02,visible:true)
            XCTAssertEqual(pose.direction,.outward)
            XCTAssertEqual(pose.amount,1)
            let released=recognizer.receive(device:1,contacts:Array(expanded.prefix(3)),time:0.03,visible:true)
            XCTAssertEqual(released.phase,.ended)
            XCTAssertEqual(released.amount,1)
        }
    }
    func testSingleFramePinchAroundAnchoredThumbStillCommits() {
        let compact=anchoredHand(1), expanded=anchoredHand(1.5)
        for direction in [ShelfPinchDirection.inward,.outward] {
            let (first,last) = direction == .inward ? (expanded,compact) : (compact,expanded)
            var recognizer=ShelfPinchRecognizer()
            _=recognizer.receive(device:1,contacts:first,time:0,visible:direction == .outward)
            let pose=recognizer.receive(device:1,contacts:last,time:0.01,visible:direction == .outward)
            XCTAssertEqual(pose.direction,direction)
            XCTAssertEqual(pose.amount,1)
            XCTAssertTrue(pose.commitsOnRelease)
        }

        var recognizer=ShelfPinchRecognizer()
        _=recognizer.receive(device:1,contacts:compact,time:0,visible:true)
        let translated = compact.map { ShelfPinchContact(id:$0.id,x:$0.x+($0.id == 0 ? 0 : 0.18),y:$0.y) }
        XCTAssertNil(recognizer.receive(device:1,contacts:translated,time:0.01,visible:true).direction)
        recognizer.reset()
        _=recognizer.receive(device:1,contacts:compact,time:0,visible:false)
        XCTAssertFalse(recognizer.receive(device:1,contacts:expanded,time:0.01,visible:false).ownsGesture)
    }
    func testFirstRecognizedInwardFrameKeepsQuickFlickVelocity() {
        for releaseTime in [0.036,0.14] {
            var recognizer=ShelfPinchRecognizer()
            _=recognizer.receive(device:1,contacts:points(1),time:0,visible:false)
            let flicked=recognizer.receive(device:1,contacts:points(0.85),time:0.02,visible:false)
            XCTAssertEqual(flicked.amount,0.5,accuracy:0.001)
            XCTAssertGreaterThan(flicked.velocity,1.6)
            _=recognizer.receive(device:1,contacts:points(0.85),time:0.028,visible:false)
            let released=recognizer.receive(device:1,contacts:Array(points(0.85).prefix(3)),time:releaseTime,visible:false)
            XCTAssertEqual(released.phase,.ended)
            XCTAssertEqual(released.velocity,releaseTime < 0.1 ? flicked.velocity : 0)
        }
    }
    func testReleasePaceSurvivesSaturationAndSmallReboundInBothDirections() throws {
        for direction in [ShelfPinchDirection.inward,.outward] {
            let visible=direction == .outward
            let sign=visible ? 1.0 : -1.0
            for partialLift in [false,true] {
                let source=ShelfTrackpadSource(acceptingFrames:true)
                defer { source.stop() }
                source.updateVisible(visible)
                func frame(_ amount:Double,_ time:Double,count:Int = 4) throws {
                    let epoch=try XCTUnwrap(source.beginCallback())
                    defer { source.endCallback() }
                    let contacts=Array(points(1+sign*0.30*amount).prefix(count))
                    source.receive(device:1,contacts:contacts,time:time,expectedGeneration:epoch)
                }
                try frame(0,0); try frame(0.98,0.020)
                try frame(1.01,0.040); try frame(1.00,0.050)
                try frame(1.00,0.055,count:partialLift ? 3 : 0)
                let release=source.snapshot()
                XCTAssertEqual(release.phase,.ended)
                XCTAssertEqual(release.direction,direction)
                XCTAssertEqual(release.amount,1,accuracy:1e-10)
                XCTAssertLessThan(abs(release.velocity),2)
                XCTAssertEqual(release.releasePaceVelocity,8)
                XCTAssertTrue(release.commitsOnRelease)
                if partialLift { try frame(0.8,0.180,count:2); try frame(0,0.185,count:0) }
                XCTAssertEqual(source.snapshot(),release)
            }
        }
    }
    func testPaceExpiresAcrossAStopAndUsesFreshMotionAfterwards() throws {
        var r=ShelfPinchRecognizer()
        func frame(_ amount:Double,_ time:Double) {
            _=r.receive(device:1,contacts:points(1-0.30*amount),time:time,visible:false)
        }
        frame(0,0); frame(0.82,0.020); frame(0.87,0.045)
        XCTAssertEqual(r.releaseSnapshot(at:0.110).releasePaceVelocity,8)
        XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:0.130).releasePaceVelocity),2,accuracy:1e-10)
        frame(0.87,0.14); frame(0.875,0.16); frame(0.87,0.18)
        XCTAssertEqual(r.releaseSnapshot(at:0.19).releasePaceVelocity,0)
        frame(0.97,0.20)
        XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:0.21).releasePaceVelocity),5,accuracy:1e-10)
    }
    func testSmallFramesAccumulateIntoMeaningfulPaceAtHighSampleRates() throws {
        for (sampleRate,speed) in [(120.0,2.8),(240.0,5.0)] {
            var r=ShelfPinchRecognizer()
            let step=1/sampleRate
            func frame(_ amount:Double,_ time:Double) {
                _=r.receive(device:1,contacts:points(1-0.30*amount),time:time,visible:false)
            }
            frame(0,0)
            for i in 1...12 { frame(Double(i)*step*speed,Double(i)*step) }
            XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:13*step).releasePaceVelocity),speed,accuracy:1e-10)
            let held=12*step*speed
            frame(held,0.25); frame(held,0.27)
            XCTAssertEqual(r.releaseSnapshot(at:0.27).releasePaceVelocity,0)
            for i in 1...12 { frame(held+Double(i)*step*speed,0.27+Double(i)*step) }
            XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:0.27+13*step).releasePaceVelocity),speed,accuracy:1e-10)
        }
    }
    func testReversalReplacesPositivePaceEvenAboveClippedProgress() throws {
        var r=ShelfPinchRecognizer()
        func frame(_ amount:Double,_ time:Double) -> ShelfPinchSnapshot {
            r.receive(device:1,contacts:points(1-0.30*amount),time:time,visible:false)
        }
        _=frame(0,0); _=frame(1.2,0.02); _=frame(1.19,0.03)
        XCTAssertEqual(r.releaseSnapshot(at:0.03).releasePaceVelocity,8)
        XCTAssertEqual(frame(1.17,0.04).amount,1)
        XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:0.04).releasePaceVelocity),-1.5,accuracy:1e-10)
        _=frame(1.23,0.05)
        XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:0.06).releasePaceVelocity),6,accuracy:1e-10)
    }
    func testReversalMeasuresFromTheActualTurningPointAndEndOfShortHold() throws {
        for (frames,expected) in [([(0.70,0.02),(0.724,0.03),(0.685,0.04)],-3.9),
                                  ([(0.71,0.02),(0.71,0.06),(0.71,0.10),(0.62,0.11)],-8.0)] {
            var r=ShelfPinchRecognizer()
            _=r.receive(device:1,contacts:points(1),time:0,visible:false)
            for (amount,time) in frames {
                _=r.receive(device:1,contacts:points(1-0.30*amount),time:time,visible:false)
            }
            let time=try XCTUnwrap(frames.last?.1)+0.002
            XCTAssertEqual(try XCTUnwrap(r.releaseSnapshot(at:time).releasePaceVelocity),expected,accuracy:1e-10)
        }
    }
    func testFastMotionInSameDirectionRestartsPaceAfterShortHold() {
        for heldAmount in [0.60,0.62] {
            var r=ShelfPinchRecognizer()
            for (amount,time) in [(0.0,0.0),(0.60,0.012),(heldAmount,0.025),
                                  (heldAmount,0.050),(heldAmount,0.092),(heldAmount+0.09,0.102)] {
                _=r.receive(device:1,contacts:points(1-0.30*amount),time:time,visible:false)
            }
            XCTAssertEqual(r.releaseSnapshot(at:0.118).releasePaceVelocity,8)
        }
    }
    func testContactsAfterFirstLiftCannotUndoAReleasedPinch() {
        let source=ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        var values:[ShelfPinchSnapshot]=[]
        source.update={ values.append($0) }
        var capture=ShelfPinchCapture()
        func frame(_ points:[ShelfPinchContact],_ time:Double) {
            let epoch=source.beginCallback()!
            source.receive(device:1,contacts:points,time:time,expectedGeneration:epoch)
            source.endCallback()
        }
        frame(points(1),0)
        XCTAssertEqual(capture.receive(phase:1,snapshot:source.snapshot(),time:0),.pending)
        frame(points(0.75),0.01)
        frame(Array(points(0.75).prefix(3)),0.02)
        let released=source.snapshot()
        frame(Array(points(0.75).prefix(3))+[.init(id:9,x:0.5,y:0.5)],0.03)
        XCTAssertEqual(values.map(\.phase),[.tracking,.ended])
        XCTAssertTrue(source.accepts(released.token),"Release remains deliverable")
        frame(points(0.5),0.04)
        XCTAssertEqual(source.snapshot(),released,"Tail contacts cannot replace the release")
        frame([],0.05)
        XCTAssertEqual(capture.receive(phase:4,snapshot:source.snapshot(),time:0.05),.own,
                       "A pending native terminal still matches the completed inward pinch")
        source.finishCapture(released.token)
        XCTAssertNil(source.snapshot().direction,"Native retirement ends the release handoff")
        frame(points(1),0.06)
        XCTAssertFalse(source.accepts(released.token))
    }
    func testOverlappingTrackpadCannotBorrowAnotherDevicesReleasedPinch() {
        let source=ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        var values:[ShelfPinchSnapshot]=[]
        source.update={ values.append($0) }
        func frame(_ contacts:[ShelfPinchContact],_ time:Double,device:UInt = 1) {
            let epoch=source.beginCallback()!
            source.receive(device:device,contacts:contacts,time:time,expectedGeneration:epoch)
            source.endCallback()
        }
        frame(points(1),0); frame(points(0.75),0.01)
        frame(Array(points(0.75).prefix(3)),0.02)
        let released=source.snapshot()
        frame(points(1),0.03,device:2)
        XCTAssertEqual(values.map(\.phase),[.tracking,.ended],"Device A already lifted")
        XCTAssertFalse(source.accepts(released.token))
        var capture=ShelfPinchCapture()
        XCTAssertEqual(capture.receive(phase:1,snapshot:source.snapshot(),time:0.03),.pending)
        XCTAssertEqual(capture.receive(phase:4,snapshot:source.snapshot(),time:0.04),.pass)
    }
    @MainActor func testRapidPinchesSettleNativePanelThroughReleaseTailInBothDirections() async throws {
        _=NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.main)
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal=ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        let style=TaskbarStyle(renderingMode:.liquidGlass)
        portal.configure(.init(),alignment:.center,animation:.scale,style:style)
        portal.start()
        let source=ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        portal.onVisibilityChange={ visible in source.updateVisible(visible) }
        let mailbox=ShelfGestureMailbox()
        let anchor=NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        source.update={ mailbox.publish($0) }
        mailbox.deliver={ sample,_ in
            portal.trackGesture(sample,at:anchor,on:screen,style:style)
        }
        func frame(_ contacts:[ShelfPinchContact],_ time:Double) {
            let epoch=source.beginCallback()!
            source.receive(device:1,contacts:contacts,time:time,expectedGeneration:epoch)
            source.endCallback()
        }
        frame(points(1),0); frame(points(0.75),0.01)
        try await Task.sleep(for:.milliseconds(40))
        let panel=try XCTUnwrap(portal.panel)
        XCTAssertTrue(panel.isVisible)
        let squeezed=points(0.5).map { ShelfPinchContact(id:$0.id,x:$0.x+0.10,y:$0.y) }
        frame(squeezed,0.02)
        let tail=Array(squeezed.prefix(3))
        frame(tail,0.03); frame(tail+[.init(id:9,x:0.5,y:0.5)],0.04); frame([],0.05)
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertTrue(portal.intent.wantsVisible); XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue,1)
        XCTAssertFalse(portal.presentationAnimating)

        let expanded=anchoredHand(1.5)
        frame(anchoredHand(1),0.1); frame(expanded,0.11)
        try await Task.sleep(for:.milliseconds(40))
        XCTAssertTrue(portal.presentationAnimating)
        XCTAssertTrue(panel.isVisible)
        let outwardTail=Array(expanded.prefix(3))
        frame(outwardTail,0.13); frame(outwardTail+[.init(id:9,x:0.5,y:0.5)],0.14); frame([],0.15)
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(portal.presentationAnimating)
        try await portal.stop()
    }
    @MainActor func testMailboxTerminalDominatesLateTrackingPublication() async {
        for terminal in [ShelfPinchSnapshot.Phase.ended,.cancelled] {
            let box=ShelfGestureMailbox(); var values:[ShelfPinchSnapshot]=[]
            box.deliver={ sample,_ in values.append(sample) }
            box.publish(.init(token:9,direction:.inward,ownsGesture:true,amount:0.6,phase:terminal))
            box.publish(.init(token:9,direction:.inward,ownsGesture:true,amount:0.5))
            box.publish(.init(token:9,direction:.inward,ownsGesture:true,amount:0.2,phase:.ended))
            try? await Task.sleep(for:.milliseconds(20))
            XCTAssertEqual(values.count,1); XCTAssertEqual(values.first?.phase,terminal)
        }
    }
    func testNativeCaptureRetirementCannotLoseRawLiftCompletion() {
        let source=ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        var values:[ShelfPinchSnapshot]=[]; source.update={ values.append($0) }
        func frame(_ scale:Double?,_ time:Double) { let epoch=source.beginCallback()!; source.receive(device:1,contacts:scale.map(points) ?? [],time:time,expectedGeneration:epoch); source.endCallback() }
        frame(1,0); frame(0.7,0.03); let token=source.snapshot().token
        source.finishCapture(token); frame(nil,0.05)
        XCTAssertEqual(values.last?.phase,.ended); XCTAssertEqual(values.last?.token,token)
        XCTAssertNil(source.snapshot().direction,"Native capture retirement must remain effective")
    }
    @MainActor func testRealPortalReversalReleaseCancelAndExternalInterruption() async throws {
        _=NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            let portal=ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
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
            XCTAssertTrue(portal.presentationAnimating); XCTAssertTrue(host.isTrackingGesture)
            XCTAssertLessThan(panel.alphaValue,0.35,"The first tracking sample cannot jump to its requested pose")
            XCTAssertNil(host.hitTest(NSPoint(x:200,y:200)))
            pose(1,.inward,0.75); pose(1,.inward,0.25)
            XCTAssertEqual(panel.frame,frame)
            pose(1,.inward,0.25,.ended); try await Task.sleep(for:.milliseconds(320))
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.intent.wantsVisible)
            XCTAssertFalse(host.isTrackingGesture); XCTAssertFalse(portal.presentationAnimating)
            pose(2,.inward,0.48); panel=try XCTUnwrap(portal.panel)
            pose(2,.inward,0.48,.ended,velocity:2.4); try await Task.sleep(for:.milliseconds(420))
            XCTAssertTrue(portal.intent.wantsVisible); XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(host.isTrackingGesture); XCTAssertNil(host.glassDeparture)
            XCTAssertEqual(panel.alphaValue,1)
            XCTAssertEqual(portal.canvas?.layer?.opacity,1)
            XCTAssertTrue(portal.canvas?.search.currentEditor() != nil,"Committed opening is ready to search")
            pose(3,.outward,0.8); pose(3,.outward,0.25); pose(3,.outward,0.25,.ended)
            try await Task.sleep(for:.milliseconds(320)); XCTAssertTrue(portal.intent.wantsVisible)
            pose(4,.outward,0.48); pose(4,.outward,0.48,.ended,velocity:2.4)
            try await Task.sleep(for:.milliseconds(420)); XCTAssertFalse(panel.isVisible)
            pose(5,.inward,0.55); portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.presentationAnimating); XCTAssertFalse(host.isTrackingGesture)
            try await portal.stop()
        }
    }
    func testReleaseStartsAtTrackedVisibilityAndCarriesVelocityInBothDirections() {
        for (from,target,velocity) in [(0.48,1.0,2.4),(0.52,0.0,-2.4),(0.88,1.0,8.0),(0.2,0.0,3.0)] {
            let motion=ShelfGestureSettle(from:from,target:target,velocity:velocity,reduced:false)
            XCTAssertEqual(motion.visibility(at:0),from)
            XCTAssertEqual(motion.visibility(at:motion.duration),target)
            let samples=(0...60).map { motion.visibility(at:Double($0)*motion.duration/60) }
            XCTAssertTrue(zip(samples,samples.dropFirst()).allSatisfy { target > from ? $0 <= $1 : $0 >= $1 })
            let step=0.00001, initial=(motion.visibility(at:step)-from)/step
            let expected=(target-from)*velocity > 0
                ? min(abs(velocity),ShelfGesturePlayback.rate(fastFraction:ShelfGesturePlayback.fastFraction(for:abs(velocity)),
                      upTo:ShelfGesturePlayback.maximumMonotonicEntryRate),3*abs(target-from)/motion.duration) : 0
            XCTAssertEqual(abs(initial),expected,accuracy:0.002)
        }
    }
    func testTrackingAndReleaseRemainBoundedInBothDirections() {
        let frameInterval=1.0/120
        for (starting,target) in [(0.0,1.0),(1.0,0.0)] {
            for reduced in [false,true] {
                var playback=ShelfGesturePlayback(visibility:starting)
                playback.track(visibility:target,velocity:target == 1 ? 8 : -8)
                for _ in 0..<3 {
                    let previous=playback.visibility
                    XCTAssertFalse(playback.advance(seconds:frameInterval))
                    XCTAssertGreaterThan(abs(playback.visibility-previous),0)
                    XCTAssertTrue((0...1).contains(playback.visibility))
                }
                let releasedFrom=playback.visibility
                let maximumReleaseStep=(reduced ? 12 : max(ShelfGesturePlayback.maximumDisplayedReleaseRate,
                                                          abs(playback.velocity)))*frameInterval
                playback.settle(to:target,velocity:target == 1 ? 8 : -8,reduced:reduced)
                XCTAssertEqual(playback.visibility,releasedFrom)
                for _ in 0..<60 {
                    let previous=playback.visibility
                    let finished=playback.advance(seconds:frameInterval)
                    XCTAssertLessThanOrEqual(abs(playback.visibility-previous),maximumReleaseStep+1e-10)
                    if finished { break }
                }
                XCTAssertEqual(playback.visibility,target)
            }
        }
    }
    func testDelayedDisplayCallbackDoesNotSkipTheTransition() {
        var playback=ShelfGesturePlayback(visibility:0)
        playback.track(visibility:1,velocity:8)
        XCTAssertFalse(playback.advance(seconds:0.5))
        XCTAssertGreaterThan(playback.visibility,0)
        XCTAssertLessThan(playback.visibility,1)
        playback.settle(to:1,velocity:8,reduced:false)
        XCTAssertFalse(playback.advance(seconds:0.5))
        XCTAssertLessThan(playback.visibility,1)
    }
    func testReleaseDurationShortensToTheUnified100msReferenceInBothDirections() {
        for (from,target) in [(0.0,1.0),(1.0,0.0)] {
            let direction=target-from
            let durations=(2...8).map {
                ShelfGestureSettle(from:from,target:target,velocity:Double($0)*direction,reduced:false).duration
            }
            XCTAssertTrue(zip(durations,durations.dropFirst()).allSatisfy { $0 > $1 })
            XCTAssertEqual(durations.first ?? 0,0.30,accuracy:0.001)
            XCTAssertEqual(durations.last ?? 0,0.100,accuracy:1e-10)
            let cappedTail=ShelfGestureSettle(from:from,target:target,velocity:0,paceVelocity:8*direction,reduced:false)
            XCTAssertEqual(cappedTail.duration,0.100,accuracy:1e-10)
            let reduced=ShelfGestureSettle(from:from,target:target,velocity:8*direction,reduced:true)
            XCTAssertEqual(reduced.duration,0.125,accuracy:1e-10)
            let reversal=ShelfGestureSettle(from:from,target:target,velocity:-8*direction,reduced:false)
            XCTAssertEqual(reversal.duration,durations.first)
        }
    }
    func testZeroDistanceCompletionKeepsReducedMotionReadinessTiming() {
        let normal = ShelfGestureSettle(from:1,target:1,velocity:6,reduced:false)
        let reduced = ShelfGestureSettle(from:1,target:1,velocity:6,reduced:true)
        let near = ShelfGestureSettle(from:1-1e-8,target:1,velocity:0.001,reduced:true)
        XCTAssertEqual(normal.duration,0)
        XCTAssertEqual(reduced.duration,0.1)
        XCTAssertEqual(near.duration,0.1)
    }

    func testFastPartialTakeoverRetainsFastPaceAndScaledEntryVelocity() {
        for (from,target,sign) in [(0.25,0.0,-1.0),(0.75,1.0,1.0)] {
            let motion=ShelfGestureSettle(from:from,target:target,velocity:2*sign,paceVelocity:8*sign,reduced:false)
            XCTAssertEqual(motion.duration,0.055,accuracy:1e-10)
            let step=0.000001
            XCTAssertEqual((motion.visibility(at:step)-from)/step,2*sign,accuracy:0.002)
        }
    }
    @MainActor func testOppositeGestureTakesOverWithoutJumpingToAnEndpoint() async throws {
        _=NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.main)
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal=ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        let style=TaskbarStyle(renderingMode:.liquidGlass)
        portal.configure(.init(),alignment:.center,animation:.scale,style:style)
        portal.start()
        let anchor=NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        func release(_ token:UInt,_ direction:ShelfPinchDirection) {
            XCTAssertTrue(portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:1,velocity:8,phase:.ended),
                                             at:anchor,on:screen,style:style))
        }
        func movingAlpha(_ panel:NSPanel) async throws -> Double {
            for _ in 0..<40 {
                let alpha=panel.alphaValue
                if alpha > 0, alpha < 1 { return alpha }
                try await Task.sleep(for:.milliseconds(4))
            }
            return panel.alphaValue
        }
        func waitForRest() async throws {
            for _ in 0..<200 {
                if !portal.presentationAnimating { return }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertFalse(portal.presentationAnimating,"Timed out waiting for native rest")
        }
        release(1,.inward)
        let panel=try XCTUnwrap(portal.panel)
        let opening=try await movingAlpha(panel)
        XCTAssertGreaterThan(opening,0); XCTAssertLessThan(opening,1)
        release(2,.outward)
        XCTAssertEqual(panel.alphaValue,opening)
        try await waitForRest()
        XCTAssertFalse(panel.isVisible)

        release(3,.inward)
        try await waitForRest()
        let reopened=try XCTUnwrap(portal.panel)
        release(4,.outward)
        let closing=try await movingAlpha(reopened)
        XCTAssertGreaterThan(closing,0); XCTAssertLessThan(closing,1)
        release(5,.inward)
        XCTAssertEqual(reopened.alphaValue,closing)
        try await waitForRest()
        XCTAssertTrue(reopened.isVisible); XCTAssertEqual(reopened.alphaValue,1)
        XCTAssertFalse(portal.presentationAnimating)
        try await portal.stop()
    }
    @MainActor func testReducedMotionUsesOnlyWindowOpacity() {
        let frame=NSRect(x:0,y:0,width:700,height:500)
        let host=ShelfRevealHost(canvas:ShelfCanvas(frame:frame))
        let panel=NSPanel(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView=host; host.present(frame)
        host.beginGesturePresentation(reduced:true); host.setGestureVisibility(0.4)
        XCTAssertEqual(panel.alphaValue,0.4)
        XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
        XCTAssertEqual(host.canvas.layer?.opacity,1)
        XCTAssertNil(host.glassDeparture)
    }
    @MainActor func testRenderedContinuousPosesAndReverseOnNativeGlassAndNormal() async throws {
        guard let path=ProcessInfo.processInfo.environment["TASKBAR_GESTURE_MOTION_CAPTURE"] else { throw XCTSkip("Opt-in native rendered gesture fixture") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen recording is required for native rendered poses") }
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory); NSApp.activate(ignoringOtherApps:true)
        let root=URL(fileURLWithPath:path); try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for glass in [false,true] {
            let backdrop=NSWindow(contentRect:NSRect(x:180,y:160,width:900,height:650),styleMask:.borderless,backing:.buffered,defer:false)
            backdrop.level = .screenSaver; backdrop.isReleasedWhenClosed=false; backdrop.backgroundColor=NSColor(calibratedRed:0.16,green:0.27,blue:0.39,alpha:1); backdrop.orderFrontRegardless()
            defer { backdrop.orderOut(nil) }
            let canvas=ShelfCanvas(frame:NSRect(x:0,y:0,width:860,height:610))
            let host=ShelfRevealHost(canvas:canvas)
            let panel=NSPanel(contentRect:NSRect(x:200,y:180,width:860,height:610),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue+1); panel.isOpaque=false; panel.backgroundColor = .clear; panel.contentView=host
            canvas.style(.init(dark:true,renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
            let icon=try XCTUnwrap(ArtworkQueue.prepare(URL(fileURLWithPath:"/System/Applications/Messages.app"),pixels:128))
            canvas.project((0..<24).map { ShelfTileContent(id:"fixture\($0)",name:"Application \($0)",detail:"",folder:false,available:true,artwork:[icon]) },scope:nil,title:"",searching:false,selection:nil)
            host.present(canvas.bounds); canvas.layoutSubtreeIfNeeded(); host.setHeaderVisible(true); panel.orderFrontRegardless(); panel.displayIfNeeded()
            defer { host.cancelDeparture(); panel.orderOut(nil) }
            try await Task.sleep(for:.milliseconds(220))
            host.beginGesturePresentation(reduced:false)
            let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
            let screen=try XCTUnwrap(panel.screen), number=try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).uint32Value
            let display=try XCTUnwrap(content.displays.first { $0.displayID == number })
            let windows=content.windows.filter { $0.windowID == CGWindowID(panel.windowNumber) || $0.windowID == CGWindowID(backdrop.windowNumber) }
            XCTAssertEqual(windows.count,2)
            let filter=SCContentFilter(display:display,including:windows)
            var records:[[String:Any]]=[]
            for (index,value) in [0.25,0.55,1.0,0.55,0.25].enumerated() {
                host.setGestureVisibility(value); CATransaction.flush(); try await Task.sleep(for:.milliseconds(220))
                let config=SCStreamConfiguration(); config.width=860; config.height=610; config.showsCursor=false; config.ignoreShadowsSingleWindow=true; config.pixelFormat=kCVPixelFormatType_32BGRA
                config.sourceRect=NSRect(x:panel.frame.minX-screen.frame.minX,y:screen.frame.maxY-panel.frame.maxY,width:panel.frame.width,height:panel.frame.height)
                if #available(macOS 15, *) { config.captureDynamicRange = .SDR }
                config.colorSpaceName = CGColorSpace.sRGB
                let cg=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
                let bitmap=NSBitmapImageRep(cgImage:cg); try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:root.appendingPathComponent("\(glass ? "glass" : "normal")-\(index)-\(value).png"))
                records.append(["index":index,"visibility":value,"width":cg.width,"height":cg.height])
            }
            try JSONSerialization.data(withJSONObject:records,options:.prettyPrinted).write(to:root.appendingPathComponent("\(glass ? "glass" : "normal")-poses.json"))
            host.cancelDeparture(); XCTAssertEqual(canvas.layer?.opacity,1)
        }
    }
}
