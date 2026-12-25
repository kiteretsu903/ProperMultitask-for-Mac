import XCTest
import TaskbarCore
@testable import MacTaskbar

final class WindowGlobalGestureRuntimeTests: XCTestCase {
    func testSharedMultitouchBusArbitratesPinchAndSwipePerSession() {
        let bus = TrackpadMultitouchBus(useHardware: false)
        let shelfSource = ShelfTrackpadSource(bus: bus)
        let windowSource = WindowTrackpadSource(bus: bus)

        XCTAssertTrue(shelfSource.start())
        XCTAssertTrue(windowSource.start())

        var windowFrames: [WindowTouchFrame] = []
        var windowContaminated = 0
        windowSource.onContactFrame = { windowFrames.append($0) }
        windowSource.onContaminate = { windowContaminated += 1 }

        let initialContacts = (0..<4).map { i in
            WindowTouchContact(
                identifier: i + 1,
                position: WindowTouchPoint(x: 0.2 + Double(i) * 0.1, y: 0.5),
                velocity: WindowTouchPoint(x: 0.0, y: 0.0)
            )
        }
        bus.deliver(device: 1, contacts: initialContacts, time: 1.0)
        XCTAssertEqual(windowFrames.count, 1)

        bus.claimWindowSwipe()
        XCTAssertEqual(shelfSource.snapshot().direction, nil)

        bus.deliver(device: 1, contacts: initialContacts, time: 1.05)
        XCTAssertEqual(windowFrames.count, 2)

        bus.deliver(device: 1, contacts: [], time: 1.10)
        bus.deliver(device: 1, contacts: initialContacts, time: 1.20)
        bus.claimShelfPinch()
        XCTAssertEqual(windowContaminated, 1)

        bus.deliver(device: 1, contacts: initialContacts, time: 1.25)
        XCTAssertEqual(windowFrames.count, 4, "Frames after claimShelfPinch must be withheld until lift")

        bus.deliver(device: 1, contacts: [], time: 1.30)
        XCTAssertEqual(windowFrames.count, 5, "Lift frame must still reach window client to reset session")
        XCTAssertEqual(windowFrames.last?.touches.isEmpty, true)
        bus.deliver(device: 1, contacts: initialContacts, time: 1.40)
        XCTAssertEqual(windowFrames.count, 6)

        shelfSource.stop()
        assertAcceptingCallbacks(bus, true)
        bus.deliver(device: 1, contacts: initialContacts, time: 1.50)
        XCTAssertEqual(windowFrames.count, 7, "Stopping pinch keeps window swipe bus active")
        windowSource.stop()
        assertAcceptingCallbacks(bus, false)
    }

    func testShelfPinchRecognizesAfterSessionInvalidationAndEligibilityChange() {
        let bus = TrackpadMultitouchBus(useHardware: false)
        let shelfSource = ShelfTrackpadSource(bus: bus)
        XCTAssertTrue(shelfSource.start())

        var received: [ShelfPinchSnapshot] = []
        let expectation = expectation(description: "Pinch recognized after invalidation")
        shelfSource.update = { snapshot in
            received.append(snapshot)
            if snapshot.direction == .inward {
                expectation.fulfill()
            }
        }

        let windowSource = WindowTrackpadSource(bus: bus)
        XCTAssertTrue(windowSource.start())
        windowSource.stop()
        assertAcceptingCallbacks(bus, true)
        shelfSource.invalidateSession()
        shelfSource.updateEligibility(inward: false, outward: true)
        shelfSource.updateEligibility(inward: true, outward: true)

        let spreadContacts = [
            WindowTouchContact(identifier: 1, position: WindowTouchPoint(x: 0.2, y: 0.2), velocity: .zero),
            WindowTouchContact(identifier: 2, position: WindowTouchPoint(x: 0.8, y: 0.2), velocity: .zero),
            WindowTouchContact(identifier: 3, position: WindowTouchPoint(x: 0.2, y: 0.8), velocity: .zero),
            WindowTouchContact(identifier: 4, position: WindowTouchPoint(x: 0.8, y: 0.8), velocity: .zero),
        ]
        let pinchedContacts = [
            WindowTouchContact(identifier: 1, position: WindowTouchPoint(x: 0.45, y: 0.45), velocity: .zero),
            WindowTouchContact(identifier: 2, position: WindowTouchPoint(x: 0.55, y: 0.45), velocity: .zero),
            WindowTouchContact(identifier: 3, position: WindowTouchPoint(x: 0.45, y: 0.55), velocity: .zero),
            WindowTouchContact(identifier: 4, position: WindowTouchPoint(x: 0.55, y: 0.55), velocity: .zero),
        ]
        bus.deliver(device: 1, contacts: spreadContacts, time: 1.0)
        bus.deliver(device: 1, contacts: pinchedContacts, time: 1.05)

        wait(for: [expectation], timeout: 1.0)
        XCTAssertTrue(received.contains { $0.direction == .inward })
        shelfSource.stop()
        assertAcceptingCallbacks(bus, false)
    }

    private func assertAcceptingCallbacks(_ bus: TrackpadMultitouchBus, _ expected: Bool,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let epoch = bus.beginCallback()
        if epoch != nil { bus.endCallback() }
        XCTAssertEqual(epoch != nil, expected, file: file, line: line)
    }

