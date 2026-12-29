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

    func testDeniedScreenRecordingListDismissalAndSetupFlow() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let suite = "app.propermultitask.preview-denied." + UUID().uuidString
        let settings = Settings(suite: suite)
        let preview = PreviewController(settings: settings)
        defer { preview.hide(animated: false); settings.defaults.removePersistentDomain(forName: suite) }

        var permitted = false
        let image = NSImage(size: NSSize(width: 480, height: 320))
        let snapshots = SnapshotService(captureImage: { _, _ in XCTAssertTrue(permitted); return image },
                                        permission: { permitted }, stageManagerEnabled: { false })
        let items = [makeWindow(1), makeWindow(2), makeWindow(3)]
        var live = items, selected: WindowIdentity?

        func showList() {
            let group = live
            preview.show(windows: group, anchor: NSRect(x: screen.frame.midX, y: screen.frame.minY + 40, width: 100, height: 30),
                         screen: screen, snapshots: snapshots, style: TaskbarStyle(layout: .floating), previewHeight: 180,
                         appIcons: [TaskbarAppIdentity(items[0].identity): image], isStillValid: { live == group },
                         canCreateWindow: { _ in false }, choose: { selected = $0.identity }, perform: { _, _ in })
        }

        showList()
        try await waitSettled(preview)
        try XCTUnwrap(preview.panel).layoutIfNeeded()
        let first = try XCTUnwrap(preview.cards.first)
        XCTAssertNotNil(first.list)
        let hint = try XCTUnwrap(first.list?.hint, "Denied Screen Recording must offer setup flow before dismissal")
        XCTAssertTrue(first.icon === image)
        let rect = try XCTUnwrap(first.imageScreenRect)
        XCTAssertTrue(first.selectionContains(CGPoint(x: rect.midX, y: rect.midY)))
        first.setCardHovered(true)
        XCTAssertFalse(first.selectionContains(CGPoint(x: rect.maxX - 20, y: rect.midY)))

        live.remove(at: 1); preview.syncWindows(live)
        hint.dismiss()
        XCTAssertEqual(preview.cards.map(\.displayName), ["Window 1", "Window 3"])
        XCTAssertNil(preview.cards.first?.list?.hint)
        XCTAssertTrue(Settings(suite: suite).dismissedPreviewPermissionHint)

        preview.hide(animated: false); showList()
        XCTAssertNil(preview.cards.first?.list?.hint)
        preview.cards.last?.activate()
        XCTAssertEqual(selected, items[2].identity)

        permitted = true; showList()
        try await waitSettled(preview)
        XCTAssertNil(preview.cards.first?.list)
        XCTAssertTrue(preview.cards.first?.thumbnail === image)
    }

    func testMultiWindowActionsReflowAndSingleWindowHides() async throws {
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
        var middleClicked: [WindowIdentity] = []
        var chosen: [WindowIdentity] = []

        func present(_ windows: [TrackedWindow]) async throws {
            preview.show(windows: windows, anchor: anchor, screen: screen, snapshots: snapshots,
                         style: TaskbarStyle(layout: .floating), previewHeight: 180,
                         isStillValid: { true }, canCreateWindow: { _ in true },
                         choose: { chosen.append($0.identity) }, perform: { performed.append(($0.identity, $1)) })
            try await waitSettled(preview)
        }

        try await present([w1, w2, w3])
        let panel = try XCTUnwrap(preview.panel), initialWidth = panel.frame.width
        let card1 = try XCTUnwrap(preview.cards.first { $0.identity == w1.identity })
        let card2 = try XCTUnwrap(preview.cards.first { $0.identity == w2.identity })
        let card3 = try XCTUnwrap(preview.cards.first { $0.identity == w3.identity })

        panel.layoutIfNeeded()
        let thumbnail = try XCTUnwrap(card1.imageScreenRect)
        let quit = try XCTUnwrap(card1.quitActionScreenRect)
        XCTAssertGreaterThan(quit.minY, thumbnail.maxY)
        let button = CGPoint(x: quit.midX, y: quit.midY)
        let imagePoint = CGPoint(x: thumbnail.maxX - 30, y: thumbnail.maxY - 25)
        XCTAssertTrue(card1.selectionContains(imagePoint))
        preview.pointerEvent(.mouseMoved, at: button)
        XCTAssertTrue(card1.actionButtonContains(screenPoint: button))
        XCTAssertTrue(card1.quitHovered)
        preview.pointerEvent(.mouseMoved, at: imagePoint)
        XCTAssertFalse(card1.quitHovered)
        preview.pointerEvent(.mouseMoved, at: button)
        XCTAssertTrue(card1.quitHovered)
        preview.pointerEvent(.mouseMoved, at: CGPoint(x: panel.frame.maxX + 1, y: button.y))
        XCTAssertFalse(card1.quitHovered)
        XCTAssertFalse(card1.actionsPresented)

        // Close keeps multi-window open, preserves card on save dialog, and reflows on confirmed close.
        card2.performAction(.closeWindow)
        XCTAssertEqual(performed.last?.1, .closeWindow)
        XCTAssertTrue(preview.panel === panel); XCTAssertTrue(preview.isWithinPostActionGrace)
        preview.syncWindows([w1, w2, w3]); XCTAssertEqual(preview.cards.count, 3)

        preview.syncWindows([w1, w3]); try await waitSettled(preview)
        XCTAssertTrue(preview.panel === panel)
        XCTAssertEqual(preview.cards.map(\.identity), [w1.identity, w3.identity])
        XCTAssertTrue(preview.cards[0] === card1 && preview.cards[1] === card3)
        XCTAssertLessThan(panel.frame.width, initialWidth)

        // Minimize applies optimistic label, resists stale scan, reverts on failure, and confirms on sync.
        card1.performAction(.minimizeWindow)
        XCTAssertNotNil(preview.panel); XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))
        preview.syncWindows([w1, w3]); XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))
        preview.revertOptimisticMinimize(for: w1.identity); XCTAssertNil(card1.stateLabel)
        card1.performAction(.minimizeWindow)
        var w1Min = w1; w1Min.minimized = true
        preview.syncWindows([w1Min, w3]); XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))

        // Middle-click keeps multi-window open; single-window actions and single-app Quit hide immediately.
        preview.middleClick = { middleClicked.append($0.identity); return true }
        card3.middleClick?()
        XCTAssertEqual(middleClicked, [w3.identity]); XCTAssertNotNil(preview.panel)
        preview.syncWindows([w1Min]); try await waitSettled(preview)
        preview.cards.first?.performAction(.minimizeWindow); XCTAssertNil(preview.panel)

        try await present([w1]); preview.cards.first?.middleClick?(); XCTAssertNil(preview.panel)
        try await present([w1, w2]); preview.cards.first?.performAction(.quitApp); XCTAssertNil(preview.panel)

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

    func testFirstFramesSurviveIdleAndShareTheBudget() async throws {
        let windows = (1...100).map { makeWindow(UInt32($0)) }
        var calls = 0
        let service = SnapshotService(captureImage:{ _,_ in
            calls += 1
            let ctx = CGContext(data:nil,width:480,height:300,bitsPerComponent:8,bytesPerRow:0,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            return NSImage(cgImage:ctx.makeImage()!,size:CGSize(width:1280,height:800))
        },permission:{ true })
        service.updateWindowStates(Array(windows.prefix(50)))
        service.configureFirstFrames(enabled:true,windows:Array(windows.prefix(50)))
        try await waitForCapture("50 first frames") { calls >= 50 && service.activeCaptureCount == 0 }
        XCTAssertEqual(calls,50)
        service.releaseUnusedImages()
        let warm = windows.prefix(50).compactMap { service.cachedThumbnail($0.identity) }
        XCTAssertEqual(warm.count,50)
        XCTAssertTrue(warm.allSatisfy { $0.size == CGSize(width:1280,height:800) })
        XCTAssertLessThan(service.cachedBytes,16*1024*1024)
        service.updateWindowStates(windows)
        try await waitForCapture("100 first frames") { calls >= 100 && service.activeCaptureCount == 0 }
        XCTAssertEqual(calls,100)
        XCTAssertLessThanOrEqual(service.cachedBytes,24*1024*1024)
        service.maximumCacheBytes = 1024*1024
        XCTAssertLessThanOrEqual(service.cachedBytes,service.maximumCacheBytes)
        let retained = service.cachedBytes
        XCTAssertGreaterThan(retained,0)
        service.handleMemoryPressure(.warning)
        XCTAssertEqual(service.cachedBytes,retained)
        service.handleMemoryPressure(.critical)
        XCTAssertEqual(service.cachedBytes,0)
        service.updateWindowStates(windows)
        await settle()
        XCTAssertEqual(calls,100)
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

    func testDelayedSwitcherPrioritizesSelectionAndStopsAtDismissal() async throws {
        let source = Captures()
        let service = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { service.configureFirstFrames(enabled:false,windows:[]); source.finishAll() }
        let windows = (1...12).map { makeWindow(UInt32($0)) }
        service.updateWindowStates(windows)
        service.configureFirstFrames(enabled:true,windows:windows)
        service.clearCachedImages()
        let items = windows.map { SwitcherItem(id:.window($0.identity),bundle:$0.bundleID,appName:$0.appName,
            title:$0.title,size:$0.frame.size,statuses:[],canPreview:true) }
        let session = try XCTUnwrap(SwitcherSession(recent:items,current:items[0].id,direction:1,
            screen:CGSize(width:720,height:360),previewHeight:170))
        let selected = windows[1].identity
        XCTAssertEqual(session.openingPreviews,[selected,windows[0].identity])
        service.prioritizeSwitcherFrames(session.openingPreviews)
        try await waitForCapture("selected window") { !source.started.isEmpty }
        XCTAssertEqual(source.started,[selected])
        service.endSwitcherPreparation()
        let image = try solidImage()
        Task { source.finish(selected,image) }
        let shown = await service.captureMissingThumbnail(selected)
        XCTAssertTrue(shown.image === image)
        await settle()
        XCTAssertEqual(source.started,[selected])
        service.prioritizeSwitcherFrames(session.openingPreviews)
        try await waitForCapture("next opening preview") { source.started.count >= 2 }
        XCTAssertEqual(source.started,[selected,windows[0].identity])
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

    func testVisiblePrewarmSurvivesWarningAndUpgradesAfterDwell() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let suite = "app.propermultitask.prewarm." + UUID().uuidString
        let image = try solidImage()
        var qualities: [PreviewCaptureQuality] = []
        let source = Captures()
        let service = SnapshotService(captureImage:{ id,quality in
            qualities.append(quality)
            if quality == .standard { return await source.capture(id,quality) }
            return image
        },permission:{ true })
        let controller = TaskbarController(stateDirectory:FileManager.default.temporaryDirectory.appendingPathComponent(suite),
            settingsSuite:suite,readActiveSpaces:{[:]},snapshotService:service)
        defer {
            controller.stopInventoryRefresh(); controller.workArea.stop(); controller.debounce?.cancel()
            controller.settings.defaults.removePersistentDomain(forName:suite)
            service.configureFirstFrames(enabled:false,windows:[])
            source.finishAll()
        }
        let window = makeWindow(1)
        service.updateWindowStates([window])
        service.configureFirstFrames(enabled:true,windows:[window])
        try await waitForCapture("low-quality preview") { source.pending[window.identity] != nil }
        let item = SwitcherItem(id:.window(window.identity),bundle:window.bundleID,appName:window.appName,
            title:window.title,size:window.frame.size,statuses:[],canPreview:true)
        let session = try XCTUnwrap(SwitcherSession(recent:[item],current:nil,direction:1,
            screen:screen.visibleFrame.size,previewHeight:Settings.defaultSwitcherHeight))
        let panel = SwitcherPanel(session:session,screen:screen,controller:controller)
        defer { panel.dismiss() }
        await settle()
        XCTAssertEqual(qualities,[.standard])
        service.handleMemoryPressure(.warning)
        source.finish(window.identity,try solidImage())
        try await waitForCapture("dwell upgrade") { service.cached(window.identity) === image }
        XCTAssertEqual(qualities,[.standard,.high])
        XCTAssertTrue(service.cached(window.identity) === image)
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

    func testFirstFrameRefreshReuseAndRetirement() async throws {
        let source = Captures()
        let service = SnapshotService(captureImage:{ await source.capture($0,$1) },permission:{ true })
        defer { source.finishAll() }
        var window = makeWindow(1)
        let id = window.identity
        window.focused = true
        service.updateWindowStates([window])
        service.configureFirstFrames(enabled:true,windows:[window])
        try await waitForCapture("initial prewarm") { source.pending[id] != nil }
        let image = try solidImage()
        Task { source.finish(id,image) }
        let first = await service.captureMissingThumbnail(id).image
        XCTAssertEqual(source.started,[id])
        XCTAssertTrue(first === image)
        window.focused = false
        service.updateWindowStates([window])
        try await waitForCapture("focus-loss refresh") { source.started.count >= 2 }
        XCTAssertEqual(source.started.count,2)
        source.finish(id,nil)
        try await waitForCapture("failed refresh completed") { service.activeCaptureCount == 0 }
        XCTAssertTrue(service.cachedThumbnail(id) === image)
        let fresh = try solidImage()
        let hover = Task { await service.capture(id,fresh:true) }
        try await waitForCapture("fresh hover") { source.pending[id] != nil }
        source.finish(id,fresh)
        _ = await hover.value
        service.releaseUnusedImages()
        XCTAssertTrue(service.cachedThumbnail(id) === fresh)
        service.retain([])
        XCTAssertNil(service.cachedThumbnail(id))
        service.configureFirstFrames(enabled:false,windows:[])
        service.updateWindowStates([window])
        await settle()
        XCTAssertEqual(source.started.count,3)
    }

    func testStageManagerGuardAndProtectedCache() async throws {
        let tracked = TrackedWindow(identity: .init(pid: 42, launched: 1, windowID: 10), appName: "Fixture", bundleID: "fixture",
                                    title: "Window", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                                    spaces: [1], minimized: false, appHidden: false, focused: false)
        let good = try solidImage()

        for scenario in ["disabled", "compressed", "missing", "verified"] {
            var enabled = scenario != "disabled", reads = 0
            let service = SnapshotService(captureImage: { _, _ in good }, permission: { true }, serverSize: { _ in
                reads += 1
                if scenario == "missing" { return nil }
                return scenario == "compressed" ? CGSize(width: 240, height: 180) : CGSize(width: 800, height: 600)
            }, stageManagerEnabled: { enabled })
            service.stageManagerProtection = true
            service.updateWindowStates([tracked])
            let result = await service.capture(tracked.identity, fresh: true)

            if scenario == "disabled" {
                XCTAssertEqual(reads, 0); XCTAssertTrue(result === good)
                enabled = true; service.beginPreviewSession(); XCTAssertEqual(service.cacheEntryCount, 0)
            } else if scenario == "verified" {
                XCTAssertEqual(reads, 2); XCTAssertTrue(result === good); XCTAssertEqual(service.protectedPreviewCount, 1)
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

    func testSwitcherDistinguishesPendingMissingAndProtectedImagesAndCancelsQueuedCaptures() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let source = Captures()
        let image = try solidImage()
        var seeding = true
        let snapshots = SnapshotService(captureImage:{ id,quality in
            if seeding { return image }
            return await source.capture(id,quality)
        },permission:{ true },serverSize:{ _ in CGSize(width:480,height:320) },stageManagerEnabled:{ true })
        let suite = "app.propermultitask.switcher." + UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let controller = TaskbarController(stateDirectory:dir,settingsSuite:suite,readActiveSpaces:{ [:] },snapshotService:snapshots)
        defer {
            source.finishAll()
            controller.stopInventoryRefresh()
            controller.settings.defaults.removePersistentDomain(forName:suite)
        }
        let windows = (1...5).map { makeWindow(UInt32($0)) }
        snapshots.stageManagerProtection = true
        snapshots.maximumCacheBytes = 0
        snapshots.updateWindowStates(windows)
        _ = await snapshots.capture(windows[0].identity)
        seeding = false
        XCTAssertNil(snapshots.cached(windows[0].identity))
        let statuses = ["Other desktop","Minimized","Hidden"]
        let items = windows.map { SwitcherItem(id:.window($0.identity),bundle:$0.bundleID,appName:$0.appName,
                                               title:$0.title,size:$0.frame.size,
                                               statuses:$0.identity == windows.last!.identity ? statuses : [],canPreview:true) }
        let session = try XCTUnwrap(SwitcherSession(recent:items,current:items[0].id,direction:-1,screen:screen.visibleFrame.size,previewHeight:controller.settings.switcherPreviewHeight))
        let overlay = SwitcherPanel(session:session,screen:screen,controller:controller)
        let panel = try XCTUnwrap(NSApp.windows.first { $0 is PreviewPanel && $0.isVisible && !$0.ignoresMouseEvents })
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let content = try XCTUnwrap(panel.contentView)
        let scroll = try XCTUnwrap(descendants(content).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let images = descendants(document).compactMap { $0 as? NSImageView }
        func missingLabels() -> [NSTextField] {
            descendants(document).compactMap { $0 as? NSTextField }
                .filter { $0.stringValue == L10n.tr("No Preview") }
        }
        XCTAssertTrue(images.contains { $0.image === image && $0.alphaValue == 1 })
        await settle()
        XCTAssertTrue(missingLabels().isEmpty)
        XCTAssertTrue(source.started.contains(windows.last!.identity))
        source.finish(windows.last!.identity,nil)
        source.finish(windows[0].identity,nil)
        await settle()
        let missing = try XCTUnwrap(missingLabels().first)
        XCTAssertEqual(missingLabels().count,1)
        let card = session.layout.frames.last!
        let message = missing.convert(missing.bounds,to:document)
        XCTAssertTrue(card.contains(message))
        let capsules = try statuses.map { status in
            let view = try XCTUnwrap(descendants(document).first { view in
                view.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == status }
            })
            return view.convert(view.bounds,to:document)
        }
        for (i,frame) in capsules.enumerated() {
            XCTAssertTrue(card.contains(frame))
            XCTAssertFalse(frame.intersects(message))
            XCTAssertFalse(capsules[..<i].contains { $0.intersects(frame) })
        }
        for row in Dictionary(grouping:capsules,by:\.midY).values {
            XCTAssertEqual(row.reduce(CGRect.null) { $0.union($1) }.midX,card.midX,accuracy:0.5)
        }
        XCTAssertTrue(images.contains { $0.image === image && $0.alphaValue == 1 })
        XCTAssertGreaterThan(snapshots.waitingCaptureCount,0)
        overlay.dismiss()
        await settle()
        XCTAssertEqual(snapshots.waitingCaptureCount,0)
        source.finishAll()
        await settle()
        XCTAssertEqual(snapshots.activeCaptureCount,0)
    }

    func testColdReadinessCancellationTimeoutAndControllerGrace() async throws {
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

        // Hung capture expires UI waits without releasing physical slots or accepting late pixels.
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

        // Controller preview context menu arms post-action grace preventing premature hover dismissal.
        let display = try XCTUnwrap(DisplayState.read().first)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("preview-ctrl-" + UUID().uuidString)
        let suite = "app.propermultitask.preview-ctrl." + UUID().uuidString
        let w1 = makeWindow(501), w2 = makeWindow(502), thumb = NSImage(size: w1.frame.size)
        let cached = SnapshotService(captureImage: { _, _ in thumb }, permission: { true }, stageManagerEnabled: { false })
        for w in [w1, w2] { _ = await cached.capture(w.identity) }

        let c = TaskbarController(stateDirectory: dir, settingsSuite: suite, readActiveSpaces: { [:] }, snapshotService: cached)
        c.settings.hoverDelay = 60; c.stopInventoryRefresh()
        let mouse = NSEvent.mouseLocation
        let buttonX = mouse.x < display.screen.frame.midX ? display.screen.frame.maxX - 240 : display.screen.frame.minX + 120
        let host = NSWindow(contentRect: NSRect(x: buttonX, y: display.screen.frame.minY + 40, width: 120, height: 32),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        let button = TaskButton(); button.frame = NSRect(x: 0, y: 0, width: 120, height: 32)
        host.contentView = button; host.orderFrontRegardless()
        defer {
            c.previewDismissTimer?.invalidate(); c.preview.hide(animated: false)
            c.debounce?.cancel(); c.workArea.stop(); host.orderOut(nil)
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        XCTAssertTrue(c.acceptScan(WindowScan(
            windows: [w1, w2], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [:], confirmedClosed: [],
            serverWindowIDs: [501, 502], fullscreenSurfaces: [], frontPID: 42, presentingPID: nil
        ), spaceRevision: c.spaceRevision))

        c.trackingMenu = true
        c.showPreview([w1, w2], button: button, display: display); try await waitSettled(c.preview)
        XCTAssertNotNil(c.preview.panel)
        let multiMenu = try XCTUnwrap(c.preview.contextMenu?(w2))
        try XCTUnwrap(multiMenu.items.first { $0.title == L10n.tr("Minimize") }).perform()
        c.trackingMenu = false
        XCTAssertNotNil(c.preview.panel); XCTAssertTrue(c.preview.isWithinPostActionGrace)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(c.preview.panel, "Post-action grace must prevent premature hover dismissal")

        c.preview.hide(animated: false)
        c.showPreview([w1], button: button, display: display); c.previewDismissTimer?.invalidate(); try await waitSettled(c.preview)
        let singleMenu = try XCTUnwrap(c.preview.contextMenu?(w1))
        try XCTUnwrap(singleMenu.items.first { $0.title == L10n.tr("Close Window") }).perform()
        XCTAssertNil(c.preview.panel)
    }

    func testHorizontalOverflowFocusedScrollEdgeFadesHoverStabilityAndAutomaticTwoRows() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)

        // Use enough windows to overflow horizontally even after automatic two-row wrapping at 100pt.
        let count = max(24, Int(ceil(screen.visibleFrame.width / 80)) * 2)
        let windows = (1...count).map { index -> TrackedWindow in
            var w = makeWindow(UInt32(800 + index))
            w.frame = NSRect(x: 100, y: 100, width: 1600, height: 1000)
            w.focused = index == count - 1
            return w
        }
        let image = NSImage(size: NSSize(width: 1600, height: 1000))
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        for w in windows { _ = await snapshots.capture(w.identity) }

        // firstViewport targets the initial scrolled viewport containing the focused window.
        let viewportWindows = PreviewController.firstViewport(windows, screen: screen, snapshots: snapshots, height: 240)
        XCTAssertTrue(viewportWindows.contains(where: { $0.identity == windows[count - 2].identity }))
        XCTAssertFalse(viewportWindows.contains(where: { $0.identity == windows[0].identity }))

        let preview = PreviewController()
        defer { preview.hide(animated: false) }
        let anchor = NSRect(x: screen.frame.midX - 50, y: screen.frame.minY + 40, width: 100, height: 30)
        preview.show(windows: windows, anchor: anchor, screen: screen, snapshots: snapshots,
                     style: TaskbarStyle(layout: .floating), previewHeight: 240,
                     isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        try await waitSettled(preview)

        let panel = try XCTUnwrap(preview.panel)
        let chrome = try XCTUnwrap(panel.contentView as? PreviewChrome)
        let scrollView = chrome.scrollView
        let distinctRows = Set(preview.cards.map { Int($0.frame.minY.rounded()) })
        XCTAssertEqual(distinctRows.count, 2)
        XCTAssertEqual(preview.cards[0].geometry.image.height, CGFloat(PreviewLayout.automaticMinimumHeight), accuracy: 0.5)
        let initialX = scrollView.contentView.bounds.origin.x
        XCTAssertGreaterThan(initialX, 0)
        XCTAssertTrue(scrollView.layer?.mask is CAGradientLayer)

        // Hover and style/opacity changes must not auto-scroll.
        preview.cards[count - 2].setCardHovered(true)
        preview.applyStyle(TaskbarStyle(layout: .floating, tintOpacity: 0.55))
        panel.layoutIfNeeded()
        XCTAssertEqual(scrollView.contentView.bounds.origin.x, initialX, accuracy: 0.5)

        // Vertical mouse wheel scrolls horizontally when overflowing.
        let wheelCG = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 4, wheel2: 0, wheel3: 0))
        let wheelEvent = try XCTUnwrap(NSEvent(cgEvent: wheelCG))
        scrollView.scrollWheel(with: wheelEvent)
        XCTAssertLessThan(scrollView.contentView.bounds.origin.x, initialX)

        // Reflowing to fewer windows enlarges cards back up from 100pt to a single row and clears horizontal overflow.
        preview.syncWindows(Array(windows.prefix(2)))
        try await waitSettled(preview)
        XCTAssertEqual(preview.cards.count, 2)
        XCTAssertEqual(Set(preview.cards.map { Int($0.frame.minY.rounded()) }).count, 1)
        XCTAssertEqual(preview.cards[0].geometry.image.height, 240, accuracy: 0.5)
        XCTAssertNil(scrollView.layer?.mask)

        panel.layoutIfNeeded()
        let plate = panel.frame.insetBy(dx: PreviewChrome.shadowInset, dy: PreviewChrome.shadowInset)
        let left = try XCTUnwrap(preview.cards.first?.imageScreenRect)
        let right = try XCTUnwrap(preview.cards.last?.imageScreenRect)
        let inset = SwitcherLayout.selectionContour.padding - SwitcherLayout.previewContour.padding
        XCTAssertEqual(left.minX - plate.minX, inset, accuracy: 0.5)
        XCTAssertEqual(plate.maxX - right.maxX, inset, accuracy: 0.5)
        XCTAssertEqual(left.minY - plate.minY, inset, accuracy: 0.5)
    }

    func testUpdateAnchorRepositionsWithoutResizingAfterThumbnailAspectChange() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let displayID = try XCTUnwrap((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value)
        let wideImage = NSImage(size: NSSize(width: 1600, height: 1000))
        let narrowImage = NSImage(size: NSSize(width: 240, height: 1200))

        // Non-overflowing pair: anchor move after thumbnail aspect change shifts origin without shrinking plate or clipping cards.
        let pair = [makeWindow(901), makeWindow(902)].map { w -> TrackedWindow in
            var copy = w; copy.frame = NSRect(x: 100, y: 100, width: 1600, height: 1000); return copy
        }
        let snapshots = SnapshotService(captureImage: { _, _ in wideImage }, permission: { true }, stageManagerEnabled: { false })

        let preview = PreviewController()
        defer { preview.hide(animated: false) }
        let anchor = NSRect(x: screen.frame.minX + 300, y: screen.frame.minY + 40, width: 100, height: 30)
        preview.show(windows: pair, anchor: anchor, screen: screen, snapshots: snapshots,
                     style: TaskbarStyle(layout: .floating), previewHeight: 200,
                     isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        try await waitSettled(preview)
        XCTAssertTrue(preview.containsHoverPoint(NSPoint(x: anchor.midX, y: anchor.midY)))

        let panel = try XCTUnwrap(preview.panel)
        let chrome = try XCTUnwrap(panel.contentView as? PreviewChrome)
        let initialFrame = panel.frame
        let initialCardFrames = preview.cards.map(\.frame)
        let initialImageSizes = preview.cards.map(\.geometry.image.size)
        let initialDocSize = try XCTUnwrap(chrome.scrollView.documentView?.frame.size)

        for card in preview.cards { card.thumbnail = narrowImage }
        preview.updateAnchor(anchor.offsetBy(dx: 120, dy: 0), on: displayID)
        try await waitSettled(preview)

        XCTAssertEqual(panel.frame.size, initialFrame.size)
        XCTAssertNotEqual(panel.frame.origin.x, initialFrame.origin.x)
        XCTAssertEqual(preview.cards.map(\.frame), initialCardFrames)
        XCTAssertEqual(preview.cards.map(\.geometry.image.size), initialImageSizes)
        XCTAssertEqual(chrome.scrollView.documentView?.frame.size, initialDocSize)

        // Overflowing strip: anchor move after aspect change preserves viewport, document size, and scroll offset.
        let count = max(24, Int(ceil(screen.visibleFrame.width / 80)) * 2)
        let strip = (1...count).map { index -> TrackedWindow in
            var w = makeWindow(UInt32(950 + index))
            w.frame = NSRect(x: 100, y: 100, width: 1600, height: 1000)
            w.focused = index == count - 1
            return w
        }
        for w in strip { _ = await snapshots.capture(w.identity) }
        preview.show(windows: strip, anchor: anchor, screen: screen, snapshots: snapshots,
                     style: TaskbarStyle(layout: .floating), previewHeight: 240,
                     isStillValid: { true }, canCreateWindow: { _ in false }, choose: { _ in }, perform: { _, _ in })
        try await waitSettled(preview)

        let stripPanel = try XCTUnwrap(preview.panel)
        let stripChrome = try XCTUnwrap(stripPanel.contentView as? PreviewChrome)
        let stripInitialFrame = stripPanel.frame
        let stripInitialDoc = try XCTUnwrap(stripChrome.scrollView.documentView?.frame.size)
        let stripInitialScrollX = stripChrome.scrollView.contentView.bounds.origin.x
        XCTAssertGreaterThan(stripInitialScrollX, 0)

        for card in preview.cards { card.thumbnail = narrowImage }
        preview.updateAnchor(anchor.offsetBy(dx: 0, dy: 24), on: displayID)
        try await waitSettled(preview)

        XCTAssertEqual(stripPanel.frame.size, stripInitialFrame.size)
        XCTAssertEqual(stripPanel.frame.origin.y, stripInitialFrame.origin.y + 24, accuracy: 1)
        XCTAssertEqual(stripChrome.scrollView.documentView?.frame.size, stripInitialDoc)
        XCTAssertEqual(stripChrome.scrollView.contentView.bounds.origin.x, stripInitialScrollX, accuracy: 0.5)
    }
}
