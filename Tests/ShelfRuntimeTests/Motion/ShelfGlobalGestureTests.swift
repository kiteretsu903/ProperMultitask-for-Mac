import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfGlobalGestureTests: XCTestCase {
    func testCaptureBuffersUnknownPrefixThenLocksOwnershipUntilEnd() {
        var capture = ShelfPinchCapture()
        XCTAssertEqual(capture.receive(phase:1,snapshot:.init(),time:0),.pending)
        XCTAssertEqual(capture.receive(phase:2,snapshot:.init(direction:.inward,ownsGesture:true),time:0.01),.own)
        XCTAssertEqual(capture.receive(phase:4,snapshot:.init(),time:0.02),.own)
        XCTAssertEqual(capture.receive(phase:1,snapshot:.init(direction:.outward,ownsGesture:false),time:0.03),.pass)
        XCTAssertEqual(capture.receive(phase:2,snapshot:.init(direction:.outward,ownsGesture:true),time:0.04),.pass)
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
    @MainActor func testCheckPermissionRecoversInactiveTapAndCleansUpMonitorAndDesktopOnFailure() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        let service = ShelfGlobalGesture(
            source:input,capture:capture,desktop:desktop,
            systemSettings:{ .init(launchpad:false,showDesktop:true) },
            permission:{ true },
            makeMonitor:{ _ in monitor }
        )
        service.configure(enabled:true)
        XCTAssertTrue(service.registered)
        XCTAssertEqual(capture.starts,1)
        XCTAssertEqual(monitor.starts,1)

        capture.active = false
        capture.canRecover = true
        service.checkPermission()
        XCTAssertEqual(capture.recovers,1)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.captureFailed)
        XCTAssertEqual(monitor.stops,0)
        XCTAssertEqual(desktop.stops,1)

        capture.active = false
        capture.canRecover = false
        service.checkPermission()
        XCTAssertEqual(capture.recovers,2)
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.captureFailed)
        XCTAssertEqual(monitor.stops,1)
        XCTAssertEqual(desktop.stops,2)
        service.stop()
    }
    @MainActor func testPermissionLossSetsAwaitingPermissionWithoutCaptureFailedAndReconfiguresOnGrant() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        var trusted = true
        let service = ShelfGlobalGesture(
            source:input,capture:capture,desktop:desktop,
            systemSettings:{ .init(launchpad:false,showDesktop:true) },
            permission:{ trusted },
            makeMonitor:{ _ in monitor }
        )
        service.configure(enabled:true)
        XCTAssertTrue(service.registered)

        trusted = false
        service.checkPermission()
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.awaitingPermission)
        XCTAssertFalse(service.captureFailed)
        XCTAssertEqual(monitor.stops,1)
        XCTAssertEqual(desktop.stops,2)

        trusted = true
        service.configure(enabled:true)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.awaitingPermission)
        XCTAssertFalse(service.captureFailed)
        service.stop()
    }
    @MainActor func testRestartDevicesRecoversInactiveTapAndCleansUpOnDisconnect() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        var restart: (() -> Void)?
        let service = ShelfGlobalGesture(
            source:input,capture:capture,desktop:desktop,
            systemSettings:{ .init(launchpad:false,showDesktop:true) },
            permission:{ true },
            makeMonitor:{ cb in restart = cb; return monitor }
        )
        service.configure(enabled:true)
        XCTAssertTrue(service.registered)
        XCTAssertEqual(input.starts,1)

        capture.active = false
        capture.canRecover = true
        restart?()
        XCTAssertEqual(capture.recovers,1)
        XCTAssertTrue(service.registered)
        XCTAssertEqual(input.starts,2)
        XCTAssertFalse(service.captureFailed)

        input.succeeds = false
        restart?()
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.captureFailed)
        XCTAssertEqual(monitor.stops,1)
        XCTAssertEqual(desktop.stops,2)
        service.stop()
    }
    @MainActor func testEventTapTimeoutAndUserInputInvalidateInterruptedSession() throws {
        let input = Input()
        input.token = 8
        input.currentSnapshot = .init(token:8,direction:.outward,ownsGesture:true,amount:0.3,phase:.tracking)
        let tap = ShelfPinchEventTap(source:input)
        defer { tap.stop() }
        var decisions: [(ShelfPinchCapture.Decision,UInt)] = []
        var failedCalls = 0
        tap.decisionChanged = { decision, token in decisions.append((decision,token)) }
        tap.failed = { failedCalls += 1 }
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern:1))
        let event = try XCTUnwrap(CGEvent(source:nil))

        _ = tap.receive(proxy:proxy,type:.tapDisabledByUserInput,event:event)
        XCTAssertEqual(input.token,9)
        XCTAssertEqual(decisions.count,1)
        XCTAssertEqual(decisions.first?.0,.pass)
        XCTAssertEqual(decisions.first?.1,8)
        XCTAssertEqual(failedCalls,1)
        XCTAssertFalse(tap.active)
    }
    @MainActor func testStartedEventTapRecoversFromTimeoutWithoutFailing() throws {
        let input = Input()
        input.token = 7
        input.currentSnapshot = .init(token:7,direction:.inward,ownsGesture:true,amount:0.2,phase:.tracking)
        let tap = ShelfPinchEventTap(source:input)
        defer { tap.stop() }
        try XCTSkipUnless(tap.start(),"CGEvent.tapCreate unavailable in this environment")
        XCTAssertTrue(tap.active)
        tap.stop()
        XCTAssertFalse(tap.active)

        var decisions: [(ShelfPinchCapture.Decision,UInt)] = []
        var failedCalls = 0
        tap.decisionChanged = { decision, token in decisions.append((decision,token)) }
        tap.failed = { failedCalls += 1 }
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern:1))
        let event = try XCTUnwrap(CGEvent(source:nil))

        _ = tap.receive(proxy:proxy,type:.tapDisabledByTimeout,event:event)
        XCTAssertTrue(tap.active)
        XCTAssertEqual(failedCalls,0)
        XCTAssertEqual(input.token,8)
        XCTAssertEqual(decisions.count,1)
        XCTAssertEqual(decisions.first?.0,.pass)
        XCTAssertEqual(decisions.first?.1,7)
    }
    @MainActor func testEventTapFailedCallbackDetectsPermissionLossWithoutSettingCaptureFailed() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        var trusted = true
        let service = ShelfGlobalGesture(
            source:input,capture:capture,desktop:desktop,
            systemSettings:{ .init(launchpad:false,showDesktop:true) },
            permission:{ trusted },
            makeMonitor:{ _ in monitor }
        )
        service.configure(enabled:true)
        XCTAssertTrue(service.registered)

        trusted = false
        capture.failed?()
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.awaitingPermission)
        XCTAssertFalse(service.captureFailed)

        trusted = true
        service.configure(enabled:true)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.awaitingPermission)
        service.stop()
    }
    @MainActor private final class Desktop: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        var stops = 0
        func start() -> Bool { true }
        func stop() { stops += 1 }
        func check() {}
        func noteSystemSpread() {}
    }
    private final class Monitor: ShelfGestureDeviceMonitor {
        var starts = 0, stops = 0
        func start() -> Bool { starts += 1; return true }
        func stop() { stops += 1 }
    }

    private final class Input: ShelfTrackpadInputProviding, @unchecked Sendable {
        var update: (@Sendable (ShelfPinchSnapshot) -> Void)?
        var deviceCount = 1, starts = 0
        var token: UInt = 0
        var succeeds = true
        var currentSnapshot: ShelfPinchSnapshot?
        func updateEligibility(inward:Bool,outward:Bool) {}
        var running = false
        func start() -> Bool {
            starts += 1; token += 1; running = succeeds
            return succeeds
        }
        func stop() { token += 1; running = false }
        func updateVisible(_ value: Bool) {}
        func invalidateSession() { token += 1; currentSnapshot = nil }
        func cancelSession(_ token: UInt) { if self.token == token { invalidateSession() } }
        func finishCapture(_ token: UInt) {}
        func snapshot() -> ShelfPinchSnapshot { currentSnapshot ?? .init(token:token) }
        func accepts(_ token: UInt) -> Bool { running && token == self.token }
    }
    @MainActor private final class Capture: ShelfGestureCapture {
        var failed: (() -> Void)?
        var decisionChanged: ((ShelfPinchCapture.Decision,UInt) -> Void)?
        func allowsRawFallback(_ direction: ShelfPinchDirection) -> Bool { true }
        func owns(_ token: UInt) -> Bool { false }
        var active = false, succeeds = true, canRecover = true, starts = 0, recovers = 0
        func start() -> Bool { starts += 1; active = succeeds; return active }
        func recover() -> Bool {
            recovers += 1
            if active { return true }
            active = canRecover
            return active
        }
        func stop() { active = false }
        func invalidateSession() {}
    }
}