    @MainActor func testWindowGlobalGestureLifecycleEngineTransitionsAndPersistence() {
        let suite = "window-gesture-runtime-\(UUID().uuidString)"
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(settings.windowGestureSettings.enabled)
        settings.defaults.set(Data("corrupt-json".utf8), forKey: "windowGestureSettings")
        XCTAssertEqual(settings.windowGestureSettings, WindowGestureSettings())

        var persisted = WindowGestureSettings()
        persisted.enabled = true
        persisted.fingers = 99
        persisted.left = .firstThird
        settings.windowGestureSettings = persisted
        XCTAssertEqual(settings.windowGestureSettings.fingers, 4)
        XCTAssertEqual(settings.windowGestureSettings.left, .firstThird)

        XCTAssertEqual(WindowGlobalGesture.smartDefaultFingers(occupied: [4]), 3)
        XCTAssertEqual(WindowGlobalGesture.smartDefaultFingers(occupied: [3, 4]), 4)
        XCTAssertEqual(WindowGlobalGesture.smartDefaultFingers(occupied: []), 4)

        let bus = TrackpadMultitouchBus(useHardware: false)
        let desktop = FakeDesktopMonitor()
        var system = ShelfGestureSystemSettings(occupiedSwipeFingers: [])
        var rectRunning = false
        var rectInstalled = true

        let service = WindowGlobalGesture(
            bus: bus,
            desktop: desktop,
            systemSettings: { system },
            permission: { true },
            makeMonitor: { _ in FakeDeviceMonitor() },
            rectangleInstalled: { rectInstalled },
            rectangleRunning: { rectRunning },
            supportsMacOSTiling: true
        )

        var config = WindowGestureSettings()
        config.enabled = true
        config.snapMode = .automatic
        config.left = .firstThird
        service.configure(settings: config, excludedApps: [])
        XCTAssertTrue(service.registered)
        XCTAssertEqual(service.resolvedEngine, .macOS)
        XCTAssertTrue(service.needsEngineAlert)

        rectRunning = true
        service.refreshEngineState()
        XCTAssertEqual(service.resolvedEngine, .rectangle)
        XCTAssertFalse(service.needsEngineAlert)

        service.updateVisibleShelf(true)
        XCTAssertFalse(service.registered)
        service.updateVisibleShelf(false)
        XCTAssertTrue(service.registered)

        desktop.mode = .missionControl
        desktop.changed?()
        XCTAssertFalse(service.registered)
        desktop.mode = .normal
        desktop.changed?()
        XCTAssertTrue(service.registered)

        system = ShelfGestureSystemSettings(occupiedSwipeFingers: [4])
        service.refreshSystemSettings()
        XCTAssertTrue(service.systemConflict)
        XCTAssertFalse(service.registered)

        system = ShelfGestureSystemSettings(occupiedSwipeFingers: [])
        service.refreshSystemSettings()
        XCTAssertFalse(service.systemConflict)
        XCTAssertTrue(service.registered)

        rectInstalled = true
        rectRunning = true
        config.snapMode = .macOS
        config.left = .firstThird
        service.configure(settings: config, excludedApps: [])
        XCTAssertTrue(service.needsEngineAlert)
        XCTAssertFalse(service.needsRectangleLaunch)
        let macOSAlert = SetupAlertItem.build(
            from: [.windowGestureEngine],
            canLaunchRectangle: service.needsRectangleLaunch,
            rectangleOnlyInMacOSMode: true
        )
        XCTAssertEqual(macOSAlert.first?.actionTitle, L10n.tr("Gesture Settings"))

        rectInstalled = false
        rectRunning = false
        config.snapMode = .rectangle
        service.configure(settings: config, excludedApps: [])
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.needsEngineAlert)
        XCTAssertFalse(service.needsRecovery)
        let checksBeforeUnblock = desktop.checkCalls
        service.checkPermission()
        service.refreshSystemSettings()
        XCTAssertEqual(desktop.checkCalls, checksBeforeUnblock, "Desktop observer must not be polled when inactive")

        rectInstalled = true
        rectRunning = true
        service.refreshEngineStateIfChanged()
        XCTAssertTrue(service.registered)
        service.invalidateSession()
        XCTAssertTrue(service.registered)

        service.stop()
        XCTAssertFalse(service.registered)
    }

    @MainActor func testMonitorStartFailureDoesNotRecurseOnDesktopTeardown() {
        let bus = TrackpadMultitouchBus(useHardware: false)
        let desktop = FakeDesktopMonitor()
        var monitorStarts = 0
        let service = WindowGlobalGesture(
            bus: bus,
            desktop: desktop,
            systemSettings: { ShelfGestureSystemSettings(occupiedSwipeFingers: []) },
            permission: { true },
            makeMonitor: { _ in
                FakeDeviceMonitor(onStart: {
                    monitorStarts += 1
                    return false
                })
            },
            rectangleInstalled: { false },
            rectangleRunning: { false },
            supportsMacOSTiling: true
        )

        var config = WindowGestureSettings()
        config.enabled = true
        config.snapMode = .macOS
        service.configure(settings: config, excludedApps: [])

        XCTAssertEqual(monitorStarts, 1)
        XCTAssertFalse(service.registered)
        XCTAssertTrue(service.captureFailed)
        XCTAssertEqual(desktop.stopCalls, 1)
    }

    @MainActor private final class FakeDesktopMonitor: ShelfDesktopMonitoring {
        var mode: ShelfDesktopMode = .normal
        var changed: (() -> Void)?
        var checkCalls = 0
        var stopCalls = 0
        func start() -> Bool {
            mode = .unknown
            changed?()
            mode = .normal
            changed?()
            return true
        }
        func check() { checkCalls += 1 }
        nonisolated func allowsInterception() -> Bool { true }
        func stop() {
            stopCalls += 1
            mode = .unknown
            changed?()
        }
    }

    private final class FakeDeviceMonitor: ShelfGestureDeviceMonitor {
        private let onStart: () -> Bool
        init(onStart: @escaping () -> Bool = { true }) { self.onStart = onStart }
        func start() -> Bool { onStart() }
        func stop() {}
    }
}
