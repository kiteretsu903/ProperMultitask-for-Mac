import AppKit
import XCTest
@testable import ProperMultitask
@testable import TaskbarCore

@MainActor final class PreviewRuntimeTests: XCTestCase {
    @MainActor private final class Captures {
        var started: [WindowIdentity] = []
        var pending: [WindowIdentity: CheckedContinuation<NSImage?, Never>] = [:]
        func capture(_ id: WindowIdentity, _ quality: PreviewCaptureQuality = .standard) async -> NSImage? {
            started.append(id)
            return await withCheckedContinuation { pending[id] = $0 }
        }
        func finish(_ id: WindowIdentity, _ image: NSImage?) { pending.removeValue(forKey: id)?.resume(returning: image) }
        func finishAll() { let values = pending.values; pending.removeAll(); values.forEach { $0.resume(returning: nil) } }
    }

    private func makeWindow(_ id: UInt32, pid: Int32 = 42, app: String = "Fixture") -> TrackedWindow {
        TrackedWindow(identity: .init(pid: pid, launched: 1, windowID: id), appName: app, bundleID: "test.preview.\(pid)",
                      title: "Window \(id)", frame: NSRect(x: 100, y: 100, width: 480, height: 320), spaces: [1],
                      minimized: false, appHidden: false, focused: false)
    }

