import AppKit
import XCTest
import ScreenCaptureKit
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class StageManagerPreviewTests: XCTestCase {
    let identity=WindowIdentity(pid:42,launched:1,windowID:10)
    func tracked(_ id: WindowIdentity? = nil, focused: Bool = false) -> TrackedWindow {
        .init(identity:id ?? identity,appName:"Fixture",bundleID:"fixture",title:"Window",frame:CGRect(x:0,y:0,width:800,height:600),spaces:[1],minimized:false,fullScreen:false,appHidden:false,focused:focused)
    }
    func image(coverage: Double = 1, alpha: CGFloat = 1) throws -> NSImage {
        let c=try XCTUnwrap(CGContext(data:nil,width:256,height:256,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(gray:0,alpha:alpha)); c.fill(CGRect(x:0,y:0,width:256*coverage,height:256))
        return NSImage(cgImage:try XCTUnwrap(c.makeImage()),size:CGSize(width:800,height:600))
    }
    func testDefaultOnPreservesExplicitOffAndLogicalGeometryIgnoresOutputScale() {
        let suite="stage-manager-\(UUID().uuidString)", settings=Settings(suite:suite)
        defer { UserDefaults.standard.removePersistentDomain(forName:suite) }
        XCTAssertTrue(settings.previewStageManagerProtection)
        settings.previewStageManagerProtection=false
        XCTAssertFalse(Settings(suite:suite).previewStageManagerProtection,"Existing explicit Off must survive the new default")
        XCTAssertFalse(SnapshotService().protectionActive)
        let ax=CGSize(width:800,height:600)
        XCTAssertFalse(StageManagerPreviewGuard.hasNormalGeometry(server:CGSize(width:300,height:200),accessibility:ax))
        for server in [CGSize(width:720,height:540),ax,CGSize(width:900,height:700)] {
            XCTAssertTrue(StageManagerPreviewGuard.hasNormalGeometry(server:server,accessibility:ax))
        }
        for server in [nil,CGSize.zero,CGSize(width:719,height:600),CGSize(width:800,height:539),CGSize(width:560,height:420),CGSize(width:66,height:98),CGSize(width:CGFloat.nan,height:200),CGSize(width:CGFloat.infinity,height:200)] {
            XCTAssertFalse(StageManagerPreviewGuard.hasNormalGeometry(server:server,accessibility:ax))
        }
        XCTAssertFalse(StageManagerPreviewGuard.hasNormalGeometry(server:ax,accessibility:nil))
    }
    func testDisabledProtectionDoesNotEnforceGeometry() async throws {
        let good=try image(); var geometryCalls=0
        let service=SnapshotService(captureImage:{ _ in good },permission:{true},serverSize:{ _ in geometryCalls += 1; return CGSize(width:20,height:20) },stageManagerEnabled:{true})
        service.updateWindowStates([tracked()])
        let result=await service.capture(identity,fresh:true)
        XCTAssertTrue(result === good); XCTAssertEqual(geometryCalls,0)
        XCTAssertTrue(service.cached(identity) === good)
    }
    func testDisabledCaptureCannotBeInheritedAsVerifiedOnActivation() async throws {
        for fullSize in [false,true] {
            let good=try image(); var geometryCalls=0
            let service=SnapshotService(captureImage:{ _ in good },permission:{true},serverSize:{ _ in
                geometryCalls += 1; return CGSize(width:800,height:600)
            },stageManagerEnabled:{true})
            service.updateWindowStates([tracked()])
            let result=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(result === good); XCTAssertEqual(geometryCalls,0)
            service.stageManagerProtection=true
            XCTAssertEqual(service.cacheEntryCount,0); XCTAssertEqual(service.protectedPreviewCount,0)
        }
    }
    func testOrdinaryVerifiedPreviewsSurviveSystemActivationWithoutRefocusing() async throws {
        for fullSize in [false,true] {
            let good=try image(); var enabled=false, small=false, captures=0
            let service=SnapshotService(captureImage:{ _ in captures += 1; return good },permission:{true},
                serverSize:{ _ in small ? CGSize(width:20,height:20) : CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
            service.stageManagerProtection=true; service.updateWindowStates([tracked()])
            let ordinary=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(ordinary === good); XCTAssertFalse(service.protectionActive)
            XCTAssertEqual(service.protectedPreviewCount,0,"System Off retains only the ordinary cache")
            enabled=true; small=true; service.beginPreviewSession()
            XCTAssertEqual(service.protectedPreviewCount,1)
            service.clearCachedImages(); service.maximumCacheBytes=0; service.releaseUnusedImages()
            let inherited=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(inherited === good); XCTAssertEqual(captures,1,"No refocus or recapture is needed")
        }
    }
    func testOrdinaryUnverifiedGeometryCannotBecomeTrustedOnActivation() async throws {
        for failure in ["before","after"] {
            let candidate=try image()
            var enabled=false, reads=0
            let service=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in
                reads += 1
                return failure == "before" || (failure == "after" && reads == 2) ? nil : CGSize(width:800,height:600)
            },stageManagerEnabled:{enabled})
            service.stageManagerProtection=true; service.updateWindowStates([tracked()])
            let ordinary=await service.capture(identity,fresh:true)
            XCTAssertTrue(ordinary === candidate,"Ordinary display stays compatible when verification is unavailable")
            enabled=true; service.beginPreviewSession()
            XCTAssertEqual(service.cacheEntryCount,0); XCTAssertEqual(service.protectedPreviewCount,0)
        }
    }
    func testRejectedRefreshPreservesLastGoodIdentityAndOriginalFreshness() async throws {
        let good=try image(),bad=try image(coverage:0.01)
        var candidate=good, server=CGSize(width:800,height:600), captures=0, date=Date(timeIntervalSince1970:100)
        let service=SnapshotService(captureImage:{ _ in captures += 1; return candidate.cgImage(forProposedRect:nil,context:nil,hints:nil).flatMap { PreviewImageValidation.hasUsableImage($0) ? candidate : nil } },permission:{true},serverSize:{ _ in server },stageManagerEnabled:{true},now:{date})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        let first=await service.capture(identity,fresh:true); XCTAssertTrue(first === good)
        date += 40; server=CGSize(width:200,height:100)
        let mini=await service.capture(identity,fresh:true); XCTAssertTrue(mini === good); XCTAssertEqual(captures,1)
        XCTAssertFalse(service.isFresh(identity,quality:.high,fullSize:false),"Rejection must not renew the last good image's timestamp")
        server=CGSize(width:800,height:600); candidate=bad
        let sparse=await service.capture(identity,fresh:true); XCTAssertTrue(sparse === good)
        let noStale=await service.capture(identity,fresh:true,allowStale:false); XCTAssertNil(noStale)
        XCTAssertTrue(service.cached(identity) === good)
        service.maximumCacheBytes=0; XCTAssertNil(service.cached(identity)); XCTAssertEqual(service.cachedBytes,0)
        let preserved=await service.capture(identity,fresh:true); XCTAssertNotNil(preserved)
        XCTAssertEqual(service.protectedPreviewCount,1,"The protected image survives ordinary cache Off")
        XCTAssertTrue(service.placeholder(identity).contains("front once"))
        let reused=WindowIdentity(pid:42,launched:2,windowID:10)
        service.retain([reused]); XCTAssertEqual(service.placeholder(reused),"Preview unavailable"); XCTAssertEqual(service.placeholder(identity),"Preview unavailable")
    }
    func testMidCaptureTransitionCannotPublishAndFocusReturnForcesRefresh() async throws {
        let good=try image(); var server=CGSize(width:800,height:600), calls=0, moveDuringCapture=false
        let service=SnapshotService(captureImage:{ _ in calls += 1; if moveDuringCapture { server=CGSize(width:100,height:80) }; return good },permission:{true},serverSize:{ _ in server },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        _=await service.capture(identity); XCTAssertEqual(calls,1)
        moveDuringCapture=true
        let rejected=await service.capture(identity,fresh:true,allowStale:false); XCTAssertNil(rejected); XCTAssertEqual(calls,2)
        moveDuringCapture=false; server=CGSize(width:800,height:600)
        service.updateWindowStates([tracked(focused:true)])
        try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(calls,3,"Returning to front seeds a capture without requiring hover")
        _=await service.capture(identity); XCTAssertEqual(calls,3,"A seeded fresh image is reused")
        XCTAssertEqual(service.placeholder(identity),"Preview unavailable")
    }
    func testPolicyToggleRetiresOldRequestAndOnlyReusesGuardedCache() async throws {
        let captures=FullSizePreviewTests.Captures(); let good=try image()
        let service=SnapshotService(captureQualityImage:captures.capture,permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.updateWindowStates([tracked()])
        let pending=Task { await service.capture(identity,quality:.native,fullSize:true,size:CGSize(width:800,height:600)) }
        for _ in 0..<80 { await Task.yield() }
        service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        let cancelled=await pending.value; XCTAssertNil(cancelled)
        captures.finish(.native,good)
        for _ in 0..<80 { await Task.yield() }
        XCTAssertEqual(service.cacheEntryCount,0)
        var candidate:NSImage?=good
        let safe=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        safe.stageManagerProtection=true; safe.updateWindowStates([tracked()]); _=await safe.capture(identity)
        safe.stageManagerProtection=false; safe.stageManagerProtection=true
        XCTAssertTrue(safe.cached(identity) === good,"A known guarded capture survives toggling")
        XCTAssertEqual(safe.protectedPreviewCount,1,"Re-enabling must protect preserved guarded regular entries")
        safe.clearCachedImages(); XCTAssertEqual(safe.cacheEntryCount,0)
        safe.maximumCacheBytes=0; safe.releaseUnusedImages(); candidate=nil
        let restored=await safe.capture(identity)
        XCTAssertTrue(restored === good,"Off/on followed by Clear and pressure must not lose the known normal image")
    }
    func testBothThumbnailAndFullSizeShareGuardAndHint() async throws {
        let good=try image()
        let service=SnapshotService(captureQualityImage:{ _,_ in good },permission:{true},serverSize:{ _ in CGSize(width:20,height:20) },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        for full in [false,true] {
            let captured=await service.capture(identity,fresh:true,quality:.native,fullSize:full,size:full ? CGSize(width:800,height:600) : nil)
            XCTAssertNil(captured)
        }
        XCTAssertEqual(service.cacheEntryCount,0)
        let card=PreviewCard(window:tracked(),parked:false,status:service.placeholder(identity),style:.init(),size:CGSize(width:240,height:210),imageHeight:160)
        XCTAssertTrue(card.badge.stringValue.contains("front once"))
    }
    func testBringMissingWindowToFrontSeedsItWithoutHoverAndClearCancelsDebounce() async throws {
        let good=try image(); var captures=0
        let service=SnapshotService(captureImage:{ _ in captures += 1; return good },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked(focused:true)])
        XCTAssertNil(service.cached(identity)); try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(captures,1); XCTAssertTrue(service.cached(identity) === good)
        service.updateWindowStates([tracked()]); service.updateWindowStates([tracked(focused:true)])
        service.clearCachedImages(); try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(captures,1); XCTAssertNil(service.cached(identity),"Clear must also retire a delayed activation capture")
    }
    func testEmptyNativeResultHasHintAndNarrowCardsWrapIt() async {
        let service=SnapshotService(captureImage:{ _ in nil },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        let result=await service.capture(identity); XCTAssertNil(result)
        let card=PreviewCard(window:tracked(),parked:false,status:service.placeholder(identity),style:.init(),size:CGSize(width:132,height:210),imageHeight:160)
        XCTAssertTrue(card.badge.stringValue.contains("front once")); XCTAssertTrue(card.badge.cell?.wraps == true)
        XCTAssertEqual(card.badge.lineBreakMode,.byWordWrapping)
        XCTAssertLessThanOrEqual(card.badge.sizeThatFits(NSSize(width:96,height:1000)).height,44)
    }
    func testExpiredUnminimizedSidebarFullSizeStillPresentsLastGood() async throws {
        let good=try image(); var server=CGSize(width:800,height:600), date=Date(timeIntervalSince1970:100)
        let item=try FullSizePreviewTests().window(), full=FullSizePreviewController()
        defer { full.reset() }
        let service=SnapshotService(captureImage:{ _ in good },permission:{true},serverSize:{ _ in server },stageManagerEnabled:{true},now:{ date })
        service.stageManagerProtection=true; service.updateWindowStates([item])
        _=await service.capture(item.identity,quality:.native,fullSize:true,size:item.frame.size)
        date += 40; server=CGSize(width:50,height:30)
        full.schedule(item,snapshots:service,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        try await Task.sleep(for:.milliseconds(120))
        XCTAssertTrue((full.panel?.contentView as? NSImageView)?.image === good)
    }
    func testProtectedMemorySurvivesZeroBudgetExpiryClearAndPressure() async throws {
        let good=try image(); var candidate: NSImage?=good
        let service=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()]); service.maximumCacheBytes=0; service.cacheLifespan=0
        _=await service.capture(identity,fresh:true)
        XCTAssertEqual(service.cacheEntryCount,0); XCTAssertEqual(service.protectedPreviewCount,1)
        XCTAssertGreaterThan(service.protectedPreviewBytes,0)
        let reused=await service.capture(identity,fresh:true)
        XCTAssertTrue(try XCTUnwrap(reused) === good,"Protected cache reuses the original image without encoding or decoding")
        candidate=nil
        for clear in [false,true] {
            if clear { service.clearCachedImages() }
            service.releaseUnusedImages()
            let captured=await service.capture(identity,fresh:true)
            let fallback=try XCTUnwrap(captured)
            let cg=try XCTUnwrap(fallback.cgImage(forProposedRect:nil,context:nil,hints:nil))
            XCTAssertTrue(PreviewImageValidation.hasUsableImage(cg)); XCTAssertEqual(cg.width,256)
            XCTAssertEqual(fallback.size,good.size); XCTAssertEqual(service.cachedBytes,0)
        }
        let noFallback=await service.capture(identity,fresh:true,allowStale:false); XCTAssertNil(noFallback)
        candidate=nil
        let nilCapture=await service.capture(identity,fresh:true); XCTAssertNotNil(nilCapture)
        service.retain([]); XCTAssertEqual(service.protectedPreviewCount,0)
        let retired=await service.capture(identity,fresh:true); XCTAssertNil(retired)
    }
    func testProtectionOffClearsProtectedImagesAndDoesNotUpscaleThumbnailIntoFullSize() async throws {
        let good=try image(); var candidate: NSImage?=good
        let service=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()]); service.maximumCacheBytes=0
        _=await service.capture(identity,fresh:true)
        candidate=nil
        let full=await service.capture(identity,fresh:true,quality:.native,fullSize:true,size:CGSize(width:800,height:600))
        XCTAssertNil(full)
        candidate=good
        _=await service.capture(identity,fresh:true,quality:.native,fullSize:true,size:CGSize(width:800,height:600))
        XCTAssertEqual(service.protectedPreviewCount,2)
        _=await service.capture(identity,fresh:true,quality:.high,fullSize:true,size:CGSize(width:400,height:300))
        XCTAssertEqual(service.protectedPreviewCount,2,"One latest variant per class, not an unbounded size history")
        candidate=nil
        let changedSize=await service.capture(identity,fresh:true,quality:.native,fullSize:true,size:CGSize(width:800,height:600))
        XCTAssertNotNil(changedSize,"Full-size protected images survive quality and target-size changes")
        service.smallQuality = .low
        let changedQuality=await service.capture(identity,fresh:true)
        XCTAssertNotNil(changedQuality,"Thumbnail protected images survive quality changes")
        service.stageManagerProtection=false; XCTAssertEqual(service.protectedPreviewCount,0)
        candidate=nil; service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        let gone=await service.capture(identity,fresh:true); XCTAssertNil(gone)
    }
    func testOnDemandSystemGateReadsOncePerSessionAndDropsExceptionsWhenOff() async throws {
        let good=try image()
        var enabled=false, reads=0, geometries=0
        var candidate:NSImage?=good
        let service=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in geometries += 1; return CGSize(width:800,height:600) },stageManagerEnabled:{ reads += 1; return enabled })
        service.maximumCacheBytes=0; service.stageManagerProtection=true; service.updateWindowStates([tracked()])
        XCTAssertEqual(reads,1); XCTAssertFalse(service.protectionActive)
        service.beginPreviewSession(); XCTAssertEqual(reads,2)
        for _ in 0..<5 { _=await service.capture(identity,fresh:true) }
        XCTAssertEqual(reads,2); XCTAssertEqual(geometries,10); XCTAssertEqual(service.protectedPreviewCount,0)
        enabled=true; service.beginPreviewSession(); XCTAssertTrue(service.protectionActive)
        _=await service.capture(identity,fresh:true); XCTAssertEqual(service.protectedPreviewCount,1)
        candidate=nil
        let fallback=await service.capture(identity,fresh:true); XCTAssertNotNil(fallback)
        let before=reads
        enabled=false; service.beginPreviewSession()
        XCTAssertEqual(reads,before+1); XCTAssertFalse(service.protectionActive); XCTAssertEqual(service.protectedPreviewCount,0)
        let unguarded=await service.capture(identity,fresh:true); XCTAssertNil(unguarded)
        XCTAssertEqual(service.cachedBytes,0); XCTAssertEqual(reads,before+1)
    }
    func testUnknownGeometryPreservesTrustedImagesAndRecoversOnNextRequest() async throws {
        for fullSize in [false,true] {
            let good=try image(), replacement=try image(coverage:0.5)
            var server:CGSize?=nil, candidate=good, loseGeometryDuringCapture=false, captures=0
            let service=SnapshotService(captureImage:{ _ in
                captures += 1
                if loseGeometryDuringCapture { server=nil }
                return candidate
            },permission:{true},serverSize:{ _ in server },stageManagerEnabled:{true})
            service.stageManagerProtection=true; service.updateWindowStates([tracked()]); service.maximumCacheBytes=0
            let cold=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertNil(cold); XCTAssertEqual(captures,0); XCTAssertEqual(service.protectedPreviewCount,0)
            XCTAssertTrue(service.placeholder(identity).contains("front once"))
            server=CGSize(width:800,height:600)
            let first=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(first === good); XCTAssertEqual(captures,1)
            server=nil; candidate=replacement
            let missingBefore=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(missingBefore === good); XCTAssertEqual(captures,1)
            server=CGSize(width:800,height:600); loseGeometryDuringCapture=true
            let missingAfter=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(missingAfter === good); XCTAssertEqual(captures,2)
            server=CGSize(width:800,height:600); loseGeometryDuringCapture=false
            let recovered=await service.capture(identity,fresh:true,fullSize:fullSize)
            XCTAssertTrue(recovered === replacement); XCTAssertEqual(captures,3)
            XCTAssertEqual(service.protectedPreviewCount,1)
        }
    }
    func testMissingAccessibilitySizeDoesNotApproveCapture() async throws {
        var captures=0
        let good=try image(), service=SnapshotService(captureImage:{ _ in captures += 1; return good },permission:{true},
            serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.stageManagerProtection=true
        let missing=await service.capture(identity,fresh:true)
        XCTAssertNil(missing); XCTAssertEqual(captures,0)
        service.updateWindowStates([tracked()])
        let recovered=await service.capture(identity,fresh:true)
        XCTAssertTrue(recovered === good); XCTAssertEqual(captures,1)
    }
    func testNativeWindowCapturePassesGuardAndRetainsClearPixelsWhenGeometryShrinks() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_STAGE_MANAGER_NATIVE"] != nil else { throw XCTSkip("Opt-in native window capture") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen Recording required") }
        _=NSApplication.shared; NSApp.setActivationPolicy(.accessory); NSApp.activate(ignoringOtherApps:true)
        let window=NSWindow(contentRect:NSRect(x:180,y:220,width:420,height:260),styleMask:.titled,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false; window.backgroundColor = .systemBlue; window.title="Stage Manager capture fixture"; window.level = .screenSaver; window.orderFrontRegardless(); window.displayIfNeeded()
        defer { window.orderOut(nil) }
        try await Task.sleep(for:.milliseconds(240))
        let id=WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(window.windowNumber))
        var record=tracked(id); record.frame=window.frame
        var disabledReads=0
        let disabled=SnapshotService(serverSize:{ _ in disabledReads += 1; return nil },stageManagerEnabled:{true})
        disabled.updateWindowStates([record])
        for fullSize in [false,true] {
            let ordinary=await disabled.capture(id,fresh:true,fullSize:fullSize)
            XCTAssertNotNil(ordinary)
        }
        XCTAssertEqual(disabledReads,0,"Disabled protection must not query geometry for native captures")
        var shrink=false, missingGeometry=false, missingAfterCapture=false, geometryReads=0, systemEnabled=false
        var geometryOverride:CGSize?
        let service=SnapshotService(serverSize:{ id in
            geometryReads += 1
            if missingGeometry || (missingAfterCapture && geometryReads == 2) { return nil }
            if let geometryOverride { return geometryOverride }
            return shrink ? CGSize(width:40,height:30) : await StageManagerPreviewGuard.serverSize(id)
        },stageManagerEnabled:{systemEnabled})
        service.stageManagerProtection=true; service.updateWindowStates([record])
        let captured=await service.capture(id,fresh:true)
        let good=try XCTUnwrap(captured)
        XCTAssertTrue(PreviewImageValidation.hasUsableImage(try XCTUnwrap(good.cgImage(forProposedRect:nil,context:nil,hints:nil))))
        XCTAssertFalse(service.protectionActive); XCTAssertEqual(service.protectedPreviewCount,0)
        systemEnabled=true; service.beginPreviewSession()
        XCTAssertEqual(service.protectedPreviewCount,1)
        XCTAssertTrue(service.cached(id) === good,"A real ordinary capture is inherited without refocusing")
        print("NATIVE ACTIVATION: ordinary captured pixels inherited on system activation")
        missingGeometry=true
        let unknownBefore=await service.capture(id,fresh:true); XCTAssertTrue(unknownBefore === good)
        let preview=PreviewController()
        try PreviewReadinessTests().show(preview,[record],service)
        try await Task.sleep(for:.milliseconds(220))
        XCTAssertTrue(preview.cards.first?.image.image === good)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,true,"Inherited native pixels do not show the refocus hint")
        preview.hide(animated:false)
        missingGeometry=false; missingAfterCapture=true; geometryReads=0
        window.backgroundColor = .systemGreen; window.displayIfNeeded()
        let unknownAfter=await service.capture(id,fresh:true); XCTAssertTrue(unknownAfter === good)
        XCTAssertEqual(geometryReads,2)
        missingAfterCapture=false
        let recoveredResult=await service.capture(id,fresh:true)
        let recovered=try XCTUnwrap(recoveredResult)
        XCTAssertFalse(recovered === good)
        XCTAssertTrue(PreviewImageValidation.hasUsableImage(try XCTUnwrap(recovered.cgImage(forProposedRect:nil,context:nil,hints:nil))))
        print("NATIVE GEOMETRY: missing-before and missing-after retained clear image; next valid capture recovered")
        for fullSize in [false,true] {
            geometryOverride=nil
            let initialResult=await service.capture(id,fresh:true,fullSize:fullSize)
            let initial=try XCTUnwrap(initialResult)
            window.backgroundColor = fullSize ? .systemOrange : .systemRed; window.displayIfNeeded()
            try await Task.sleep(for:.milliseconds(120))
            for ratio in [CGSize(width:0.85,height:1),CGSize(width:1,height:0.85)] {
                geometryOverride=CGSize(width:record.frame.width*ratio.width,height:record.frame.height*ratio.height)
                let rejected=await service.capture(id,fresh:true,fullSize:fullSize)
                XCTAssertTrue(rejected === initial,"Either compressed axis must retain the previous native image")
            }
            geometryOverride=nil
            let replacementResult=await service.capture(id,fresh:true,fullSize:fullSize)
            let replacement=try XCTUnwrap(replacementResult)
            XCTAssertFalse(replacement === initial,"A restored window must publish a fresh native capture")
            let before=try XCTUnwrap(initial.cgImage(forProposedRect:nil,context:nil,hints:nil))
            let after=try XCTUnwrap(replacement.cgImage(forProposedRect:nil,context:nil,hints:nil))
            XCTAssertNotEqual(NSBitmapImageRep(cgImage:before).representation(using:.png,properties:[:]),
                              NSBitmapImageRep(cgImage:after).representation(using:.png,properties:[:]),"Recovered capture must contain the changed window pixels")
        }
        print("NATIVE THRESHOLD: width-only and height-only 85% retain pixels; normal geometry refreshes changed pixels for thumbnail and full size")
        let currentResult=await service.capture(id,fresh:true)
        let current=try XCTUnwrap(currentResult)
        shrink=true; let retained=await service.capture(id,fresh:true); XCTAssertTrue(retained === current)
        XCTAssertTrue(service.cached(id) === current)
        service.maximumCacheBytes=0; service.cacheLifespan=0; service.clearCachedImages(); service.releaseUnusedImages()
        let restoredCapture=await service.capture(id,fresh:true)
        let restored=try XCTUnwrap(restoredCapture)
        let restoredPixels=try XCTUnwrap(restored.cgImage(forProposedRect:nil,context:nil,hints:nil))
        XCTAssertTrue(PreviewImageValidation.hasUsableImage(restoredPixels))
        XCTAssertEqual(restoredPixels.width,good.cgImage(forProposedRect:nil,context:nil,hints:nil)?.width)
        XCTAssertEqual(service.cachedBytes,0); XCTAssertEqual(service.protectedPreviewCount,2,"Thumbnail and full-size images remain protected")
        if let path=ProcessInfo.processInfo.environment["TASKBAR_STAGE_MANAGER_NATIVE"] {
            let data=try XCTUnwrap(NSBitmapImageRep(cgImage:good.cgImage(forProposedRect:nil,context:nil,hints:nil)!).representation(using:.png,properties:[:]))
            let root=URL(fileURLWithPath:path)
            try data.write(to:root.appendingPathComponent("native-clear-preview.png"))
            try XCTUnwrap(NSBitmapImageRep(cgImage:restoredPixels).representation(using:.png,properties:[:])).write(to:root.appendingPathComponent("native-memory-retained-preview.png"))
            let hint=PreviewCard(window:tracked(),parked:false,status:"Bring this window to the front once",style:.init(),size:CGSize(width:132,height:210),imageHeight:160)
            let panel=NSPanel(contentRect:NSRect(x:650,y:260,width:132,height:210),styleMask:.borderless,backing:.buffered,defer:false)
            panel.isOpaque=true; panel.backgroundColor = .darkGray; panel.level = .screenSaver; panel.contentView=hint; panel.orderFrontRegardless(); panel.displayIfNeeded()
            defer { panel.orderOut(nil) }
            try await Task.sleep(for:.milliseconds(200))
            let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
            let native=try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
            let config=SCStreamConfiguration(); config.width=264; config.height=420; config.showsCursor=false
            if #available(macOS 15, *) { config.captureDynamicRange = .SDR }
            let screenshot=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:native),configuration:config)
            try XCTUnwrap(NSBitmapImageRep(cgImage:screenshot).representation(using:.png,properties:[:])).write(to:root.appendingPathComponent("narrow-recovery-hint.png"))
        }
    }
}
