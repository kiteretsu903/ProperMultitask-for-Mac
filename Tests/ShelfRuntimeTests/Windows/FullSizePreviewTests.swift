import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class FullSizePreviewTests: XCTestCase {
    @MainActor final class Captures {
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
                             title:"Full preview",frame:cg,spaces:[],minimized:false,appHidden:false,focused:false)
    }
    func settle() async { for _ in 0..<80 { await Task.yield() } }
    func testWaitsForSeparateFullQualityAndNeverPresentsThumbnail() async throws {
        let source = Captures(), item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
        defer { full.cancel(); source.finishAll() }
        let small = Task { await snapshots.capture(item.identity) }; await settle()
        let thumbnail = NSImage(size:CGSize(width:48,height:32))
        source.finish(.high,thumbnail); _ = await small.value
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        XCTAssertEqual(source.qualities,[.high,.native]); XCTAssertNil(full.panel); XCTAssertTrue(full.isPreparing)
        let image = NSImage(size:item.frame.size); source.finish(.native,image); await settle()
        let panel = try XCTUnwrap(full.panel)
        XCTAssertTrue((panel.contentView as? FullSizePreviewSurface)?.image === image)
        XCTAssertTrue(panel.ignoresMouseEvents); XCTAssertEqual(panel.level.rawValue,NSWindow.Level.popUpMenu.rawValue-1)
        XCTAssertEqual(panel.frame,FullSizePreviewController.screenFrame(item.frame,primaryHeight:DisplayState.primaryHeight))
        XCTAssertTrue(snapshots.cached(item.identity) === thumbnail)
        XCTAssertTrue(snapshots.cached(item.identity,quality:.native,fullSize:true,size:item.frame.size) === image)
    }

    func testControllerSuppressesFullSizeOnlyForFocusedVisibleWindowWhileGroupSiblingsSchedule() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.fullsize-controller-test."+UUID().uuidString
        let smallImage = NSImage(size:CGSize(width:48,height:32))
        var allowSmall = true
        var nativeImage: NSImage?
        var stageManagerEnabled = false
        let frontSize = CGSize(width:480,height:320)
        let snapshots = SnapshotService(
            captureImage:{ _, quality in quality == .native ? nativeImage : (allowSmall ? smallImage : nil) },
            permission:{ true },
            serverSize:{ _ in frontSize },
            stageManagerEnabled:{ stageManagerEnabled })
        let controller = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,
                                           readActiveSpaces:{ [:] },snapshotService:snapshots)
        let hostWindow = NSWindow(contentRect:NSRect(x:display.screen.frame.midX-60,y:display.screen.frame.minY+40,width:120,height:32),
                                  styleMask:[.borderless],backing:.buffered,defer:false)
        let button = TaskButton()
        button.frame = NSRect(x:0,y:0,width:120,height:32)
        hostWindow.contentView = button
        hostWindow.orderFrontRegardless()
        defer {
            snapshots.stopProtectedPreviews()
            controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
            controller.preview.hide(animated:false)
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel(); controller.admissionFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            hostWindow.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }

        func makeWindow(_ id: UInt32, focused: Bool, minimized: Bool, appHidden: Bool) throws -> TrackedWindow {
            var item = try window(id)
            item.focused = focused; item.minimized = minimized; item.appHidden = appHidden
            return item
        }
        let frontFocused = try makeWindow(1,focused:true,minimized:false,appHidden:false)
        let background = try makeWindow(2,focused:false,minimized:false,appHidden:false)
        let minimizedFocused = try makeWindow(3,focused:true,minimized:true,appHidden:false)
        let hiddenFocused = try makeWindow(4,focused:true,minimized:false,appHidden:true)
        let group = [frontFocused,background,minimizedFocused,hiddenFocused]

        for item in group { _ = await snapshots.capture(item.identity) }
        XCTAssertTrue(controller.acceptScan(WindowScan(
            windows:group,successfulPIDs:[42],runningPIDs:[42],activeSpaces:[:],confirmedClosed:[],
            serverWindowIDs:Set(group.map(\.identity.windowID)),fullscreenSurfaces:[],frontPID:42,presentingPID:nil),
            spaceRevision:controller.spaceRevision))

        controller.showPreview(group,button:button,display:display)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
        for _ in 0..<60 where controller.preview.isPresenting || controller.preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let panel = try XCTUnwrap(controller.preview.panel)
        panel.layoutIfNeeded()
        XCTAssertEqual(controller.preview.cards.map(\.identity),group.map(\.identity),"Thumbnail cards remain shown for all windows including frontmost focused")
        XCTAssertTrue(controller.preview.cards.allSatisfy { $0.thumbnail === smallImage })

        func alignCardUnderPointer(_ card: PreviewCard) throws {
            let rect = try XCTUnwrap(card.imageScreenRect)
            let point = CGPoint(x:rect.midX,y:rect.minY+12)
            let mouse = NSEvent.mouseLocation
            panel.setFrameOrigin(NSPoint(x:panel.frame.origin.x+mouse.x-point.x,
                                         y:panel.frame.origin.y+mouse.y-point.y))
        }

        let focusedCard = try XCTUnwrap(controller.preview.cards.first(where:{ $0.identity == frontFocused.identity }))
        controller.preview.fullSizeHover?(focusedCard,frontFocused,true)
        XCTAssertNil(controller.preview.fullSize.identity,"Frontmost focused visible window must suppress FullSizePreview")
        XCTAssertFalse(controller.preview.fullSize.isPreparing)

        // Hovering the frontmost focused visible card still suppresses FullSizePreview even
        // under Stage Manager protection, without seeding full-size 1:1 protected copies.
        controller.preview.hide(animated:false)
        allowSmall = false
        nativeImage = NSImage(size:frontFocused.frame.size)
        stageManagerEnabled = true
        snapshots.stageManagerProtection = true
        snapshots.beginPreviewSession()
        XCTAssertTrue(snapshots.protectionActive)
        XCTAssertEqual(snapshots.protectedPreviewCount,0)

        controller.showPreview([frontFocused],button:button,display:display)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
        for _ in 0..<60 where controller.preview.isPreparing || controller.preview.isPresenting || controller.preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let stagePanel = try XCTUnwrap(controller.preview.panel)
        stagePanel.layoutIfNeeded()
        let stageFocusedCard = try XCTUnwrap(controller.preview.cards.first)
        controller.preview.fullSizeHover?(stageFocusedCard,frontFocused,true)
        XCTAssertNil(controller.preview.fullSize.identity)
        XCTAssertFalse(controller.preview.fullSize.isPreparing)
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertNil(controller.preview.fullSize.identity)
        XCTAssertEqual(snapshots.protectedPreviewCount,0)
        XCTAssertNil(snapshots.cached(frontFocused.identity,quality:.native,fullSize:true,size:frontFocused.frame.size))

        try XCTSkipIf(NSEvent.pressedMouseButtons != 0,"Requires unpressed mouse buttons for pointer-aligned sibling hover")
        stageManagerEnabled = false
        allowSmall = true
        controller.preview.hide(animated:false)
        controller.showPreview(group,button:button,display:display)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
        for _ in 0..<60 where controller.preview.isPresenting || controller.preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let groupPanel = try XCTUnwrap(controller.preview.panel)
        groupPanel.layoutIfNeeded()
        func alignGroupCardUnderPointer(_ card: PreviewCard) throws {
            let rect = try XCTUnwrap(card.imageScreenRect)
            let point = CGPoint(x:rect.midX,y:rect.minY+12)
            let mouse = NSEvent.mouseLocation
            groupPanel.setFrameOrigin(NSPoint(x:groupPanel.frame.origin.x+mouse.x-point.x,
                                              y:groupPanel.frame.origin.y+mouse.y-point.y))
        }
        let alignedFocused = try XCTUnwrap(controller.preview.cards.first(where:{ $0.identity == frontFocused.identity }))
        try alignGroupCardUnderPointer(alignedFocused)
        XCTAssertTrue(alignedFocused.pointerInside)
        // Background, minimized, and hidden siblings in the same group still schedule FullSizePreview.
        for target in [background,minimizedFocused,hiddenFocused] {
            let card = try XCTUnwrap(controller.preview.cards.first(where:{ $0.identity == target.identity }))
            try alignGroupCardUnderPointer(card)
            XCTAssertTrue(card.pointerInside,"Card \(target.identity.windowID) should align under pointer")
            controller.preview.fullSizeHover?(card,target,true)
            XCTAssertEqual(controller.preview.fullSize.identity,target.identity)
            XCTAssertTrue(controller.preview.fullSize.isPreparing)
        }
        // Moving onto the focused card cancels a non-held FullSizePreview.
        try alignGroupCardUnderPointer(alignedFocused)
        controller.preview.fullSizeHover?(alignedFocused,frontFocused,true)
        XCTAssertNil(controller.preview.fullSize.identity)
        XCTAssertFalse(controller.preview.fullSize.isPreparing)
    }

    func testFullSizeBackdropAndLiveRefreshLifecycle() async throws {
        let activeItem = try window(51)
        let heldItem = try window(52)
        var restoredItem = try window(53); restoredItem.minimized = true
        var minimizedItem = try window(54); minimizedItem.minimized = true
        let invalidItem = try window(55)

        let firstImage = NSImage(size: activeItem.frame.size)
        let secondImage = NSImage(size: activeItem.frame.size)
        var images: [WindowIdentity: NSImage] = [
            activeItem.identity: firstImage,
            heldItem.identity: firstImage,
            restoredItem.identity: firstImage,
            minimizedItem.identity: firstImage,
            invalidItem.identity: firstImage,
        ]
        var counts: [WindowIdentity: Int] = [:]
        let snapshots = SnapshotService(captureImage: { id, _ in
            counts[id, default: 0] += 1
            return images[id]
        }, permission: { true }, stageManagerEnabled: { false })

        let fullActive = FullSizePreviewController()
        let fullHeld = FullSizePreviewController()
        let fullRestored = FullSizePreviewController()
        let fullMinimized = FullSizePreviewController()
        let fullInvalid = FullSizePreviewController()
        defer {
            fullActive.cancel(animated: false)
            fullHeld.cancel(animated: false)
            fullRestored.cancel(animated: false)
            fullMinimized.cancel(animated: false)
            fullInvalid.cancel(animated: false)
        }

        var restoredState = restoredItem
        var invalidState = invalidItem
        var minimizedResolveCalls = 0

        fullActive.schedule(activeItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: true, hovered: { true }, resolve: { activeItem })
        fullHeld.schedule(heldItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: false, hovered: { true }, resolve: { heldItem })
        fullRestored.schedule(restoredItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: false, hovered: { true }, resolve: { restoredState })
        fullMinimized.schedule(minimizedItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: false, hovered: { true }, resolve: {
            minimizedResolveCalls += 1
            return minimizedItem
        })
        fullInvalid.schedule(invalidItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: false, hovered: { true }, resolve: { invalidState })
        await settle()

        let activePanel = try XCTUnwrap(fullActive.panel)
        let activeSurface = try XCTUnwrap(activePanel.contentView as? FullSizePreviewSurface)
        let heldPanel = try XCTUnwrap(fullHeld.panel)
        let heldSurface = try XCTUnwrap(heldPanel.contentView as? FullSizePreviewSurface)
        let restoredSurface = try XCTUnwrap(fullRestored.panel?.contentView as? FullSizePreviewSurface)
        XCTAssertTrue(activeSurface.image === firstImage)

        // Backdrop behavioral invariants: covers every screen, stays below taskbar and preview, passes clicks through, softly dims without obscuring.
        XCTAssertEqual(fullActive.backdropPanels.count, NSScreen.screens.count)
        for screen in NSScreen.screens {
            XCTAssertTrue(fullActive.backdropPanels.contains { $0.frame.equalTo(screen.frame) }, "Backdrop must cover every display")
        }
        for veil in fullActive.backdropPanels {
            XCTAssertTrue(veil.ignoresMouseEvents)
            XCTAssertGreaterThan(veil.level.rawValue, NSWindow.Level.normal.rawValue)
            XCTAssertLessThan(veil.level.rawValue, NSWindow.Level.floating.rawValue)
            XCTAssertLessThan(veil.level.rawValue, activePanel.level.rawValue)
            let scrimAlpha = try XCTUnwrap(veil.contentView?.layer?.backgroundColor?.alpha)
            XCTAssertGreaterThan(scrimAlpha, 0)
            XCTAssertLessThan(scrimAlpha, 0.5)
        }
        XCTAssertTrue(fullHeld.backdropPanels.isEmpty, "Disabling backdrop must create no backdrop panels")

        // Sync minimized inventory so periodic checks skip AX resolution entirely while minimized.
        fullMinimized.syncWindows([minimizedItem.identity: minimizedItem])
        let resolveCountBeforeTick = minimizedResolveCalls

        // Prepare live-refresh transitions before the real 5s tick fires.
        restoredState.minimized = false
        fullRestored.syncWindows([restoredState.identity: restoredState])
        invalidState.frame = CGRect(x: 100, y: 100, width: .nan, height: 1e20)
        images[activeItem.identity] = secondImage
        images[heldItem.identity] = secondImage
        images[restoredItem.identity] = secondImage
        images[invalidItem.identity] = secondImage
        let beforeTick = counts

        // Hold for selection right before the 5s tick so the 2s hold deadline spans the actual refresh tick.
        try await Task.sleep(for: .milliseconds(4200))
        XCTAssertTrue(fullHeld.holdForSelection(heldItem.identity))

        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline && (activeSurface.image !== secondImage || restoredSurface.image !== secondImage) {
            try await Task.sleep(for: .milliseconds(50))
        }
        await settle()

        XCTAssertTrue(fullActive.panel === activePanel, "Live refresh must update surface in place")
        XCTAssertTrue(activeSurface.image === secondImage)
        XCTAssertTrue(restoredSurface.image === secondImage, "Restoring a minimized window must resume live refresh")
        XCTAssertTrue(fullHeld.panel === heldPanel, "Held panel must still be open across the refresh tick")
        XCTAssertTrue(fullHeld.selectionHeld)
        XCTAssertEqual(counts[heldItem.identity, default: 0], beforeTick[heldItem.identity, default: 0], "Selection hold must pause live refresh")
        XCTAssertTrue(heldSurface.image === firstImage)
        XCTAssertEqual(minimizedResolveCalls, resolveCountBeforeTick, "Minimized full-size preview must skip AX resolution on tick")
        XCTAssertEqual(counts[minimizedItem.identity, default: 0], beforeTick[minimizedItem.identity, default: 0], "Minimized full-size preview must not poll")
        XCTAssertEqual(counts[invalidItem.identity, default: 0], beforeTick[invalidItem.identity, default: 0], "Nonfinite/out-of-range AX dimensions must be rejected before capture")

        // Cancel tears down backdrop panels cleanly.
        let veils = fullActive.backdropPanels
        fullActive.cancel(animated: false)
        XCTAssertTrue(fullActive.backdropPanels.isEmpty)
        XCTAssertTrue(veils.allSatisfy { !$0.isVisible })

        let suite = "app.mactaskbar.backdrop-setting-test." + UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(settings.previewFullBackdrop)
        settings.previewFullBackdrop = false
        XCTAssertFalse(settings.previewFullBackdrop)
    }

    func testActivationHandoffMasksBackdropDropsShadowAndYieldsForMinimizedRestore() async throws {
        let normalItem = try window(61)
        var minimizedItem = try window(62); minimizedItem.minimized = true
        let image = NSImage(size: normalItem.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })

        // Option 1A: non-minimized activation cuts out target rect from backdrop, drops preview shadow, and orders panel out cleanly.
        let full = FullSizePreviewController()
        defer { full.cancel(animated: false) }
        full.schedule(normalItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: true, hovered: { true }, resolve: { normalItem })
        await settle()
        let panel = try XCTUnwrap(full.panel)
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline && (panel.alphaValue < 0.99 || full.backdropPanels.contains { $0.alphaValue < 0.99 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let targetVeil = try XCTUnwrap(full.backdropPanels.first { $0.frame.intersects(panel.frame) })
        XCTAssertNil(targetVeil.contentView?.layer?.mask, "Hover backdrop must stay uniform before activation")
        XCTAssertTrue(panel.hasShadow)

        var ready = false
        let token = full.beginActivation(normalItem.identity, smoothTransition: true) { ready }
        XCTAssertNotNil(token)
        XCTAssertTrue(full.isActivating(normalItem.identity))
        XCTAssertTrue(panel.hasShadow, "Keep preview shadow until real window is confirmed on top")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let mask = try XCTUnwrap(targetVeil.contentView?.layer?.mask as? CAShapeLayer)
            XCTAssertEqual(mask.fillRule, .evenOdd)
            let hole = panel.frame.offsetBy(dx: -targetVeil.frame.minX, dy: -targetVeil.frame.minY)
            let center = CGPoint(x: hole.midX, y: hole.midY)
            let outside = CGPoint(x: targetVeil.contentView!.bounds.minX + 2, y: targetVeil.contentView!.bounds.minY + 2)
            XCTAssertFalse(try XCTUnwrap(mask.path).contains(center, using: .evenOdd), "Target window region must be excluded from dim backdrop")
            if !hole.contains(outside) {
                XCTAssertTrue(try XCTUnwrap(mask.path).contains(outside, using: .evenOdd), "Surrounding screen must remain dimmed while fading out")
            }
        }

        ready = true
        let handoffDeadline = Date().addingTimeInterval(0.5)
        while Date() < handoffDeadline && full.panel != nil {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertNil(full.panel)
        XCTAssertFalse(panel.isVisible, "Preview panel must hand off directly without lingering in retiring")
        XCTAssertFalse(full.retiring.contains { $0 === panel })
        XCTAssertFalse(panel.hasShadow, "Preview shadow must clear once real window is confirmed on top")
        XCTAssertTrue(full.backdropPanels.isEmpty)

        // Clicking during a partial entrance fade retires the preview instead of freezing it translucent.
        full.schedule(normalItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: true, hovered: { true }, resolve: { normalItem })
        await settle()
        let partialPanel = try XCTUnwrap(full.panel)
        partialPanel.alphaValue = 0.4
        XCTAssertNil(full.beginActivation(normalItem.identity, smoothTransition: true) { false })
        XCTAssertFalse(full.isActivating(normalItem.identity))
        XCTAssertNil(full.panel)
        XCTAssertTrue(full.backdropPanels.isEmpty)
        let partialDeadline = Date().addingTimeInterval(0.3)
        while Date() < partialDeadline && partialPanel.isVisible {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(partialPanel.isVisible)

        // Option 2A: clicking a minimized window from preview yields immediately without entering activation hold.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.minimized-preview-restore." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [:] }, snapshotService: snapshots)
        defer {
            controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
            controller.preview.hide(animated: false)
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel(); controller.admissionFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        XCTAssertTrue(controller.acceptScan(WindowScan(
            windows: [minimizedItem], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [:], confirmedClosed: [],
            serverWindowIDs: [minimizedItem.identity.windowID], fullscreenSurfaces: [], frontPID: nil, presentingPID: nil),
            spaceRevision: controller.spaceRevision))
        controller.preview.fullSize.schedule(minimizedItem, snapshots: snapshots, quality: .native, delay: 0, backdrop: true, hovered: { true }, resolve: { minimizedItem })
        await settle()
        let minimizedPanel = try XCTUnwrap(controller.preview.fullSize.panel)
        controller.activateFromPreview(minimizedItem)
        XCTAssertFalse(controller.preview.fullSize.isActivating(minimizedItem.identity), "Minimized restore must not hold FullSizePreview over native unminimize animation")
        XCTAssertNil(controller.preview.fullSize.panel)
        XCTAssertTrue(controller.preview.fullSize.backdropPanels.isEmpty)
        let retireDeadline = Date().addingTimeInterval(0.3)
        while Date() < retireDeadline && minimizedPanel.isVisible {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(minimizedPanel.isVisible)
    }

}
