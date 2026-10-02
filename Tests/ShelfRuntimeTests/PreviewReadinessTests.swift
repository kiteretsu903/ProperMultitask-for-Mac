import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class PreviewReadinessTests: XCTestCase {
    final class Captures {
        var started: [WindowIdentity] = []
        var pending: [WindowIdentity:CheckedContinuation<NSImage?,Never>] = [:]
        func capture(_ id: WindowIdentity) async -> NSImage? {
            started.append(id)
            return await withCheckedContinuation { pending[id] = $0 }
        }
        func finish(_ id: WindowIdentity, _ image: NSImage?) { pending.removeValue(forKey:id)?.resume(returning:image) }
        func finishAll() { let values = pending.values; pending.removeAll(); for value in values { value.resume(returning:nil) } }
    }
    func window(_ id: UInt32) -> TrackedWindow {
        TrackedWindow(identity:.init(pid:42,launched:1,windowID:id),appName:"Fixture",bundleID:"test.preview-ready",
                      title:"Window \(id)",frame:NSRect(x:100,y:100,width:480,height:320),spaces:[],
                      minimized:false,fullScreen:false,appHidden:false,focused:false)
    }
    func settle() async { for _ in 0..<40 { await Task.yield() } }
    func show(_ preview: PreviewController, _ windows: [TrackedWindow], _ snapshots: SnapshotService,
              valid: @escaping () -> Bool = { true }) throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        preview.show(windows:windows,anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                     screen:screen,snapshots:snapshots,parked:[],style:TaskbarStyle(layout:.floating),previewHeight:180,
                     isStillValid:valid,canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
    }
    func testNoPanelUntilImageEvenBeyondFormerTimeoutThenFirstFrameHasContent() async throws {
        let source = Captures(), item = window(1), preview = PreviewController()
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { preview.hide(animated:false); source.finishAll() }
        try show(preview,[item],snapshots)
        await settle()
        XCTAssertTrue(preview.isPreparing); XCTAssertNil(preview.panel)
        try await Task.sleep(nanoseconds:250_000_000)
        XCTAssertNil(preview.panel,"Cold capture has no presentation deadline")
        let image = NSImage(size:item.frame.size)
        source.finish(item.identity,image); await settle()
        XCTAssertNotNil(preview.panel)
        XCTAssertTrue(preview.cards.first?.image.image === image)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,true)
        XCTAssertEqual(source.started.count,1,"The completed first capture is not immediately repeated")
    }
    func testHideAndReplacementRejectLateImages() async throws {
        let source = Captures(), preview = PreviewController(), a = window(1), b = window(2), c = window(3)
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { preview.hide(animated:false); source.finishAll() }
        try show(preview,[a],snapshots); await settle()
        preview.hide(animated:false)
        source.finish(a.identity,NSImage(size:a.frame.size)); await settle()
        XCTAssertNil(preview.panel)
        // Use a cold target: A is now intentionally cached after its cancelled capture.
        try show(preview,[c],snapshots); await settle()
        try show(preview,[b],snapshots); await settle()
        source.finish(c.identity,NSImage(size:c.frame.size)); await settle()
        XCTAssertNil(preview.panel)
        source.finish(b.identity,NSImage(size:b.frame.size)); await settle()
        XCTAssertEqual(preview.cards.map(\.identity),[b.identity])
    }
    func testColdMinimizedAndHiddenThumbnailsCaptureBeforePresenting() async throws {
        for hidden in [false,true] {
            let source = Captures(), preview = PreviewController()
            var item = window(hidden ? 2 : 1)
            item.minimized = !hidden; item.appHidden = hidden
            let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
            defer { preview.hide(animated:false); source.finishAll() }
            try show(preview,[item],snapshots); await settle()
            XCTAssertEqual(source.started,[item.identity])
            XCTAssertNil(preview.panel,"Wait for the first thumbnail instead of showing an unavailable placeholder")
            let image = NSImage(size:item.frame.size)
            source.finish(item.identity,image); await settle()
            XCTAssertTrue(preview.cards.first?.image.image === image)
            XCTAssertEqual(preview.cards.first?.badge.isHidden,true)
            XCTAssertEqual(source.started.count,1)
        }
    }
    func testMinimizedThumbnailRefreshFailureKeepsCachedImage() async throws {
        let source = Captures(), preview = PreviewController()
        var item = window(1); item.minimized = true
        var date = Date(timeIntervalSince1970:100)
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true },now:{ date })
        defer { preview.hide(animated:false); source.finishAll() }
        let first = Task { await snapshots.capture(item.identity) }; await settle()
        let image = NSImage(size:item.frame.size); source.finish(item.identity,image); _ = await first.value
        date += 31
        try show(preview,[item],snapshots)
        XCTAssertTrue(preview.cards.first?.image.image === image)
        await settle(); XCTAssertEqual(source.started.count,2,"A stale minimized image also attempts a fresh capture")
        source.finish(item.identity,nil); await settle()
        XCTAssertTrue(preview.cards.first?.image.image === image)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,true)
    }
    func testOffSkipsPrefetchButColdMinimizedPreviewStillOwnsItsImage() async throws {
        _ = NSApplication.shared
        let preview = PreviewController()
        var item = window(1); item.minimized = true
        var captures = 0
        let image = NSImage(size:item.frame.size)
        let snapshots = SnapshotService(captureImage:{ _ in captures += 1; return image },permission:{ true })
        snapshots.maximumCacheBytes = 0
        defer { preview.hide(animated:false) }
        await PreviewController.prefetch([item],screen:try XCTUnwrap(NSScreen.main),snapshots:snapshots,parked:[],height:180)
        XCTAssertEqual(captures,0,"Off must not capture and discard speculative images")
        try show(preview,[item],snapshots); await settle()
        XCTAssertTrue(preview.cards.first?.image.image === image)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,true)
        XCTAssertEqual(snapshots.cachedBytes,0); XCTAssertEqual(captures,1)
        preview.hide(animated:false)
        try show(preview,[item],snapshots); await settle()
        XCTAssertEqual(captures,2,"The next preview must capture again")
    }
    func testPrefetchIncludesMinimizedAndHiddenButSkipsParkedWindows() async throws {
        _ = NSApplication.shared
        var minimized = window(1); minimized.minimized = true
        var hidden = window(2); hidden.appHidden = true
        let parked = window(3)
        var captured = Set<WindowIdentity>()
        let snapshots = SnapshotService(captureImage:{ id in
            captured.insert(id); return NSImage(size:CGSize(width:480,height:320))
        },permission:{ true })
        await PreviewController.prefetch([minimized,hidden,parked],screen:try XCTUnwrap(NSScreen.main),
                                         snapshots:snapshots,parked:[parked.identity],height:180)
        XCTAssertEqual(captured,[minimized.identity,hidden.identity])
        XCTAssertNotNil(snapshots.cached(minimized.identity)); XCTAssertNotNil(snapshots.cached(hidden.identity))
        XCTAssertNil(snapshots.cached(parked.identity))
    }
    func testInvalidatedTargetDoesNotOpenAndExplicitFailureSettles() async throws {
        let source = Captures(), preview = PreviewController(), item = window(1)
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { preview.hide(animated:false); source.finishAll() }
        try show(preview,[item],snapshots,valid:{ false }); await settle()
        source.finish(item.identity,nil); await settle()
        XCTAssertNil(preview.panel); XCTAssertFalse(preview.isPreparing)
        try show(preview,[item],snapshots); await settle()
        source.finish(item.identity,nil); await settle()
        XCTAssertNotNil(preview.panel); XCTAssertEqual(preview.cards.first?.badge.isHidden,false)
    }
    func testCachedPreviewIsImmediateAndRefreshFailureKeepsImage() async throws {
        let source = Captures(), item = window(1), preview = PreviewController()
        var date = Date(timeIntervalSince1970:100)
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true },now:{ date })
        defer { preview.hide(animated:false); source.finishAll() }
        let first = Task { await snapshots.capture(item.identity) }; await settle()
        let image = NSImage(size:item.frame.size); source.finish(item.identity,image); _ = await first.value
        date = date.addingTimeInterval(31)
        try show(preview,[item],snapshots)
        XCTAssertNotNil(preview.panel); XCTAssertTrue(preview.cards.first?.image.image === image)
        await settle(); source.finish(item.identity,nil); await settle()
        XCTAssertTrue(preview.cards.first?.image.image === image); XCTAssertEqual(preview.cards.first?.badge.isHidden,true)
    }
    func testInvalidatedCachedAndPermissionDeniedTargetsNeverPresent() async throws {
        let preview = PreviewController(), item = window(1)
        defer { preview.hide(animated:false) }
        let cached = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        _ = await cached.capture(item.identity)
        try show(preview,[item],cached,valid:{ false })
        XCTAssertNil(preview.panel,"A cache hit still requires a current destination")
        try show(preview,[item],SnapshotService(permission:{ false }),valid:{ false })
        XCTAssertNil(preview.panel,"Missing permission must not bypass destination validity")
    }
    func testColdExplicitPreviewStartsDismissTrackingBeforeCaptureFinishes() async throws {
        _ = NSApplication.shared
        let source = Captures(), item = window(1)
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.review-preview."+UUID().uuidString
        let controller = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,snapshotService:snapshots)
        defer {
            controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
            controller.preview.hide(animated:false); source.finishAll()
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        try show(controller.preview,[item],snapshots)
        XCTAssertNil(controller.preview.panel); XCTAssertTrue(controller.preview.isPreparing)
        controller.schedulePreviewDismiss()
        XCTAssertNotNil(controller.previewDismissTimer,"Pointer exit must be observed during the first cold request")
    }
    func testWarmSwitchInterruptsMotionAndKeepsOnePanelWithShorterCATrack() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Motion disabled") }
        let preview = PreviewController(), items = (1...3).map { window(UInt32($0)) }
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:NSSize(width:480,height:320)) },permission:{ true })
        for item in items { _ = await snapshots.capture(item.identity) }
        defer { preview.hide(animated:false) }
        try show(preview,[items[0]],snapshots)
        let panel = try XCTUnwrap(preview.panel)
        func track() throws -> CAAnimation {
            let content = try XCTUnwrap(panel.contentView?.subviews.first)
            return try XCTUnwrap(content.layer?.animation(forKey:"panel-motion"))
        }
        XCTAssertEqual(try track().duration,0.22,accuracy:0.001)
        for i in 1...30 {
            let item = items[i % items.count]
            try show(preview,[item],snapshots)
            XCTAssertTrue(preview.panel === panel)
            XCTAssertFalse(preview.isPreparing)
            XCTAssertEqual(preview.cards.map(\.identity),[item.identity])
            XCTAssertNotNil(preview.cards.first?.image.image)
            XCTAssertEqual(try track().duration,0.12,accuracy:0.001)
            try await Task.sleep(nanoseconds:20_000_000)
        }
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertFalse(preview.isSwitching)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue,1)
    }

    func testSharedCaptureLimitAndQueuedCancellation() async throws {
        let source = Captures(), a = window(1).identity, b = window(2).identity, c = window(3).identity
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { source.finishAll() }
        let first = Task { await snapshots.capture(a) }; await settle()
        let duplicate = Task { await snapshots.capture(a) }
        let second = Task { await snapshots.capture(b) }; await settle()
        let cancelled = Task { await snapshots.capture(c) }; await settle()
        XCTAssertEqual(source.started,[a,b])
        cancelled.cancel(); await settle()
        let image = NSImage(size:NSSize(width:100,height:80)); source.finish(a,image); source.finish(b,image)
        let firstValue = await first.value, duplicateValue = await duplicate.value
        _ = await second.value; let cancelledValue = await cancelled.value
        XCTAssertTrue(firstValue === image && duplicateValue === image)
        XCTAssertNil(cancelledValue); XCTAssertEqual(source.started,[a,b])
        _ = await snapshots.capture(a); XCTAssertEqual(source.started.count,2,"Fresh cache avoids another request")
    }
    func testCompletedCaptureAfterPointerLeavesWarmsReturnHover() async throws {
        let source = Captures(), item = window(1), preview = PreviewController()
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { preview.hide(animated:false); source.finishAll() }
        try show(preview,[item],snapshots); await settle()
        preview.cancelPreparation(); await settle()
        let image = NSImage(size:item.frame.size)
        source.finish(item.identity,image); await settle()
        XCTAssertNil(preview.panel,"Cancelled target must not appear late")
        XCTAssertTrue(snapshots.cached(item.identity) === image)
        try show(preview,[item],snapshots)
        XCTAssertNotNil(preview.panel,"Return hover reuses completed capture immediately")
        XCTAssertTrue(preview.cards.first?.image.image === image)
        XCTAssertEqual(source.started.count,1)
    }

    func testRetiredIdentityCannotBeRecachedByLateCompletion() async {
        let source = Captures(), id = window(1).identity
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        let task = Task { await snapshots.capture(id) }; await settle()
        snapshots.retain([])
        source.finish(id,NSImage(size:NSSize(width:100,height:80)))
        let result = await task.value; await settle()
        XCTAssertNil(result); XCTAssertNil(snapshots.cached(id))
    }
    func testMissingPermissionAndFailedMinimizedCaptureSettle() async throws {
        let preview = PreviewController()
        defer { preview.hide(animated:false) }
        let denied = SnapshotService(permission:{ false })
        try show(preview,[window(1)],denied)
        XCTAssertNotNil(preview.panel); XCTAssertFalse(preview.isPreparing)
        preview.hide(animated:false)
        var minimized = window(2); minimized.minimized = true
        try show(preview,[minimized],SnapshotService(captureImage:{ _ in nil },permission:{ true }))
        await settle()
        XCTAssertNotNil(preview.panel); XCTAssertFalse(preview.isPreparing)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,false)
    }
    func testGroupWaitsForVisibleCardsButNotOffscreenCards() async throws {
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController()
        let items = (1...100).map { window(UInt32($0)) }
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:NSSize(width:480,height:320)) },permission:{ true })
        let visible = PreviewController.firstViewport(items,screen:screen,snapshots:snapshots,height:180)
        XCTAssertGreaterThan(visible.count,0); XCTAssertLessThan(visible.count,items.count)
        defer { preview.hide(animated:false) }
        try show(preview,items,snapshots)
        for _ in 0..<20 where preview.panel == nil { await settle() }
        XCTAssertNotNil(preview.panel)
        for id in visible.map(\.identity) {
            XCTAssertNotNil(preview.cards.first { $0.identity == id }?.image.image)
        }
    }
    func testNativeColdCaptureIsReadyBeforePanelAppears() async throws {
        guard let evidence = ProcessInfo.processInfo.environment["TASKBAR_PREVIEW_READY_EVIDENCE"] else {
            throw XCTSkip("Opt-in native ScreenCaptureKit fixture")
        }
        _ = NSApplication.shared
        let owned = NSPanel(contentRect:NSRect(x:160,y:160,width:480,height:320),
                            styleMask:.borderless,backing:.buffered,defer:false)
        owned.hidesOnDeactivate = false
        owned.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        owned.backgroundColor = .systemRed; owned.isOpaque = true; owned.level = .floating
        owned.contentView = NSView(frame:NSRect(x:0,y:0,width:480,height:320))
        owned.orderFrontRegardless(); owned.displayIfNeeded(); CATransaction.flush()
        let preview = PreviewController(), native = SnapshotService(), gate = Captures()
        defer { preview.hide(animated:false); gate.finishAll(); owned.orderOut(nil) }
        XCTAssertTrue(native.permitted,"Native fixture requires Screen Recording access")
        let identity = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(owned.windowNumber))
        let item = TrackedWindow(identity:identity,appName:"Fixture",bundleID:"test.preview-ready",
                                 title:"Native first frame",frame:owned.frame,spaces:[],minimized:false,
                                 fullScreen:false,appHidden:false,focused:false)
        let service = SnapshotService(captureImage: { id in
            _ = await gate.capture(id)
            return await native.capture(id)
        },permission:{ true })
        try show(preview,[item],service)
        await settle()
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertNil(preview.panel,"No loading panel while the real capture is pending")
        gate.finish(item.identity,nil)
        let deadline = Date().addingTimeInterval(8)
        while preview.panel == nil && Date() < deadline { try await Task.sleep(nanoseconds:5_000_000) }
        let panel = try XCTUnwrap(preview.panel)
        let card = try XCTUnwrap(preview.cards.first)
        let image = try XCTUnwrap(card.image.image,"The first visible panel must already contain the native screenshot")
        XCTAssertTrue(card.badge.isHidden)
        let data = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:data))
        let center = try XCTUnwrap(bitmap.colorAt(x:bitmap.pixelsWide/2,y:bitmap.pixelsHigh/2)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(center.redComponent,0.7); XCTAssertLessThan(center.greenComponent,0.5)
        let folder = URL(fileURLWithPath:evidence)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try bitmap.representation(using:.png,properties:[:])?.write(to:folder.appendingPathComponent("native-source.png"))
        try await Task.sleep(nanoseconds:300_000_000)
        let panelID = WindowIdentity(pid:getpid(),launched:item.identity.launched,windowID:UInt32(panel.windowNumber))
        let captured = await native.capture(panelID)
        let shown = try XCTUnwrap(captured)
        let rendered = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(shown.tiffRepresentation)))
        try rendered.representation(using:.png,properties:[:])?.write(to:folder.appendingPathComponent("native-preview.png"))
        print("Native cold preview: withheld for 300 ms, real screenshot present at first observed panel, badge hidden")
    }

}
