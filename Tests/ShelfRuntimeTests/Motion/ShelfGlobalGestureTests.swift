import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfGlobalGestureTests: XCTestCase {
    func testVersionedSettingsUseEffectiveAppsAndNeverRequireTahoeSwitch() {
        let off=ShelfGestureSystemSettings.resolve(majorVersion:27,legacyDock:true,deviceStates:[false,false],showDesktop:false)
        XCTAssertEqual(off.launchpad,false); XCTAssertTrue(off.summary.contains("System Apps: Off"))
        XCTAssertTrue(off.allowsRawFallback(.inward)); XCTAssertFalse(off.openingConflict)
        for version in [14,15] {
            let old=ShelfGestureSystemSettings.resolve(majorVersion:version,legacyDock:true,deviceStates:[false],showDesktop:true)
            XCTAssertTrue(old.openingConflict); XCTAssertEqual(old.openingName,"Launchpad")
            XCTAssertFalse(old.allowsRawFallback(.inward))
        }
        let tahoe=ShelfGestureSystemSettings.resolve(majorVersion:26,legacyDock:true,deviceStates:[true],showDesktop:true)
        XCTAssertNil(tahoe.openingName); XCTAssertFalse(tahoe.openingConflict); XCTAssertFalse(tahoe.openingUnknown)
        XCTAssertFalse(tahoe.allowsRawFallback(.inward),"No separate switch is not proof the system gesture is disabled")
        XCTAssertFalse(tahoe.summary.contains("Apps")); XCTAssertFalse(tahoe.summary.contains("Launchpad"))
        XCTAssertNil(ShelfGestureSystemSettings.combine([])); XCTAssertNil(ShelfGestureSystemSettings.combine([false,nil]))
        XCTAssertEqual(ShelfGestureSystemSettings.combine([false,true]),true)
        XCTAssertEqual(ShelfGestureSystemSettings.pinchState(NSNumber(value:0)),false)
        XCTAssertEqual(ShelfGestureSystemSettings.pinchState(NSNumber(value:2)),true)
        for value: Any in ["0",NSNumber(value:true),NSNumber(value:-1),NSNumber(value:0.5)] {
            XCTAssertNil(ShelfGestureSystemSettings.pinchState(value))
        }
    }
    @MainActor func testEnabledAndUnknownSystemPinchWarnButOnlyOwnedProgressIsDelivered() async {
        for setting in [true,nil] as [Bool?] {
            let input=Input(), capture=Capture(), monitor=Monitor()
            let service=ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:setting,showDesktop:true) },permission:{true},makeMonitor:{ _ in monitor })
            var values:[ShelfPinchSnapshot]=[]; service.progress={ values.append($0) }; service.configure(enabled:true)
            XCTAssertTrue(service.registered); XCTAssertTrue(input.inward); XCTAssertTrue(service.status.hasPrefix("Ready"))
            XCTAssertTrue(service.needsAttention)
            input.publish(.inward); try? await Task.sleep(for:.milliseconds(20))
            XCTAssertTrue(values.isEmpty,"A raw pose cannot bypass native ownership when the system setting is enabled or unknown")
            input.invalidateSession(); capture.ownedToken=input.token
            input.publish(.inward); try? await Task.sleep(for:.milliseconds(20))
            XCTAssertEqual(values.map(\.phase),[.tracking]); XCTAssertEqual(values.last?.token,input.token)
            service.stop()
        }
    }
    func points(_ scale: Double = 1, dx: Double = 0) -> [ShelfPinchContact] {
        [(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map {
            .init(id:$0.offset,x:0.5+$0.element.0*scale+dx,y:0.5+$0.element.1*scale)
        }
    }
    func testContinuousContractionKeepsDirectionUntilFirstLiftAndResetsAfterAllLift() {
        var recognizer = ShelfPinchRecognizer()
        XCTAssertNil(recognizer.receive(device:1,contacts:points(),time:0,visible:false).direction)
        let first = recognizer.receive(device:1,contacts:points(0.94),time:0.01,visible:false)
        XCTAssertEqual(first.direction,.inward); XCTAssertTrue(first.ownsGesture)
        let contracted = recognizer.receive(device:1,contacts:points(0.75),time:0.02,visible:false)
        let continued = recognizer.receive(device:1,contacts:points(0.5),time:0.03,visible:true)
        XCTAssertEqual(continued.direction,.inward); XCTAssertTrue(continued.ownsGesture)
        XCTAssertGreaterThan(continued.rawAmount ?? 0,contracted.rawAmount ?? 0)
        let ended = recognizer.receive(device:1,contacts:Array(points().prefix(2)),time:0.04,visible:true)
        XCTAssertEqual(ended.phase,.ended); XCTAssertEqual(ended.direction,.inward)
        _ = recognizer.receive(device:1,contacts:[],time:0.05,visible:true)
        _ = recognizer.receive(device:1,contacts:points(),time:0.06,visible:true)
        let next = recognizer.receive(device:1,contacts:points(1.25),time:0.07,visible:true)
        XCTAssertEqual(next.direction,.outward); XCTAssertTrue(next.ownsGesture)
    }
    func testClosedOutwardPassesAndVisibilityIsLatched() {
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
        let result = recognizer.receive(device:1,contacts:points(1.25),time:0.01,visible:true)
        XCTAssertEqual(result.direction,.outward); XCTAssertFalse(result.ownsGesture)
    }
    func testTwoFingerZoomAndFourFingerTranslationDoNotGainOwnership() {
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:Array(points().prefix(2)),time:0,visible:false)
        XCTAssertNil(recognizer.receive(device:1,contacts:Array(points(0.5).prefix(2)),time:0.01,visible:false).direction)
        _ = recognizer.receive(device:1,contacts:[],time:0.02,visible:false)
        _ = recognizer.receive(device:1,contacts:points(),time:0.03,visible:false)
        XCTAssertNil(recognizer.receive(device:1,contacts:points(1,dx:0.10),time:0.04,visible:false).direction)
        XCTAssertFalse(recognizer.receive(device:1,contacts:points(0.5),time:0.05,visible:false).ownsGesture)
    }
    func testAddedFingerReplacementAndPartialLiftContaminateSession() {
        for modification in [points()+[.init(id:5,x:0.5,y:0.5)],
                             points().enumerated().map { ShelfPinchContact(id:$0.offset+10,x:$0.element.x,y:$0.element.y) },
                             Array(points().prefix(3))] {
            var recognizer = ShelfPinchRecognizer()
            _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
            _ = recognizer.receive(device:1,contacts:modification,time:0.01,visible:false)
            XCTAssertFalse(recognizer.receive(device:1,contacts:points(0.5),time:0.02,visible:false).ownsGesture)
        }
    }
    func testOverlappingDevicesMustBothLift() {
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
        _ = recognizer.receive(device:2,contacts:points(),time:0.01,visible:false)
        _ = recognizer.receive(device:1,contacts:[],time:0.02,visible:false)
        XCTAssertFalse(recognizer.receive(device:2,contacts:points(0.5),time:0.03,visible:false).ownsGesture)
        _ = recognizer.receive(device:2,contacts:[],time:0.04,visible:false)
        _ = recognizer.receive(device:2,contacts:points(),time:0.05,visible:false)
        XCTAssertEqual(recognizer.receive(device:2,contacts:points(0.7),time:0.06,visible:false).direction,.inward)
        XCTAssertTrue(recognizer.snapshot.ownsGesture)
    }
    func testInvalidFramesStaleTimeAndCancellationFailClosed() {
        for time in [-1.0,1.0,Double.nan] {
            var recognizer = ShelfPinchRecognizer()
            _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
            XCTAssertFalse(recognizer.receive(device:1,contacts:points(0.5),time:time,visible:false).ownsGesture)
        }
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
        _ = recognizer.receive(device:1,contacts:points(0.9),time:0.01,visible:false)
        recognizer.cancelUntilLift()
        XCTAssertFalse(recognizer.receive(device:1,contacts:points(0.5),time:0.02,visible:false).ownsGesture)
        _ = recognizer.receive(device:1,contacts:[],time:0.03,visible:false)
        _ = recognizer.receive(device:1,contacts:points(),time:0.04,visible:false)
        XCTAssertEqual(recognizer.receive(device:1,contacts:points(0.5),time:0.05,visible:false).direction,.inward)
        XCTAssertTrue(recognizer.snapshot.ownsGesture)
    }
    func testIdleOtherDeviceFramesAndIdleCancellationDoNotPoisonPinch() {
        var recognizer = ShelfPinchRecognizer()
        recognizer.cancelUntilLift()
        _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
        _ = recognizer.receive(device:2,contacts:[],time:0.01,visible:false)
        XCTAssertEqual(recognizer.receive(device:1,contacts:points(0.7),time:0.02,visible:false).direction,.inward)
        XCTAssertTrue(recognizer.snapshot.ownsGesture)
        _ = recognizer.receive(device:1,contacts:[],time:0.03,visible:true)
        recognizer.cancelUntilLift() // Late native Ended / idle Space invalidation.
        _ = recognizer.receive(device:1,contacts:points(),time:0.04,visible:true)
        XCTAssertEqual(recognizer.receive(device:1,contacts:points(1.3),time:0.05,visible:true).direction,.outward)
        XCTAssertTrue(recognizer.snapshot.ownsGesture)
    }
    func testRetainedDeviceRestartKeepsAllLiftBarrier() {
        var recognizer = ShelfPinchRecognizer()
        _ = recognizer.receive(device:1,contacts:points(),time:0,visible:false)
        XCTAssertEqual(recognizer.receive(device:1,contacts:points(0.7),time:0.01,visible:false).direction,.inward)
        XCTAssertTrue(recognizer.snapshot.ownsGesture)
        recognizer.cancelUntilLift(); recognizer.retainDevices([1])
        _ = recognizer.receive(device:1,contacts:points(0.7),time:0.02,visible:true)
        XCTAssertFalse(recognizer.receive(device:1,contacts:points(1.3),time:0.03,visible:true).ownsGesture)
        _ = recognizer.receive(device:1,contacts:[],time:0.04,visible:true)
        _ = recognizer.receive(device:1,contacts:points(),time:0.05,visible:true)
        XCTAssertEqual(recognizer.receive(device:1,contacts:points(1.3),time:0.06,visible:true).direction,.outward)
        XCTAssertTrue(recognizer.snapshot.ownsGesture)
    }
    @MainActor func testProgressWaitsForMatchingCaptureAndPassthroughCancelsPresentation() async {
        let input = Input(), capture = Capture(), monitor = Monitor()
        capture.rawFallback = false
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ true },makeMonitor:{ monitor.changed = $0; return monitor })
        var values:[ShelfPinchSnapshot]=[]; service.progress = { values.append($0) }
        service.configure(enabled:true)
        input.publish(.inward)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(values.isEmpty)
        capture.ownedToken = input.token; capture.decisionChanged?(.own,input.token)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.map(\.phase),[.tracking])
        capture.ownedToken = nil; capture.decisionChanged?(.pass,input.token)
        XCTAssertEqual(values.map(\.phase),[.tracking,.cancelled])
        input.publish(.inward)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.count,2,"Late tracking cannot revive the cancelled presentation")
        service.stop()
    }
    @MainActor func testNativeStreamBeforeRawSessionForbidsUnownedProgress() async {
        let input = Input(), capture = Capture(), monitor = Monitor()
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ true },makeMonitor:{ monitor.changed = $0; return monitor })
        var values:[ShelfPinchSnapshot]=[]; service.progress = { values.append($0) }
        service.configure(enabled:true)
        capture.rawFallback = false // Native Began/passthrough predates raw contact.
        capture.decisionChanged?(.pass,input.token)
        input.invalidateSession(); input.publish(.inward)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(values.isEmpty,"An existing native stream cannot be replaced by raw-only presentation")
        service.stop()
    }
    @MainActor func testIndependentSystemDirectionSettingsKeepRawOnlyProgressAvailable() async {
        let input = Input(), capture = Capture(), monitor = Monitor()
        var settings=ShelfGestureSystemSettings(launchpad:false,showDesktop:true)
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ settings },permission:{ true },makeMonitor:{ monitor.changed = $0; return monitor })
        var directions:[ShelfPinchDirection?]=[]
        service.progress = { if $0.phase == .tracking { directions.append($0.direction) } }
        service.configure(enabled:true)
        for disabled in [ShelfPinchDirection.outward,.inward] {
            capture.disabledDirections = [disabled]
            settings.launchpad = disabled != .inward; settings.showDesktop = disabled != .outward; service.refreshSystemSettings()
            let native: ShelfPinchDirection = disabled == .inward ? .outward : .inward
            input.invalidateSession(); capture.ownedToken = input.token
            input.publish(native); try? await Task.sleep(for:.milliseconds(20))
            input.invalidateSession(); capture.ownedToken = nil
            input.publish(disabled); try? await Task.sleep(for:.milliseconds(20))
            XCTAssertEqual(Array(directions.suffix(2)),[native,disabled])
        }
        input.invalidateSession(); capture.disabledDirections = []
        input.publish(.inward); capture.decisionChanged?(.pass,input.token)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(directions.count,4,"Native passthrough rejects raw-only presentation even when the system setting is off")
        service.stop()
    }
    @MainActor func testRawFallbackRequiresExplicitBooleanDisabledSystemSetting() {
        XCTAssertTrue(ShelfPinchEventTap.systemGestureExplicitlyDisabled(NSNumber(value:false)))
        for value: Any? in [nil,NSNumber(value:true),NSNumber(value:0),"false",""] {
            XCTAssertFalse(ShelfPinchEventTap.systemGestureExplicitlyDisabled(value))
        }
    }
    func testRawOnlyCompletionRetiresBeforeNextNativeGestureBegins() {
        for finishBeforeLift in [true,false] {
            let source = ShelfTrackpadSource(acceptingFrames:true)
            func frame(_ contacts: [ShelfPinchContact], _ time: Double) {
                let token = source.beginCallback()!
                source.receive(device:1,contacts:contacts,time:time,expectedGeneration:token); source.endCallback()
            }
            frame(points(),0); frame(points(0.7),0.01)
            let token = source.snapshot().token
            if finishBeforeLift { source.finishCapture(token) }
            frame([],0.02)
            if !finishBeforeLift { source.finishCapture(token) }
            XCTAssertNil(source.snapshot().direction)
            let presented = source.presentationSnapshot()
            XCTAssertEqual(presented.token,token)
            XCTAssertEqual(presented.direction,.inward)
            XCTAssertEqual(presented.phase,.ended,"Native retirement must retain the queued presentation terminal")
            XCTAssertEqual(source.presentationSnapshot(),presented,"Pose refresh must not consume the terminal")
            var capture = ShelfPinchCapture()
            XCTAssertEqual(capture.receive(phase:1,snapshot:source.snapshot(),time:0.03),.pending)
            source.updateVisible(true); frame(points(),0.03); frame(points(1.3),0.04)
            XCTAssertEqual(source.snapshot().direction,.outward)
            XCTAssertNotEqual(source.snapshot().token,token)
            XCTAssertNotEqual(source.presentationSnapshot().token,token)
            XCTAssertEqual(source.presentationSnapshot().direction,.outward)
            XCTAssertEqual(capture.receive(phase:2,snapshot:source.snapshot(),time:0.04),.own)
            source.stop()
            XCTAssertNil(source.presentationSnapshot().direction)
        }
    }
    func testPresentationTerminalCannotSurviveCancellationOrBorrowAnotherDevice() {
        for invalidate in [true,false] {
            let source = ShelfTrackpadSource(acceptingFrames:true)
            func frame(_ device:UInt, _ contacts:[ShelfPinchContact], _ time:Double) {
                let epoch = source.beginCallback()!
                source.receive(device:device,contacts:contacts,time:time,expectedGeneration:epoch); source.endCallback()
            }
            frame(1,points(),0); frame(1,points(0.7),0.01); frame(1,[],0.02)
            let terminal = source.presentationSnapshot()
            XCTAssertEqual(terminal.phase,.ended)
            if invalidate { source.cancelSession(terminal.token) }
            else { frame(2,points(),0.03) }
            XCTAssertFalse(source.accepts(terminal.token))
            XCTAssertNil(source.presentationSnapshot().direction)
            source.stop()
        }
    }
    func testCancellationPreservesEnteredLiftButRejectsStaleRecognition() {
        for cancelMatchingSession in [true,false] {
            let source = ShelfTrackpadSource(acceptingFrames:true)
            func frame(_ contacts: [ShelfPinchContact], _ time: Double) {
                let epoch = source.beginCallback()!
                source.receive(device:1,contacts:contacts,time:time,expectedGeneration:epoch); source.endCallback()
            }
            frame(points(),0)
            let staleRecognition = source.beginCallback()!, enteredLift = source.beginCallback()!
            if cancelMatchingSession { source.cancelSession(source.snapshot().token) }
            else { source.invalidateSession() }
            source.receive(device:1,contacts:points(0.5),time:0.01,expectedGeneration:staleRecognition)
            source.endCallback(); XCTAssertNil(source.snapshot().direction)
            source.receive(device:1,contacts:[],time:0.02,expectedGeneration:enteredLift)
            source.endCallback()
            frame(points(),0.03); frame(points(0.7),0.04)
            XCTAssertEqual(source.snapshot().direction,.inward,"Old all-lift must release cancellation barrier")
            source.stop()
        }
    }
    func testStaleLiftCannotEraseNewEpochContacts() {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        func frame(_ contacts: [ShelfPinchContact], _ time: Double) {
            let epoch = source.beginCallback()!
            source.receive(device:1,contacts:contacts,time:time,expectedGeneration:epoch); source.endCallback()
        }
        frame(points(),0); let oldLift = source.beginCallback()!
        source.invalidateSession(); frame([],0.01); frame(points(),0.02)
        source.receive(device:1,contacts:[],time:0.005,expectedGeneration:oldLift); source.endCallback()
        frame(points(0.7),0.03)
        XCTAssertEqual(source.snapshot().direction,.inward)
        source.stop()
    }
    func testFirstDisplaySourceReturnsTrackingSamplesOnlyForItsLivePose() {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        func frame(_ contacts: [ShelfPinchContact], _ time: Double) {
            let epoch = source.beginCallback()!
            source.receive(device:1,contacts:contacts,time:time,expectedGeneration:epoch)
            source.endCallback()
        }
        frame(points(),0)
        frame(points(0.7),0.01)
        frame(points(0.6),0.02)
        let (tracking,samples) = source.presentationSnapshotWithTrackingSamples()
        XCTAssertEqual(tracking.phase,.tracking)
        XCTAssertEqual(samples.count,2)
        XCTAssertEqual(samples.last?.time,tracking.receivedTime)
        frame([],0.03)
        let (terminal,endedSamples) = source.presentationSnapshotWithTrackingSamples()
        XCTAssertEqual(terminal.phase,.ended)
        XCTAssertEqual(terminal.token,tracking.token)
        XCTAssertTrue(endedSamples.isEmpty)
        frame(points(),0.04)
        let (next,nextSamples) = source.presentationSnapshotWithTrackingSamples()
        XCTAssertNotEqual(next.token,tracking.token)
        XCTAssertTrue(nextSamples.isEmpty)
    }
    func testConcurrentDeviceCallbackEntriesCannotLoseOverlappingContacts() {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        let first = source.beginCallback()!, second = source.beginCallback()!
        source.receive(device:1,contacts:points(),time:0,expectedGeneration:first)
        source.receive(device:2,contacts:points(),time:0,expectedGeneration:second)
        source.endCallback(); source.endCallback()
        let next = source.beginCallback()!
        source.receive(device:1,contacts:points(0.7),time:0.01,expectedGeneration:next)
        source.endCallback()
        XCTAssertNil(source.snapshot().direction)
        source.stop()
    }
    func testActualSourceContaminationInvalidatesPendingActionToken() {
        for extra in [points()+[.init(id:5,x:0.5,y:0.5)],
                      points().enumerated().map { ShelfPinchContact(id:$0.offset+10,x:$0.element.x,y:$0.element.y) }] {
            let source = ShelfTrackpadSource(acceptingFrames:true)
            func frame(_ contacts: [ShelfPinchContact], _ time: Double, device: UInt = 1) {
                let token = source.beginCallback()!
                source.receive(device:device,contacts:contacts,time:time,expectedGeneration:token); source.endCallback()
            }
            frame(points(),0); frame(points(0.7),0.01)
            let token = source.snapshot().token
            frame(extra,0.02)
            XCTAssertFalse(source.accepts(token)); XCTAssertNil(source.snapshot().direction)
            source.stop()
        }
        let source = ShelfTrackpadSource(acceptingFrames:true)
        for (device,contacts,time) in [(UInt(1),points(),0.0),(UInt(1),points(0.7),0.01),(UInt(2),points(),0.02)] {
            let token = source.beginCallback()!
            source.receive(device:device,contacts:contacts,time:time,expectedGeneration:token); source.endCallback()
        }
        XCTAssertNil(source.snapshot().direction); source.stop()
    }
    @MainActor func testRawProgressRequiresLiveCaptureAndCurrentSession() async {
        let input = Input(), capture = Capture(), monitor = Monitor()
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ true },makeMonitor:{ monitor.changed = $0; return monitor })
        var values:[ShelfPinchSnapshot]=[]; service.progress = { values.append($0) }
        service.configure(enabled:true)
        input.publish(.inward); try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.filter { $0.phase == .tracking }.count,1)
        let old = input.snapshot()
        input.invalidateSession(); capture.active = false
        input.publish(.inward); try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.filter { $0.phase == .tracking }.count,1)
        capture.active = true; input.update?(old)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.filter { $0.phase == .tracking }.count,1,"An old token cannot resume after capture returns")
        input.publish(.inward); try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.filter { $0.phase == .tracking }.count,2)
        XCTAssertEqual(values.last?.token,input.token)
        service.stop()
    }
    func testCaptureBuffersUnknownPrefixThenLocksOwnershipUntilEnd() {
        var capture = ShelfPinchCapture()
        XCTAssertEqual(capture.receive(phase:1,snapshot:.init(),time:0),.pending)
        XCTAssertEqual(capture.receive(phase:2,snapshot:.init(direction:.inward,ownsGesture:true),time:0.01),.own)
        XCTAssertEqual(capture.receive(phase:4,snapshot:.init(),time:0.02),.own)
        XCTAssertEqual(capture.receive(phase:1,snapshot:.init(direction:.outward,ownsGesture:false),time:0.03),.pass)
        XCTAssertEqual(capture.receive(phase:2,snapshot:.init(direction:.outward,ownsGesture:true),time:0.04),.pass)
    }
    func testUnknownOrCancelledPinchPrefixIsPassedThrough() {
        var capture = ShelfPinchCapture()
        _ = capture.receive(phase:1,snapshot:.init(),time:0)
        XCTAssertEqual(capture.receive(phase:2,snapshot:.init(),time:0.19),.pass)
        _ = capture.receive(phase:1,snapshot:.init(),time:1)
        XCTAssertEqual(capture.receive(phase:8,snapshot:.init(),time:1.01),.pass)
    }
    @MainActor func testDefaultOffMissingPermissionAndCaptureFailureDoNotStartDeviceInput() {
        let suite = "gesture-test-\(UUID())", settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertFalse(settings.shelfGestureEnabled)
        let input = Input(), capture = Capture()
        var trusted = false
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ trusted })
        service.configure(enabled:false); XCTAssertEqual(input.starts,0); XCTAssertEqual(capture.starts,0)
        service.configure(enabled:true); XCTAssertFalse(service.registered); XCTAssertEqual(input.starts,0)
        trusted = true; capture.succeeds = false
        service.configure(enabled:true); XCTAssertFalse(service.registered); XCTAssertEqual(input.starts,0)
        service.stop()
    }
    @MainActor func testNoDeviceWaitHotplugPauseAndPermissionRevocation() {
        let input = Input(), capture = Capture(), monitor = Monitor()
        var trusted = true
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ trusted },makeMonitor:{ monitor.changed = $0; return monitor })
        input.deviceCount = 0; service.configure(enabled:true)
        XCTAssertTrue(service.registered); XCTAssertEqual(service.status,"Waiting for a trackpad…")
        input.deviceCount = 1; monitor.changed?()
        XCTAssertTrue(service.status.hasPrefix("Ready")); XCTAssertEqual(input.starts,2)
        service.configure(enabled:true,paused:true); XCTAssertFalse(service.registered); XCTAssertFalse(capture.active)
        let before = input.starts; monitor.changed?(); XCTAssertEqual(input.starts,before)
        service.configure(enabled:true); XCTAssertTrue(service.registered)
        trusted = false; service.checkPermission(); XCTAssertFalse(service.registered); XCTAssertFalse(capture.active)
        service.configure(enabled:false); XCTAssertEqual(service.status,"Off")
    }
    @MainActor func testQueuedProgressAfterStopCannotPresent() async {
        let input = Input(), capture = Capture(), monitor = Monitor()
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ true },makeMonitor:{ monitor.changed = $0; return monitor })
        var values:[ShelfPinchSnapshot]=[]; service.progress = { values.append($0) }
        service.configure(enabled:true)
        input.publish(.inward); service.stop()
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(values.isEmpty)
    }
    @MainActor func testGestureVisibilityChangesBeforeClosingAnimationCompletes() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("A native display is required") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gesture-visibility-\(UUID())")
        let root = directory.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[root]))
        portal.configure(.init(),alignment:.center,style:.init()); portal.start()
        let end = Date().addingTimeInterval(6)
        while !portal.categoryControlsReady, Date() < end { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertTrue(portal.categoryControlsReady)
        var visible: Bool?; portal.onVisibilityChange = { visible = $0 }
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        portal.toggleFromShortcut(at:anchor,on:screen,style:.init()); XCTAssertEqual(visible,true)
        portal.dismiss(.escape); XCTAssertFalse(portal.intent.wantsVisible); XCTAssertEqual(visible,false)
        portal.toggleFromShortcut(at:anchor,on:screen,style:.init()); XCTAssertEqual(visible,true)
        portal.toggle(at:anchor,on:screen,style:.init()); XCTAssertEqual(visible,false)
        try await portal.stop()
    }
    func testActualSourceRetainsCompletedDirectionAndRejectsOldSessionCallbacks() {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        func frame(_ contacts: [ShelfPinchContact], _ time: Double) {
            guard let token = source.beginCallback() else { XCTFail("Source must accept frames"); return }
            source.receive(device:1,contacts:contacts,time:time,expectedGeneration:token)
            source.endCallback()
        }
        frame(points(),0); frame(points(0.7),0.01)
        let owned = source.snapshot(); XCTAssertEqual(owned.direction,.inward)
        frame([],0.02)
        XCTAssertEqual(source.snapshot().direction,.inward,"Tap must still see the completed raw direction")
        XCTAssertEqual(source.snapshot().token,owned.token)
        frame(points(),0.03)
        XCTAssertFalse(source.accepts(owned.token),"A new contact session invalidates a queued old action")
        frame([],0.05)
        source.cancelSession(owned.token) // Late native Ended belongs to the old session.
        frame(points(),0.06); frame(points(0.7),0.07)
        XCTAssertEqual(source.snapshot().direction,.inward)
    }
    func testNativeTrackpadEnumerationCanBeStoppedAndRestarted() throws {
        let source = ShelfTrackpadSource()
        defer { source.stop() }
        guard source.start() else { throw XCTSkip("MultitouchSupport unavailable on this host") }
        guard source.deviceCount > 0 else { throw XCTSkip("No physical trackpad enumerated") }
        source.stop(); XCTAssertEqual(source.deviceCount,0)
        XCTAssertFalse(source.accepts(0)); XCTAssertNil(source.snapshot().direction)
        XCTAssertTrue(source.start()); XCTAssertGreaterThan(source.deviceCount,0)
    }
    func testCurrentPlatformDecoderRejectsUnrelatedEvents() throws {
        let decoder = ShelfDockPinchDecoder()
        XCTAssertTrue(decoder.available,"Current host must provide the current Dock HID decoder")
        let event = try XCTUnwrap(CGEvent(source:nil)); event.type = .mouseMoved
        XCTAssertNil(decoder.decode(event))
    }
    @MainActor private final class Desktop: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        func start() -> Bool { true }
        func stop() {}
        func check() {}
        func noteSystemSpread() { mode = .unknown; changed?() }
    }
    func testRestoringPinchStaysSystemOwnedUntilEveryFingerLifts() {
        var r = ShelfPinchRecognizer()
        _ = r.receive(device:1,contacts:Array(points().prefix(2)),time:-0.01,visible:false,inwardAllowed:false)
        _ = r.receive(device:1,contacts:points(),time:0,visible:false,inwardAllowed:true)
        let denied = r.receive(device:1,contacts:points(0.7),time:0.01,visible:false,inwardAllowed:true)
        XCTAssertFalse(denied.ownsGesture)
        XCTAssertFalse(r.receive(device:1,contacts:points(0.5),time:0.02,visible:false,inwardAllowed:true).ownsGesture)
        _ = r.receive(device:1,contacts:[],time:0.03,visible:false)
        _ = r.receive(device:1,contacts:points(),time:0.04,visible:false,inwardAllowed:true)
        XCTAssertEqual(r.receive(device:1,contacts:points(0.7),time:0.05,visible:false).direction,.inward)
        XCTAssertTrue(r.snapshot.ownsGesture)
    }
    @MainActor func testDesktopAndSystemSettingChangesGateProgress() async {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        capture.rawFallback = false
        var setting = ShelfGestureSystemSettings(launchpad:false,showDesktop:true)
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:desktop,systemSettings:{ setting },permission:{ true },makeMonitor:{ _ in monitor })
        var values:[ShelfPinchSnapshot]=[]; service.progress = { values.append($0) }; service.configure(enabled:true)
        XCTAssertTrue(input.inward)
        input.publish(.inward); try? await Task.sleep(for:.milliseconds(20))
        desktop.mode = .showDesktop; desktop.changed?()
        capture.ownedToken = input.token; input.publish(.inward); capture.decisionChanged?(.own,input.token)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(values.isEmpty); XCTAssertFalse(input.inward)
        desktop.mode = .unknown; desktop.changed?(); XCTAssertFalse(input.inward)
        desktop.mode = .normal; desktop.changed?(); XCTAssertTrue(input.inward)
        setting.launchpad = true; service.refreshSystemSettings(); XCTAssertTrue(input.inward)
        XCTAssertTrue(service.needsAttention)
        setting.launchpad = false; service.refreshSystemSettings(); XCTAssertTrue(input.inward)
        capture.ownedToken = input.token; input.publish(.inward)
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.map(\.phase),[.tracking])
        service.stop()
    }
    @MainActor func testLateNativeOwnershipCapturesReleaseBeforeRetirement() async {
        let input=Input(), capture=Capture(), monitor=Monitor()
        let service=ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),systemSettings:{ .init(launchpad:false,showDesktop:true) },permission:{ true },makeMonitor:{ _ in monitor })
        var values:[ShelfPinchSnapshot]=[]; service.progress={ values.append($0) }; service.configure(enabled:true)
        capture.rawFallback=false
        let sample=ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:0.9,phase:.ended)
        input.current=sample; input.update?(sample)
        try? await Task.sleep(for:.milliseconds(20)); XCTAssertTrue(values.isEmpty)
        capture.ownedToken=input.token; capture.decisionChanged?(.own,input.token)
        input.finishCapture(input.token); capture.ownedToken=nil
        try? await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values,[sample]); service.stop()
        XCTAssertEqual(values.last?.phase,.cancelled,"Suspending during release settlement cancels presentation")
    }
    @MainActor func testDesktopRevocationCancelsActiveAndSettlingProgress() async {
        for ended in [false,true] {
            let input=Input(), capture=Capture(), monitor=Monitor()
            var settings=ShelfGestureSystemSettings(launchpad:false,showDesktop:false)
            let desktop=Desktop()
            let service=ShelfGlobalGesture(source:input,capture:capture,desktop:desktop,systemSettings:{ settings },permission:{ true },makeMonitor:{ _ in monitor })
            var values:[ShelfPinchSnapshot]=[]; service.progress={ values.append($0) }; service.configure(enabled:true)
            input.update?(.init(token:input.token,direction:.outward,ownsGesture:true,amount:0.5,phase:ended ? .ended : .tracking))
            try? await Task.sleep(for:.milliseconds(20)); XCTAssertEqual(values.count,1)
            settings.launchpad=true; service.refreshSystemSettings()
            XCTAssertNotEqual(values.last?.phase,.cancelled,"System conflict is advisory and must not revoke an owned gesture")
            desktop.mode = .showDesktop; desktop.changed?()
            XCTAssertEqual(values.last?.phase,.cancelled); service.stop()
        }
    }
    @MainActor func testOppositeGestureTakesOverReleaseWithoutCancellation() async throws {
        let input=Input(), capture=Capture()
        let service=ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),
                                       systemSettings:{ .init(launchpad:false,showDesktop:false) },
                                       permission:{ true },makeMonitor:{ _ in Monitor() })
        var samples:[ShelfPinchSnapshot]=[]
        service.progress={ samples.append($0) }
        service.configure(enabled:true)
        defer { service.stop() }
        let opening=ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:1,phase:.ended)
        input.update?(opening)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(samples,[opening])

        input.invalidateSession()
        let closing=ShelfPinchSnapshot(token:input.token,direction:.outward,ownsGesture:true,amount:1,phase:.ended)
        input.update?(closing)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(samples,[opening,closing])
        service.completePresentation(closing.token)
        service.stop()
        XCTAssertEqual(samples,[opening,closing],"Completed playback has no cancellation to deliver")
    }
    @MainActor func testOwnershipHandoffAndMailboxNeverRewindToAnOlderTrackedPose() async throws {
        for ownershipFirst in [false,true] {
            let input = Input(), capture = Capture()
            capture.rawFallback = false
            let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),
                systemSettings:{ .init(launchpad:true,showDesktop:true) },permission:{ true },makeMonitor:{ _ in Monitor() })
            var values: [ShelfPinchSnapshot] = []
            service.progress = { values.append($0) }; service.configure(enabled:true)
            let earlier = ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:0.7,
                                             rawAmount:0.7,inputTime:1)
            let newer = ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:1,
                                           rawAmount:1.2,inputTime:2)
            input.current = earlier
            if !ownershipFirst { input.update?(earlier) }
            capture.ownedToken = input.token; capture.decisionChanged?(.own,input.token)
            input.current = newer; input.update?(newer)
            try await Task.sleep(for:.milliseconds(20))
            XCTAssertEqual(values.first?.rawAmount,1.2)
            XCTAssertTrue(values.allSatisfy { $0.rawAmount == 1.2 })
            input.update?(earlier)
            try await Task.sleep(for:.milliseconds(20))
            XCTAssertTrue(values.allSatisfy { $0.rawAmount == 1.2 },"A delayed tracking packet cannot rewind the pose")
            var sameTime = newer; sameTime.rawAmount = 1.3
            input.update?(sameTime)
            try await Task.sleep(for:.milliseconds(20))
            XCTAssertEqual(values.last?.rawAmount,1.3,"Equal timestamps may still contain a legitimate new pose")
            service.stop()
        }
    }

    @MainActor func testOwnershipDiagnosticsRecordTransitionsAndQueuedGrantRespectsPass() async throws {
        let input = Input(), capture = Capture()
        capture.rawFallback = false
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),
            systemSettings:{ .init(launchpad:true,showDesktop:true) },permission:{ true },makeMonitor:{ _ in Monitor() })
        var decisions = 0, delivered = 0
        service.diagnostic = { name,_ in if name == "gestureOwnershipDecision" { decisions += 1 } }
        service.progress = { _ in delivered += 1 }; service.configure(enabled:true)
        input.current = .init(token:input.token,direction:.inward,ownsGesture:true,amount:1,rawAmount:1.3,inputTime:1)
        capture.ownedToken = input.token
        for _ in 0..<300 { capture.decisionChanged?(.own,input.token) }
        XCTAssertEqual(decisions,1)
        capture.ownedToken = nil; capture.decisionChanged?(.pass,input.token)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(decisions,2); XCTAssertEqual(delivered,0)
        service.stop()
    }

    @MainActor func testMailboxCannotReplaceNewTrackingWithAStaleUnlockedPublication() async throws {
        let box = ShelfGestureMailbox()
        var values: [ShelfPinchSnapshot] = []; box.deliver = { sample,_ in values.append(sample) }
        let newest = ShelfPinchSnapshot(token:1,direction:.inward,amount:1,rawAmount:1.2,inputTime:2,receivedTime:20)
        let stale = ShelfPinchSnapshot(token:1,direction:.inward,amount:0.7,rawAmount:0.7,inputTime:1,receivedTime:21)
        box.publish(newest); box.publish(stale)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values,[newest])
        var equalTimeNew = newest; equalTimeNew.rawAmount = 1.3; equalTimeNew.receivedTime = 22
        box.publish(equalTimeNew); box.publish(newest)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values,[newest,equalTimeNew])
        var terminal = newest; terminal.phase = .ended
        box.publish(terminal); box.publish(equalTimeNew)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values.last,terminal)
    }

    @MainActor func testExpiredTrackingPresentationCannotBeResurrectedByItsLateTerminal() async throws {
        let input = Input(), capture = Capture()
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),
            systemSettings:{ .init(launchpad:false,showDesktop:false) },permission:{ true },makeMonitor:{ _ in Monitor() })
        var values: [ShelfPinchSnapshot] = []; service.progress = { values.append($0) }; service.configure(enabled:true)
        let tracked = ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:1,rawAmount:1.3,inputTime:1)
        input.current = tracked; input.update?(tracked)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values,[tracked])
        let token = input.token
        service.completePresentation(token) // Deferred timeout, followed by close completion.
        XCTAssertEqual(input.token,token,"Retirement must not reset the still-held contacts")
        var terminal = tracked; terminal.phase = .ended
        input.update?(terminal)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values,[tracked],"The late terminal cannot reopen the now-hidden panel")
        input.invalidateSession()
        var fresh = terminal; fresh.token = input.token
        input.update?(fresh)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertEqual(values,[tracked,fresh],"A genuinely fresh gesture is independent")
        service.stop()
    }

    @MainActor func testPreparedOpeningRefreshKeepsCaptureFreshnessAndTerminalOwnership() {
        let input = Input(), capture = Capture(), monitor = Monitor()
        let service = ShelfGlobalGesture(source:input,capture:capture,desktop:Desktop(),
            systemSettings:{ .init(launchpad:true,showDesktop:false) },permission:{true},makeMonitor:{ _ in monitor })
        service.configure(enabled:true); defer { service.stop() }
        capture.ownedToken = input.token
        let now = ProcessInfo.processInfo.systemUptime
        let admitted = ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:0.25,
            rawAmount:0.25,inputTime:100,receivedTime:now)
        var current = ShelfPinchSnapshot(token:input.token,direction:.inward,ownsGesture:true,amount:1,
            phase:.ended,rawAmount:1.1,inputTime:110,receivedTime:now,terminalReceivedTime:now)
        input.current = current
        XCTAssertEqual(service.latestAuthorizedPose(for:admitted),current)
        XCTAssertEqual(input.current,current,"Reading a terminal must not consume it")
        current.phase = .cancelled; input.current = current
        XCTAssertNil(service.latestAuthorizedPose(for:admitted))
        current.phase = .tracking; current.inputTime = 99; input.current = current
        XCTAssertEqual(service.latestAuthorizedPose(for:admitted),admitted)
        current.inputTime = 110; current.receivedTime = now-1; input.current = current
        XCTAssertNil(service.latestAuthorizedPose(for:admitted))
        current.receivedTime = now; current.rawAmount = .nan; input.current = current
        XCTAssertNil(service.latestAuthorizedPose(for:admitted))
        current.rawAmount = 1.1; current.inputTime = .nan; input.current = current
        XCTAssertNil(service.latestAuthorizedPose(for:admitted))
        current.inputTime = 110; current.token += 1; input.current = current
        XCTAssertNil(service.latestAuthorizedPose(for:admitted))
        current.token = input.token; input.current = current
        capture.decisionChanged?(.pass,input.token)
        XCTAssertNil(service.latestAuthorizedPose(for:admitted))
    }

    private final class Input: ShelfTrackpadInputProviding, @unchecked Sendable {
        var update: (@Sendable (ShelfPinchSnapshot) -> Void)?
        var current: ShelfPinchSnapshot?
        func publish(_ direction: ShelfPinchDirection) {
            let sample = ShelfPinchSnapshot(token:token,direction:direction,ownsGesture:true,amount:0.5)
            current = sample; update?(sample)
        }
        var deviceCount = 1, starts = 0
        var token: UInt = 0
        var inward = true, outward = true
        func updateEligibility(inward:Bool,outward:Bool) {
            if (self.inward && !inward) || (self.outward && !outward) { invalidateSession() }
            self.inward = inward; self.outward = outward
        }
        var running = false
        func start() -> Bool { starts += 1; token += 1; running = true; return true }
        func stop() { token += 1; running = false }
        func updateVisible(_ value: Bool) {}
        func invalidateSession() { token += 1 }
        func cancelSession(_ token: UInt) { if self.token == token { invalidateSession() } }
        func finishCapture(_ token: UInt) { if current?.token == token { current = nil } }
        func snapshot() -> ShelfPinchSnapshot { current ?? .init(token:token) }
        func accepts(_ token: UInt) -> Bool { running && token == self.token }
    }
    @MainActor private final class Capture: ShelfGestureCapture {
        var failed: (() -> Void)?
        var decisionChanged: ((ShelfPinchCapture.Decision,UInt) -> Void)?
        var rawFallback = true
        var disabledDirections: Set<ShelfPinchDirection>?
        func allowsRawFallback(_ direction: ShelfPinchDirection) -> Bool { disabledDirections?.contains(direction) ?? rawFallback }
        var ownedToken: UInt?
        func owns(_ token: UInt) -> Bool { ownedToken == token }
        var active = false, succeeds = true, starts = 0
        func start() -> Bool { starts += 1; active = succeeds; return active }
        func stop() { active = false; ownedToken = nil }
        func invalidateSession() {}
    }
    private final class Monitor: ShelfGestureDeviceMonitor {
        var changed: (() -> Void)?
        func start() -> Bool { true }
        func stop() { changed = nil }
    }
}
