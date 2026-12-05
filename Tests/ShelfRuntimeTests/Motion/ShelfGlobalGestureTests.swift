import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfGlobalGestureTests: XCTestCase {
    func points(_ scale: Double = 1, dx: Double = 0) -> [ShelfPinchContact] {
        [(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map {
            .init(id:$0.offset,x:0.5+$0.element.0*scale+dx,y:0.5+$0.element.1*scale)
        }
    }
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
    @MainActor private final class Desktop: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        func start() -> Bool { true }
        func stop() {}
        func check() {}
        func noteSystemSpread() { mode = .unknown; changed?() }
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
}
