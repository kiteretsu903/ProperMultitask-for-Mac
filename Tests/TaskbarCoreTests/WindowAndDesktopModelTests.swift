import CoreFoundation
import CoreGraphics
import Foundation
import XCTest
@testable import TaskbarCore

final class WindowAndDesktopModelTests: XCTestCase {
    private final class MockRectPrefs: RectangleGapPreferences {
        let mainScreenOnly = false
        var value = RectangleGapValue(), writes = 0
        func read() throws -> RectangleGapValue { value }
        func write(_ value: RectangleGapValue) throws { self.value = value; writes += 1 }
    }

    private final class MockRectJournal: RectangleGapJournal {
        var state: RectangleGapState?, saves = 0, failAt: Int?
        func load() throws -> RectangleGapState? { state }
        func save(_ state: RectangleGapState) throws {
            saves += 1
            if saves == failAt { throw CocoaError(.fileWriteUnknown) }
            self.state = state
        }
    }

    private func touch(_ id: Int, _ x: Double, _ y: Double = 0.5, vx: Double = 2, size: Double? = nil, majorAxis: Double? = nil) -> WindowTouchContact {
        WindowTouchContact(identifier: id, position: .init(x: x, y: y), velocity: .init(x: vx, y: 0), size: size, majorAxis: majorAxis)
    }

    private func touchFrame(_ count: Int, x: Double, time: Double) -> WindowTouchFrame {
        WindowTouchFrame(timestamp: time, touches: (0..<count).map { touch($0, x) })
    }

    func testInventorySchedulingBackoffAndBurstCoalescing() throws {
        var reg = NotificationRegistration(), now: TimeInterval = 10, fastDelays: [TimeInterval] = []
        for step in 1...20 {
            reg.completed(.transientFailure, now: now)
            XCTAssertEqual(reg.attempts, step)
            let next = try XCTUnwrap(reg.nextAttempt)
            XCTAssertFalse(reg.shouldAttempt(now: next - 0.001))
            XCTAssertTrue(reg.shouldAttempt(now: next))
            if reg.fastRetry { fastDelays.append(next - now); now = next }
            else { XCTAssertGreaterThanOrEqual(next - now, 10); break }
        }
        XCTAssertFalse(reg.fastRetry)
        reg.resetBackoff(now: now + 0.5)
        reg.completed(.transientFailure, now: now + 0.5)
        XCTAssertEqual(try XCTUnwrap(reg.nextAttempt) - (now + 0.5), try XCTUnwrap(fastDelays.first), accuracy: 0.0001)
        reg.completed(.registered, now: now + 1); reg.resetBackoff(now: now + 2)
        XCTAssertNil(reg.nextAttempt)

        var schedule = RefreshSchedule()
        let event = InventoryEvent(.created, pid: 42)
        schedule.enqueue(event, now: 10.0, immediate: false)
        schedule.enqueue(event, now: 10.012, immediate: false)
        schedule.enqueue(event, now: 10.045, immediate: false)
        XCTAssertEqual(schedule.deadline ?? -1, 10.050, accuracy: 0.0001)
        schedule.enqueue(event, now: 10.046, immediate: true)
        schedule.enqueue(event, now: 10.049, immediate: false)
        XCTAssertEqual(schedule.deadline ?? -1, 10.046, accuracy: 0.0001)
        XCTAssertEqual(schedule.begin()?.eventCount, 5)
        schedule.enqueue(.init(.metadata, pid: 42), now: 20.0)
        schedule.enqueue(.init(.termination, pid: 42), now: 20.01)
        XCTAssertEqual(schedule.deadline ?? -1, 20.01, accuracy: 0.0001)
    }

