import AppKit
import Combine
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
    func testDeniedScreenRecordingShowsSelectableListAndRemembersDismissal() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let suite = "preview-list." + UUID().uuidString
        let settings = Settings(suite:suite)
        let preview = PreviewController(settings:settings)
        defer { preview.hide(animated:false); settings.defaults.removePersistentDomain(forName:suite) }
        var permitted = false
        let image = NSImage(size:NSSize(width:480,height:320))
        let snapshots = SnapshotService(captureImage:{ _,_ in
            XCTAssertTrue(permitted)
            return image
        },permission:{ permitted },stageManagerEnabled:{ false })
        let items = [window(1),window(2),window(3)]
        var selected: WindowIdentity?
        var live = items
        func presentGroup() {
            let group = live
            preview.show(windows:group,anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                         screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:180,
                         appIcons:[TaskbarAppIdentity(items[0].identity):image],
                         isStillValid:{ live == group },canCreateWindow:{ _ in false },choose:{ selected = $0.identity },perform:{ _,_ in })
        }
        try show(preview,items,snapshots)
        XCTAssertNotNil(preview.cards.first?.list)
        XCTAssertNotNil(preview.cards.first?.list?.hint)
        preview.hide(animated:false)
        presentGroup()
        let hint = try XCTUnwrap(preview.cards.first?.list?.hint)
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        let panel = try XCTUnwrap(preview.panel)
        panel.layoutIfNeeded()
        let first = try XCTUnwrap(preview.cards.first)
        XCTAssertTrue(first.icon === image)
        let rect = try XCTUnwrap(first.imageScreenRect)
        let next = try XCTUnwrap(preview.cards[1].imageScreenRect)
        XCTAssertGreaterThanOrEqual(rect.minY,next.maxY-0.5)
        XCTAssertTrue(first.selectionContains(CGPoint(x:rect.midX,y:rect.midY)))
        first.setCardHovered(true)
        XCTAssertFalse(first.selectionContains(CGPoint(x:rect.maxX-20,y:rect.midY)))
        live.remove(at:1)
        preview.syncWindows(live)
        hint.dismiss()
        XCTAssertEqual(preview.cards.map(\.displayName),["Window 1","Window 3"])
        XCTAssertNil(preview.cards.first?.list?.hint)
        preview.hide(animated:false)
        XCTAssertTrue(Settings(suite:suite).dismissedPreviewPermissionHint)
        presentGroup()
        XCTAssertNil(preview.cards.first?.list?.hint)
        preview.cards.last?.activate()
        XCTAssertEqual(selected,items[2].identity)
        permitted = true
        presentGroup()
        await settle()
        XCTAssertTrue(preview.cards.first?.thumbnail === image)
        XCTAssertNil(preview.cards.first?.list)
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

    func testActionHoverKeepsFullSizeWhileActionClickCancelsAndSuppresses() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let item = window(10)
        let image = NSImage(size:item.frame.size)
        let snapshots = SnapshotService(captureImage:{ _,_ in image },permission:{ true },stageManagerEnabled:{ false })
        _ = await snapshots.capture(item.identity)
        let preview = PreviewController()
        var performed: [(WindowIdentity,PreviewAction)] = []
        var allowNewWindow = false
        defer { preview.hide(animated:false) }

        preview.fullSizeHover = { [weak preview] card, target, entered in
            guard let preview else { return }
            if !entered { preview.fullSize.leave(target.identity); return }
            preview.fullSize.schedule(target,snapshots:snapshots,quality:.native,delay:0.2,
                                      hovered:{ [weak card] in card?.pointerInside == true },
                                      resolve:{ target })
        }
        let anchor = NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30)
        preview.show(windows:[item],anchor:anchor,
                     screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:180,
                     isStillValid:{ true },canCreateWindow:{ _ in allowNewWindow },choose:{ _ in },
                     perform:{ performed.append(($0.identity,$1)) })
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let panel = try XCTUnwrap(preview.panel)
        panel.layoutIfNeeded()
        let card = try XCTUnwrap(preview.cards.first)
        let input = try XCTUnwrap(card.selectionInput)
        let host = try XCTUnwrap(card.container?.subviews.first { input.isDescendant(of:$0) })
        XCTAssertFalse(panel.convertToScreen(host.convert(host.bounds,to:nil)).intersects(anchor),
                       "The pointer must enter the interactive host after leaving the taskbar button")
        XCTAssertFalse(card.newWindowAvailable)
        let twoDotRect = try XCTUnwrap(card.leftActionsScreenRect)
        let quitRect = try XCTUnwrap(card.quitActionScreenRect)
        XCTAssertEqual(twoDotRect.width,49,accuracy:0.5)
        XCTAssertEqual(quitRect.width,48,accuracy:0.5)

        card.newWindowAvailable = true
        let threeDotRect = try XCTUnwrap(card.leftActionsScreenRect)
        XCTAssertEqual(threeDotRect.width,70,accuracy:0.5)
        let middleGapScreen = CGPoint(x:(threeDotRect.maxX+quitRect.minX)/2,y:threeDotRect.midY)

        let imageRect = try XCTUnwrap(card.imageScreenRect)
        let imagePoint = CGPoint(x:imageRect.midX,y:imageRect.minY+12)
        let leftPoint = CGPoint(x:threeDotRect.midX,y:threeDotRect.midY)
        let leftEndcapPoint = CGPoint(x:threeDotRect.minX+5,y:threeDotRect.midY)
        let leftBoundingCorner = CGPoint(x:threeDotRect.minX+1,y:threeDotRect.minY+1)
        let quitPoint = CGPoint(x:quitRect.midX,y:quitRect.midY)

        // Symbol reveal is restricted to the rounded traffic-light capsule contour.
        XCTAssertTrue(card.trafficLightCapsuleContains(screenPoint:leftPoint))
        XCTAssertTrue(card.trafficLightCapsuleContains(screenPoint:leftEndcapPoint))
        XCTAssertFalse(card.trafficLightCapsuleContains(screenPoint:leftBoundingCorner))
        XCTAssertFalse(card.trafficLightCapsuleContains(screenPoint:middleGapScreen))
        XCTAssertFalse(card.trafficLightCapsuleContains(screenPoint:quitPoint))
        XCTAssertFalse(card.trafficLightCapsuleContains(screenPoint:imagePoint))
        preview.pointerEvent(.mouseMoved,at:imagePoint)
        XCTAssertFalse(card.showsTrafficLightSymbols)

        // Focusing a traffic-light action while pointer is on lower body publishes symbol visibility;
        // focusing Quit does not reveal traffic-light symbols.
        var publishedSymbolUpdates = 0
        let symbolWatch = card.$showsTrafficLightSymbols.dropFirst().sink { _ in publishedSymbolUpdates += 1 }
        card.setActionFocus(.closeWindow,focused:true)
        XCTAssertTrue(card.showsTrafficLightSymbols)
        XCTAssertEqual(publishedSymbolUpdates,1)
        card.setActionFocus(.closeWindow,focused:false)
        XCTAssertFalse(card.showsTrafficLightSymbols)
        XCTAssertEqual(publishedSymbolUpdates,2)
        card.setActionFocus(.quitApp,focused:true)
        XCTAssertFalse(card.showsTrafficLightSymbols)
        card.setActionFocus(.quitApp,focused:false)
        symbolWatch.cancel()
        preview.pointerEvent(.mouseMoved,at:quitPoint)
        XCTAssertFalse(card.showsTrafficLightSymbols)
        preview.pointerEvent(.mouseMoved,at:middleGapScreen)
        XCTAssertFalse(card.showsTrafficLightSymbols)
        preview.pointerEvent(.mouseMoved,at:leftBoundingCorner)
        XCTAssertFalse(card.showsTrafficLightSymbols)
        preview.pointerEvent(.mouseMoved,at:leftPoint)
        XCTAssertTrue(card.showsTrafficLightSymbols)
        preview.pointerEvent(.mouseMoved,at:leftEndcapPoint)
        XCTAssertTrue(card.showsTrafficLightSymbols)
        preview.pointerEvent(.mouseMoved,at:imagePoint)
        XCTAssertFalse(card.showsTrafficLightSymbols)

        // Repeatedly calling setCardHovered(false) on an unhovered card publishes no redundant invalidations.
        _ = card.setCardHovered(false)
        var changeEvents = 0
        let changeWatch = card.objectWillChange.sink { _ in changeEvents += 1 }
        _ = card.setCardHovered(false)
        XCTAssertEqual(changeEvents,0)
        changeWatch.cancel()

        // Scrolling under a stationary pointer updates top-strip symbol visibility too.
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            return view.subviews.lazy.compactMap(findScrollView).first
        }
        var scrollItems: [TrackedWindow] = []
        while PreviewLayout(windowSizes:scrollItems.map(\.frame.size),height:320,
                            availableWidth:screen.visibleFrame.width-16,
                            availableHeight:screen.visibleFrame.height-80).size.height < screen.visibleFrame.height + 320 {
            scrollItems.append(window(UInt32(101+scrollItems.count)))
        }
        for item in scrollItems { _ = await snapshots.capture(item.identity) }
        let scrollPreview = PreviewController()
        defer { scrollPreview.hide(animated:false) }
        scrollPreview.show(windows:scrollItems,anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                           screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:320,
                           isStillValid:{ true },canCreateWindow:{ _ in true },choose:{ _ in },perform:{ _,_ in })
        for _ in 0..<60 where scrollPreview.isPresenting || scrollPreview.isSwitching {
            try await Task.sleep(for:.milliseconds(20))
        }
        await settle()
        let scrollPanel = try XCTUnwrap(scrollPreview.panel)
        scrollPanel.layoutIfNeeded()
        let content = try XCTUnwrap(scrollPanel.contentView)
        let scrollView = try XCTUnwrap(findScrollView(in:content))
        let docHeight = scrollView.documentView?.frame.height ?? 0
        let clipHeight = scrollView.contentView.bounds.height
        XCTAssertGreaterThan(docHeight,clipHeight + 100,"Multi-row preview should be scrollable")
        let clip = scrollView.contentView
        let maxScroll = max(0,docHeight - clipHeight)
        let initialY: CGFloat = clip.isFlipped ? min(maxScroll,340) : max(0,maxScroll - 340)
        clip.scroll(to:NSPoint(x:0,y:initialY))
        scrollView.reflectScrolledClipView(clip)
        await settle()
        let secondRowCard = try XCTUnwrap(scrollPreview.cards.first(where:{
            guard let img = $0.imageScreenRect, let vp = scrollPreview.cards.first?.container?.viewportScreenRect else { return false }
            return vp.contains(CGPoint(x:img.midX,y:img.minY+20)) && vp.contains(CGPoint(x:img.midX,y:img.maxY-20))
        }))
        let scrolledBody = try XCTUnwrap(secondRowCard.imageScreenRect)
        let scrolledCapsule = try XCTUnwrap(secondRowCard.leftActionsScreenRect)
        let stationaryMouse = NSEvent.mouseLocation
        let bodyPt = CGPoint(x:scrolledCapsule.midX,y:scrolledBody.minY+16)
        scrollPanel.setFrameOrigin(NSPoint(x:scrollPanel.frame.origin.x+stationaryMouse.x-bodyPt.x,
                                           y:scrollPanel.frame.origin.y+stationaryMouse.y-bodyPt.y))
        scrollPreview.pointerEvent(.mouseMoved,at:stationaryMouse)
        XCTAssertFalse(secondRowCard.showsTrafficLightSymbols)
        let updatedCapsule = try XCTUnwrap(secondRowCard.leftActionsScreenRect)
        let dy = updatedCapsule.midY - stationaryMouse.y
        let targetY = clip.isFlipped ? max(0,clip.bounds.origin.y - dy) : min(maxScroll,clip.bounds.origin.y + dy)
        clip.scroll(to:NSPoint(x:0,y:targetY))
        scrollView.reflectScrolledClipView(clip)
        await settle()
        XCTAssertTrue(secondRowCard.trafficLightCapsuleContains(screenPoint:stationaryMouse))
        XCTAssertTrue(secondRowCard.showsTrafficLightSymbols,"Scrolling traffic-light capsule under stationary pointer reveals symbols")

        card.setActionsPresented(true)
        XCTAssertFalse(card.selectionContains(leftPoint),"Left capsule excludes thumbnail selection")
        XCTAssertFalse(card.selectionContains(quitPoint),"Quit capsule excludes thumbnail selection")
        XCTAssertTrue(card.selectionContains(middleGapScreen),"Middle gap remains click-through for window activation")
        XCTAssertTrue(card.pointerInsideFullSizeZone(at:imagePoint))
        XCTAssertTrue(card.pointerInsideFullSizeZone(at:leftPoint),"Hovering buttons must not exclude FullSizePreview")
        XCTAssertTrue(card.pointerInsideFullSizeZone(at:quitPoint),"Hovering Quit must not exclude FullSizePreview")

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
        allowNewWindow = true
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
        hoverCard.setActionsPresented(true)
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

        // Hovering over Quit keeps FullSizePreview scheduled.
        let updatedQuit = try XCTUnwrap(hoverCard.quitActionScreenRect)
        placePanel(aligning:CGPoint(x:updatedQuit.midX,y:updatedQuit.midY),to:NSEvent.mouseLocation)
        XCTAssertTrue(hoverCard.pointerInside)
        preview.reconcileFullSizeHover()
        XCTAssertEqual(preview.fullSize.identity,item.identity)

        // Pressing an action button cancels FullSizePreview and suppresses re-arm through mouseUp.
        preview.pointerEvent(.leftMouseDown,at:NSEvent.mouseLocation)
        XCTAssertTrue(hoverCard.actionPressSuppressed)
        XCTAssertFalse(hoverCard.pointerInside)
        XCTAssertNil(preview.fullSize.identity)
        XCTAssertFalse(preview.fullSize.isPreparing)
        XCTAssertNil(preview.fullSize.panel)

        preview.pointerEvent(.leftMouseUp,at:NSEvent.mouseLocation)
        XCTAssertTrue(hoverCard.actionPressSuppressed)
        preview.reconcileFullSizeHover()
        XCTAssertNil(preview.fullSize.identity)

        // Drag-off / moving outside buttons onto thumbnail clears suppression and re-arms FullSizePreview.
        let updatedImage = try XCTUnwrap(hoverCard.imageScreenRect)
        placePanel(aligning:CGPoint(x:updatedImage.midX,y:updatedImage.minY+12),to:NSEvent.mouseLocation)
        preview.pointerEvent(.leftMouseUp,at:NSEvent.mouseLocation)
        XCTAssertFalse(hoverCard.actionPressSuppressed)
        preview.reconcileFullSizeHover()
        XCTAssertEqual(preview.fullSize.identity,item.identity)

        hoverCard.performAction(.quitApp)
        XCTAssertEqual(performed.count,2)
        XCTAssertEqual(performed.last?.1,.quitApp)
        XCTAssertNil(preview.panel)
        XCTAssertNil(preview.fullSize.identity)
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

    func testNewWindowMenuMatchingCoversFinderAndRejectsNonWindowCommands() {
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Window", cmdChar: nil, cmdModifiers: nil), .exact)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "新建窗口", cmdChar: nil, cmdModifiers: nil), .exact)

        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Finder Window", cmdChar: "N", cmdModifiers: 0), .fallback)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Finder Window…", cmdChar: "n", cmdModifiers: 0), .fallback)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "新建“访达”窗口", cmdChar: "N", cmdModifiers: 0), .fallback)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "新增 Finder 視窗", cmdChar: "N", cmdModifiers: 0), .fallback)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "新規Finderウインドウ", cmdChar: "N", cmdModifiers: 0), .fallback)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "새로운 Finder 윈도우", cmdChar: "N", cmdModifiers: 0), .fallback)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New", cmdChar: "N", cmdModifiers: 0), .fallback)

        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Finder Window", cmdChar: "N", cmdModifiers: 1), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Finder Window", cmdChar: "T", cmdModifiers: 0), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Note", cmdChar: "N", cmdModifiers: 0), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Message", cmdChar: "N", cmdModifiers: 0), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Folder", cmdChar: "N", cmdModifiers: 0), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "New Private Window", cmdChar: "N", cmdModifiers: 0), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "新建无痕窗口", cmdChar: "N", cmdModifiers: 0), .none)
        XCTAssertEqual(WindowService.matchNewWindowMenuItem(title: "Renew Window", cmdChar: "N", cmdModifiers: 0), .none)
    }

    func testPreviewChromeReuseRebindsSelectionInputAndPreferredHeightInvalidation() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let itemA = window(201), itemB = window(202), itemC = window(203)
        let thumbA = NSImage(size: itemA.frame.size)
        let thumbB = NSImage(size: itemB.frame.size)
        let thumbC = NSImage(size: itemC.frame.size)
        let images: [WindowIdentity: NSImage] = [itemA.identity: thumbA, itemB.identity: thumbB, itemC.identity: thumbC]
        let snapshots = SnapshotService(captureImage: { id, _ in images[id] }, permission: { true }, stageManagerEnabled: { false })
        snapshots.preferredThumbnailHeight = 180
        for item in [itemA, itemB, itemC] { _ = await snapshots.capture(item.identity) }

        let preview = PreviewController()
        defer { preview.hide(animated: false) }
        try show(preview, [itemA, itemB], snapshots)
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        let firstCardA = try XCTUnwrap(preview.cards.first)
        let inputA = try XCTUnwrap(firstCardA.selectionInput)
        XCTAssertTrue(inputA.card === firstCardA)
        XCTAssertEqual(snapshots.displayedThumbnails, [itemA.identity, itemB.identity])

        try show(preview, [itemA, itemC], snapshots)
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        let reboundCardA = try XCTUnwrap(preview.cards.first)
        XCTAssertFalse(reboundCardA === firstCardA)
        let reboundInput = try XCTUnwrap(reboundCardA.selectionInput)
        XCTAssertTrue(reboundInput.card === reboundCardA, "Reused SwiftUI bridge must rebind new card instance")
        XCTAssertEqual(snapshots.displayedThumbnails, [itemA.identity, itemC.identity])

        snapshots.preferredThumbnailHeight = 320
        XCTAssertNil(snapshots.cached(itemA.identity), "Changing preview height must invalidate cached thumbnails")
    }

    func testLiveRefreshFollowsCurrentWindowStateAndSkipsMinimizedHiddenOrClosed() async throws {
        let active = window(301)
        let minimizedLater = window(302)
        var restoredLater = window(303); restoredLater.minimized = true
        var hidden = window(304); hidden.appHidden = true
        let closedLater = window(305)
        let all = [active, minimizedLater, restoredLater, hidden, closedLater]

        let initial = Dictionary(uniqueKeysWithValues: all.map { ($0.identity, NSImage(size: $0.frame.size)) })
        let refreshedActive = NSImage(size: active.frame.size)
        let refreshedRestored = NSImage(size: restoredLater.frame.size)
        var counts: [WindowIdentity: Int] = [:]
        var nextImages = initial
        let snapshots = SnapshotService(captureImage: { id, _ in
            counts[id, default: 0] += 1
            return nextImages[id]
        }, permission: { true }, stageManagerEnabled: { false })
        for item in all { _ = await snapshots.capture(item.identity) }

        let preview = PreviewController()
        defer { preview.hide(animated: false) }
        try show(preview, all, snapshots)
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        let panel = try XCTUnwrap(preview.panel)
        panel.layoutIfNeeded()

        let activeCard = try XCTUnwrap(preview.cards.first { $0.identity == active.identity })
        let minimizedCard = try XCTUnwrap(preview.cards.first { $0.identity == minimizedLater.identity })
        let restoredCard = try XCTUnwrap(preview.cards.first { $0.identity == restoredLater.identity })
        let hiddenCard = try XCTUnwrap(preview.cards.first { $0.identity == hidden.identity })
        XCTAssertEqual(restoredCard.stateLabel, L10n.tr("Minimized"))
        XCTAssertEqual(hiddenCard.stateLabel, L10n.tr("Hidden"))

        // Mutate live inventory while the preview stays open: minimize one, restore one, close one.
        var nowMinimized = minimizedLater; nowMinimized.minimized = true
        var nowRestored = restoredLater; nowRestored.minimized = false
        preview.syncWindows([active, nowMinimized, nowRestored, hidden])
        XCTAssertEqual(minimizedCard.stateLabel, L10n.tr("Minimized"))
        XCTAssertNil(restoredCard.stateLabel)

        nextImages[active.identity] = refreshedActive
        nextImages[restoredLater.identity] = refreshedRestored
        let beforeRefresh = counts

        // Wait for the real production freshnessInterval (5s) tick.
        let deadline = Date().addingTimeInterval(SnapshotService.freshnessInterval + 1.5)
        while Date() < deadline && (activeCard.thumbnail !== refreshedActive || restoredCard.thumbnail !== refreshedRestored) {
            try await Task.sleep(for: .milliseconds(50))
        }
        await settle()

        XCTAssertTrue(activeCard.thumbnail === refreshedActive, "Visible active card must refresh on 5s cadence")
        XCTAssertTrue(restoredCard.thumbnail === refreshedRestored, "Restored card must resume live refresh")
        XCTAssertGreaterThan(counts[active.identity, default: 0], beforeRefresh[active.identity, default: 0])
        XCTAssertGreaterThan(counts[restoredLater.identity, default: 0], beforeRefresh[restoredLater.identity, default: 0])
        XCTAssertEqual(counts[minimizedLater.identity, default: 0], beforeRefresh[minimizedLater.identity, default: 0], "Minimized window must stop polling")
        XCTAssertEqual(counts[hidden.identity, default: 0], beforeRefresh[hidden.identity, default: 0], "Hidden window must not poll")
        XCTAssertEqual(counts[closedLater.identity, default: 0], beforeRefresh[closedLater.identity, default: 0], "Closed window must not poll")
    }

    func testMultiWindowActionsKeepPreviewOpenAndReflowWhileSingleWindowHides() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let screenID = try XCTUnwrap((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value)
        let anchor = NSRect(x: screen.frame.midX - 50, y: screen.frame.minY + 40, width: 100, height: 30)
        func appWindow(_ id: UInt32, pid: Int32 = 42, appName: String = "Fixture") -> TrackedWindow {
            TrackedWindow(identity: .init(pid: pid, launched: 1, windowID: id), appName: appName,
                          bundleID: "test.preview-keep-open.\(pid)", title: "Window \(id)",
                          frame: NSRect(x: 100, y: 100, width: 480, height: 320), spaces: [],
                          minimized: false, appHidden: false, focused: false)
        }

        let w1 = appWindow(401)
        let w2 = appWindow(402)
        let w3 = appWindow(403)
        let otherApp = appWindow(404, pid: 99, appName: "OtherApp")
        let allWindows = [w1, w2, w3, otherApp]
        let image = NSImage(size: w1.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        for item in allWindows { _ = await snapshots.capture(item.identity) }

        let preview = PreviewController()
        defer { preview.hide(animated: false) }
        var performed: [(WindowIdentity, PreviewAction)] = []
        var middleClicked: [WindowIdentity] = []
        var chosen: [WindowIdentity] = []

        func present(_ windows: [TrackedWindow]) async throws {
            preview.show(windows: windows, anchor: anchor, screen: screen, snapshots: snapshots,
                         style: TaskbarStyle(layout: .floating), previewHeight: 180,
                         isStillValid: { true }, canCreateWindow: { _ in true },
                         choose: { chosen.append($0.identity) },
                         perform: { performed.append(($0.identity, $1)) })
            for _ in 0..<80 where preview.isPresenting || preview.isSwitching {
                try await Task.sleep(for: .milliseconds(20))
            }
            await settle()
        }

        // 1. Multi-window preview: red close keeps open, cancels fullSize, sets grace, keeps card if save dialog prevents close, and reflows on confirmed close.
        try await present([w1, w2, w3])
        let initialPanel = try XCTUnwrap(preview.panel)
        let initialWidth = initialPanel.frame.width
        let card1 = try XCTUnwrap(preview.cards.first { $0.identity == w1.identity })
        let card2 = try XCTUnwrap(preview.cards.first { $0.identity == w2.identity })
        let card3 = try XCTUnwrap(preview.cards.first { $0.identity == w3.identity })

        preview.fullSize.schedule(w2, snapshots: snapshots, quality: .native, delay: 0, hovered: { true }, resolve: { w2 })
        await settle()
        XCTAssertNotNil(preview.fullSize.panel)

        card2.performAction(.closeWindow)
        XCTAssertEqual(performed.last?.0, w2.identity)
        XCTAssertEqual(performed.last?.1, .closeWindow)
        XCTAssertTrue(preview.panel === initialPanel, "Multi-window close must keep preview open")
        XCTAssertTrue(card2.active, "Card must stay interactive in case a save dialog cancels close")
        XCTAssertNil(preview.fullSize.identity, "Close must cancel fullSize hover preview immediately")
        XCTAssertNil(preview.fullSize.panel)
        XCTAssertTrue(preview.isWithinPostActionGrace, "Close must arm post-action grace period")

        // Save dialog scenario: window stays in live inventory -> card remains visible.
        preview.syncWindows([w1, w2, w3])
        XCTAssertEqual(preview.cards.map(\.identity), [w1.identity, w2.identity, w3.identity])

        // Confirmed close: card2 is removed, surviving cards stay alive, panel smoothly shrinks.
        preview.syncWindows([w1, w3])
        for _ in 0..<80 where preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        XCTAssertTrue(preview.panel === initialPanel)
        XCTAssertEqual(preview.cards.map(\.identity), [w1.identity, w3.identity])
        XCTAssertTrue(preview.cards[0] === card1 && preview.cards[1] === card3, "Surviving cards must be reused in place")
        XCTAssertFalse(card2.active)
        XCTAssertLessThan(initialPanel.frame.width, initialWidth, "Panel must shrink after card removal")
        XCTAssertEqual(snapshots.displayedThumbnails, [w1.identity, w3.identity])

        // Anchor update aligns reflowed panel cleanly.
        let shiftedAnchor = anchor.offsetBy(dx: 80, dy: 0)
        let beforeShiftX = initialPanel.frame.minX
        preview.updateAnchor(shiftedAnchor, on: screenID)
        for _ in 0..<80 where preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(initialPanel.frame.minX, beforeShiftX)

        // 2. Multi-window minimize: keeps open, cancels fullSize, immediately reflects Minimized state, resists stale scan, confirms, and reverts on failure.
        preview.fullSize.schedule(w1, snapshots: snapshots, quality: .native, delay: 0, hovered: { true }, resolve: { w1 })
        await settle()
        XCTAssertNotNil(preview.fullSize.panel)

        card1.performAction(.minimizeWindow)
        XCTAssertEqual(performed.last?.0, w1.identity)
        XCTAssertEqual(performed.last?.1, .minimizeWindow)
        XCTAssertNotNil(preview.panel, "Multi-window minimize must keep preview open")
        XCTAssertNil(preview.fullSize.identity)
        XCTAssertTrue(preview.isWithinPostActionGrace)
        XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"), "Minimize must reflect optimistic state immediately")
        XCTAssertTrue(card1.active)

        // Stale in-flight scan before AX confirms must not flicker the badge off.
        preview.syncWindows([w1, w3])
        XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))

        // Action failure reverts optimistic minimize immediately.
        preview.revertOptimisticMinimize(for: w1.identity)
        XCTAssertNil(card1.stateLabel)

        // Re-minimize and confirm via syncWindows.
        card1.performAction(.minimizeWindow)
        XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))
        var w1Minimized = w1; w1Minimized.minimized = true
        preview.syncWindows([w1Minimized, w3])
        XCTAssertEqual(card1.stateLabel, L10n.tr("Minimized"))

        // 3. Multi-window middle-click close keeps open and reflows when confirmed; last window closing externally hides preview.
        preview.middleClick = { target in
            middleClicked.append(target.identity)
            return true
        }
        preview.fullSize.schedule(w3, snapshots: snapshots, quality: .native, delay: 0, hovered: { true }, resolve: { w3 })
        await settle()
        card3.middleClick?()
        XCTAssertEqual(middleClicked, [w3.identity])
        XCTAssertNotNil(preview.panel, "Multi-window middle-click close must keep preview open")
        XCTAssertNil(preview.fullSize.identity)
        XCTAssertTrue(preview.isWithinPostActionGrace)

        preview.syncWindows([w1Minimized])
        for _ in 0..<80 where preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(preview.cards.map(\.identity), [w1.identity])

        // 4. Single-window preview: minimize hides immediately.
        let singleCard = try XCTUnwrap(preview.cards.first)
        singleCard.performAction(.minimizeWindow)
        XCTAssertNil(preview.panel, "Single-window minimize must hide preview")

        // Single-window preview: middle-click close hides immediately.
        try await present([w1])
        preview.cards.first?.middleClick?()
        XCTAssertNil(preview.panel, "Single-window middle-click close must hide preview")

        // 5. Single-app multi-window Quit hides immediately; Green New Window hides immediately; Left-click activates and hides.
        try await present([w1, w2])
        preview.cards.first?.performAction(.quitApp)
        XCTAssertNil(preview.panel, "Single-app Quit must hide preview immediately")

        try await present([w1, w2])
        preview.cards.first?.newWindowAvailable = true
        preview.cards.first?.performAction(.newWindow)
        XCTAssertNil(preview.panel, "New Window must hide preview immediately")

        try await present([w1, w2])
        preview.cards.first?.activate()
        XCTAssertEqual(chosen, [w1.identity])
        XCTAssertNil(preview.panel, "Thumbnail click must hide preview")

        // 6. Multi-app overflow preview Quit keeps open while another app's windows remain, then removes quit app's cards on syncWindows.
        try await present([w1, w2, otherApp])
        preview.fullSize.schedule(w1, snapshots: snapshots, quality: .native, delay: 0, hovered: { true }, resolve: { w1 })
        await settle()
        preview.cards.first(where: { $0.identity == w1.identity })?.performAction(.quitApp)
        XCTAssertNotNil(preview.panel, "Multi-app overflow Quit must keep preview open")
        XCTAssertNil(preview.fullSize.identity)
        XCTAssertTrue(preview.isWithinPostActionGrace)

        preview.syncWindows([otherApp])
        for _ in 0..<80 where preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(preview.panel)
        XCTAssertEqual(preview.cards.map(\.identity), [otherApp.identity])

        // 0 remaining cards hides preview.
        preview.syncWindows([])
        XCTAssertNil(preview.panel, "Closing the last remaining card in syncWindows must hide preview")
    }

    func testControllerPreviewContextMenuAndPostActionGracePeriod() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.preview-keep-open-test." + UUID().uuidString
        let w1 = window(501)
        let w2 = window(502)
        let image = NSImage(size: w1.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        for item in [w1, w2] { _ = await snapshots.capture(item.identity) }

        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [:] }, snapshotService: snapshots)
        controller.settings.previewHideDelay = 60
        // Keep action-triggered system scans from replacing the synthetic inventory.
        controller.stopInventoryRefresh()
        let liveMouse = NSEvent.mouseLocation
        let buttonX = liveMouse.x < display.screen.frame.midX ? (display.screen.frame.maxX - 240) : (display.screen.frame.minX + 120)
        let hostWindow = NSWindow(contentRect: NSRect(x: buttonX, y: display.screen.frame.minY + 40, width: 120, height: 32),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        let button = TaskButton()
        button.frame = NSRect(x: 0, y: 0, width: 120, height: 32)
        hostWindow.contentView = button
        hostWindow.orderFrontRegardless()
        defer {
            snapshots.stopProtectedPreviews()
            controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
            controller.preview.hide(animated: false)
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel(); controller.admissionFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            hostWindow.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        XCTAssertTrue(controller.acceptScan(WindowScan(
            windows: [w1, w2], successfulPIDs: [42], runningPIDs: [42], activeSpaces: [:], confirmedClosed: [],
            serverWindowIDs: Set([w1.identity.windowID, w2.identity.windowID]), fullscreenSurfaces: [], frontPID: 42, presentingPID: nil),
            spaceRevision: controller.spaceRevision))

        // Multi-window preview right-click Minimize keeps preview open, sets optimistic Minimized state, and grace prevents early hover dismiss.
        controller.showPreview([w1, w2], button: button, display: display)
        for _ in 0..<60 where controller.preview.isPresenting || controller.preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        XCTAssertNotNil(controller.preview.panel)

        let multiMenu = try XCTUnwrap(controller.preview.contextMenu?(w2))
        let minimizeItem = try XCTUnwrap(multiMenu.items.first { $0.title == L10n.tr("Minimize") })
        XCTAssertTrue(minimizeItem.enabled)
        minimizeItem.perform()
        XCTAssertNotNil(controller.preview.panel, "Multi-window right-click Minimize must keep preview open")
        XCTAssertEqual(controller.preview.cards.first(where: { $0.identity == w2.identity })?.stateLabel, L10n.tr("Minimized"))
        XCTAssertTrue(controller.preview.isWithinPostActionGrace)

        // With pointer outside preview & bar, hideDelay (60ms) alone must NOT dismiss while within 550ms post-action grace.
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertNotNil(controller.preview.panel, "Post-action grace must prevent premature hover dismissal")

        // Right-click Close Window in multi-window preview keeps open and refreshes grace.
        let closeItem = try XCTUnwrap(multiMenu.items.first { $0.title == L10n.tr("Close Window") })
        closeItem.perform()
        XCTAssertNotNil(controller.preview.panel, "Multi-window right-click Close Window must keep preview open")
        XCTAssertTrue(controller.preview.isWithinPostActionGrace)

        // Single-window preview right-click Close Window hides immediately.
        controller.preview.hide(animated: false)
        controller.showPreview([w1], button: button, display: display)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
        for _ in 0..<60 where controller.preview.isPresenting || controller.preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        let singleMenu = try XCTUnwrap(controller.preview.contextMenu?(w1))
        let singleClose = try XCTUnwrap(singleMenu.items.first { $0.title == L10n.tr("Close Window") })
        singleClose.perform()
        XCTAssertNil(controller.preview.panel, "Single-window right-click Close Window must hide preview")

        // Single-window preview right-click Minimize hides immediately.
        controller.showPreview([w1], button: button, display: display)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
        for _ in 0..<60 where controller.preview.isPresenting || controller.preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        let singleMenu2 = try XCTUnwrap(controller.preview.contextMenu?(w1))
        let singleMinimize = try XCTUnwrap(singleMenu2.items.first { $0.title == L10n.tr("Minimize") })
        singleMinimize.perform()
        XCTAssertNil(controller.preview.panel, "Single-window right-click Minimize must hide preview")
    }

}
