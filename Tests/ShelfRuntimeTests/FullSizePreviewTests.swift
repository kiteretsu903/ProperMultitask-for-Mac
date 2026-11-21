import AppKit
import XCTest
import ScreenCaptureKit
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class FullSizePreviewTests: XCTestCase {
    final class Captures {
        var qualities: [PreviewCaptureQuality] = []
        var pending: [PreviewCaptureQuality:CheckedContinuation<NSImage?,Never>] = [:]
        func capture(_ id: WindowIdentity, _ quality: PreviewCaptureQuality) async -> NSImage? {
            qualities.append(quality)
            return await withCheckedContinuation { pending[quality] = $0 }
        }
        func finish(_ quality: PreviewCaptureQuality, _ image: NSImage?) { pending.removeValue(forKey:quality)?.resume(returning:image) }
        func finishAll() { let values = pending.values; pending.removeAll(); for value in values { value.resume(returning:nil) } }
    }
    func window(_ id: UInt32 = 1) throws -> TrackedWindow {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let ns = CGRect(x:screen.frame.minX+100,y:screen.frame.minY+200,width:480,height:320)
        let cg = CGRect(x:ns.minX,y:DisplayState.primaryHeight-ns.maxY,width:ns.width,height:ns.height)
        return TrackedWindow(identity:.init(pid:42,launched:1,windowID:id),appName:"Fixture",bundleID:"test.full-preview",
                             title:"Full preview",frame:cg,spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
    }
    func settle() async { for _ in 0..<80 { await Task.yield() } }
    func testWaitsForSeparateFullQualityAndNeverPresentsThumbnail() async throws {
        let source = Captures(), item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureQualityImage:source.capture,permission:{ true })
        defer { full.cancel(); source.finishAll() }
        let small = Task { await snapshots.capture(item.identity) }; await settle()
        let thumbnail = NSImage(size:CGSize(width:48,height:32))
        source.finish(.high,thumbnail); _ = await small.value
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        XCTAssertEqual(source.qualities,[.high,.native]); XCTAssertNil(full.panel); XCTAssertTrue(full.isPreparing)
        let image = NSImage(size:item.frame.size); source.finish(.native,image); await settle()
        let panel = try XCTUnwrap(full.panel)
        XCTAssertTrue((panel.contentView as? NSImageView)?.image === image)
        XCTAssertTrue(panel.ignoresMouseEvents); XCTAssertEqual(panel.level.rawValue,NSWindow.Level.popUpMenu.rawValue-1)
        XCTAssertEqual(panel.frame,FullSizePreviewController.screenFrame(item.frame,primaryHeight:DisplayState.primaryHeight))
        XCTAssertTrue(snapshots.cached(item.identity) === thumbnail)
        XCTAssertTrue(snapshots.cached(item.identity,quality:.native,fullSize:true,size:item.frame.size) === image)
    }
    func testDelayAndLateCompletionCannotResurrectCancelledHover() async throws {
        let source = Captures(), item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureQualityImage:source.capture,permission:{ true })
        defer { full.cancel(); source.finishAll() }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0.1,hovered:{ true },resolve:{ item })
        await settle(); XCTAssertTrue(source.qualities.isEmpty)
        full.cancel(); try await Task.sleep(nanoseconds:130_000_000)
        XCTAssertTrue(source.qualities.isEmpty)
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle(); full.cancel()
        source.finish(.native,NSImage(size:item.frame.size)); await settle()
        XCTAssertNil(full.panel); XCTAssertNil(full.identity)
    }
    func testOldExitCannotCancelReplacementAndInvalidIdentityNeverShows() async throws {
        let full = FullSizePreviewController(), a = try window(), b = try window(2)
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:a.frame.size) },permission:{ true })
        defer { full.cancel() }
        full.schedule(a,snapshots:snapshots,quality:.native,delay:0.2,hovered:{ true },resolve:{ a })
        full.schedule(b,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ b })
        full.cancel(for:a.identity); await settle()
        XCTAssertEqual(full.identity,b.identity); XCTAssertNotNil(full.panel)
        full.schedule(a,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ nil }); await settle()
        XCTAssertNil(full.panel); XCTAssertFalse(full.isPreparing)
    }
    func testExpirationRequiresNewFullCaptureAndFailureDoesNotUseOldOrSmallImage() async throws {
        var date = Date(timeIntervalSince1970:100), count = 0
        let item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in count += 1; return count == 1 ? NSImage(size:item.frame.size) : nil },permission:{ true },now:{ date })
        snapshots.cacheLifespan = 30
        _ = await snapshots.capture(item.identity,quality:.native,fullSize:true,size:item.frame.size)
        date = date.addingTimeInterval(31)
        defer { full.cancel() }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item }); await settle()
        XCTAssertEqual(count,2); XCTAssertNil(full.panel)
    }
    func testMinimizedColdCaptureAndMatchingStaleFallbackNeverUseThumbnail() async throws {
        var date = Date(timeIntervalSince1970:100), count = 0
        var item = try window(); item.minimized = true
        let image = NSImage(size:item.frame.size), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in count += 1; return count <= 2 ? image : nil },permission:{ true },now:{ date })
        defer { full.cancel(animated:false) }
        _ = await snapshots.capture(item.identity)
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item }); await settle()
        XCTAssertEqual(count,2,"A minimized cache miss must attempt a separate high-resolution capture")
        XCTAssertTrue((full.panel?.contentView as? NSImageView)?.image === image)
        full.cancel(animated:false); date += 31
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item }); await settle()
        XCTAssertEqual(count,3)
        XCTAssertTrue((full.panel?.contentView as? NSImageView)?.image === image,"Use the compatible full-size cache if native capture fails")
        full.cancel(animated:false)
        full.schedule(item,snapshots:snapshots,quality:.retina,delay:0,hovered:{ true },resolve:{ item }); await settle()
        XCTAssertNil(full.panel,"A thumbnail or a different full-size specification is not a fallback")
        XCTAssertTrue(snapshots.cached(item.identity,quality:.native,fullSize:true,size:item.frame.size) === image,
                      "A failed replacement capture must preserve the previous full-size image")
    }
    func testHiddenColdCaptureCancelledCompletionDoesNotResurrectPanel() async throws {
        let source = Captures(); var item = try window(); item.appHidden = true
        let snapshots = SnapshotService(captureQualityImage:source.capture,permission:{ true }), full = FullSizePreviewController()
        defer { full.cancel(animated:false); source.finishAll() }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item }); await settle()
        XCTAssertEqual(source.qualities,[.native])
        full.cancel(animated:false); source.finish(.native,NSImage(size:item.frame.size)); await settle()
        snapshots.releaseUnusedImages()
        XCTAssertNil(full.panel); XCTAssertEqual(snapshots.cachedBytes,0,"Cancelled hover must release its cache protection")
    }
    func testOpeningSettingsClosesPreviewAndReleasesItsCacheProtection() async throws {
        let suite = "app.mactaskbar.settings-preview-test."+UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let item = try window()
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true },stageManagerEnabled:{ false })
        let controller = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true,snapshotService:snapshots)
        defer {
            controller.settingsWindow?.window.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        controller.preview.fullSize.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        let panel = try XCTUnwrap(controller.preview.fullSize.panel)
        controller.showSettings(page:.previews)
        XCTAssertNil(controller.preview.fullSize.panel); XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(controller.settingsWindow?.window.isVisible == true)
        snapshots.releaseUnusedImages(); XCTAssertEqual(snapshots.cachedBytes,0)
    }
    func testWindowMenuDismissesBothPreviewWindowsBeforeItOpens() async throws {
        let suite="app.mactaskbar.context-preview-test."+UUID().uuidString
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let item=try window()
        let display=try XCTUnwrap(DisplayState.read().first { $0.geometry.frame.intersects(item.frame) })
        let controller=TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true,
                                         readActiveSpaces:{ [:] },snapshotService:SnapshotService(permission:{ false }))
        controller.settings.allSpaces=true
        controller.displays=[display]; controller.windows=[item]
        let bar=controller.makePanel(display:display)
        controller.panels[display.geometry.id]=bar
        defer {
            controller.cancelPreviewHover(); controller.preview.hide(animated:false)
            controller.previewDismissTimer?.invalidate(); bar.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        controller.renderPanel(bar,on:display,space:nil)
        let button=try XCTUnwrap(bar.buttons.first)
        let frame=controller.screenRect(button)
        let point=NSPoint(x:frame.midX,y:frame.midY)
        controller.previewPointerLocation={ point }
        controller.showPreview([item],button:button,display:display)
        let thumbnail=try XCTUnwrap(controller.preview.panel)
        let snapshots=SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true },
                                      stageManagerEnabled:{ false })
        controller.preview.fullSize.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        let full=try XCTUnwrap(controller.preview.fullSize.panel)
        controller.scheduleHoverPreview([item],button:button,display:display)
        let pending=try XCTUnwrap(controller.hover)

        let menu=try XCTUnwrap(button.context?())
        XCTAssertTrue(menu.items.contains { $0.title == "Activate" })
        XCTAssertFalse(thumbnail.isVisible)
        XCTAssertFalse(full.isVisible)
        XCTAssertTrue(pending.isCancelled)
        controller.scheduleHoverPreview([item],button:button,display:display)
        XCTAssertNil(controller.hover)
        XCTAssertTrue(controller.isPreviewHoverSuppressed(button:button,displayID:display.geometry.id,at:point))
    }
    func testCacheSpecificationsExpiryZeroAndMemoryBound() async throws {
        var date = Date(timeIntervalSince1970:100), count = 0
        let id = try window().identity
        let snapshots = SnapshotService(captureQualityImage:{ _,_ in count += 1; return NSImage(size:CGSize(width:100,height:100)) },permission:{ true },now:{ date })
        snapshots.cacheLifespan = 30
        _ = await snapshots.capture(id); _ = await snapshots.capture(id)
        XCTAssertEqual(count,1)
        _ = await snapshots.capture(id,quality:.high,fullSize:true)
        XCTAssertEqual(count,2,"Same quality still has separate thumbnail/full-size ownership")
        _ = await snapshots.capture(id,quality:.native,fullSize:true); XCTAssertEqual(count,3)
        date = date.addingTimeInterval(31)
        _ = await snapshots.capture(id); XCTAssertEqual(count,4)
        snapshots.cacheLifespan = 0
        _ = await snapshots.capture(id); _ = await snapshots.capture(id); XCTAssertEqual(count,6)
        snapshots.maximumCacheBytes = 10; snapshots.trimCache()
        XCTAssertLessThanOrEqual(snapshots.cachedBytes,10)
        XCTAssertNil(snapshots.cached(id)); snapshots.retain([])
    }
    func testEscapeSuppressionEndsWithParentSessionAndRepeatedCyclesReuseOnlyFullCapture() async throws {
        let item = try window(), full = FullSizePreviewController()
        var count = 0
        let snapshots = SnapshotService(captureImage:{ _ in count += 1; return NSImage(size:item.frame.size) },permission:{ true })
        defer { full.reset() }
        func show() { full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item }) }
        show(); await settle(); XCTAssertNotNil(full.panel)
        full.escape(); show(); await settle(); XCTAssertNil(full.panel)
        full.reset()
        for _ in 0..<20 {
            show(); await settle(); XCTAssertNotNil(full.panel)
            full.reset(); XCTAssertNil(full.panel); XCTAssertNil(full.identity); XCTAssertFalse(full.isPreparing)
        }
        XCTAssertEqual(count,1)
        XCTAssertNil(snapshots.cached(item.identity),"Repeated full-size previews must not populate the thumbnail cache")
    }
    func testQualityPixelsSettingsAndNegativeMonitorCoordinates() {
        XCTAssertEqual(PreviewCaptureQuality.high.pixels(for:CGSize(width:400,height:1200),scale:2),CGSize(width:320,height:960))
        XCTAssertEqual(PreviewCaptureQuality.native.pixels(for:CGSize(width:400,height:1200),scale:2),CGSize(width:800,height:2400))
        XCTAssertEqual(FullSizePreviewController.screenFrame(CGRect(x:-600,y:-900,width:400,height:300),primaryHeight:1000),CGRect(x:-600,y:1600,width:400,height:300))
        let suite = "test.full-preview."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(settings.previewSmallQuality,.high); XCTAssertEqual(settings.previewFullQuality,.native)
        XCTAssertEqual(settings.previewCacheLifespan,30); XCTAssertEqual(settings.previewFullDelay,1500)
        settings.previewFullDelay = .nan; XCTAssertEqual(settings.previewFullDelay,1500)
        settings.previewCacheLifespan = 90; XCTAssertEqual(settings.previewCacheLifespan,60)
        settings.previewSmallQuality = .low; settings.previewFullQuality = .retina
        XCTAssertEqual(settings.previewSmallQuality,.low); XCTAssertEqual(settings.previewFullQuality,.retina)
    }
    func testNativeCaptureSpecificationsAndFullPanelProof() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TASKBAR_FULL_PREVIEW_PROOF"] else { throw XCTSkip("Opt-in native capture proof") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let frame = CGRect(x:screen.frame.minX+80,y:screen.frame.minY+150,width:560,height:360)
        let source = NSWindow(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        source.title = "Full preview capture fixture"
        let view = NSView(frame:NSRect(origin:.zero,size:frame.size)); view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(srgbRed:0.12,green:0.42,blue:0.73,alpha:1).cgColor
        let label = NSTextField(labelWithString:"FULL SIZE · NATIVE CAPTURE")
        label.font = .systemFont(ofSize:30,weight:.bold); label.textColor = .white
        label.frame = CGRect(x:20,y:130,width:520,height:70); view.addSubview(label)
        source.contentView = view; source.orderFrontRegardless()
        let full = FullSizePreviewController(), snapshots = SnapshotService()
        defer { full.cancel(); source.orderOut(nil) }
        XCTAssertTrue(snapshots.permitted,"Screen recording permission must already be granted")
        var item = try window(); item.identity = .init(pid:getpid(),launched:1,windowID:UInt32(source.windowNumber))
        item.frame = CGRect(x:frame.minX,y:DisplayState.primaryHeight-frame.maxY,width:frame.width,height:frame.height)
        let capturedSmall = await snapshots.capture(item.identity,quality:.thumbnail)
        let thumbnail = try XCTUnwrap(capturedSmall)
        let smallCG = try XCTUnwrap(thumbnail.cgImage(forProposedRect:nil,context:nil,hints:nil))
        XCTAssertEqual(max(smallCG.width,smallCG.height),320)
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0.05,hovered:{ true },resolve:{ item })
        for _ in 0..<500 {
            if full.panel != nil || !full.isPreparing { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let panel = try XCTUnwrap(full.panel)
        // Capture the settled rendering, after the intentionally short fade-in.
        try await Task.sleep(nanoseconds:180_000_000)
        let image = try XCTUnwrap((panel.contentView as? NSImageView)?.image)
        let largeCG = try XCTUnwrap(image.cgImage(forProposedRect:nil,context:nil,hints:nil))
        XCTAssertEqual(largeCG.width,Int(frame.width*screen.backingScaleFactor))
        XCTAssertEqual(largeCG.height,Int(frame.height*screen.backingScaleFactor))
        XCTAssertEqual(panel.frame,frame)
        let root = URL(fileURLWithPath:directory)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for (name,cg) in [("thumbnail",smallCG),("full-native",largeCG)] {
            try XCTUnwrap(NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])).write(to:root.appendingPathComponent(name+".png"))
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let capturedPanel = try XCTUnwrap(content.windows.first { $0.windowID == UInt32(panel.windowNumber) })
        let config = SCStreamConfiguration(); config.width = largeCG.width; config.height = largeCG.height
        config.showsCursor = false; config.ignoreShadowsSingleWindow = true
        if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
        let rendered = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:capturedPanel),configuration:config)
        try XCTUnwrap(NSBitmapImageRep(cgImage:rendered).representation(using:.png,properties:[:])).write(to:root.appendingPathComponent("full-panel-rendered.png"))
        full.escape(); XCTAssertNil(full.panel)
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item }); await settle()
        XCTAssertNil(full.panel,"Escape remains effective until pointer leaves the card")
        full.leave(item.identity)
    }

    func testFastFadeKeepsGeometryAndReversesFromCurrentAlpha() async throws {
        let item = try window(), full = FullSizePreviewController()
        full.reduceMotion = { false }
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        defer { full.reset(animated:false) }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        let panel = try XCTUnwrap(full.panel), frame = panel.frame
        try await Task.sleep(nanoseconds:60_000_000)
        let partial = panel.alphaValue
        XCTAssertGreaterThan(partial,0); XCTAssertLessThan(partial,1)
        full.cancel()
        XCTAssertNil(full.panel); XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue,partial,"Closing must start from the current fade-in alpha")
        try await Task.sleep(nanoseconds:40_000_000)
        XCTAssertLessThan(panel.alphaValue,partial); XCTAssertEqual(panel.frame,frame)
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertFalse(panel.isVisible); XCTAssertTrue(full.retiring.isEmpty)
        full.reduceMotion = { true }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        let immediate = try XCTUnwrap(full.panel)
        XCTAssertEqual(immediate.alphaValue,1)
        full.cancel(); XCTAssertFalse(immediate.isVisible); XCTAssertTrue(full.retiring.isEmpty)
    }

    func testDisabledSmoothTransitionRemovesImageImmediatelyWithoutReadinessQuery() async throws {
        let item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        var queries = 0
        defer { full.reset(animated:false) }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle(); let panel = try XCTUnwrap(full.panel)
        XCTAssertTrue(full.holdForSelection(item.identity))
        let token = full.beginActivation(item.identity,smoothTransition:false) { queries += 1; return false }
        XCTAssertNil(token); XCTAssertNil(full.panel); XCTAssertNil(full.identity)
        XCTAssertFalse(panel.isVisible); XCTAssertTrue(full.retiring.isEmpty); XCTAssertFalse(full.selectionHeld)
        await settle(); XCTAssertEqual(queries,0,"Disabled transitions must not wait for target readiness")
    }

    func testButtonStatePollingBeforeMouseEventsCannotRetireSelectionImage() async throws {
        let item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        var pressed = false
        full.mousePressed = { pressed }
        defer { full.reset(animated:false) }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle(); let panel = try XCTUnwrap(full.panel)
        try await Task.sleep(for:.milliseconds(180))
        // WindowServer reports the press before the local mouseDown arrives.
        pressed = true
        try await Task.sleep(for:.milliseconds(70))
        XCTAssertTrue(full.panel === panel); XCTAssertEqual(panel.alphaValue,1)
        XCTAssertTrue(full.selectionHeld)
        XCTAssertTrue(full.holdForSelection(item.identity))
        // Likewise, mouseUp can still be queued when the timer sees release.
        pressed = false; full.leave(item.identity)
        try await Task.sleep(for:.milliseconds(70))
        XCTAssertTrue(full.panel === panel); XCTAssertEqual(panel.alphaValue,1)
        _ = try XCTUnwrap(full.beginActivation(item.identity,ready:{ true }))
        try await Task.sleep(for:.milliseconds(180))
        XCTAssertNil(full.panel); XCTAssertTrue(full.retiring.isEmpty); XCTAssertFalse(panel.isVisible)
    }

    func testSelectionHoldsImageUntilTargetIsReadyAndThenRetires() async throws {
        let item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        var hovered = true, pressed = false, ready = false
        full.mousePressed = { pressed }
        defer { full.reset(animated:false) }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ hovered },resolve:{ item })
        await settle(); let panel = try XCTUnwrap(full.panel)
        try await Task.sleep(for:.milliseconds(180))
        pressed = true; hovered = false
        XCTAssertTrue(full.holdForSelection(item.identity))
        try await Task.sleep(for:.milliseconds(70))
        XCTAssertTrue(full.panel === panel); XCTAssertEqual(panel.alphaValue,1)
        pressed = false
        _ = try XCTUnwrap(full.beginActivation(item.identity,ready:{ ready }))
        full.leave(item.identity)
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertTrue(full.panel === panel,"Mouse exit and release must not remove the activation bridge")
        ready = true
        try await Task.sleep(for:.milliseconds(160))
        XCTAssertNil(full.panel); XCTAssertTrue(full.retiring.isEmpty); XCTAssertFalse(panel.isVisible)
    }

    func testActivationDeadlineRemovesImageEvenWhenReadinessNeverReturns() async throws {
        let item = try window(), full = FullSizePreviewController(animationFramesEnabled:false)
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        var query: CheckedContinuation<Bool,Never>?
        defer { query?.resume(returning:false); full.reset(animated:false) }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle(); let panel = try XCTUnwrap(full.panel)
        try await Task.sleep(for:.milliseconds(240))
        XCTAssertEqual(panel.alphaValue,1,"Missing display frames must still settle the fade-in")
        _ = try XCTUnwrap(full.beginActivation(item.identity,ready:{ await withCheckedContinuation { query = $0 } }))
        try await Task.sleep(for:.milliseconds(560))
        XCTAssertTrue(full.panel === panel,"Activation must remain visible beyond the former 500 ms deadline")
        try await Task.sleep(for:.milliseconds(2560))
        XCTAssertNil(full.panel); XCTAssertNil(full.identity); XCTAssertFalse(full.selectionHeld)
        XCTAssertTrue(full.retiring.isEmpty); XCTAssertFalse(panel.isVisible)
        query?.resume(returning:true); query = nil; await settle()
        XCTAssertNil(full.panel,"Late readiness must never revive an expired bridge")
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle(); let closing = try XCTUnwrap(full.panel)
        try await Task.sleep(for:.milliseconds(240))
        full.cancel(); XCTAssertTrue(closing.isVisible)
        try await Task.sleep(for:.milliseconds(180))
        XCTAssertFalse(closing.isVisible); XCTAssertTrue(full.retiring.isEmpty)
    }

    func testOldActivationFailureAndReadinessCannotDismissReplacement() async throws {
        let a = try window(), b = try window(2), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:a.frame.size) },permission:{ true })
        var query: CheckedContinuation<Bool,Never>?
        defer { query?.resume(returning:false); full.reset(animated:false) }
        full.schedule(a,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ a }); await settle()
        let old = try XCTUnwrap(full.beginActivation(a.identity,ready:{ await withCheckedContinuation { query = $0 } }))
        await settle()
        full.schedule(b,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ b }); await settle()
        let panel = try XCTUnwrap(full.panel)
        full.activationFailed(old); query?.resume(returning:true); query = nil
        try await Task.sleep(for:.milliseconds(550))
        XCTAssertTrue(full.panel === panel); XCTAssertEqual(full.identity,b.identity)
        let current = try XCTUnwrap(full.beginActivation(b.identity,ready:{ false }))
        full.activationFailed(current)
        XCTAssertNil(full.panel); XCTAssertFalse(panel.isVisible); XCTAssertTrue(full.retiring.isEmpty)
    }

    func testLostMouseUpCannotKeepSelectionImageForever() async throws {
        let item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:{ _ in NSImage(size:item.frame.size) },permission:{ true })
        full.mousePressed = { true }
        defer { full.reset(animated:false) }
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle(); let panel = try XCTUnwrap(full.panel)
        XCTAssertTrue(full.holdForSelection(item.identity))
        try await Task.sleep(for:.milliseconds(2150))
        XCTAssertNil(full.panel); XCTAssertNil(full.identity); XCTAssertFalse(full.selectionHeld)
        XCTAssertTrue(full.retiring.isEmpty); XCTAssertFalse(panel.isVisible)
    }

}