    func testWindowGestureRecognizerScrollGateResolutionAndFilters() {
        var swipe = WindowSwipeRecognizer()
        XCTAssertNil(swipe.process(touchFrame(3, x: 0.2, time: 1.0)))
        XCTAssertEqual(swipe.process(touchFrame(3, x: 0.5, time: 1.1))?.direction, .right)
        XCTAssertNil(swipe.process(touchFrame(4, x: 0.9, time: 1.2)))
        _ = swipe.process(touchFrame(0, x: 0, time: 1.35))
        _ = swipe.process(touchFrame(4, x: 0.2, time: 1.36))
        XCTAssertNil(swipe.process(touchFrame(4, x: 0.5, time: 1.39)))
        _ = swipe.process(touchFrame(0, x: 0, time: 1.8))
        _ = swipe.process(touchFrame(4, x: 0.2, time: 1.9))
        XCTAssertEqual(swipe.process(touchFrame(4, x: 0.6, time: 2.0))?.fingers, 4)

        var resting = WindowSwipeRecognizer()
        let anchor = touch(9, 0.95, 0.05, vx: 0)
        _ = resting.process(.init(timestamp: 1.0, touches: [touch(1, 0.1), touch(2, 0.2), anchor]))
        XCTAssertNil(resting.process(.init(timestamp: 1.1, touches: [touch(1, 0.5), touch(2, 0.6), anchor])))
        XCTAssertTrue(resting.rejected)

        var palm = WindowSwipeRecognizer()
        _ = palm.process(.init(timestamp: 1.0, touches: [touch(1, 0.1, size: 1, majorAxis: 1), touch(2, 0.2, size: 1, majorAxis: 1), touch(3, 0.3, size: 4, majorAxis: 4)]))
        XCTAssertTrue(palm.rejected)

        var bad = WindowSwipeRecognizer()
        XCTAssertNil(bad.process(.init(timestamp: 1.0, touches: [touch(1, .nan), touch(2, 0.2), touch(3, 0.3)])))
        XCTAssertTrue(bad.rejected)

        var cancelled = WindowSwipeRecognizer()
        _ = cancelled.process(touchFrame(3, x: 0.2, time: 1.0))
        _ = cancelled.process(touchFrame(3, x: 0.25, time: 1.03))
        cancelled.cancelUntilLift()
        XCTAssertNil(cancelled.process(touchFrame(3, x: 0.55, time: 1.06)))
        _ = cancelled.process(touchFrame(0, x: 0, time: 1.1))
        XCTAssertFalse(cancelled.rejected)

        // Scroll gate blocks after 2-finger leak, drains momentum after clean swipe, and checks commit revision.
        var gate = WindowScrollGate()
        gate.setAllowedFingerCounts([4]); gate.setEnabled(true)
        gate.observeContactCount(2, now: 0.0)
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .active, now: 0.01))
        gate.observeContactCount(4, now: 0.02); gate.observeMotion(eligible: true, committed: true)
        XCTAssertFalse(gate.canAuthorizeAction)
        gate.observeContactCount(0, now: 0.04); gate.observeContactCount(4, now: 0.05)
        gate.observeMotion(eligible: true, committed: false)
        let rev = gate.revision
        XCTAssertTrue(gate.canAuthorizeAction)
        gate.observeContactCount(0, now: 0.06)
        XCTAssertTrue(gate.commitAction(revision: rev, now: 0.07))
        XCTAssertFalse(gate.commitAction(revision: rev &- 1, now: 0.08))
        XCTAssertTrue(gate.shouldSuppressScroll(phase: .momentumEnded, now: 0.09))
        XCTAssertFalse(gate.shouldSuppressScroll(phase: .none, now: 0.10))

        XCTAssertEqual(WindowSnapResolvedEngine.resolve(mode: .automatic, rectangleInstalled: true, rectangleRunning: true, supportsMacOSTiling: true), .rectangle)
        XCTAssertEqual(WindowSnapResolvedEngine.resolve(mode: .automatic, rectangleInstalled: true, rectangleRunning: false, supportsMacOSTiling: true), .macOS)
        var rectOnly = WindowGestureSettings()
        rectOnly.up = .firstThird; rectOnly.down = .none; rectOnly.left = .none; rectOnly.right = .none
        XCTAssertTrue(rectOnly.hasRectangleOnlyAction && !rectOnly.hasExecutableAction(with: .macOS) && rectOnly.hasExecutableAction(with: .rectangle))

        let catalog = MacOSWindowMenuCatalog(loctable: ["en": ["Window": "Window", "Move to %@": "Move to %@"], "zh_CN": ["Window": "窗口", "Move to %@": "移到“%@”"]])
        XCTAssertTrue(catalog.moveToDisplayTitles(targetName: "Studio Display", duplicateOrdinal: 2).contains("移到“Studio Display (2)”"))
        let left = (DisplayGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900)), "Built-in")
        let right = (DisplayGeometry(id: 2, frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440)), "Studio")
        XCTAssertEqual(MacOSWindowMenuCatalog.targetDisplay(for: CGRect(x: 100, y: 100, width: 500, height: 400), displays: [right, left], step: 1)?.name, "Studio")

        XCTAssertFalse(WindowGestureAppFilter.allowsGestures(bundleID: "com.example.Excluded", userExcluded: ["com.example.Excluded"], usingRectangle: false))
        XCTAssertTrue(WindowGestureAppFilter.allowsGestures(bundleID: "com.example.App", userExcluded: [], usingRectangle: false, rectangleDisabled: ["com.example.App"]))
        XCTAssertFalse(WindowGestureAppFilter.allowsGestures(bundleID: "com.example.App", userExcluded: [], usingRectangle: true, rectangleDisabled: ["com.example.App"]))
        XCTAssertFalse(WindowGestureAppFilter.allowsGestures(bundleID: "com.example.Prefix.Sub", userExcluded: [], usingRectangle: true, rectangleFullIgnorePrefixes: ["com.example.Prefix"]))
        XCTAssertEqual(WindowGestureAction.leftHalf.rectangleURLName, "left-half")
        XCTAssertTrue(WindowGestureAction.leftHalf.mayOverlapTaskbarWhenTiled && !WindowGestureAction.topHalf.mayOverlapTaskbarWhenTiled)
    }

    func testShelfGestureBounceSpringIntentAndBrowseEdge() {
        var input = ShelfGestureInput(timestamp: 0)
        let first = input.update(dx: -10, dy: 0, width: 1000, timestamp: 0)
        input.continuePaging(from: ShelfPageMotion(position: 1, velocity: 5, target: 2), delta: first, timestamp: 0)
        var reversed = input
        XCTAssertEqual(reversed.update(dx: 10, dy: 0, width: 1000, timestamp: 0.008), -first)
        XCTAssertEqual(reversed.update(dx: -10, dy: 0, width: 1000, timestamp: 0.016), first)
        let next = input.update(dx: -10, dy: 0, width: 1000, timestamp: 0.008)
        XCTAssertTrue(next > first && next < 2 * first)

        var burst = ShelfGestureInput(timestamp: 0)
        _ = burst.update(dx: -200, dy: 0, width: 1000, timestamp: 0.01)
        _ = burst.update(dx: -100, dy: 0, width: 1000, timestamp: 0.01)
        XCTAssertEqual(burst.rawPosition, 0.3, accuracy: 1e-9)
        XCTAssertEqual(burst.releaseVelocity(timestamp: 0.02), ShelfGestureInput.maximumPagesPerSecond)
        _ = burst.update(dx: 30, dy: 0, width: 1000, timestamp: 0.04)
        XCTAssertLessThan(burst.releaseVelocity(timestamp: 0.04), 0)
        XCTAssertEqual(burst.releaseVelocity(timestamp: 0.13), 0)

        // Outer pull saturates, reverses, hands off excess, and spring settles monotonically to 0.
        var bounce = ShelfOuterEdgeBounce(direction: 1)
        bounce.update(displacement: 10)
        let peak = bounce.offset
        XCTAssertLessThan(peak, ShelfOuterEdgeBounce.maxOffset)
        var resumed = ShelfOuterEdgeBounce(direction: 1, initialOffset: peak)
        let timeline = ShelfPageTimeline(motion: resumed.releaseMotion(rawVelocity: -4), maximumOffset: ShelfOuterEdgeBounce.maxOffset)
        let positions = timeline.states.map(\.position)
        XCTAssertTrue(zip(positions, positions.dropFirst()).allSatisfy { $0 >= $1 } && positions.last == 0)
        XCTAssertEqual(resumed.update(displacement: -(peak + 0.1)), -0.1, accuracy: 1e-9)
        XCTAssertEqual(bounce.update(displacement: -(ShelfOuterEdgeBounce.maxRawPull + 0.1)), -0.1, accuracy: 1e-9)
        XCTAssertEqual(bounce.offset, 0)

        // Intent clamps drags to one page and invalidates tokens on navigate, cancel, or duplicate end.
        var intent = ShelfIntent(); intent.page = 3; intent.target = 3; intent.offset = 3
        let token = intent.beginGesture(visual: 3)
        intent.updateGesture(token, offset: 103, pages: 8)
        XCTAssertEqual(intent.offset, 4)
        intent.endGesture(token, velocity: 100, cancelled: false, pages: 8)
        XCTAssertEqual(intent.target, 4)
        let epoch = intent.navigationEpoch
        intent.endGesture(token, velocity: -5, cancelled: false, pages: 8)
        XCTAssertEqual(intent.navigationEpoch, epoch)

        let navToken = intent.beginGesture(visual: 4)
        intent.navigate(to: 1, pages: 8, visual: 1)
        intent.updateGesture(navToken, offset: 6, pages: 8)
        XCTAssertEqual(intent.offset, 1)

        // Browse edge entry, 1:1 pullback, unit pose separation, reduced motion, and takeover finish thresholds.
        XCTAssertEqual(ShelfBrowseMode.edgeEntryPage(entering: .custom, from: .categories, pages: 5), 4)
        var edge = ShelfBrowseEdgeTransition(source: .custom, target: .categories)
        edge.update(displacement: 1.5); edge.update(displacement: -0.05)
        XCTAssertEqual(edge.unsignedTravel, ShelfBrowseMotion.span - 0.05, accuracy: 0.0001)
        XCTAssertEqual(edge.finish(velocity: 0), .categories)
        edge.update(displacement: -0.5)
        XCTAssertNil(edge.finish(velocity: -1))
        let outPose = ShelfBrowseMotion.pose(progress: 0.5, incoming: false, reduced: false)
        let inPose = ShelfBrowseMotion.pose(progress: 0.5, incoming: true, reduced: false)
        XCTAssertEqual(outPose.x - inPose.x, 1, accuracy: 1e-9)
        for incoming in [false, true] {
            for progress in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let normal = ShelfBrowseMotion.pose(progress: progress, incoming: incoming, reduced: false)
                let flat = ShelfBrowseMotion.pose(progress: progress, incoming: incoming, reduced: true)
                XCTAssertEqual(flat.x, normal.x)
                XCTAssertEqual(flat.opacity, normal.opacity)
                XCTAssertEqual(flat.scale, 1)
                XCTAssertEqual(flat.tilt, 0)
            }
        }
        XCTAssertEqual(ShelfBrowseEdgeOrigin(mode: .custom, targetPage: 4, pages: 5).neighbor(for: 0.05), .categories)
    }

    @MainActor func testRectangleGapBackupAdoptionWorkerAndLayoutHelper() async throws {
        let failPrefs = MockRectPrefs(), failJournal = MockRectJournal(); failJournal.failAt = 1
        let failCoord = try RectangleGapCoordinator(preferences: failPrefs, journal: failJournal)
        XCTAssertThrowsError(try failCoord.enable(requiredGap: 46, processToken: "p"))
        XCTAssertEqual(failPrefs.writes, 0)

        let p = MockRectPrefs(), j = MockRectJournal(); p.value = try RectangleGapValue(number: 25)
        let c = try RectangleGapCoordinator(preferences: p, journal: j)
        try c.enable(requiredGap: 34, processToken: "p1")
        XCTAssertEqual(p.value.number, 34)
        // Taskbar off or auto-hide actively sets Rectangle bottom gap to 0 while retaining the 25 pt backup.
        try c.reconcile(requiredGap: 0, processToken: "p1")
        XCTAssertEqual(p.value.number, 0)
        XCTAssertEqual(c.state?.original.number, 25)
        XCTAssertEqual(c.state?.restartToken, "p1")
        // External edit while at 0 pt triggers conflict and is preserved on disable or adopted on reapply.
        p.value = try RectangleGapValue(number: 16)
        XCTAssertThrowsError(try c.reconcile(requiredGap: 0, processToken: "p1"))
        try c.reapply(requiredGap: 34, processToken: "p1")
        XCTAssertEqual(c.state?.original.number, 16)
        XCTAssertEqual(c.state?.restartBaseline?.number, 25)
        XCTAssertThrowsError(try c.reapply(requiredGap: .nan, processToken: "p1"))
        try c.reconcile(requiredGap: 0, processToken: "p1")
        XCTAssertEqual(p.value.number, 0)
        XCTAssertFalse(try c.disable(processToken: "p1"))
        XCTAssertEqual(p.value.number, 16); XCTAssertEqual(c.state?.restartToken, "p1")

        // Enabling while Taskbar is off/auto-hide writes 0 over nonzero baseline; disabling restores 25 and clears restart when unchanged from process baseline.
        let p0 = MockRectPrefs(), j0 = MockRectJournal(); p0.value = try RectangleGapValue(number: 25)
        let c0 = try RectangleGapCoordinator(preferences: p0, journal: j0)
        try c0.enable(requiredGap: 0, processToken: "p2")
        XCTAssertEqual(p0.value.number, 0)
        XCTAssertEqual(c0.state?.original.number, 25)
        XCTAssertEqual(c0.state?.restartToken, "p2")
        XCTAssertFalse(try c0.disable(processToken: "p2"))
        XCTAssertEqual(p0.value.number, 25)
        XCTAssertNil(c0.state?.restartToken)

        let wp = MockRectPrefs(), wj = MockRectJournal()
        wp.value = try RectangleGapValue(number: 25)
        let worker = RectangleGapWorker(preferences: wp, journal: wj)
        let ctx1 = RectangleGapContext(barHeight: 34, bottomInsets: [0], mainScreenBottomInsets: [0], processToken: "p1")
        let enabled = await withCheckedContinuation { cont in worker.setEnabled(true, context: ctx1) { cont.resume(returning: $0) } }
        let deferred = RectangleGapDeferredRestart(restartToken: "p1", targetGap: try XCTUnwrap(enabled.state?.lastApplied))
        XCTAssertEqual(enabled.restartSettlement(isRunning: true, autoRestart: false, deferred: deferred), .none)

        let ctxZero = RectangleGapContext(barHeight: 0, bottomInsets: [0], mainScreenBottomInsets: [0], processToken: "p1")
        let hidden = await worker.flush(ctxZero)
        XCTAssertEqual(wp.value.number, 0)
        XCTAssertEqual(hidden.state?.original.number, 25)
        XCTAssertEqual(hidden.restartSettlement(isRunning: true, autoRestart: false, deferred: deferred), .prompt)

        let ctx2 = RectangleGapContext(barHeight: 46, bottomInsets: [0], mainScreenBottomInsets: [0], processToken: "p1")
        let resized = await worker.flush(ctx2)
        XCTAssertEqual(resized.restartSettlement(isRunning: true, autoRestart: false, deferred: deferred), .prompt)
        wp.value = try RectangleGapValue(number: 18)
        let external = await worker.flush(ctx2)
        XCTAssertTrue(external.externalChange)
        XCTAssertEqual(external.restartSettlement(isRunning: true, autoRestart: true, deferred: nil), .none)
        let reapplied = await withCheckedContinuation { cont in worker.reapply(ctx2) { cont.resume(returning: $0) } }
        XCTAssertEqual(reapplied.state?.original.number, 18)
        XCTAssertEqual(reapplied.restartSettlement(isRunning: true, autoRestart: true, deferred: nil), .restartAutomatically)
        let badSnap = await withCheckedContinuation { cont in worker.reapply(.init(barHeight: .nan, bottomInsets: [0], mainScreenBottomInsets: [0], processToken: "p1")) { cont.resume(returning: $0) } }
        XCTAssertFalse(badSnap.error.isEmpty)
        let disabled = await withCheckedContinuation { cont in worker.setEnabled(false, context: ctxZero) { cont.resume(returning: $0) } }
        XCTAssertFalse(disabled.preservedEdit)
        XCTAssertEqual(wp.value.number, 18)

        let domain = "app.propermultitask.tests.lh.\(UUID().uuidString)"
        let prefs = RectanglePreferences(domain: domain)
        defer {
            CFPreferencesSetValue(RectanglePreferences.layoutHelperKey as CFString, nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSetValue(RectanglePreferences.layoutHelperUrlKey as CFString, nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            _ = CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        try prefs.writeLayoutHelperUrl(true, enableMaster: true)
        XCTAssertEqual(try prefs.readLayoutHelperStatus(), .init(masterEnabled: true, urlEnabled: true))
        try prefs.writeLayoutHelperUrl(false, enableMaster: false); XCTAssertFalse(try prefs.readLayoutHelperStatus().urlEnabled)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rect-lh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lhJournal = RectangleLayoutHelperJournal(url: dir.appendingPathComponent("lh.json"))
        let lhState = RectangleLayoutHelperRestartState(token: "1:2", baseline: .init())
        try lhJournal.save(lhState); XCTAssertEqual(try lhJournal.load(), lhState)
        try Data("bad".utf8).write(to: dir.appendingPathComponent("lh.json"))
        XCTAssertThrowsError(try lhJournal.load())
    }

    func testWorkAreaActionsSettleTileSwitchAndBounceAttempts() {
        let id = WindowIdentity(pid: 10, launched: 1, windowID: 2)
        let visible = CGRect(x: -1440, y: 929, width: 1440, height: 900)
        let small = CGRect(x: -1340, y: 1100, width: 700, height: 450)
        let left = CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height)
        let right = CGRect(x: visible.minX + visible.width / 2, y: visible.minY, width: visible.width / 2, height: visible.height)

        var actions = WorkAreaActions()
        actions.observe(id, frame: small, visible: visible, now: 0)
        actions.pointerChanged(down: true, dragged: false)
        XCTAssertFalse(actions.pointerChanged(down: false, dragged: false))
        actions.pointerChanged(down: true, dragged: false); actions.observe(id, frame: visible, visible: visible, now: 1)
        XCTAssertFalse(actions.shouldCorrect(id, frame: visible, now: 1.1))
        XCTAssertTrue(actions.pointerChanged(down: false, dragged: false))
        actions.observe(id, frame: visible, visible: visible, now: 1.2)
        XCTAssertFalse(actions.shouldCorrect(id, frame: visible, now: 1.4))
        actions.pointerChanged(down: true, dragged: false)
        actions.observe(id, frame: visible, visible: visible, now: 1.5)
        XCTAssertFalse(actions.shouldCorrect(id, frame: visible, now: 1.6))
        XCTAssertTrue(actions.pointerChanged(down: false, dragged: false))
        XCTAssertTrue(actions.shouldCorrect(id, frame: visible, now: 1.6))

        actions.observe(id, frame: left, visible: visible, now: 2.0)
        actions.observe(id, frame: right, visible: visible, now: 2.1)
        XCTAssertTrue(actions.shouldCorrect(id, frame: right, now: 2.5))
        let floatBottom = CGRect(x: small.minX, y: visible.maxY - small.height, width: small.width, height: small.height)
        actions.observe(id, frame: small, visible: visible, now: 3.0)
        actions.observe(id, frame: floatBottom, visible: visible, now: 3.1)
        XCTAssertFalse(actions.shouldCorrect(id, frame: floatBottom, now: 3.6))

        var drag = WorkAreaActions()
        drag.observe(id, frame: small, visible: visible, now: 0)
        drag.observe(id, frame: left, visible: visible, now: 0.1)
        drag.pointerChanged(down: true, dragged: false)
        XCTAssertTrue(drag.pointerChanged(down: false, dragged: true))
        XCTAssertFalse(drag.shouldCorrect(id, frame: left, now: 0.8))
        drag.observe(id, frame: right, visible: visible, now: 1)
        XCTAssertFalse(drag.shouldCorrect(id, frame: right, now: 1.4))

        let leftTrim = CGRect(x: left.minX, y: left.minY, width: left.width, height: left.height - 46)
        let rightTrim = CGRect(x: right.minX, y: right.minY, width: right.width, height: right.height - 46)
        var attempts = WorkAreaAttempts()
        XCTAssertTrue(attempts.begin(id, expected: left, target: leftTrim, now: 0))
        XCTAssertTrue(attempts.begin(id, expected: right, target: rightTrim, now: 0.5))
        attempts.observeFrame(id, frame: small, visible: visible)
        XCTAssertTrue(attempts.begin(id, expected: left, target: leftTrim, now: 1.0))
        XCTAssertFalse(attempts.paused.contains(id))

        var bouncing = WorkAreaAttempts()
        let mid = CGRect(x: left.minX, y: left.minY, width: left.width, height: left.height - 20)
        XCTAssertTrue(bouncing.begin(id, expected: left, target: leftTrim, now: 0))
        bouncing.observeFrame(id, frame: mid, visible: visible)
        XCTAssertTrue(bouncing.begin(id, expected: left, target: leftTrim, now: 0.4))
        bouncing.observeFrame(id, frame: left, visible: visible)
        XCTAssertFalse(bouncing.begin(id, expected: left, target: leftTrim, now: 0.8))
        XCTAssertTrue(bouncing.paused.contains(id))
    }
}
