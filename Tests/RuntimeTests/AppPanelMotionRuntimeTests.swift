import AppKit
import TaskbarCore
import XCTest
@testable import ProperMultitask

@MainActor
final class AppPanelMotionRuntimeTests: XCTestCase {
    private func waitUntil(_ message: String, timeout: TimeInterval = 2.0, _ predicate: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !predicate() && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(predicate(), message)
    }

    func testRevealInterruptCancelConvergenceLaunchDepartureAndMotionWorkGate() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("motion-rt-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: []), gestureReduceMotion: { false })
        portal.configure(.init(), alignment: .center, animation: .scale); portal.start()
        defer { Task { try? await portal.stop() } }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)

        // Rapid open -> dismiss -> reopen converges open; immediate spaceChanged cancels without stale close dismissing new session.
        portal.toggle(at: anchor, on: screen, style: .init())
        let panel = try XCTUnwrap(portal.panel)
        let firstPanel = panel
        portal.dismiss(.escape); portal.toggle(at: anchor, on: screen, style: .init())
        XCTAssertTrue(portal.panel === firstPanel)
        try await waitUntil("Reversal settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
        XCTAssertTrue(portal.intent.wantsVisible && firstPanel.isVisible)

        portal.dismiss(.escape); portal.dismiss(.spaceChanged)
        XCTAssertFalse(portal.occupied || portal.presentationAnimating)
        portal.toggle(at: anchor, on: screen, style: .init())
        let secondPanel = try XCTUnwrap(portal.panel)
        XCTAssertFalse(secondPanel === firstPanel)
        try await waitUntil("Reopen after cancel") { portal.revealProgress == 1 && !portal.presentationAnimating }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(portal.intent.wantsVisible && secondPanel.isVisible)

        // Launch departure keeps presentationAnimating true while dropping inventory deferral immediately.
        portal.dismiss(.appLaunch)
        XCTAssertTrue(portal.launchDepartureActive && portal.presentationAnimating && !portal.presentationDefersInventory)
        try await waitUntil("Launch departure") { !portal.occupied && !portal.presentationAnimating }
        try await portal.stop()

        let gate = MotionWorkGate(); var deferBG = true, deferInv = true; var executed: [String] = []
        gate.shouldDefer = { deferBG }; gate.shouldDeferInventory = { deferInv }
        XCTAssertTrue(gate.deferIfNeeded(.status) { executed.append("status") })
        XCTAssertTrue(gate.deferIfNeeded(.refresh) { executed.append("stale") })
        XCTAssertTrue(gate.deferIfNeeded(.refresh) { executed.append("latest") })
        deferInv = false; gate.drainIfReady(); gate.drainIfReady(); XCTAssertEqual(executed, ["latest"])
        deferBG = false; gate.drainIfReady(); XCTAssertEqual(executed, ["latest", "status"]); gate.stop()
    }

