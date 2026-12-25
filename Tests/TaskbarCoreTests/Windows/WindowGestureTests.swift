import CoreGraphics
import XCTest
@testable import TaskbarCore

final class WindowGestureTests: XCTestCase {
    private func touch(
        _ id: Int,
        _ x: Double,
        _ y: Double = 0.5,
        vx: Double = 2.0,
        vy: Double = 0.0,
        size: Double? = nil,
        majorAxis: Double? = nil
    ) -> WindowTouchContact {
        WindowTouchContact(
            identifier: id,
            position: WindowTouchPoint(x: x, y: y),
            velocity: WindowTouchPoint(x: vx, y: vy),
            size: size,
            majorAxis: majorAxis
        )
    }

    private func frame(_ count: Int, x: Double, y: Double = 0.5, time: Double, vx: Double = 2.0, vy: Double = 0.0) -> WindowTouchFrame {
        WindowTouchFrame(timestamp: time, touches: (0..<count).map { touch($0, x, y, vx: vx, vy: vy) })
    }

    func testThreeAndFourFingerSwipeOncePerSessionAndCooldown() {
        var recognizer = WindowSwipeRecognizer()
        XCTAssertNil(recognizer.process(frame(3, x: 0.2, time: 1.0)))
        XCTAssertEqual(recognizer.process(frame(3, x: 0.5, time: 1.1))?.direction, .right)
        XCTAssertNil(recognizer.process(frame(4, x: 0.5, time: 1.2)))
        XCTAssertNil(recognizer.process(frame(4, x: 0.9, time: 1.3)))

        XCTAssertNil(recognizer.process(frame(0, x: 0.0, time: 1.35)))
        XCTAssertNil(recognizer.process(frame(4, x: 0.2, time: 1.36)))
        XCTAssertNil(recognizer.process(frame(4, x: 0.5, time: 1.39)))

        XCTAssertNil(recognizer.process(frame(0, x: 0.0, time: 1.8)))
        XCTAssertNil(recognizer.process(frame(4, x: 0.2, time: 1.9)))
        let event = recognizer.process(frame(4, x: 0.6, time: 2.0))
        XCTAssertEqual(event?.direction, .right)
        XCTAssertEqual(event?.fingers, 4)
    }

    func testFingerDropRestingContactBroadPalmOpposingAndInvalidInputsRejected() {
        var drop = WindowSwipeRecognizer()
        XCTAssertNil(drop.process(frame(4, x: 0.2, time: 1.0)))
        XCTAssertNil(drop.process(frame(3, x: 0.3, time: 1.1)))
        XCTAssertNil(drop.process(frame(3, x: 0.8, time: 1.2)))

        var stationary = WindowSwipeRecognizer()
        let resting = touch(9, 0.95, 0.05, vx: 0.0)
        _ = stationary.process(WindowTouchFrame(timestamp: 1.0, touches: [touch(1, 0.1), touch(2, 0.2), resting]))
        XCTAssertNil(stationary.process(WindowTouchFrame(timestamp: 1.1, touches: [touch(1, 0.5), touch(2, 0.6), resting])))
        XCTAssertTrue(stationary.rejected)

        var palm = WindowSwipeRecognizer()
        let broad = touch(3, 0.3, 0.5, size: 4.0, majorAxis: 4.0)
        _ = palm.process(WindowTouchFrame(timestamp: 1.0, touches: [
            touch(1, 0.1, size: 1.0, majorAxis: 1.0),
            touch(2, 0.2, size: 1.0, majorAxis: 1.0),
            broad,
        ]))
        XCTAssertTrue(palm.rejected)

        var opposing = WindowSwipeRecognizer()
        _ = opposing.process(WindowTouchFrame(timestamp: 1.0, touches: [touch(1, 0.1), touch(2, 0.1), touch(3, 0.1)]))
        XCTAssertNil(opposing.process(WindowTouchFrame(timestamp: 1.1, touches: [touch(1, 0.4), touch(2, 0.4), touch(3, 0.4, vx: -2.0)])))

        for bad in [
            [touch(1, 0.1), touch(1, 0.2), touch(3, 0.3)],
            [touch(1, .nan), touch(2, 0.2), touch(3, 0.3)],
        ] {
            var invalid = WindowSwipeRecognizer()
            XCTAssertNil(invalid.process(WindowTouchFrame(timestamp: 1.0, touches: bad)))
            XCTAssertTrue(invalid.rejected)
        }

        var cancelled = WindowSwipeRecognizer()
        _ = cancelled.process(WindowTouchFrame(timestamp: 1.0, touches: [touch(1, 0.2), touch(2, 0.2), touch(3, 0.2)]))
        _ = cancelled.process(WindowTouchFrame(timestamp: 1.03, touches: [touch(1, 0.25), touch(2, 0.25), touch(3, 0.25)]))
        XCTAssertEqual(cancelled.eligibleDirection, .right)
        cancelled.cancelUntilLift()
        XCTAssertNil(cancelled.eligibleDirection)
        XCTAssertNil(cancelled.process(WindowTouchFrame(timestamp: 1.06, touches: [touch(1, 0.50), touch(2, 0.50), touch(3, 0.50)])))
        XCTAssertNil(cancelled.eligibleDirection)
        _ = cancelled.process(WindowTouchFrame(timestamp: 1.10, touches: []))
        XCTAssertFalse(cancelled.rejected)
    }

