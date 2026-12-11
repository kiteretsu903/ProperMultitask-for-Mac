import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class PreviewReadinessTests: XCTestCase {
    @MainActor final class Captures {
        var started: [WindowIdentity] = []
        var pending: [WindowIdentity:CheckedContinuation<NSImage?,Never>] = [:]
        func capture(_ id: WindowIdentity, _ quality: PreviewCaptureQuality = .low) async -> NSImage? {
            started.append(id)
            return await withCheckedContinuation { pending[id] = $0 }
        }
        func finish(_ id: WindowIdentity, _ image: NSImage?) { pending.removeValue(forKey:id)?.resume(returning:image) }
        func finishAll() { let values = pending.values; pending.removeAll(); for value in values { value.resume(returning:nil) } }
    }
    func window(_ id: UInt32) -> TrackedWindow {
        TrackedWindow(identity:.init(pid:42,launched:1,windowID:id),appName:"Fixture",bundleID:"test.preview-ready",
                      title:"Window \(id)",frame:NSRect(x:100,y:100,width:480,height:320),spaces:[],
                      minimized:false,appHidden:false,focused:false)
    }
    func settle() async { for _ in 0..<40 { await Task.yield() } }
    func show(_ preview: PreviewController, _ windows: [TrackedWindow], _ snapshots: SnapshotService) throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        preview.show(windows:windows,anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                     screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:180,
                     isStillValid:{ true },canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
    }
    func testColdPreviewWaitsForUsableFirstFrameAcrossWindowStates() async throws {
        for state in ["ordinary","minimized","hidden"] {
            let source = Captures(), preview = PreviewController()
            var item = window(1)
            item.minimized = state == "minimized"; item.appHidden = state == "hidden"
            let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
            defer { preview.hide(animated:false); source.finishAll() }
            try show(preview,[item],snapshots); await settle()
            XCTAssertTrue(preview.isPreparing); XCTAssertNil(preview.panel,state)
            if state == "ordinary" {
                try await Task.sleep(for:.milliseconds(250))
                XCTAssertNil(preview.panel,"Cold capture has no presentation deadline")
            }
            let image = NSImage(size:item.frame.size)
            source.finish(item.identity,image); await settle()
            XCTAssertNotNil(preview.panel,state)
            XCTAssertTrue(preview.cards.first?.thumbnail === image,state)
            XCTAssertEqual(preview.cards.first.map { $0.thumbnail != nil },true,state)
            XCTAssertEqual(source.started,[item.identity],"The first capture must not immediately repeat")
        }
    }

    func testActionZoneExcludesFullSizeHoverAndActionClickDismissesAndSuppresses() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let item = window(10)
        let image = NSImage(size:item.frame.size)
        let snapshots = SnapshotService(captureImage:{ _,_ in image },permission:{ true },stageManagerEnabled:{ false })
        _ = await snapshots.capture(item.identity)
        let preview = PreviewController()
        var performed: [(WindowIdentity,PreviewAction)] = []
        defer { preview.hide(animated:false) }

        preview.fullSizeHover = { [weak preview] card, target, entered in
            guard let preview else { return }
            if !entered { preview.fullSize.leave(target.identity); return }
            preview.fullSize.schedule(target,snapshots:snapshots,quality:.native,delay:0.2,
                                      hovered:{ [weak card] in card?.pointerInside == true },
                                      resolve:{ target })
        }
        preview.show(windows:[item],anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                     screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:180,
                     isStillValid:{ true },canCreateWindow:{ _ in true },choose:{ _ in },
                     perform:{ performed.append(($0.identity,$1)) })
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let panel = try XCTUnwrap(preview.panel)
        panel.layoutIfNeeded()
        let card = try XCTUnwrap(preview.cards.first)
        let imageRect = try XCTUnwrap(card.imageScreenRect)
        let actionsRect = try XCTUnwrap(card.actionsScreenRect)
        let imagePoint = CGPoint(x:imageRect.midX,y:imageRect.minY+12)
        let actionsPoint = CGPoint(x:actionsRect.midX,y:actionsRect.midY)
        XCTAssertFalse(actionsRect.contains(imagePoint))
        XCTAssertTrue(card.pointerInsideFullSizeZone(at:imagePoint))
        XCTAssertFalse(card.pointerInsideFullSizeZone(at:actionsPoint))
        card.setActionsPresented(true)
        XCTAssertFalse(card.pointerInsideFullSizeZone(at:actionsPoint),"Action buttons remain excluded when presented")

        card.performAction(.closeWindow)
        XCTAssertEqual(performed.count,1)
        XCTAssertEqual(performed.first?.0,item.identity)
        XCTAssertEqual(performed.first?.1,.closeWindow)
        XCTAssertFalse(card.active)
        XCTAssertNil(preview.panel)
        XCTAssertNil(preview.fullSize.identity)
        XCTAssertFalse(preview.fullSize.isPreparing)
        XCTAssertNil(preview.fullSize.panel)
        XCTAssertFalse(card.pointerInsideFullSizeZone(at:imagePoint))

        // Immediate duplicate action or hover reconciliation cannot re-trigger.
        card.performAction(.closeWindow)
        preview.reconcileFullSizeHover()
        XCTAssertEqual(performed.count,1)
        XCTAssertNil(preview.fullSize.identity)

        try XCTSkipIf(NSEvent.pressedMouseButtons != 0,"Requires unpressed mouse buttons for pointer-aligned hover reconciliation")
        preview.show(windows:[item],anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                     screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:180,
                     isStillValid:{ true },canCreateWindow:{ _ in true },choose:{ _ in },
                     perform:{ performed.append(($0.identity,$1)) })
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let hoverPanel = try XCTUnwrap(preview.panel)
        hoverPanel.layoutIfNeeded()
        let hoverCard = try XCTUnwrap(preview.cards.first)
        let hoverImageRect = try XCTUnwrap(hoverCard.imageScreenRect)
        func placePanel(aligning point: CGPoint, to mouse: CGPoint) {
            hoverPanel.setFrameOrigin(NSPoint(x:hoverPanel.frame.origin.x+mouse.x-point.x,
                                              y:hoverPanel.frame.origin.y+mouse.y-point.y))
        }
        placePanel(aligning:CGPoint(x:hoverImageRect.midX,y:hoverImageRect.minY+12),to:NSEvent.mouseLocation)
        XCTAssertTrue(hoverCard.pointerInside)
        preview.reconcileFullSizeHover()
        XCTAssertEqual(preview.fullSize.identity,item.identity)
        XCTAssertTrue(preview.fullSize.isPreparing)

        // Moving into geometry.actions cancels any pending/active FullSizePreview.
        let updatedActions = try XCTUnwrap(hoverCard.actionsScreenRect)
        placePanel(aligning:CGPoint(x:updatedActions.midX,y:updatedActions.midY),to:NSEvent.mouseLocation)
        XCTAssertFalse(hoverCard.pointerInside)
        preview.reconcileFullSizeHover()
        XCTAssertNil(preview.fullSize.identity)
        XCTAssertFalse(preview.fullSize.isPreparing)
        XCTAssertNil(preview.fullSize.panel)

        // Re-entering the thumbnail image re-arms FullSizePreview before clicking an action.
        let updatedImage = try XCTUnwrap(hoverCard.imageScreenRect)
        placePanel(aligning:CGPoint(x:updatedImage.midX,y:updatedImage.minY+12),to:NSEvent.mouseLocation)
        preview.reconcileFullSizeHover()
        XCTAssertEqual(preview.fullSize.identity,item.identity)
    }

    func testRapidConsecutiveShowsInterruptPanelMotionAndSettleCleanly() async throws {
        _ = NSApplication.shared
        _ = try XCTUnwrap(NSScreen.main)
        func sizedWindow(_ id: UInt32, size: CGSize) -> TrackedWindow {
            TrackedWindow(identity:.init(pid:Int32(40+id),launched:1,windowID:id),appName:"Fixture \(id)",
                          bundleID:"test.preview-switch.\(id)",title:"Window \(id)",
                          frame:NSRect(origin:CGPoint(x:100,y:100),size:size),spaces:[],
                          minimized:false,appHidden:false,focused:false)
        }
        let first = [sizedWindow(1,size:CGSize(width:480,height:320))]
        let second = [sizedWindow(2,size:CGSize(width:360,height:240)),sizedWindow(3,size:CGSize(width:360,height:240))]
        let third = [sizedWindow(4,size:CGSize(width:600,height:300))]
        let snapshots = SnapshotService(captureImage:{ _,_ in NSImage(size:CGSize(width:480,height:320)) },
                                        permission:{ true },stageManagerEnabled:{ false })
        for item in first + second + third {
            _ = await snapshots.capture(item.identity)
        }
        let preview = PreviewController()
        defer { preview.hide(animated:false) }

        try show(preview,first,snapshots)
        try await Task.sleep(for:.milliseconds(20))
        try show(preview,second,snapshots)
        try await Task.sleep(for:.milliseconds(20))
        try show(preview,third,snapshots)

        for _ in 0..<80 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        let panel = try XCTUnwrap(preview.panel)
        XCTAssertFalse(preview.isPresenting)
        XCTAssertFalse(preview.isSwitching)
        XCTAssertEqual(panel.alphaValue,1,accuracy:0.001)
        XCTAssertTrue(panel.contentView is PreviewChrome,"Interrupted PanelMotion must restore PreviewChrome on completion")
        XCTAssertEqual(preview.cards.map(\.identity),third.map(\.identity))
        XCTAssertEqual(preview.presentationFrame,panel.frame)
    }

}