    func testCenteredPresentationReduceMotionOpacityOnlyFade() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        XCTAssertEqual(ShelfPortal.centeredFrame(visible: NSRect(x: 10, y: 20, width: 600, height: 400), configuration: .init()),
                       NSRect(x: 22, y: 32, width: 576, height: 376))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reduce-rt-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: []), gestureReduceMotion: { true })
        portal.configure(.init(), alignment: .center, animation: .genie, style: .init(), centeredPresentation: true); portal.start()
        defer { Task { try? await portal.stop() } }

        portal.toggleFromShortcut(at: .zero, on: screen, style: .init())
        let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
        for closing in [false, true] {
            if closing { portal.dismiss(.escape) }
            try await waitUntil("Reduced fade start") { host.isRevealing }
            XCTAssertFalse(portal.genieAnimating)
            let motionLayer = try XCTUnwrap(host.canvas.superview?.layer)
            let tracks = try XCTUnwrap((motionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)?.animations as? [CAKeyframeAnimation])
            let opacity = try XCTUnwrap(tracks.first { $0.keyPath == "opacity" }?.values as? [NSNumber])
            XCTAssertEqual(opacity.first?.doubleValue ?? -1, closing ? 1 : 0, accuracy: 0.001)
            XCTAssertEqual(opacity.last?.doubleValue ?? -1, closing ? 0 : 1, accuracy: 0.001)
            XCTAssertNil(tracks.first { $0.keyPath == "transform" })
            XCTAssertTrue(CATransform3DIsIdentity(motionLayer.transform))
            try await waitUntil("Reduced fade settle") { !portal.presentationAnimating }
        }
        try await portal.stop()

        // Centered presentation applies Normal vs Fast speed (1.3x, even when stored type is Genie).
        let speedDir = FileManager.default.temporaryDirectory.appendingPathComponent("centered-speed-rt-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: speedDir) }
        let speedPortal = ShelfPortal(directory: speedDir, catalogueProvider: ApplicationIndex(directory: speedDir, roots: []), gestureReduceMotion: { false })
        speedPortal.configure(.init(), alignment: .center, animation: .genieFast, style: .init(), centeredPresentation: true); speedPortal.start()
        defer { Task { try? await speedPortal.stop() } }

        speedPortal.toggleFromShortcut(at: .zero, on: screen, style: .init())
        let speedHost = try XCTUnwrap(speedPortal.panel?.contentView as? ShelfRevealHost)
        let speedMotionLayer = try XCTUnwrap(speedHost.canvas.superview?.layer)
        try await waitUntil("Centered fast open start") { speedHost.isRevealing }
        let fastOpen = try XCTUnwrap(speedMotionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(fastOpen.duration, ShelfCenteredRevealMotion.openDuration / 1.3, accuracy: 0.01)
        try await waitUntil("Centered fast open settle") { !speedPortal.presentationAnimating }

        speedPortal.dismiss(.escape)
        try await waitUntil("Centered fast close start") { speedHost.isRevealing }
        let fastClose = try XCTUnwrap(speedMotionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(fastClose.duration, ShelfCenteredRevealMotion.closeDuration / 1.3, accuracy: 0.01)
        try await waitUntil("Centered fast close settle") { !speedPortal.presentationAnimating }

        speedPortal.configure(.init(), alignment: .center, animation: .genie, style: .init(), centeredPresentation: true)
        speedPortal.toggleFromShortcut(at: .zero, on: screen, style: .init())
        try await waitUntil("Centered normal open start") { speedHost.isRevealing }
        let normalOpen = try XCTUnwrap(speedMotionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(normalOpen.duration, ShelfCenteredRevealMotion.openDuration, accuracy: 0.01)
        try await waitUntil("Centered normal open settle") { !speedPortal.presentationAnimating }
        try await speedPortal.stop()
    }

    func testGlobalPinchStateMachineServiceLifecycleAndPortalTracking() async throws {
        var capture = ShelfPinchCapture()
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: -0.04, time: 0, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)
        XCTAssertEqual(capture.receiveScale(phase: 4, progress: -0.20, time: 0.02, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: 0.04, time: 0.03, desktopAllowsInterception: true, panelInterceptsOutward: false), .pass)
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: 0.04, time: 0.05, desktopAllowsInterception: true, panelInterceptsOutward: true), .own)
        XCTAssertEqual(capture.receiveScale(phase: 1, progress: 0, time: 0.10, desktopAllowsInterception: true, panelInterceptsOutward: false), .pending)
        XCTAssertEqual(capture.receiveScale(phase: 2, progress: -0.03, time: 0.11, desktopAllowsInterception: true, panelInterceptsOutward: false), .own)

        var recognizer = ShelfPinchRecognizer()
        let four: [ShelfPinchContact] = [.init(id: 1, x: 0.2, y: 0.2), .init(id: 2, x: 0.8, y: 0.2), .init(id: 3, x: 0.2, y: 0.8), .init(id: 4, x: 0.8, y: 0.8)]
        let five = four + [.init(id: 5, x: 0.5, y: 0.15)]
        let tight: [ShelfPinchContact] = [.init(id: 1, x: 0.42, y: 0.42), .init(id: 2, x: 0.58, y: 0.42), .init(id: 3, x: 0.42, y: 0.58), .init(id: 4, x: 0.58, y: 0.58), .init(id: 5, x: 0.5, y: 0.4)]
        _ = recognizer.receive(device: 1, contacts: four, time: 1.0, visible: false)
        _ = recognizer.receive(device: 1, contacts: five, time: 1.016, visible: false)
        var st = recognizer.receive(device: 1, contacts: tight, time: 1.06, visible: false)
        XCTAssertEqual(st.direction, .inward); XCTAssertTrue(st.ownsGesture && st.commitsOnRelease)
        st = recognizer.receive(device: 1, contacts: Array(tight.prefix(4)), time: 1.08, visible: false)
        XCTAssertEqual(st.phase, .ended); XCTAssertTrue(st.releasesVisible)
        _ = recognizer.receive(device: 1, contacts: [], time: 1.1, visible: false)
        _ = recognizer.receive(device: 1, contacts: tight, time: 2.0, visible: true)
        st = recognizer.receive(device: 1, contacts: five, time: 2.06, visible: true)
        XCTAssertEqual(st.direction, .outward); XCTAssertTrue(st.ownsGesture && st.commitsOnRelease)
        XCTAssertEqual(ShelfDesktopProbe.classify(normalCount: 0, displacedCount: 4, axMode: .normal), .showDesktop)

        let input = StubTrackpadInput(), capStub = StubGestureCapture(), desktop = StubDesktop(), monitor = StubMonitor()
        var trusted = false
        let service = ShelfGlobalGesture(source: input, capture: capStub, desktop: desktop, permission: { trusted }, makeMonitor: { _ in monitor })
        service.configure(enabled: true); XCTAssertFalse(service.registered); XCTAssertEqual(input.starts, 0)
        XCTAssertEqual(service.settingsFeedback, .warning(service.status))
        trusted = true; service.configure(enabled: true); XCTAssertTrue(service.registered)
        XCTAssertEqual(service.settingsFeedback, .none)
        for mode in [ShelfDesktopMode.missionControl, .showDesktop, .unknown] {
            desktop.mode = mode; desktop.changed?(); XCTAssertEqual(service.settingsFeedback, .none)
        }
        desktop.mode = .normal; input.deviceCount = 0; desktop.changed?()
        XCTAssertEqual(service.settingsFeedback, .note(service.status))
        input.deviceCount = 1; service.configure(enabled: true, paused: true)
        XCTAssertEqual(service.settingsFeedback, .none)
        service.configure(enabled: true, paused: false)
        capStub.active = false; capStub.canRecover = true; service.checkPermission()
        XCTAssertEqual(capStub.recovers, 1); XCTAssertTrue(service.registered)
        capStub.active = false; capStub.canRecover = false; service.checkPermission()
        XCTAssertTrue(!service.registered && service.captureFailed); XCTAssertEqual(service.settingsFeedback, .warning(service.status))
        capStub.canRecover = true; service.configure(enabled: true)
        trusted = false; service.checkPermission()
        XCTAssertTrue(!service.registered && service.awaitingPermission && !service.captureFailed)
        XCTAssertEqual(service.settingsFeedback, .warning(service.status))
        service.stop()

        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gesture-rt-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: []))
        portal.configure(.init(), alignment: .center, animation: .scale); portal.start()
        defer { Task { try? await portal.stop() } }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 5, width: 36, height: 32)
        func pose(_ token: UInt, _ dir: ShelfPinchDirection, _ amount: Double, _ phase: ShelfPinchSnapshot.Phase = .tracking, velocity: Double = 0) {
            portal.trackGesture(.init(token: token, direction: dir, ownsGesture: true, amount: amount, velocity: velocity, phase: phase), at: anchor, on: screen, style: .init())
        }
        pose(1, .inward, 0.35); pose(1, .inward, 0.20, .ended)
        try await waitUntil("Abandoned pinch close") { !portal.occupied && !portal.presentationAnimating }
        pose(2, .inward, 0.48); pose(2, .inward, 0.48, .ended, velocity: 2.4)
        try await waitUntil("Committed pinch open") { portal.intent.wantsVisible && !portal.presentationAnimating }
        pose(3, .outward, 0.48); pose(3, .outward, 0.48, .ended, velocity: 2.4)
        try await waitUntil("Outward pinch close") { !portal.occupied && !portal.presentationAnimating }
        pose(4, .inward, 0.55); portal.dismiss(.spaceChanged)
        XCTAssertFalse(portal.intent.wantsVisible || portal.presentationAnimating || portal.presentationDefersInventory)
        try await portal.stop()
    }

    func testHoverPopoverHandoffGeometryAlignmentAndTeardown() async throws {
        let sourcePlate = NSRect(x: 120, y: 52, width: 240, height: 180)
        let stickiesInsets = NSEdgeInsets(top: PreviewChrome.shadowInset, left: PreviewChrome.shadowInset,
                                          bottom: PreviewChrome.shadowInset + StickiesChrome.motionBottomSlack, right: PreviewChrome.shadowInset)
        let targetWin = NSRect(x: 368, y: 10, width: 664, height: 434)
        let recovered = HoverPopoverPose.livePlateFrame(
            visualWindowFrame: HoverPopoverPose(plateFrame: sourcePlate, alpha: 0.85).motionSourceWindowFrame(forTargetWindowFrame: targetWin, plateInsets: stickiesInsets),
            restingWindowFrame: targetWin, plateInsets: stickiesInsets
        )
        XCTAssertEqual(recovered.minX, sourcePlate.minX, accuracy: 0.01); XCTAssertEqual(recovered.height, sourcePlate.height, accuracy: 0.01)
        let anchorRect = NSRect(x: 200, y: 40, width: 48, height: 32), plateRect = NSRect(x: 120, y: 80, width: 304, height: 220)
        XCTAssertTrue(HoverPopoverMotion.containsHoverPoint(NSPoint(x: 224, y: 76), plateFrame: plateRect, anchorRect: anchorRect))
        XCTAssertFalse(HoverPopoverMotion.containsHoverPoint(NSPoint(x: 110, y: 76), plateFrame: plateRect, anchorRect: anchorRect))

        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let screenID = (try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)).uint32Value
        let previewAnchor = NSRect(x: screen.frame.minX + 180, y: screen.frame.minY + 40, width: 64, height: 32)
        let stickiesAnchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY + 40, width: 32, height: 32)
        let style = TaskbarStyle(layout: .floating)
        let item = TrackedWindow(identity: .init(pid: 77, launched: 1, windowID: 7), appName: "Fixture", bundleID: "test.handoff",
                                 title: "Main", frame: NSRect(x: 100, y: 100, width: 480, height: 320), spaces: [], minimized: false, appHidden: false, focused: false)
        let snapshots = SnapshotService(captureImage: { _, _ in NSImage(size: item.frame.size) }, permission: { true }, stageManagerEnabled: { false })
        _ = await snapshots.capture(item.identity)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-rt-" + UUID().uuidString)
        let preview = PreviewController(), stickies = StickiesController(url: dir.appendingPathComponent("stickies.json"))
        defer { preview.hide(animated: false); stickies.hide(animated: false); try? FileManager.default.removeItem(at: dir) }
        await stickies.loadNow()

        preview.show(windows: [item], anchor: previewAnchor, screen: screen, snapshots: snapshots, style: style,
                     previewHeight: 180, isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        try await waitUntil("Preview settle") { !preview.isPresenting && !preview.isSwitching }
        let previewPose = try XCTUnwrap(preview.visiblePlatePose(on: screenID))
        XCTAssertEqual(previewPose.plateFrame.minY, previewAnchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)

        preview.dismissForHandoff(); XCTAssertNil(preview.panel)
        stickies.onWillPresent = { _, _ in previewPose }
        stickies.open(at: stickiesAnchor, on: screen, style: style, cardSize: .standard, customCardHeight: nil, mode: .hover)
        XCTAssertTrue(stickies.isVisible && stickies.mode == .hover)
        stickies.promoteToLockedOpen()
        let stickiesPose = try XCTUnwrap(stickies.visiblePlatePose(on: screenID))
        XCTAssertEqual(stickiesPose.plateFrame.minY, previewPose.plateFrame.minY, accuracy: 1)

        stickies.dismissForHandoff(); XCTAssertEqual(stickies.mode, .hidden)
        preview.show(windows: [item], anchor: previewAnchor, screen: screen, snapshots: snapshots, style: style, previewHeight: 180,
                     consumeHandoff: { stickiesPose }, isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        try await waitUntil("Reverse handoff") { !preview.isPresenting && !preview.isSwitching }
        XCTAssertEqual(try XCTUnwrap(preview.panel).alphaValue, 1, accuracy: 0.001)
    }

    private final class StubDesktop: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal; var changed: (() -> Void)?
        nonisolated func allowsInterception() -> Bool { true }
        func start() -> Bool { true }; func stop() {}; func check() {}
    }
    private final class StubMonitor: ShelfGestureDeviceMonitor { func start() -> Bool { true }; func stop() {} }
    private final class StubTrackpadInput: ShelfTrackpadInputProviding, @unchecked Sendable {
        private let lock = NSLock(); private var _token: UInt = 0; private var _running = false
        var update: (@Sendable (ShelfPinchSnapshot) -> Void)?; var desktopAllowsInterception: (@Sendable () -> Bool)?
        var deviceCount = 1; var starts = 0
        var token: UInt { lock.withLock { _token } }; var running: Bool { lock.withLock { _running } }
        func updateEligibility(inward: Bool, outward: Bool) {}
        func start() -> Bool { lock.withLock { starts += 1; _token += 1; _running = true; return true } }
        func stop() { lock.withLock { _token += 1; _running = false } }
        func updateVisible(_ value: Bool) {}
        func invalidateSession() { lock.withLock { _token += 1 } }
        func cancelSession(_ token: UInt) { lock.withLock { if _token == token { _token += 1 } } }
        func finishCapture(_ token: UInt) {}
        func snapshot() -> ShelfPinchSnapshot { .init(token: token) }
        func accepts(_ token: UInt) -> Bool { lock.withLock { _running && token == _token } }
    }
    private final class StubGestureCapture: ShelfGestureCapture {
        var failed: (@MainActor () -> Void)?; var decisionChanged: (@MainActor (ShelfPinchCapture.Decision, UInt) -> Void)?
        var active = false; var canRecover = true; var recovers = 0
        func updatePanelActive(_ active: Bool) {}
        func start() -> Bool { active = true; return true }
        func recover() -> Bool { recovers += 1; active = active || canRecover; return active }
        func stop() { active = false }; func invalidateSession() {}
    }
}
