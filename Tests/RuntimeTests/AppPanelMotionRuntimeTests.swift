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

    func testTypingImmediatelyAfterSwitchingFromListStartsSearch() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var preferences = ShelfBrowsePreferences()
        preferences.mode = .list
        try JSONEncoder().encode(preferences).write(to: dir.appendingPathComponent("shelf-browse.json"))
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: []))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start()
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Open") { !portal.presentationAnimating }
        let panel = try XCTUnwrap(portal.panel)
        for (code, text) in [(123, "\u{F702}"), (45, "n"), (34, "i")] {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))))
        }
        XCTAssertEqual(portal.canvas?.browseMode, .categories)
        try await waitUntil("Search receives both keys in order") { portal.canvas?.search.activeEditor?.string == "ni" }
        try await portal.stop()
    }

    func testKeypadEnterRequiresAnExplicitBrowseSelection() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let tile = ShelfTileContent(id: "app", name: "App", detail: "", folder: false, available: true)
        canvas.project([tile], scope: nil, title: "", searching: false, selection: nil)
        var activations = 0
        canvas.activateFocused = { activations += 1 }
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .numericPad,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: "\u{3}", charactersIgnoringModifiers: "\u{3}", isARepeat: false, keyCode: 76))
        _ = canvas.key(enter)
        XCTAssertEqual(activations, 0)
        canvas.select(tile.id)
        _ = canvas.key(enter)
        XCTAssertEqual(activations, 1)
    }

    func testTypingStartsSearchWithoutRestoringTheEditorOnReopen() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: []))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start()
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        let panel = try XCTUnwrap(portal.panel)
        XCTAssertNil(portal.canvas?.search.activeEditor)
        for (code, character) in [(45, "n"), (34, "i")] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code)))
            NSApp.sendEvent(event)
        }
        try await waitUntil("Opening keystrokes reach search once and in order") {
            !portal.presentationAnimating && portal.canvas?.search.activeEditor?.string == "ni"
        }
        portal.dismiss(.spaceChanged)
        portal.toggle(at: anchor, on: screen, style: .init(), preserveBrowsePosition: true)
        try await waitUntil("Reopened for browsing") { !portal.presentationAnimating }
        XCTAssertNil(portal.canvas?.search.activeEditor)
        try await portal.stop()
    }

    func testReversingDismissalLeavesSpaceAvailableForSearch() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: []))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start()
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 6, width: 32, height: 32)
        func send(_ code: UInt16, _ text: String) throws {
            let panel = try XCTUnwrap(portal.panel)
            NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
        }
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Open") { !portal.presentationAnimating }
        try send(125, "\u{F701}")
        XCTAssertTrue(portal.canvas?.keyboardFocusVisible == true)
        portal.dismiss(.escape)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Reopened") { !portal.presentationAnimating }
        try send(49, " ")
        try await waitUntil("Space starts search after reopening") { portal.canvas?.search.activeEditor?.string == " " }
        try await portal.stop()
    }

    func testReopenAfterInterruptedDismissalAndSpaceChange() async throws {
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
        let firstPanel = try XCTUnwrap(portal.panel)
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
        XCTAssertTrue(portal.intent.wantsVisible && secondPanel.isVisible)

        // Launch departure keeps presentationAnimating true while dropping inventory deferral immediately.
        portal.dismiss(.appLaunch)
        XCTAssertTrue(portal.launchDepartureActive && portal.presentationAnimating && !portal.presentationDefersInventory)
        try await waitUntil("Launch departure") { !portal.occupied && !portal.presentationAnimating }
        try await portal.stop()
    }

    func testPinchOwnershipAndRelease() {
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
    }

    func testPinchServiceRecoversAndStopsOnPermissionLoss() {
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
    }

    func testPinchCommitCancelAndSpaceChange() async throws {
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
