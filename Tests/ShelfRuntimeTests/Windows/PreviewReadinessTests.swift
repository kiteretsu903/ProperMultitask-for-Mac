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
        preview.show(windows:[item],anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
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

}