    func testScrollGatePassthroughSuppressionAndMomentumDrain() {
        var gate = WindowScrollGate()
        gate.setAllowedFingerCounts([4])
        gate.setEnabled(true)

        gate.observeContactCount(2, now: 0.0)
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .active, now: 0.01))
        XCTAssertTrue(gate.hasLeakedScrollInSession)

        gate.observeContactCount(4, now: 0.02)
        gate.observeMotion(eligible: true, committed: true)
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .active, now: 0.03))
        XCTAssertFalse(gate.canAuthorizeAction)

        gate.observeContactCount(0, now: 0.04)
        gate.observeContactCount(4, now: 0.05)
        gate.observeMotion(eligible: true, committed: true)
        XCTAssertTrue(gate.canAuthorizeAction)
        XCTAssertTrue(gate.shouldSuppressScroll(phase: .active, now: 0.06))

        gate.observeContactCount(0, now: 0.08)
        XCTAssertTrue(gate.shouldSuppressScroll(phase: .active, now: 0.12))
        XCTAssertTrue(gate.shouldSuppressScroll(phase: .momentumEnded, now: 0.15))
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .none, now: 0.16))

        gate.observeContactCount(4, now: 0.20)
        gate.observeMotion(eligible: true, committed: true)
        gate.observeContactCount(0, now: 0.21)
        gate.observeContactCount(2, now: 0.22)
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .active, now: 0.23))

        gate.observeContactCount(0, now: 0.24)
        gate.observeContactCount(4, now: 0.25)
        gate.observeMotion(eligible: true, committed: false)
        let pendingRevision = gate.revision
        XCTAssertTrue(gate.canAuthorizeAction)
        gate.observeContactCount(0, now: 0.26)
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .active, now: 0.27))
        XCTAssertTrue(gate.commitAction(revision: pendingRevision, now: 0.28))
        XCTAssertTrue(gate.shouldSuppressScroll(phase: .active, now: 0.29))
        XCTAssertFalse(gate.commitAction(revision: pendingRevision &- 1, now: 0.30))
    }

    func testEngineResolutionActionGatingAndPreservedConfig() {
        XCTAssertEqual(
            WindowSnapResolvedEngine.resolve(
                mode: .automatic,
                rectangleInstalled: true,
                rectangleRunning: true,
                supportsMacOSTiling: true
            ),
            .rectangle
        )
        XCTAssertEqual(
            WindowSnapResolvedEngine.resolve(
                mode: .automatic,
                rectangleInstalled: true,
                rectangleRunning: false,
                supportsMacOSTiling: true
            ),
            .macOS
        )
        if case .unavailable = WindowSnapResolvedEngine.resolve(
            mode: .automatic,
            rectangleInstalled: false,
            rectangleRunning: false,
            supportsMacOSTiling: false
        ) {} else {
            XCTFail("Expected unavailable on macOS 14 without Rectangle")
        }

        XCTAssertEqual(WindowGestureAction.maximize.title, L10n.tr("Maximize (Fill)"))
        XCTAssertEqual(WindowGestureAction.restore.title, L10n.tr("Restore"))
        XCTAssertEqual(WindowGestureAction.leftHalf.rectangleURLName, "left-half")
        XCTAssertEqual(WindowGestureAction.firstTwoThirds.rectangleURLName, "first-two-thirds")

        var settings = WindowGestureSettings()
        settings.left = .firstThird
        XCTAssertTrue(settings.hasRectangleOnlyAction)
        XCTAssertFalse(WindowGestureAction.firstThird.isExecutable(with: .macOS))
        XCTAssertTrue(WindowGestureAction.firstThird.isExecutable(with: .rectangle))
        XCTAssertTrue(WindowGestureAction.minimize.isExecutable(with: .macOS))
        XCTAssertTrue(settings.hasExecutableAction(with: .macOS))

        var onlyRectangleSettings = WindowGestureSettings()
        onlyRectangleSettings.up = .firstThird
        onlyRectangleSettings.down = .none
        onlyRectangleSettings.left = .none
        onlyRectangleSettings.right = .none
        XCTAssertFalse(onlyRectangleSettings.hasExecutableAction(with: .macOS))
    }

    func testMacOSMenuCatalogAndDisplayCycling() {
        let loctable: [String: Any] = [
            "en": [
                "Window": "Window",
                "Move & Resize": "Move & Resize",
                "Fill": "Fill",
                "Move to %@": "Move to %@",
            ],
            "zh_CN": [
                "Window": "窗口",
                "Move & Resize": "移动与调整大小",
                "Fill": "填充",
                "Move to %@": "移到“%@”",
            ],
            "ja": [
                "Window": "ウインドウ",
                "Move & Resize": "移動とサイズ変更",
                "Fill": "画面全体に表示",
                "Move to %@": "%@に移動",
            ],
        ]
        let catalog = MacOSWindowMenuCatalog(loctable: loctable)
        XCTAssertTrue(catalog.windowMenuTitles.contains("窗口"))
        XCTAssertTrue(catalog.titles(forKey: "Fill").contains("画面全体に表示"))

        let titles = catalog.moveToDisplayTitles(targetName: "Studio Display", duplicateOrdinal: 2)
        XCTAssertTrue(titles.contains("Move to Studio Display"))
        XCTAssertTrue(titles.contains("移到“Studio Display (2)”"))
        XCTAssertTrue(titles.contains("Studio Displayに移動"))
        XCTAssertFalse(titles.contains("Move to iPad"))

        let left = (DisplayGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900)), "Built-in Display")
        let right = (DisplayGeometry(id: 2, frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440)), "Studio Display")
        XCTAssertNil(MacOSWindowMenuCatalog.targetDisplay(for: CGRect(x: 100, y: 100, width: 500, height: 400), displays: [left], step: 1))
        let next = MacOSWindowMenuCatalog.targetDisplay(for: CGRect(x: 100, y: 100, width: 500, height: 400), displays: [right, left], step: 1)
        XCTAssertEqual(next?.name, "Studio Display")
        let prev = MacOSWindowMenuCatalog.targetDisplay(for: CGRect(x: 1500, y: 100, width: 500, height: 400), displays: [right, left], step: -1)
        XCTAssertEqual(prev?.name, "Built-in Display")
    }

    func testAppFilterExclusions() {
        XCTAssertFalse(WindowGestureAppFilter.allowsGestures(
            bundleID: "com.apple.Terminal",
            userExcluded: ["com.apple.Terminal"],
            usingRectangle: false
        ))
        XCTAssertFalse(WindowGestureAppFilter.allowsGestures(
            bundleID: "com.adobe.illustrator",
            userExcluded: [],
            usingRectangle: false
        ))
        XCTAssertTrue(WindowGestureAppFilter.allowsGestures(
            bundleID: "com.example.App",
            userExcluded: [],
            usingRectangle: false,
            rectangleDisabled: ["com.example.App"]
        ))
        XCTAssertFalse(WindowGestureAppFilter.allowsGestures(
            bundleID: "com.example.App",
            userExcluded: [],
            usingRectangle: true,
            rectangleDisabled: ["com.example.App"]
        ))

        for overlapping: WindowGestureAction in [
            .maximize, .leftHalf, .rightHalf, .bottomHalf, .bottomLeft, .bottomRight, .nextDisplay, .previousDisplay,
        ] {
            XCTAssertTrue(overlapping.mayOverlapTaskbarWhenTiled)
        }
        for safe: WindowGestureAction in [.topHalf, .topLeft, .topRight, .center, .restore, .minimize, .none] {
            XCTAssertFalse(safe.mayOverlapTaskbarWhenTiled)
        }
    }
}
