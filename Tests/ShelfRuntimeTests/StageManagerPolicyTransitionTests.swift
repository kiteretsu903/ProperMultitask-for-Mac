import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class StageManagerPolicyTransitionTests: XCTestCase {
    func testExplicitReplacementDoesNotReplayPreviousShowDuringPolicyChange() async throws {
        let fixture=StageManagerPreviewTests(), good=try fixture.image(), helper=PreviewReadinessTests()
        let old=helper.window(1), replacement=helper.window(2), preview=PreviewController()
        var enabled=false, oldValidations=0
        let service=SnapshotService(captureImage:{ _ in good },permission:{true},
            serverSize:{ _ in CGSize(width:480,height:320) },stageManagerEnabled:{enabled})
        service.stageManagerProtection=true; service.updateWindowStates([old,replacement])
        _=await service.capture(old.identity); _=await service.capture(replacement.identity)
        defer { preview.hide(animated:false) }
        try helper.show(preview,[old],service,valid:{ oldValidations += 1; return true })
        let before=oldValidations
        enabled=true
        try helper.show(preview,[replacement],service)
        XCTAssertEqual(oldValidations,before,"A new explicit show must not re-enter the previous request")
        XCTAssertEqual(preview.cards.map(\.identity),[replacement.identity])
        XCTAssertTrue(service.protectionActive)
    }

    func testRejectedHintsFollowLiveWindowLifetimeWithoutAnArbitraryCap() async throws {
        let fixture=StageManagerPreviewTests()
        let windows=(1...129).map { fixture.tracked(.init(pid:42,launched:1,windowID:UInt32($0))) }
        let service=SnapshotService(captureImage:{ _ in nil },permission:{true},
            serverSize:{ _ in nil },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates(windows)
        for window in windows { _=await service.capture(window.identity) }
        XCTAssertTrue(windows.allSatisfy { service.placeholder($0.identity).contains("front once") })
        let survivor=try XCTUnwrap(windows.last)
        service.retain([survivor.identity])
        XCTAssertTrue(service.placeholder(survivor.identity).contains("front once"))
        XCTAssertEqual(service.placeholder(windows[0].identity),"Preview unavailable")
    }

    func testSystemEnableThenFocusShouldSeedBeforeAnyHover() async throws {
        let fixture=StageManagerPreviewTests(), good=try fixture.image()
        var enabled=false, reads=0, captures=0
        let service=SnapshotService(captureImage:{ _ in captures += 1; return good },permission:{true},
            serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{ reads += 1; return enabled })
        service.stageManagerProtection=true
        service.updateWindowStates([fixture.tracked()])
        enabled=true
        service.updateWindowStates([fixture.tracked(focused:true)])
        try await Task.sleep(for:.milliseconds(650))
        print("POLICY focus: reads=\(reads), captures=\(captures), active=\(service.protectionActive), backups=\(service.protectedPreviewCount)")
        XCTAssertTrue(service.protectionActive)
        XCTAssertGreaterThan(captures,0)
        let before=reads
        for _ in 0..<8 { service.updateWindowStates([fixture.tracked(focused:true)]) }
        XCTAssertEqual(reads,before,"Unchanged focus must not reread system preferences")
        enabled=false
        service.updateWindowStates([fixture.tracked()])
        service.updateWindowStates([fixture.tracked(focused:true)])
        XCTAssertFalse(service.protectionActive)
        XCTAssertEqual(service.protectedPreviewCount,0)
    }

    func testSameCardsShouldDiscardUnguardedPixelsAfterEnabling() async throws {
        let fixture=StageManagerPreviewTests(), bad=try fixture.image(coverage:0.01)
        let item=fixture.tracked(), preview=PreviewController(), helper=PreviewReadinessTests()
        var enabled=false
        let service=SnapshotService(captureImage:{ _ in bad },permission:{true},
            serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
        defer { preview.hide(animated:false) }
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        try helper.show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertTrue(preview.cards.first?.image.image === bad)
        enabled=true
        try helper.show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(350))
        print("POLICY cards: active=\(service.protectionActive), cached=\(service.cacheEntryCount), retainsOldPixels=\(preview.cards.first?.image.image === bad), badgeHidden=\(preview.cards.first?.badge.isHidden ?? true)")
        XCTAssertNil(preview.cards.first?.image.image)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,false)
    }

    func testSameCardsShouldRefreshHintWhenSystemDisables() async throws {
        let fixture=StageManagerPreviewTests(), item=fixture.tracked()
        let preview=PreviewController(), helper=PreviewReadinessTests()
        var enabled=true
        let service=SnapshotService(captureImage:{ _ in nil },permission:{true},
            serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
        defer { preview.hide(animated:false) }
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        try helper.show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertTrue(preview.cards.first?.badge.stringValue.contains("front once") == true)
        enabled=false
        try helper.show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(350))
        print("POLICY hint: active=\(service.protectionActive), service=\(service.placeholder(item.identity)), UI=\(preview.cards.first?.badge.stringValue ?? "nil")")
        XCTAssertEqual(preview.cards.first?.badge.stringValue,service.placeholder(item.identity))
    }
    func testModeChangeWhileVisibleRefreshesWithoutAnotherShow() async throws {
        let fixture=StageManagerPreviewTests(), item=fixture.tracked(), preview=PreviewController()
        var enabled=true
        let service=SnapshotService(captureImage:{ _ in nil },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        defer { preview.hide(animated:false) }
        try PreviewReadinessTests().show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(300))
        let panel=try XCTUnwrap(preview.panel)
        XCTAssertTrue(preview.cards.first?.badge.stringValue.contains("front once") == true)
        enabled=false; service.beginPreviewSession()
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertTrue(preview.panel === panel)
        XCTAssertEqual(preview.cards.first?.badge.stringValue,"Preview unavailable")
        enabled=true; service.beginPreviewSession()
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertTrue(preview.panel === panel)
        XCTAssertTrue(preview.cards.first?.badge.stringValue.contains("front once") == true)
    }
    func testColdPreparationReplaysAndRejectsLateOldPixels() async throws {
        let fixture=StageManagerPreviewTests(), item=fixture.tracked(), preview=PreviewController()
        var enabled=false, pending:[CheckedContinuation<NSImage?,Never>]=[]
        let service=SnapshotService(captureImage:{ _ in await withCheckedContinuation { pending.append($0) } },
            permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
        defer { preview.hide(animated:false); pending.forEach { $0.resume(returning:nil) } }
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        try PreviewReadinessTests().show(preview,[item],service)
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(pending.count,1); XCTAssertNil(preview.panel)
        enabled=true; service.beginPreviewSession()
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(pending.count,2)
        pending.removeFirst().resume(returning:try fixture.image(coverage:0.01))
        for _ in 0..<100 { await Task.yield() }
        XCTAssertNil(preview.panel,"An old unguarded callback cannot finish the replayed show")
        pending.removeFirst().resume(returning:try fixture.image())
        try await Task.sleep(for:.milliseconds(250))
        XCTAssertNotNil(preview.panel)
        XCTAssertNotNil(preview.cards.first?.image.image)
        XCTAssertEqual(service.protectedPreviewCount,1)
    }
    func testCacheEvictionDoesNotDiscardStillValidVisibleImage() async throws {
        let fixture=StageManagerPreviewTests(), item=fixture.tracked(), good=try fixture.image(), preview=PreviewController()
        var candidate:NSImage?=good
        let service=SnapshotService(captureImage:{ _ in candidate },permission:{true})
        defer { preview.hide(animated:false) }
        try PreviewReadinessTests().show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(300))
        service.clearCachedImages(); candidate=nil
        try PreviewReadinessTests().show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertTrue(preview.cards.first?.image.image === good)
    }

    func testReusedGroupRestartsOffscreenImagesAndActionQueries() async throws {
        let fixture=StageManagerPreviewTests(), good=try fixture.image(), preview=PreviewController()
        let screen=try XCTUnwrap(NSScreen.main)
        var enabled=false, queries=0
        let service=SnapshotService(captureImage:{ _ in good },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
        let windows=(1...40).map { fixture.tracked(.init(pid:42,launched:1,windowID:UInt32($0))) }
        service.stageManagerProtection=true; service.updateWindowStates(windows)
        defer { preview.hide(animated:false) }
        XCTAssertLessThan(PreviewController.firstViewport(windows,screen:screen,snapshots:service,height:180).count,windows.count)
        preview.show(windows:windows,anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
            screen:screen,snapshots:service,parked:[],style:.init(),previewHeight:180,
            canCreateWindow:{ _ in queries += 1; do { try await Task.sleep(for:.milliseconds(600)); return true } catch { return false } },choose:{ _ in },perform:{ _,_ in })
        try await Task.sleep(for:.milliseconds(200))
        enabled=true; service.beginPreviewSession()
        try await Task.sleep(for:.milliseconds(1100))
        XCTAssertEqual(preview.cards.count,40)
        XCTAssertTrue(preview.cards.allSatisfy { $0.image.image != nil },"Offscreen cards must restart their capture tasks")
        XCTAssertTrue(preview.cards.allSatisfy { $0.actions.newWindow.isEnabled },"Canceled menu queries must be restarted")
        XCTAssertGreaterThanOrEqual(queries,2)
        XCTAssertFalse(preview.isPresenting,"A policy transition must not orphan opening completion")
    }
    func testProductionHoverRemainsValidInsideVisiblePreviewAfterFocusModeChange() async throws {
        _=NSApplication.shared
        let display=try XCTUnwrap(DisplayState.read().first), fixture=StageManagerPreviewTests(), good=try fixture.image()
        var enabled=false, candidate:NSImage?=nil
        let service=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{enabled})
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite="app.mactaskbar.policy-hover."+UUID().uuidString
        let controller=TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true,readActiveSpaces:{[:]},snapshotService:service)
        controller.settings.previews=true; controller.settings.previewStageManagerProtection=true
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        let panel=BarPanel(display:display,readPresentationSpace:{nil},attachFullscreenSpace:{_,_ in},attachDesktopSpace:{_,_ in},readDesktopMembership:{_ in []},readOrdinaryDesktopSpaces:{[]})
        let button=TaskButton(); button.frame=NSRect(x:20,y:0,width:180,height:32)
        panel.background.controls.addSubview(button); panel.buttons=[button]; panel.orderFrontRegardless()
        controller.panels[display.geometry.id]=panel
        var window=fixture.tracked(); controller.windows=[window]
        var point=NSPoint(x:controller.screenRect(button).midX,y:controller.screenRect(button).midY)
        controller.previewPointerLocation={point}
        defer {
            controller.cancelPreviewHover(); controller.preview.hide(animated:false); controller.previewDismissTimer?.invalidate()
            controller.stopInventoryRefresh(); controller.workArea.stop(); panel.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:directory)
        }
        controller.showPreview([window],button:button,display:display,fromHover:true)
        try await Task.sleep(for:.milliseconds(300))
        let visible=try XCTUnwrap(controller.preview.panel)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer=nil
        point=NSPoint(x:visible.frame.midX,y:visible.frame.midY)
        controller.cancelPreviewHover()
        enabled=true; candidate=good; window.focused=true
        service.updateWindowStates([window])
        try await Task.sleep(for:.milliseconds(450))
        XCTAssertTrue(controller.preview.panel === visible)
        XCTAssertNotNil(controller.preview.cards.first?.image.image)
        XCTAssertEqual(controller.preview.cards.first?.badge.isHidden,true)
    }

    func testFullSizeFinalResolveCannotPublishAcrossPolicyChange() async throws {
        let fixture=StageManagerPreviewTests(), good=try fixture.image(), item=try FullSizePreviewTests().window()
        let full=FullSizePreviewController(), service=SnapshotService(captureImage:{ _ in good },permission:{true},stageManagerEnabled:{true})
        var calls=0, finish:CheckedContinuation<TrackedWindow?,Never>?
        defer { full.reset(animated:false); finish?.resume(returning:nil) }
        full.schedule(item,snapshots:service,quality:.native,delay:0,hovered:{true},resolve:{
            calls += 1
            if calls == 1 { return item }
            return await withCheckedContinuation { finish=$0 }
        })
        for _ in 0..<200 { await Task.yield() }
        XCTAssertEqual(calls,2); XCTAssertNotNil(finish)
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        let old=finish; finish=nil; old?.resume(returning:item)
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertNil(full.panel)
        XCTAssertFalse(full.isPreparing)
    }

    func testPolicyReplayPreservesCurrentAppearance() async throws {
        let fixture=StageManagerPreviewTests(), preview=PreviewController(), item=fixture.tracked()
        var enabled=false
        let service=SnapshotService(captureImage:{ _ in nil },permission:{true},stageManagerEnabled:{enabled})
        service.stageManagerProtection=true; service.updateWindowStates([fixture.tracked()])
        defer { preview.hide(animated:false) }
        try PreviewReadinessTests().show(preview,[item],service)
        try await Task.sleep(for:.milliseconds(250))
        let style=TaskbarStyle(dark:false,renderingMode:.liquidGlass,followsSystemAppearance:false)
        preview.applyStyle(style)
        enabled=true; service.beginPreviewSession()
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertEqual(preview.panel?.appearance?.name,style.appearance?.name)
        let surfaces=try XCTUnwrap(preview.panel?.contentView).subviews.compactMap { $0 as? MaterialSurface }
        XCTAssertFalse(surfaces.isEmpty)
        XCTAssertTrue(surfaces.allSatisfy { $0.renderingMode == .liquidGlass })
    }

}
