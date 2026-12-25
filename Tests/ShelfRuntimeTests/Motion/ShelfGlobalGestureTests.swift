import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfGlobalGestureTests: XCTestCase {
    func testCaptureDecidesSignedScaleImmediatelyAndBuffersUnsignedPrefix() {
        var capture = ShelfPinchCapture()

        // Normal desktop + inward (progress < 0) owns on frame 1.
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: -0.04, time: 0, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)
        XCTAssertEqual(capture.receiveScale(phase: 4, progress: -0.20, time: 0.02, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)

        // Normal desktop + closed panel + outward (progress > 0) passes on frame 1.
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: 0.04, time: 0.03, desktopAllowsInterception: true, panelInterceptsOutward: false), .pass)
        XCTAssertEqual(capture.receiveScale(phase: 4, progress: 0.20, time: 0.04, desktopAllowsInterception: true, panelInterceptsOutward: false), .pass)

        // Active panel or post-close cooldown intercepts outward Scale on frame 1.
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: 0.04, time: 0.05, desktopAllowsInterception: true, panelInterceptsOutward: true), .own)
        XCTAssertEqual(capture.receiveScale(phase: 4, progress: 0.30, time: 0.06, desktopAllowsInterception: true, panelInterceptsOutward: true), .own)

        // Show Desktop / Mission Control passes inward Scale on frame 1.
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: -0.05, time: 0.07, desktopAllowsInterception: false, panelInterceptsOutward: false), .pass)
        XCTAssertEqual(capture.receiveScale(phase: 4, progress: -0.25, time: 0.08, desktopAllowsInterception: false, panelInterceptsOutward: false), .pass)

        // Unsigned begin (progress == 0) buffers until signed progress arrives.
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: 0, time: 0.10, desktopAllowsInterception: true, panelInterceptsOutward: false), .pending)
        XCTAssertEqual(capture.receiveScale(phase: 2, progress: -0.03, time: 0.11, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)
        XCTAssertEqual(capture.receiveScale(phase: 4, progress: -0.10, time: 0.12, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)
    }

    func testFiveFingerAndSequentialFourToFivePinchOpenAndClose() {
        var recognizer = ShelfPinchRecognizer()
        let fourStart: [ShelfPinchContact] = [
            .init(id: 1, x: 0.20, y: 0.20),
            .init(id: 2, x: 0.80, y: 0.20),
            .init(id: 3, x: 0.20, y: 0.80),
            .init(id: 4, x: 0.80, y: 0.80),
        ]
        let fiveStart = fourStart + [.init(id: 5, x: 0.50, y: 0.15)]
        let fiveInward: [ShelfPinchContact] = [
            .init(id: 1, x: 0.42, y: 0.42),
            .init(id: 2, x: 0.58, y: 0.42),
            .init(id: 3, x: 0.42, y: 0.58),
            .init(id: 4, x: 0.58, y: 0.58),
            .init(id: 5, x: 0.50, y: 0.40),
        ]
        let partialLift = Array(fiveInward.prefix(4))

        var state = recognizer.receive(device: 1, contacts: fourStart, time: 1.00, visible: false)
        XCTAssertNil(state.direction)
        // Sequential landing of 5th finger before radial lock rebases instead of blocking.
        state = recognizer.receive(device: 1, contacts: fiveStart, time: 1.016, visible: false)
        XCTAssertFalse(recognizer.isBlocked)
        XCTAssertNil(state.direction)

        state = recognizer.receive(device: 1, contacts: fiveInward, time: 1.06, visible: false)
        XCTAssertEqual(state.direction, .inward)
        XCTAssertTrue(state.ownsGesture)
        XCTAssertEqual(state.phase, .tracking)
        XCTAssertTrue(state.commitsOnRelease)

        state = recognizer.receive(device: 1, contacts: partialLift, time: 1.08, visible: false)
        XCTAssertEqual(state.phase, .ended)
        XCTAssertTrue(state.releasesVisible)

        _ = recognizer.receive(device: 1, contacts: [], time: 1.10, visible: false)

        // Five-finger outward spread closes an open panel.
        let fiveTight = fiveInward
        let fiveSpread: [ShelfPinchContact] = [
            .init(id: 1, x: 0.15, y: 0.15),
            .init(id: 2, x: 0.85, y: 0.15),
            .init(id: 3, x: 0.15, y: 0.85),
            .init(id: 4, x: 0.85, y: 0.85),
            .init(id: 5, x: 0.50, y: 0.10),
        ]
        _ = recognizer.receive(device: 1, contacts: fiveTight, time: 2.00, visible: true)
        state = recognizer.receive(device: 1, contacts: fiveSpread, time: 2.06, visible: true)
        XCTAssertEqual(state.direction, .outward)
        XCTAssertTrue(state.ownsGesture)
        XCTAssertTrue(state.commitsOnRelease)
    }

    func testDesktopProbeClassificationHandlesShowDesktopStageManagerAndEmptyDesktop() {
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 5, displacedCount: 0, axMode: .unknown), .normal)
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 5, axMode: .normal), .showDesktop)
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 1, displacedCount: 3, axMode: .normal), .normal)
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 2, axMode: .missionControl), .missionControl)
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 0, axMode: .unknown), .normal)
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 0, axMode: .showDesktop), .showDesktop)
        XCTAssertEqual(ShelfDesktopProbe.classifyUnavailable(axMode: .unknown, previousMode: .unknown), .unknown)
        XCTAssertEqual(ShelfDesktopProbe.classifyUnavailable(axMode: .unknown, previousMode: .showDesktop), .showDesktop)
        XCTAssertEqual(ShelfDesktopProbe.classifyUnavailable(axMode: .normal, previousMode: .showDesktop), .showDesktop)
        XCTAssertEqual(ShelfDesktopProbe.classifyUnavailable(axMode: .normal, previousMode: .normal), .normal)

        let display = CGRect(x: 0, y: 0, width: 1440, height: 932)
        XCTAssertTrue(ShelfDesktopProbe.isShowDesktopOverlay(
            owner: "WindowManager", name: "ShowDesktopOverlay", layer: 18, alpha: 1.0, rect: display, displayBounds: display
        ))
        XCTAssertFalse(ShelfDesktopProbe.isShowDesktopOverlay(
            owner: "WindowManager", name: "Wallpaper", layer: -2147483624, alpha: 1.0, rect: display, displayBounds: display
        ))
        XCTAssertFalse(ShelfDesktopProbe.isShowDesktopOverlay(
            owner: "WindowManager", name: "ShowDesktopOverlay", layer: 18, alpha: 0.05, rect: display, displayBounds: display
        ))
        XCTAssertFalse(ShelfDesktopProbe.isShowDesktopOverlay(
            owner: "WindowManager", name: "ShowDesktopOverlay", layer: 18, alpha: 1.0, rect: CGRect(x: 1500, y: 0, width: 1440, height: 932), displayBounds: display
        ))
        XCTAssertTrue(ShelfDesktopProbe.isShowDesktopOverlay(
            owner: "WindowManager", name: nil, layer: 18, alpha: 1.0, rect: display, displayBounds: display
        ))
        XCTAssertFalse(ShelfDesktopProbe.isShowDesktopOverlay(
            owner: "WindowManager", name: nil, layer: 18, alpha: 1.0, rect: CGRect(x: 0, y: 0, width: 400, height: 300), displayBounds: display
        ))
    }

    func testShowDesktopBlocksRawPinchUntilContactsLift() {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var allowDesktop = false
            var updates: [ShelfPinchSnapshot] = []
            func allowed() -> Bool { lock.withLock { allowDesktop } }
            func setAllowed(_ value: Bool) { lock.withLock { allowDesktop = value } }
            func append(_ value: ShelfPinchSnapshot) { lock.withLock { updates.append(value) } }
            func snapshotUpdates() -> [ShelfPinchSnapshot] { lock.withLock { updates } }
        }
        let bus = TrackpadMultitouchBus(useHardware: false)
        let source = ShelfTrackpadSource(bus: bus)
        let box = Box()
        source.desktopAllowsInterception = { box.allowed() }
        XCTAssertTrue(source.start())
        defer { source.stop() }

        source.update = { box.append($0) }

        let spread: [WindowTouchContact] = [
            .init(identifier: 1, position: .init(x: 0.2, y: 0.2), velocity: .zero),
            .init(identifier: 2, position: .init(x: 0.8, y: 0.2), velocity: .zero),
            .init(identifier: 3, position: .init(x: 0.2, y: 0.8), velocity: .zero),
            .init(identifier: 4, position: .init(x: 0.8, y: 0.8), velocity: .zero),
        ]
        let pinched: [WindowTouchContact] = [
            .init(identifier: 1, position: .init(x: 0.45, y: 0.45), velocity: .zero),
            .init(identifier: 2, position: .init(x: 0.55, y: 0.45), velocity: .zero),
            .init(identifier: 3, position: .init(x: 0.45, y: 0.55), velocity: .zero),
            .init(identifier: 4, position: .init(x: 0.55, y: 0.55), velocity: .zero),
        ]

        bus.deliver(device: 1, contacts: spread, time: 1.0)
        bus.deliver(device: 1, contacts: pinched, time: 1.05)
        XCTAssertTrue(box.snapshotUpdates().isEmpty)

        // Even if Show Desktop exits mid-touch, the blocked session stays suppressed until lift.
        box.setAllowed(true)
        bus.deliver(device: 1, contacts: pinched, time: 1.08)
        XCTAssertTrue(box.snapshotUpdates().isEmpty)

        // Lifting all contacts clears the session block for the next gesture.
        bus.deliver(device: 1, contacts: [], time: 1.12)
        bus.deliver(device: 1, contacts: spread, time: 1.20)
        bus.deliver(device: 1, contacts: pinched, time: 1.25)
        XCTAssertEqual(box.snapshotUpdates().first?.direction, .inward)
    }

    func testTentativePinchAwaitsSwipeArbitrationEvenWithoutWindowSwipeClient() {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [ShelfPinchSnapshot] = []
            func append(_ s: ShelfPinchSnapshot) { lock.withLock { snapshots.append(s) } }
            func all() -> [ShelfPinchSnapshot] { lock.withLock { snapshots } }
        }
        let bus = TrackpadMultitouchBus(useHardware: false)
        let shelfSource = ShelfTrackpadSource(bus: bus)
        XCTAssertTrue(shelfSource.start())
        defer { shelfSource.stop() }

        let box = Box()
        shelfSource.update = { box.append($0) }

        let start: [WindowTouchContact] = [
            .init(identifier: 1, position: .init(x: 0.2, y: 0.2), velocity: .zero),
            .init(identifier: 2, position: .init(x: 0.8, y: 0.2), velocity: .zero),
            .init(identifier: 3, position: .init(x: 0.2, y: 0.8), velocity: .zero),
            .init(identifier: 4, position: .init(x: 0.8, y: 0.8), velocity: .zero),
        ]
        // Small ~5% contraction (< 0.35 commit claim): tentative, awaits swipe arbitration.
        let slightContract: [WindowTouchContact] = [
            .init(identifier: 1, position: .init(x: 0.215, y: 0.215), velocity: .zero),
            .init(identifier: 2, position: .init(x: 0.785, y: 0.215), velocity: .zero),
            .init(identifier: 3, position: .init(x: 0.215, y: 0.785), velocity: .zero),
            .init(identifier: 4, position: .init(x: 0.785, y: 0.785), velocity: .zero),
        ]
        // Strong inward pinch (>= 0.35): claims shelf pinch and clears arbitration hold.
        let strongPinch: [WindowTouchContact] = [
            .init(identifier: 1, position: .init(x: 0.42, y: 0.42), velocity: .zero),
            .init(identifier: 2, position: .init(x: 0.58, y: 0.42), velocity: .zero),
            .init(identifier: 3, position: .init(x: 0.42, y: 0.58), velocity: .zero),
            .init(identifier: 4, position: .init(x: 0.58, y: 0.58), velocity: .zero),
        ]

        bus.deliver(device: 1, contacts: start, time: 1.0)
        bus.deliver(device: 1, contacts: slightContract, time: 1.02)
        XCTAssertEqual(box.all().last?.awaitingSwipeArbitration, true)

        bus.deliver(device: 1, contacts: strongPinch, time: 1.06)
        XCTAssertEqual(box.all().last?.awaitingSwipeArbitration, false)
        XCTAssertTrue(bus.isShelfSessionClaimed)
    }

    @MainActor func testDefaultOnMissingPermissionAndCaptureFailureDoNotStartDeviceInput() {
        let suite = "gesture-test-\(UUID())", settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(settings.shelfGestureEnabled)
        let input = Input(), capture = Capture()
        var trusted = false
        let service = ShelfGlobalGesture(source: input, capture: capture, desktop: Desktop(), permission: { trusted })
        service.configure(enabled: false); XCTAssertEqual(input.starts, 0); XCTAssertEqual(capture.starts, 0)
        service.configure(enabled: true); XCTAssertFalse(service.registered); XCTAssertEqual(input.starts, 0)
        trusted = true; capture.succeeds = false
        service.configure(enabled: true); XCTAssertFalse(service.registered); XCTAssertEqual(input.starts, 0)
        service.stop()
    }

    @MainActor func testCheckPermissionRecoversInactiveTapAndCleansUpMonitorAndDesktopOnFailure() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        let service = ShelfGlobalGesture(
            source: input,
            capture: capture,
            desktop: desktop,
            permission: { true },
            makeMonitor: { _ in monitor }
        )
        service.configure(enabled: true)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.needsAttention)
        XCTAssertEqual(service.status, L10n.tr("Ready"))
        XCTAssertEqual(capture.starts, 1)
        XCTAssertEqual(monitor.starts, 1)

        service.updateVisible(true)
        XCTAssertEqual(capture.panelActiveHistory.last, true)
        service.updateVisible(false)
        XCTAssertEqual(capture.panelActiveHistory.last, false)

        capture.active = false
        capture.canRecover = true
        service.checkPermission()
        XCTAssertEqual(capture.recovers, 1)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.captureFailed)
        XCTAssertEqual(monitor.stops, 0)
        XCTAssertEqual(desktop.stops, 1)

        capture.active = false
        capture.canRecover = false
        service.checkPermission()
        XCTAssertEqual(capture.recovers, 2)
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.captureFailed)
        XCTAssertEqual(monitor.stops, 1)
        XCTAssertEqual(desktop.stops, 2)
        service.stop()
    }

    @MainActor func testPermissionLossSetsAwaitingPermissionWithoutCaptureFailedAndReconfiguresOnGrant() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        var trusted = true
        let service = ShelfGlobalGesture(
            source: input,
            capture: capture,
            desktop: desktop,
            permission: { trusted },
            makeMonitor: { _ in monitor }
        )
        service.configure(enabled: true)
        XCTAssertTrue(service.registered)

        trusted = false
        service.checkPermission()
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.awaitingPermission)
        XCTAssertFalse(service.captureFailed)
        XCTAssertEqual(monitor.stops, 1)
        XCTAssertEqual(desktop.stops, 2)

        trusted = true
        service.configure(enabled: true)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.awaitingPermission)
        XCTAssertFalse(service.captureFailed)
        service.stop()
    }

    @MainActor func testRestartDevicesRecoversInactiveTapAndCleansUpOnDisconnect() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        var restart: (() -> Void)?
        let service = ShelfGlobalGesture(
            source: input,
            capture: capture,
            desktop: desktop,
            permission: { true },
            makeMonitor: { cb in restart = cb; return monitor }
        )
        service.configure(enabled: true)
        XCTAssertTrue(service.registered)
        XCTAssertEqual(input.starts, 1)

        capture.active = false
        capture.canRecover = true
        restart?()
        XCTAssertEqual(capture.recovers, 1)
        XCTAssertTrue(service.registered)
        XCTAssertEqual(input.starts, 2)
        XCTAssertFalse(service.captureFailed)

        input.succeeds = false
        restart?()
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.captureFailed)
        XCTAssertEqual(monitor.stops, 1)
        XCTAssertEqual(desktop.stops, 2)
        service.stop()
    }

    @MainActor func testEventTapTimeoutAndUserInputInvalidateInterruptedSession() async throws {
        let input = Input()
        input.token = 8
        input.currentSnapshot = .init(token: 8, direction: .outward, ownsGesture: true, amount: 0.3, phase: .tracking)
        let tap = ShelfPinchEventTap(source: input)
        defer { tap.stop() }
        var decisions: [(ShelfPinchCapture.Decision, UInt)] = []
        var failedCalls = 0
        let decisionDelivered = expectation(description: "off-main disable decision delivered")
        let failureDelivered = expectation(description: "off-main failure delivered")
        tap.decisionChanged = { decision, token in
            decisions.append((decision, token))
            decisionDelivered.fulfill()
        }
        tap.failed = {
            failedCalls += 1
            failureDelivered.fulfill()
        }
        let proxyBits = UInt(bitPattern: try XCTUnwrap(OpaquePointer(bitPattern: 1)))
        nonisolated(unsafe) let event = try XCTUnwrap(CGEvent(source: nil))

        DispatchQueue.global(qos: .userInteractive).async {
            guard let proxy = OpaquePointer(bitPattern: proxyBits) else { return }
            _ = tap.receive(proxy: proxy, type: .tapDisabledByUserInput, event: event)
        }
        await fulfillment(of: [decisionDelivered, failureDelivered], timeout: 2.0)
        XCTAssertEqual(input.token, 9)
        XCTAssertEqual(decisions.count, 1)
        XCTAssertEqual(decisions.first?.0, .pass)
        XCTAssertEqual(decisions.first?.1, 8)
        XCTAssertEqual(failedCalls, 1)
        XCTAssertFalse(tap.active)
    }

    @MainActor func testStartedEventTapRecoversFromTimeoutWithoutFailing() async throws {
        let input = Input()
        let tap = ShelfPinchEventTap(source: input)
        defer { tap.stop() }
        try XCTSkipUnless(tap.start(), "CGEvent.tapCreate unavailable in this environment")
        XCTAssertTrue(tap.active)

        input.token = 7
        input.currentSnapshot = .init(token: 7, direction: .inward, ownsGesture: true, amount: 0.2, phase: .tracking)
        var decisions: [(ShelfPinchCapture.Decision, UInt)] = []
        var failedCalls = 0
        let decisionDelivered = expectation(description: "off-main timeout decision delivered")
        tap.decisionChanged = { decision, token in
            decisions.append((decision, token))
            decisionDelivered.fulfill()
        }
        tap.failed = { failedCalls += 1 }
        let proxyBits = UInt(bitPattern: try XCTUnwrap(OpaquePointer(bitPattern: 1)))
        nonisolated(unsafe) let event = try XCTUnwrap(CGEvent(source: nil))

        DispatchQueue.global(qos: .userInteractive).async {
            guard let proxy = OpaquePointer(bitPattern: proxyBits) else { return }
            _ = tap.receive(proxy: proxy, type: .tapDisabledByTimeout, event: event)
        }
        await fulfillment(of: [decisionDelivered], timeout: 2.0)
        XCTAssertTrue(tap.active)
        XCTAssertEqual(failedCalls, 0)
        XCTAssertEqual(input.token, 8)
        XCTAssertEqual(decisions.count, 1)
        XCTAssertEqual(decisions.first?.0, .pass)
        XCTAssertEqual(decisions.first?.1, 7)
    }

    @MainActor func testEventTapFailedCallbackDetectsPermissionLossWithoutSettingCaptureFailed() {
        let input = Input(), capture = Capture(), desktop = Desktop(), monitor = Monitor()
        var trusted = true
        let service = ShelfGlobalGesture(
            source: input,
            capture: capture,
            desktop: desktop,
            permission: { trusted },
            makeMonitor: { _ in monitor }
        )
        service.configure(enabled: true)
        XCTAssertTrue(service.registered)

        trusted = false
        capture.failed?()
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.awaitingPermission)
        XCTAssertFalse(service.captureFailed)

        trusted = true
        service.configure(enabled: true)
        XCTAssertTrue(service.registered)
        XCTAssertFalse(service.awaitingPermission)
        service.stop()
    }

    @MainActor private final class Desktop: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        var stops = 0
        nonisolated func allowsInterception() -> Bool { true }
        func start() -> Bool { true }
        func stop() { stops += 1 }
        func check() {}
    }

    private final class Monitor: ShelfGestureDeviceMonitor {
        var starts = 0, stops = 0
        func start() -> Bool { starts += 1; return true }
        func stop() { stops += 1 }
    }

    private final class Input: ShelfTrackpadInputProviding, @unchecked Sendable {
        private let lock = NSLock()
        var update: (@Sendable (ShelfPinchSnapshot) -> Void)?
        var desktopAllowsInterception: (@Sendable () -> Bool)?
        var deviceCount = 1, starts = 0
        private var _token: UInt = 0
        var token: UInt {
            get { lock.withLock { _token } }
            set { lock.withLock { _token = newValue } }
        }
        var succeeds = true
        private var _currentSnapshot: ShelfPinchSnapshot?
        var currentSnapshot: ShelfPinchSnapshot? {
            get { lock.withLock { _currentSnapshot } }
            set { lock.withLock { _currentSnapshot = newValue } }
        }
        func updateEligibility(inward: Bool, outward: Bool) {}
        private var _running = false
        var running: Bool {
            get { lock.withLock { _running } }
            set { lock.withLock { _running = newValue } }
        }
        func start() -> Bool {
            lock.withLock {
                starts += 1; _token += 1; _running = succeeds
                return succeeds
            }
        }
        func stop() { lock.withLock { _token += 1; _running = false } }
        func updateVisible(_ value: Bool) {}
        func invalidateSession() { lock.withLock { _token += 1; _currentSnapshot = nil } }
        func cancelSession(_ token: UInt) {
            lock.withLock {
                guard _token == token else { return }
                _token += 1; _currentSnapshot = nil
            }
        }
        func finishCapture(_ token: UInt) {}
        func snapshot() -> ShelfPinchSnapshot {
            lock.withLock { _currentSnapshot ?? .init(token: _token) }
        }
        func accepts(_ token: UInt) -> Bool { lock.withLock { _running && token == _token } }
    }

    private final class Capture: ShelfGestureCapture {
        var failed: (@MainActor () -> Void)?
        var decisionChanged: (@MainActor (ShelfPinchCapture.Decision, UInt) -> Void)?
        var panelActiveHistory: [Bool] = []
        func updatePanelActive(_ active: Bool) { panelActiveHistory.append(active) }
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