    private func solidImage() throws -> NSImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        return NSImage(cgImage: try XCTUnwrap(ctx.makeImage()), size: CGSize(width: 800, height: 600))
    }

    private func settle() async { for _ in 0..<40 { await Task.yield() } }
    private func waitSettled(_ preview: PreviewController) async throws {
        for _ in 0..<80 where preview.isPreparing || preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
    }

    func testDeniedScreenRecordingStillAllowsWindowSelection() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let suite = "app.propermultitask.preview-denied." + UUID().uuidString
        let settings = Settings(suite: suite)
        let preview = PreviewController(settings: settings)
        defer { preview.hide(animated: false); settings.defaults.removePersistentDomain(forName: suite) }

        var selected: WindowIdentity?
        let snapshots = SnapshotService(captureImage: { _, _ in XCTFail("Unexpected capture without permission"); return nil },
                                        permission: { false }, stageManagerEnabled: { false })
        let items = [makeWindow(1), makeWindow(2), makeWindow(3)]
        preview.show(windows: items, anchor: NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 100, height: 30),
                     screen: screen, snapshots: snapshots, style: TaskbarStyle(layout: .floating), previewHeight: 180,
                     canCreateWindow: { _ in false }, choose: { selected = $0.identity }, perform: { _, _ in })
        try await waitSettled(preview)
        let first = try XCTUnwrap(preview.cards.first)
        XCTAssertNotNil(first.list)
        preview.cards.last?.activate()
        XCTAssertEqual(selected, items[2].identity)
    }

    func testCloseQuitAndMinimizeReconcileWithScans() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX - 50, y: screen.frame.minY + 40, width: 100, height: 30)
        let w1 = makeWindow(101), w2 = makeWindow(102), w3 = makeWindow(103)
        let otherApp = makeWindow(104, pid: 99, app: "OtherApp")
        let image = NSImage(size: w1.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        for item in [w1, w2, w3, otherApp] { _ = await snapshots.capture(item.identity) }

        let preview = PreviewController()
        defer { preview.hide(animated: false) }
        var performed: [(WindowIdentity, PreviewAction)] = []

        func present(_ windows: [TrackedWindow]) async throws {
            preview.show(windows: windows, anchor: anchor, screen: screen, snapshots: snapshots,
                         style: TaskbarStyle(layout: .floating), previewHeight: 180,
                         isStillValid: { true }, canCreateWindow: { _ in true },
                         choose: { _ in }, perform: { performed.append(($0.identity, $1)) })
            try await waitSettled(preview)
        }

        try await present([w1, w2, w3])
        let panel = try XCTUnwrap(preview.panel)
        let card1 = try XCTUnwrap(preview.cards.first { $0.identity == w1.identity })
        let card2 = try XCTUnwrap(preview.cards.first { $0.identity == w2.identity })

        // Close keeps multi-window open, preserves card on save dialog, and reflows on confirmed close.
        card2.performAction(.closeWindow)
        XCTAssertEqual(performed.last?.0, w2.identity)
        XCTAssertEqual(performed.last?.1, .closeWindow)
        XCTAssertTrue(preview.panel === panel); XCTAssertTrue(preview.isWithinPostActionGrace)
        preview.syncWindows([w1, w2, w3]); XCTAssertEqual(preview.cards.count, 3)

        preview.syncWindows([w1, w3]); try await waitSettled(preview)
        XCTAssertTrue(preview.panel === panel)
        XCTAssertEqual(preview.cards.map(\.identity), [w1.identity, w3.identity])

        // Minimize applies optimistic label, resists stale scan, reverts on failure, and confirms on sync.
        card1.performAction(.minimizeWindow)
        XCTAssertNotNil(preview.panel); XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))
        preview.syncWindows([w1, w3]); XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))
        preview.revertOptimisticMinimize(for: w1.identity); XCTAssertNil(card1.stateLabel)
        card1.performAction(.minimizeWindow)
        var w1Min = w1; w1Min.minimized = true
        preview.syncWindows([w1Min, w3]); XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))

        // Multi-app overflow Quit keeps remaining app open until all cards close.
        try await present([w1, otherApp])
        preview.cards.first?.performAction(.quitApp); XCTAssertNotNil(preview.panel)
        preview.syncWindows([otherApp]); try await waitSettled(preview)
        XCTAssertEqual(preview.cards.map(\.identity), [otherApp.identity])
        preview.syncWindows([]); XCTAssertNil(preview.panel)
    }

    private enum CaptureWaitError: Error { case timedOut(String) }

    private func waitForCapture(_ event: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CaptureWaitError.timedOut(event) }
            try await Task.sleep(for:.milliseconds(5))
        }
    }

    func testPressureAndWakeOnlyRestoreMissingEligibleFrames() async throws {
        let image = try solidImage()
        var calls: [WindowIdentity] = []
        let service = SnapshotService(captureImage:{ id,_ in calls.append(id); return image },permission:{ true })
        var windows = (1...4).map { makeWindow(UInt32($0)) }
        windows[2].minimized = true
        windows[3].appHidden = true
        let first = windows[0].identity, second = windows[1].identity
        service.updateWindowStates(windows)
        service.configureFirstFrames(enabled:true,windows:windows)
        try await waitForCapture("both eligible thumbnails") {
            service.cachedThumbnail(first) != nil && service.cachedThumbnail(second) != nil
        }
        XCTAssertEqual(Set(calls),[first,second])
        _ = await service.capture(first,fullSize:true)
        XCTAssertNotNil(service.cached(first,fullSize:true))
        service.handleMemoryPressure(.warning)
        XCTAssertNil(service.cached(first,fullSize:true))
        XCTAssertTrue(service.cachedThumbnail(first) === image)
        service.handleMemoryPressure(.normal)
        await settle()
        XCTAssertEqual(calls.count,3)
        service.handleMemoryPressure(.critical)
        service.recoverFirstFrames()
        await settle()
        XCTAssertEqual(calls.count,3)
        XCTAssertNil(service.cachedThumbnail(first))
        service.retain(Set(windows.dropFirst().map(\.identity)))
        service.handleMemoryPressure(.normal)
        try await waitForCapture("recovery after critical pressure") { service.cachedThumbnail(second) != nil }
        XCTAssertEqual(calls.count,4)
        XCTAssertEqual(calls.last,second)
        service.clearCachedImages()
        service.recoverFirstFrames()
        service.recoverFirstFrames()
        try await waitForCapture("wake recovery") { service.cachedThumbnail(second) != nil }
        XCTAssertEqual(calls.count,5)
        XCTAssertTrue(service.cachedThumbnail(second) === image)
        service.configureFirstFrames(enabled:false,windows:[])
        service.recoverFirstFrames()
        await settle()
        XCTAssertEqual(calls.count,5)
    }

    func testDismissingDelayedSwitcherRemovesOnlyItsQueuedCapture() async throws {
        let source = Captures()
        let service = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { service.configureFirstFrames(enabled:false,windows:[]); source.finishAll() }
        service.configureFirstFrames(enabled:true,windows:[])
        let ids = (1...4).map { makeWindow(UInt32($0)).identity }
        let first = Task { await service.capture(ids[0]) }
        let second = Task { await service.capture(ids[1]) }
        try await waitForCapture("both foreground slots") { source.pending.count == 2 }
        XCTAssertEqual(service.activeCaptureCount,2)
        service.prioritizeSwitcherFrames([ids[2]])
        try await waitForCapture("queued switcher preview") { service.waitingCaptureCount == 1 }
        let hover = Task { await service.capture(ids[3]) }
        try await waitForCapture("queued hover") { service.waitingCaptureCount == 2 }
        service.endSwitcherPreparation()
        XCTAssertEqual(service.waitingCaptureCount,1)
        source.finish(ids[0],nil)
        _ = await first.value
        try await waitForCapture("hover after dismissal") { source.started.count >= 3 }
        XCTAssertEqual(source.started.last,ids[3])
        source.finishAll()
        _ = await second.value
        _ = await hover.value
        XCTAssertFalse(source.started.contains(ids[2]))
    }

    func testRetiredPreparationLeavesRoomForForegroundCapture() async throws {
        let source = Captures()
        let service = SnapshotService(captureImage:source.capture,permission:{ true })
        let windows = [makeWindow(1),makeWindow(2)]
        defer {
            service.configureFirstFrames(enabled:false,windows:[])
            source.finishAll()
        }
        service.updateWindowStates(windows)
        service.configureFirstFrames(enabled:true,windows:windows)
        try await waitForCapture("initial preparation") { !source.started.isEmpty }
        let first = try XCTUnwrap(source.started.first)
        let remaining = windows.map(\.identity).filter { $0 != first }
        let target = makeWindow(3).identity
        service.retain(Set(remaining + [target]))
        try await waitForCapture("remaining preparation") { service.waitingCaptureCount > 0 }
        XCTAssertEqual(source.started,[first])
        XCTAssertEqual(service.waitingCaptureCount,1)
        let hover = Task { await service.capture(target) }
        try await waitForCapture("capture of foreground target") { source.started.count >= 2 }
        XCTAssertEqual(source.started,[first,target])
        source.finish(target,try solidImage())
        let result = await hover.value
        XCTAssertNotNil(result)
        let queued = try XCTUnwrap(remaining.first)
        let visible = Task { await service.captureMissingThumbnail(queued) }
        try await waitForCapture("capture of promoted preview") { source.started.count >= 3 }
        XCTAssertEqual(source.started,[first,target,queued])
        source.finish(first,nil)
        try await waitForCapture("retired slot released") { service.activeCaptureCount == 1 }
        source.finish(queued,try solidImage())
        _ = await visible.value
        XCTAssertEqual(source.started.count,3)
    }

    func testFocusLossDuringForegroundCaptureRefreshesFirstFrame() async throws {
        var window = makeWindow(1)
        window.focused = true
        let source = Captures()
        let service = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { service.configureFirstFrames(enabled:false,windows:[]); source.finishAll() }
        let id = window.identity
        service.updateWindowStates([window])
        let hover = Task { await service.capture(id) }
        try await waitForCapture("foreground preview") { source.pending[id] != nil }
        service.configureFirstFrames(enabled:true,windows:[window])
        window.focused = false
        service.updateWindowStates([window])
        let initial = try solidImage()
        Task { source.finish(id,initial) }
        let joined = await service.capture(id)
        XCTAssertTrue(joined === initial)
        _ = await hover.value
        try await waitForCapture("refresh after focus loss") { source.started.count >= 2 }
        XCTAssertEqual(source.started,[id,id])
        let updated = try solidImage()
        source.finish(id,updated)
        try await waitForCapture("refresh completed") { service.activeCaptureCount == 0 }
        service.releaseUnusedImages()
        XCTAssertTrue(service.cachedThumbnail(id) === updated)
    }

    func testFailedPrewarmOnlyMarksVisibleMissesAndRecovers() async throws {
        let source = Captures()
        let service = SnapshotService(captureImage:source.capture,permission:{ true })
        let windows = [makeWindow(1),makeWindow(2)]
        defer { service.configureFirstFrames(enabled:false,windows:[]); source.finishAll() }
        service.updateWindowStates(windows)
        service.configureFirstFrames(enabled:true,windows:windows)
        try await waitForCapture("first prewarm") { !source.started.isEmpty }
        let first = try XCTUnwrap(source.started.first)
        source.finish(first,nil)
        try await waitForCapture("second prewarm after background failure") { source.started.count >= 2 }
        XCTAssertTrue(service.canPreview(first))
        let visible = try XCTUnwrap(source.started.last)
        XCTAssertNotEqual(first,visible)
        // Join the in-flight prewarm on the main actor before handing it the failure.
        Task { source.finish(visible,nil) }
        let result = await service.captureMissingThumbnail(visible)
        XCTAssertNil(result.image)
        XCTAssertFalse(service.canPreview(visible))
        let retry = Task { await service.captureMissingThumbnail(visible) }
        try await waitForCapture("retry of visible preview") { source.pending[visible] != nil }
        source.finish(visible,try solidImage())
        _ = await retry.value
        XCTAssertTrue(service.canPreview(visible))
    }

    func testStageManagerGuardAndProtectedCache() async throws {
        let tracked = TrackedWindow(identity: .init(pid: 42, launched: 1, windowID: 10), appName: "Fixture", bundleID: "fixture",
                                    title: "Window", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                                    spaces: [1], minimized: false, appHidden: false, focused: false)
        let good = try solidImage()

        for scenario in ["disabled", "compressed", "missing", "verified"] {
            var enabled = scenario != "disabled"
            let service = SnapshotService(captureImage: { _, _ in good }, permission: { true }, serverSize: { _ in
                if scenario == "missing" { return nil }
                return scenario == "compressed" ? CGSize(width: 240, height: 180) : CGSize(width: 800, height: 600)
            }, stageManagerEnabled: { enabled })
            service.stageManagerProtection = true
            service.updateWindowStates([tracked])
            let result = await service.capture(tracked.identity, fresh: true)

            if scenario == "disabled" {
                XCTAssertTrue(result === good)
                enabled = true; service.beginPreviewSession(); XCTAssertEqual(service.cacheEntryCount, 0)
            } else if scenario == "verified" {
                XCTAssertTrue(result === good); XCTAssertEqual(service.protectedPreviewCount, 1)
            } else {
                XCTAssertNil(result, scenario); XCTAssertEqual(service.protectedPreviewCount, 0, scenario)
                XCTAssertEqual(service.placeholder(tracked.identity), L10n.tr("Bring this window to the front once"))
            }
        }

        var candidate: NSImage? = good
        let service = SnapshotService(captureImage: { _, _ in candidate }, permission: { true },
                                      serverSize: { _ in CGSize(width: 800, height: 600) }, stageManagerEnabled: { true })
        let second = makeWindow(11, pid: 43)
        service.stageManagerProtection = true; service.maximumCacheBytes = 0
        service.updateWindowStates([tracked, second])
        _ = await service.capture(tracked.identity, fresh: true); _ = await service.capture(second.identity, fresh: true)
        XCTAssertEqual(service.protectedPreviewCount, 2)
        candidate = nil; service.clearCachedImages()
        let fallback = await service.capture(tracked.identity, fresh: true)
        let noFallback = await service.capture(tracked.identity, fresh: true, allowStale: false)
        XCTAssertNotNil(fallback)
        XCTAssertNil(noFallback)
        service.displayedThumbnails = [tracked.identity]; service.handleMemoryPressure(.critical)
        XCTAssertEqual(service.protectedPreviewCount, 1)
        service.retain([]); XCTAssertEqual(service.protectedPreviewCount, 0)
    }

    func testCancelledPreparationCannotOpenPanel() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 100, height: 30)

        let source = Captures(), preview = PreviewController(), item = makeWindow(201)
        let snapshots = SnapshotService(captureImage: source.capture, permission: { true })
        defer { preview.hide(animated: false); source.finishAll() }

        preview.show(windows: [item], anchor: anchor, screen: screen, snapshots: snapshots,
                     style: TaskbarStyle(layout: .floating), previewHeight: 180,
                     isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        await settle()
        XCTAssertTrue(preview.isPreparing); XCTAssertNil(preview.panel)
        XCTAssertTrue(preview.containsHoverPoint(NSPoint(x: anchor.midX, y: anchor.midY)))
        preview.cancelPreparation(); XCTAssertFalse(preview.isPreparing)
        source.finish(item.identity, NSImage(size: item.frame.size)); await settle()
        XCTAssertNil(preview.panel)
    }

    func testTimedOutCapturesHoldSlotsAndRejectLateImages() async throws {
        let hung = Captures()
        let bounded = SnapshotService(captureImage: hung.capture, permission: { true }, captureTimeout: 0.08)
        let ids: [WindowIdentity] = [1, 1, 2, 3].map { .init(pid: 42, launched: 1, windowID: $0) }
        let tasks = ids.map { id in Task { await bounded.capture(id) } }
        defer { tasks.forEach { $0.cancel() }; hung.finishAll() }
        await settle(); XCTAssertEqual(bounded.activeCaptureCount, 2)
        for task in tasks { let value = await task.value; XCTAssertNil(value) }
        XCTAssertEqual(bounded.activeCaptureCount, 2)
        let late = NSImage(size: CGSize(width: 100, height: 80))
        hung.finish(ids[0], late); hung.finish(ids[2], late); await settle()
        XCTAssertEqual(bounded.activeCaptureCount, 0); XCTAssertEqual(bounded.cachedBytes, 0)
    }
}
