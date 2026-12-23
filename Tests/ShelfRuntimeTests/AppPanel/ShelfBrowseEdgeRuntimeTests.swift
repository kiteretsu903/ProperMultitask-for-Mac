import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfBrowseEdgeRuntimeTests: XCTestCase {
    @MainActor private func wait(_ message:@autoclosure () -> String,_ predicate:() -> Bool) async throws {
        let deadline = CACurrentMediaTime()+4
        while !predicate() {
            guard CACurrentMediaTime() < deadline else { XCTFail(message()); throw CocoaError(.userCancelled) }
            try await Task.sleep(for:.milliseconds(5))
        }
    }
    @MainActor private func withPortal(glass:Bool,animation:ShelfAnimation = .scale,categories:[String] = ["public.app-category.utilities"],_ body:(ShelfPortal,ShelfCanvas,URL) async throws -> Void) async throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<200).map { "app:\($0)" }
        var tree = ShelfArrangement(root:ids); tree.applePresetApplied = true
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let cache = directory.appendingPathComponent("shelf-catalogue.json")
        let prefixes = ["Alpha","Bravo","Charlie","Delta","Echo","Foxtrot","Golf","Hotel","India","Juliet"]
        let records = ids.enumerated().map { index,id in
            ShelfApplication(id:id,name:"\(prefixes[index%prefixes.count]) \(index)",
                             url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),
                             alternatives:[],revision:"1",keys:[],category:categories[index%categories.count])
        }
        try JSONEncoder().encode(records).write(to:cache)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[cache]),applicationLauncher:{ _, completion in completion(nil) })
        let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
        portal.configure(.init(),alignment:.center,animation:animation,style:style)
        portal.start()
        do {
            let screen = try XCTUnwrap(NSScreen.main)
            portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:style)
            NSApp.activate(ignoringOtherApps:true)
            try await wait("Fixture did not open: visible=\(portal.panel?.isVisible == true), wants=\(portal.intent.wantsVisible), reveal=\(portal.revealProgress), count=\(portal.canvas?.items.count ?? -1)") {
                portal.canvas?.items.count == 200 && portal.panel?.isVisible == true &&
                portal.revealProgress == 1 && !portal.presentationAnimating && portal.canvas?.contentMotionActive == false
            }
            try await body(portal,try XCTUnwrap(portal.canvas),directory)
        } catch { try? await portal.stop(); throw error }
        try await portal.stop()
    }
    @MainActor private final class Input {
        var timestamp = ProcessInfo.processInfo.systemUptime
        var interval = 0.12
        func send(_ canvas:ShelfCanvas,phase:Int64,dx:Double = 0,dy:Double = 0,momentum:Int64 = 0) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:Int32(dy),wheel2:Int32(dx),wheel3:0))
            cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase,value:momentum)
            timestamp += interval; cg.timestamp = UInt64(timestamp*1e9)
            canvas.scroll.scrollWheel(with:try XCTUnwrap(NSEvent(cgEvent:cg)))
        }
        func pull(_ canvas:ShelfCanvas,direction:Double,steps:Int = 3,stepFraction:Double = 0.06) throws {
            try send(canvas,phase:1)
            for _ in 0..<steps { try send(canvas,phase:2,dx:-direction*Double(canvas.pageLayout.geometry.width)*stepFraction) }
        }
        func wheelNotch(_ canvas:ShelfCanvas,dx:Double = 0,dy:Double = 0) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:Int32(dy),wheel2:Int32(dx),wheel3:0))
            timestamp += interval; cg.timestamp = UInt64(timestamp*1e9)
            canvas.scroll.scrollWheel(with:try XCTUnwrap(NSEvent(cgEvent:cg)))
        }
        func key(_ canvas:ShelfCanvas,code:UInt16,modifiers:NSEvent.ModifierFlags = [],characters:String = "") throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:canvas.window?.windowNumber ?? 0,
                context:nil,characters:characters,charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code))
            _ = canvas.key(event)
        }
    }
    @MainActor private func assertButtonsOpacityAnimationCleared(_ buttons: [ShelfHeaderAction], transitionOpacity: Float? = nil, hidden: Bool? = nil) {
        for button in buttons {
            XCTAssertNil(button.layer?.animation(forKey:"opacity"))
            if let transitionOpacity {
                XCTAssertNotNil(button.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
                XCTAssertEqual(button.layer?.opacity ?? -1,transitionOpacity,accuracy:0.001)
            }
            if let hidden {
                XCTAssertEqual(button.isHidden,hidden)
                XCTAssertEqual(button.layer?.opacity ?? 0,1,accuracy:0.001)
            }
        }
    }
    @MainActor func testColdPickerKeepsLiveScenesAndReusesHomeAfterSettling() async throws {
        for glass in [false,true] {
            for destination in [ShelfBrowseMode.categories,.list] {
                try await withPortal(glass:glass) { _,canvas,_ in
                    let home = canvas.scroll, homeStage = canvas.browseStage, surface = canvas.content
                    XCTAssertEqual(canvas.targetPage,0)
                    canvas.modePicker.choose(destination)
                    try await wait("Picker did not switch sections") { canvas.browseMode == destination }
                    XCTAssertTrue(canvas.browseTransition.active)
                    XCTAssertTrue(homeStage.superview === canvas.rootBackdrop)
                    XCTAssertTrue(home.documentView === surface)
                    XCTAssertEqual(canvas.browseStage.layer?.opacity,1)
                    let body = try XCTUnwrap(canvas.browseStage.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
                    let pill = try XCTUnwrap(canvas.modePicker.plate.animation(forKey:"shelf-position"))
                    XCTAssertEqual(pill.duration,body.duration,accuracy:0.001)
                    if !ShelfInteractionMotion.reduced {
                        let span = ShelfBrowseMotion.span
                        let spring = ShelfPageTimeline(motion:ShelfPageMotion(position:0,target:span,bounds:0...span,omega:ShelfBrowseMotion.springOmega),maximumOffset:span)
                        XCTAssertEqual(body.duration,spring.duration,accuracy:0.001)
                    }
                    let input = Input()
                    try input.send(canvas,phase:1,dx:3)
                    try input.send(canvas,phase:4)
                    XCTAssertTrue(canvas.browseTransition.active)
                    XCTAssertFalse(canvas.browseTransition.previewing)
                    try await wait("Picker transition did not finish") { !canvas.browseTransition.active }
                    XCTAssertTrue(homeStage.superview === canvas.parkedBrowseHost)
                    canvas.modePicker.choose(.custom)
                    try await wait("Home did not return") { canvas.browseMode == .custom && !canvas.browseTransition.active }
                    XCTAssertTrue(canvas.scroll === home)
                    XCTAssertTrue(canvas.content === surface)
                }
            }
        }
    }

    @MainActor func testFirstCategoryFolderUsesPreparedPageFromHomeAndList() async throws {
        for start in [ShelfBrowseMode.custom,.list] {
            try await withPortal(glass:true) { _,canvas,_ in
                if start == .list {
                    canvas.modePicker.choose(.list)
                    try await wait("List did not settle") { canvas.browseMode == .list && !canvas.browseTransition.active }
                }
                XCTAssertFalse(canvas.items.contains(where: \.folder))
                canvas.modePicker.choose(.categories)
                try await wait("Categories did not settle") { canvas.browseMode == .categories && !canvas.browseTransition.active }
                let folder = try XCTUnwrap(canvas.items.first(where: \.folder))
                let page = try XCTUnwrap(canvas.folderForegroundClip.subviews.compactMap { $0 as? ShelfScrollView }.first)
                canvas.activate?(folder.id)
                XCTAssertTrue(canvas.scroll === page)
                try await waitForFolder(canvas)
                XCTAssertEqual(canvas.scope,folder.id)
                XCTAssertNotNil(canvas.content.tile(at:0))
            }
        }
    }

    @MainActor func testResizeRetiresPickerTransitionBeforeReversal() async throws {
        try await withPortal(glass:false) { portal,canvas,_ in
            let home = canvas.scroll, homeStage = canvas.browseStage
            canvas.modePicker.choose(.categories)
            try await wait("Categories did not open") { canvas.browseMode == .categories }
            XCTAssertTrue(canvas.browseTransition.canTakeOver)
            canvas.setFrameSize(NSSize(width:canvas.bounds.width-48,height:canvas.bounds.height))
            XCTAssertFalse(canvas.browseTransition.canTakeOver)
            canvas.layoutSubtreeIfNeeded()
            XCTAssertFalse(canvas.browseTransition.active)
            XCTAssertNil(homeStage.superview)
            canvas.modePicker.choose(.custom)
            try await wait("Home did not return") { canvas.browseMode == .custom && !canvas.browseTransition.active }
            XCTAssertFalse(canvas.scroll === home)

            // Switch before AppKit lays out the new bounds.
            let resizedHome = canvas.scroll
            canvas.setFrameSize(NSSize(width:canvas.bounds.width+48,height:canvas.bounds.height))
            portal.switchBrowseMode(.categories)
            XCTAssertFalse(canvas.browseTransition.canTakeOver)
            try await wait("Categories did not settle") { !canvas.browseTransition.active }
            portal.switchBrowseMode(.custom)
            XCTAssertFalse(canvas.scroll === resizedHome)
        }
    }

    @MainActor func testNewScanSupersedesQueuedCatalogueAfterBounceCancellation() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { portal,canvas,directory in
            let data = try Data(contentsOf:directory.appendingPathComponent("shelf-catalogue.json"))
            let current = try JSONDecoder().decode([ShelfApplication].self,from:data)
            let first = try XCTUnwrap(current.first)
            let stale = ShelfApplication(id:first.id,name:"Stale",url:first.url,alternatives:[],revision:"0",keys:[])
            let input = Input()
            try input.pull(canvas,direction:-1)
            XCTAssertTrue(canvas.outerBounceActive)
            portal.applyCatalogue([stale])
            try input.send(canvas,phase:4)
            XCTAssertTrue(canvas.outerBounceActive)
            canvas.cancelOuterBounce()
            XCTAssertEqual(canvas.items.first?.name,first.name)
            portal.applyCatalogue(current)
            // Run behind the bounce cancellation's queued flush.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            XCTAssertEqual(canvas.items.first?.name,first.name)
            XCTAssertEqual(canvas.items.count,current.count)
        }
    }

    @MainActor func testAlphabetGridPreservesHomeBookmarkAndForwardBounceDirection() async throws {
        try await withPortal(glass:false) { portal,canvas,_ in
            let page = canvas.pages-1
            XCTAssertGreaterThan(page,0)
            canvas.navigate?(page)
            try await wait("Home did not settle") { canvas.settledPage == page }
            canvas.selected = nil
            canvas.selectionChanged?(nil)
            XCTAssertNil(portal.intent.focus)
            canvas.modePicker.choose(.list)
            try await wait("List did not open") { canvas.verticalList && !canvas.browseTransition.active }
            XCTAssertEqual(portal.intent.rootFocus,portal.intent.focus)
            portal.toggleAlphabet()
            XCTAssertTrue(canvas.alphabetPresented)
            XCTAssertEqual(canvas.pages,1)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let input = Input()
                try input.pull(canvas,direction:1)
                try input.send(canvas,phase:4)
                XCTAssertTrue(canvas.outerBounceActive)
                try input.send(canvas,phase:1,dx:-5)
                XCTAssertLessThan(try XCTUnwrap(canvas.scroll.layer).transform.m41,-2)
                try input.send(canvas,phase:8)
            }
            canvas.modePicker.choose(.custom)
            try await wait("Home did not return") { canvas.browseMode == .custom && !canvas.browseTransition.active }
            XCTAssertEqual(canvas.settledPage,page)
            XCTAssertEqual(canvas.offset,Double(page))
            XCTAssertEqual(portal.intent.rootPage,page)
            let selected = try XCTUnwrap(canvas.selected)
            XCTAssertEqual(portal.intent.focus,selected)
            XCTAssertEqual(portal.intent.rootFocus,selected)
            let index = try XCTUnwrap(canvas.items.firstIndex { $0.id == selected })
            XCTAssertEqual(canvas.pageLayout.geometry.page(for:index),page)
        }
    }

    @MainActor func testBadgesWaitForOuterPullAndPageDragToSettle() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { portal,canvas,_ in
            let input = Input(), width = Double(canvas.pageLayout.geometry.width)
            let id = try XCTUnwrap(canvas.items.first?.id)
            portal.configureNotificationBadges(enabled:true,badges:[id:"1"])
            try input.pull(canvas,direction:-1,steps:1,stepFraction:0.2)
            let pull = canvas.displayedOuterBounceTranslation
            XCTAssertGreaterThan(pull,0)
            portal.updateNotificationBadges([id:"2"])
            XCTAssertEqual(canvas.items.first?.notificationBadge,"1")
            XCTAssertEqual(canvas.displayedOuterBounceTranslation,pull)
            try input.send(canvas,phase:2,dx:-0.13*width)
            XCTAssertTrue(canvas.outerBounceActive)
            XCTAssertGreaterThan(canvas.displayedOuterBounceTranslation,0)
            XCTAssertLessThan(canvas.displayedOuterBounceTranslation,pull)
            XCTAssertEqual(canvas.offset,0)
            try input.send(canvas,phase:4)
            XCTAssertTrue(canvas.outerBounceActive)
            XCTAssertEqual(canvas.items.first?.notificationBadge,"1")
            try await wait("Badge did not refresh after bounce") {
                !canvas.outerBounceActive && canvas.items.first?.notificationBadge == "2"
            }
            XCTAssertEqual(canvas.settledPage,0)

            try input.pull(canvas,direction:1,steps:1,stepFraction:0.2)
            let offset = canvas.offset
            portal.updateNotificationBadges([id:"3"])
            XCTAssertEqual(canvas.items.first?.notificationBadge,"2")
            XCTAssertEqual(canvas.offset,offset)
            try input.send(canvas,phase:4)
            try await wait("Badge did not refresh after paging") {
                canvas.settledPage == 1 && canvas.items.first?.notificationBadge == "3"
            }
        }
    }

    @MainActor func testCachedHomeTileDropsPressAndRefreshesKeyboardFocus() async throws {
        try await withPortal(glass:false) { portal,canvas,_ in
            let page = canvas.pages-1
            canvas.navigate?(page)
            try await wait("Home did not settle") { canvas.settledPage == page }
            let index = try XCTUnwrap(canvas.pageLayout.geometry.indices(on:page).first)
            let tile = try XCTUnwrap(canvas.content.tile(at:index))
            let art = tile.visibleArtworkFrame
            let location = tile.convert(NSPoint(x:art.midX,y:art.midY),to:nil)
            let window = try XCTUnwrap(canvas.window)
            tile.mouseDown(with:try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseDown,location:location,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)))
            XCTAssertTrue(tile.pressed)
            XCTAssertTrue(tile.chosen)
            portal.switchBrowseMode(.categories)
            XCTAssertFalse(tile.pressed)
            XCTAssertNil(tile.pressedID)
            try await wait("Home did not retire") { !canvas.browseTransition.active }
            XCTAssertTrue(tile.enclosingScrollView?.superview?.superview === canvas.parkedBrowseHost)
            canvas.keyboardFocusVisible = true
            let input = Input()
            try input.pull(canvas,direction:-1)
            XCTAssertTrue(canvas.browseTransition.previewing)
            XCTAssertTrue(tile.window === window)
            XCTAssertEqual(tile.visual.face?.focus,true)
            canvas.keyboardFocusVisible = false
            try input.send(canvas,phase:4)
            try await wait("Home did not return") { canvas.browseMode == .custom && !canvas.browseTransition.active }
            XCTAssertTrue(canvas.content.tile(at:index) === tile)
            XCTAssertEqual(tile.visual.face?.focus,false)
            XCTAssertEqual(tile.visual.face?.pressed,false)
        }
    }

    @MainActor func testPickerDoesNotRecycleHomeWithDeferredBadges() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { portal,canvas,_ in
            let id = try XCTUnwrap(canvas.items.first?.id)
            portal.configureNotificationBadges(enabled:true,badges:[id:"1"])
            canvas.navigate?(1)
            XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            portal.updateNotificationBadges([id:"2"])
            XCTAssertEqual(canvas.items.first?.notificationBadge,"1")
            canvas.modePicker.choose(.list)
            try await wait("List did not open") { canvas.verticalList && !canvas.browseTransition.active }
            canvas.modePicker.choose(.custom)
            try await wait("Home did not return") { canvas.browseMode == .custom && !canvas.browseTransition.active }
            XCTAssertEqual(canvas.items.first { $0.id == id }?.notificationBadge,"2")

            let input = Input()
            portal.switchBrowseMode(.categories)
            portal.updateNotificationBadges([id:"3"])
            try input.pull(canvas,direction:-1,steps:1,stepFraction:0.42)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.send(canvas,phase:4)
            try await wait("Reversal did not return to Home") { canvas.browseMode == .custom && !canvas.browseTransition.active }
            XCTAssertEqual(canvas.items.first { $0.id == id }?.notificationBadge,"3")
        }
    }

    @MainActor func testCompositionEndsPageDragAndReleasesDeferredUpdates() async throws {
        try await withPortal(glass:false) { portal,canvas,_ in
            let input = Input(), id = try XCTUnwrap(canvas.items.first?.id)
            portal.configureNotificationBadges(enabled:true,badges:[:])
            canvas.focusSearch(explicit:false)
            try await wait("Search editor did not open") { canvas.search.activeEditor != nil }
            let editor = try XCTUnwrap(canvas.search.activeEditor)
            for phase in [Int64(4),2] {
                let badge = String(phase)
                try input.pull(canvas,direction:1)
                XCTAssertNotNil(portal.intent.gesture)
                portal.updateNotificationBadges([id:badge])
                editor.setMarkedText("中",selectedRange:NSRange(location:1,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
                XCTAssertTrue(canvas.composing)
                try input.send(canvas,phase:phase)
                XCTAssertNil(portal.intent.gesture)
                editor.setMarkedText("",selectedRange:NSRange(location:0,length:0),replacementRange:NSRange(location:0,length:editor.string.utf16.count))
                editor.unmarkText(); canvas.search.text = ""
                if phase == 2 {
                    try input.send(canvas,phase:2,dx:-50)
                    XCTAssertNil(portal.intent.gesture,"The interrupted stream cannot reclaim the page")
                    try input.send(canvas,phase:4)
                }
                try await wait("Cancelled page drag did not release the badge update") {
                    canvas.offset == 0 && canvas.pageLayout.preparedPageRange == nil && canvas.items.first?.notificationBadge == badge
                }
            }
            let renamed = ShelfApplication(id:id,name:"Updated",url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),
                                           alternatives:[],revision:"2",keys:[])
            portal.applyCatalogue([renamed])
            XCTAssertEqual(canvas.items.first?.name,renamed.name)
        }
    }

    @MainActor func testForwardSwipeDuringPickerReturnToFirstHomePageStaysInHome() async throws {
        for reversePicker in [false,true] {
            try await withPortal(glass:false) { portal,canvas,_ in
                let input = Input()
                portal.switchBrowseMode(.categories)
                if reversePicker {
                    try input.pull(canvas,direction:-1,steps:1,stepFraction:0.42)
                    XCTAssertTrue(canvas.browseTransition.previewing)
                    try input.send(canvas,phase:4)
                } else {
                    try await wait("Categories did not settle") { !canvas.browseTransition.active }
                    canvas.modePicker.choose(.custom)
                }
                try await wait("Home did not open") { canvas.browseMode == .custom }
                XCTAssertGreaterThan(canvas.pages,1)
                XCTAssertEqual(canvas.targetPage,0)
                XCTAssertTrue(canvas.browseTransition.active)
                XCTAssertFalse(canvas.browseTransition.canTakeOver)
                try input.pull(canvas,direction:1)
                XCTAssertFalse(canvas.browseTransition.previewing)
                try input.send(canvas,phase:4)
                try await wait("Swipe did not advance Home") { canvas.browseMode == .custom && canvas.settledPage == 1 }
            }
        }
    }

    @MainActor func testPickerCapturesDisplayedHomePageDuringPlayback() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { portal,canvas,_ in
            let input = Input(), home = canvas.scroll, homeStage = canvas.browseStage, surface = canvas.content
            let width = canvas.pageLayout.geometry.width
            try input.pull(canvas,direction:1,steps:1,stepFraction:0.25)
            try input.send(canvas,phase:4)
            XCTAssertNotNil(home.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            XCTAssertEqual(canvas.targetPage,1)
            portal.switchBrowseMode(.categories)
            XCTAssertTrue(canvas.browseTransition.active)
            XCTAssertFalse(canvas.browseTransition.canTakeOver)
            XCTAssertNil(home.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            let viewport = home.documentVisibleRect
            XCTAssertGreaterThan(viewport.minX,0)
            XCTAssertLessThan(viewport.minX,width)
            XCTAssertNotNil(homeStage.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            XCTAssertTrue(surface.enclosingScrollView === home)
        }
    }

    @MainActor func testOutwardTakeoverTracksOnlyFingerTravelBeforeHome() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { _,canvas,_ in
            canvas.navigate?(1)
            try await wait("Home did not reach page one") { canvas.settledPage == 1 }
            let input = Input(), width = Double(canvas.pageLayout.geometry.width)
            input.interval = 0.01
            try input.pull(canvas,direction:-1,steps:1,stepFraction:0.2)
            let release = canvas.offset
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.targetPage,0)
            XCTAssertEqual(canvas.settledPage,1)
            try input.send(canvas,phase:1,dx:5)
            XCTAssertEqual((release-canvas.offset)*width,5,accuracy:0.01)
            try input.send(canvas,phase:2,dx:5)
            XCTAssertGreaterThan(canvas.offset,0)
            XCTAssertEqual((release-canvas.offset)*width,10,accuracy:0.01)
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.targetPage,1)
            try await wait("Stopping the swipe did not snap to the near page") {
                canvas.settledPage == 1 && canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) == nil
            }
        }
    }

    @MainActor func testPageReversalBeforeCommitRetainsWarmTilesAcrossTheNextBoundary() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { _,canvas,_ in
            let input = Input(), width = Double(canvas.pageLayout.geometry.width)
            let geometry = canvas.pageLayout.geometry
            let next = geometry.indices(on:2)
            XCTAssertFalse(next.isEmpty)
            try await wait("Page two never warmed") { next.allSatisfy { canvas.content.tile(at:$0) != nil } }
            let tiles = canvas.content.preparedTiles
            input.interval = 0.01
            try input.pull(canvas,direction:1,steps:1,stepFraction:0.3)
            let release = canvas.offset
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.targetPage,1)
            try input.send(canvas,phase:1,dx:10)
            XCTAssertEqual((release-canvas.offset)*width,10,accuracy:0.01)
            try input.send(canvas,phase:2,dx:-0.8*width)
            XCTAssertGreaterThan(canvas.offset,1)
            XCTAssertEqual(canvas.content.preparedTiles,tiles)
            try input.send(canvas,phase:4)
            try await wait("Chained swipe did not settle") { canvas.settledPage == 2 }
            canvas.navigate?(canvas.pages-1)
            try await wait("Final page did not settle") { canvas.settledPage == canvas.pages-1 }
            XCTAssertNil(canvas.content.tile(at:0))
        }
    }

    @MainActor func testReversalDuringCoalescedInputDropsUnshownTravel() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { portal,canvas,_ in
            let input = Input(), width = Double(canvas.pageLayout.geometry.width)
            try input.send(canvas,phase:1,dx:-10)
            // Pause just the clip clock so layout and reversal share a frame.
            let clip = try XCTUnwrap(canvas.scroll.contentView.layer)
            clip.timeOffset = clip.convertTime(CACurrentMediaTime(),from:nil)
            clip.speed = 0
            try input.send(canvas,phase:2,dx:-0.25*width)
            canvas.content.needsLayout = true
            canvas.content.layoutSubtreeIfNeeded()
            XCTAssertTrue(canvas.bodyInputBlocked)
            XCTAssertLessThan(canvas.trackedOffset,canvas.offset)
            try input.send(canvas,phase:2,dx:20)
            XCTAssertFalse(canvas.bodyInputBlocked)
            XCTAssertLessThan(canvas.offset,portal.intent.offset)
            clip.timeOffset = 0
            clip.speed = 1
            // After a pause there is no release velocity. Raw travel still
            // crosses the threshold even though we discarded unshown travel.
            try input.send(canvas,phase:4)
            try await wait("Corrected swipe did not settle") { canvas.settledPage == 1 }

            canvas.navigate?(2)
            try await wait("Home did not reach page two") { canvas.settledPage == 2 }
            clip.timeOffset = clip.convertTime(CACurrentMediaTime(),from:nil)
            clip.speed = 0
            try input.send(canvas,phase:1,dx:-10)
            for _ in 0..<3 {
                try input.send(canvas,phase:2,dx:-0.25*width)
                try input.send(canvas,phase:2,dx:0.25*width)
            }
            try input.send(canvas,phase:2,dx:-1.25*width)
            XCTAssertEqual(canvas.offset,3,accuracy:0.001)
            try input.send(canvas,phase:2,dx:2.25*width)
            XCTAssertEqual(canvas.offset,1,accuracy:0.001)
            clip.timeOffset = 0
            clip.speed = 1
            try input.send(canvas,phase:4)
            try await wait("Reversed swipe did not settle") { canvas.settledPage == 1 }
        }
    }

    @MainActor func testReversalFollowsPresentedPageAndKeepsInterruptedRoute() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { _,canvas,_ in
            let input = Input(), width = Double(canvas.pageLayout.geometry.width)
            let clip = try XCTUnwrap(canvas.scroll.contentView.layer)
            canvas.navigate?(1)
            try await wait("Home never showed an intermediate frame") {
                let x = clip.presentation()?.bounds.minX ?? 0
                return x > 0.25*width && x < 0.95*width
            }
            let displayed = try XCTUnwrap(clip.presentation()).bounds.minX
            try input.send(canvas,phase:1,dx:10)
            XCTAssertEqual(canvas.offset*width,displayed-10,accuracy:5)
            try input.send(canvas,phase:8)
            try await wait("Home did not return to page one") { canvas.settledPage == 1 }

            let last = canvas.pages-1
            canvas.navigate?(last)
            let index = try XCTUnwrap(canvas.pageLayout.geometry.indices(on:last).first)
            let distant = try XCTUnwrap(canvas.content.tile(at:index))
            try input.send(canvas,phase:1,dx:10)
            XCTAssertTrue(canvas.content.tile(at:index) === distant)
            try input.send(canvas,phase:8)
            try await wait("Long navigation did not finish") { canvas.settledPage == last }
            XCTAssertTrue(canvas.content.tile(at:index) === distant)
            XCTAssertNil(canvas.content.tile(at:0))

            canvas.navigate?(0)
            try await wait("Home did not return to the first page") { canvas.settledPage == 0 }
            canvas.navigate?(last)
            canvas.beforePointerHit?()
            try input.pull(canvas,direction:1)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.custom)
            XCTAssertEqual(canvas.targetPage,1)
            XCTAssertFalse(canvas.browseTransition.active)
        }
    }

    @MainActor func testOutwardPullTakesOverSettleAcrossEventsAndBlocksShiftedHits() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { portal,canvas,_ in
            let input = Input(), width = Double(canvas.pageLayout.geometry.width)
            canvas.navigate?(1)
            try await wait("Home did not reach page one") { canvas.settledPage == 1 }
            try input.pull(canvas,direction:-1,steps:2,stepFraction:0.6)
            XCTAssertEqual(canvas.offset,0)
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:2,dx:0.05*width)
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:2,dx:-0.14*width)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.targetPage,0)
            XCTAssertEqual(canvas.settledPage,1)
            try input.pull(canvas,direction:-1,steps:1,stepFraction:0.05)
            XCTAssertGreaterThan(canvas.offset,0)
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:2,dx:0.14*width)
            XCTAssertTrue(canvas.outerBounceActive)
            XCTAssertEqual(canvas.settledPage,0)
            XCTAssertEqual(portal.intent.page,0)
            XCTAssertNil(canvas.pageLayout.preparedPageRange)
            XCTAssertGreaterThan(canvas.displayedOuterBounceTranslation,2)
            canvas.beforePointerHit?()
            XCTAssertTrue(canvas.bodyInputBlocked)
            let tile = try XCTUnwrap(canvas.content.preparedTiles.first)
            let point = tile.convert(NSPoint(x:tile.bounds.midX,y:tile.bounds.midY),to:canvas.superview)
            XCTAssertTrue(canvas.hitTest(point) === canvas)
            try input.send(canvas,phase:8)
            XCTAssertFalse(canvas.bodyInputBlocked)
            try input.send(canvas,phase:1,dx:4)
            XCTAssertTrue(canvas.outerBounceActive)
            canvas.beforePointerHit?()
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:4)

            canvas.navigate?(1)
            try await wait("Home did not return to page one") { canvas.settledPage == 1 }
            canvas.navigate?(0)
            XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            let renamed = ShelfApplication(id:"app:0",name:"Renamed",url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),
                                           alternatives:[],revision:"2",keys:[],category:"public.app-category.utilities")
            portal.applyCatalogue([renamed])
            canvas.beforePointerHit?()
            XCTAssertNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            try input.pull(canvas,direction:-1,steps:1,stepFraction:1.2)
            XCTAssertTrue(canvas.outerBounceActive)
            try input.send(canvas,phase:4)
            try await wait("Interrupted Home bounce did not deliver the pending catalogue") {
                !canvas.outerBounceActive && canvas.items.first?.name == renamed.name
            }
            XCTAssertEqual(canvas.pointerLightBlocked?(),false)
        }
    }

    @MainActor func testOuterBounceAndPullbackIntoPreparedPage() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { _,canvas,_ in
            let input = Input()
            try input.pull(canvas,direction:-1)
            XCTAssertTrue(canvas.outerBounceActive)
            try input.key(canvas,code:116) // PageUp
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:4,dx:5)
            XCTAssertFalse(canvas.outerBounceActive)
            XCTAssertFalse(canvas.bodyInputBlocked)

            try input.pull(canvas,direction:-1)
            XCTAssertGreaterThan(try XCTUnwrap(canvas.scroll.layer).transform.m41,0)
            try input.send(canvas,phase:4)
            XCTAssertNotNil(canvas.scroll.layer?.animation(forKey:ShelfCanvas.outerBounceAnimationKey))
            try await wait("Home bounce did not settle") { !canvas.outerBounceActive }
            XCTAssertEqual(canvas.scroll.layer?.transform.m41,0)
            try input.pull(canvas,direction:-1,steps:1)
            let width = Double(canvas.pageLayout.geometry.width)
            try input.send(canvas,phase:2,dx:-0.26*width)
            XCTAssertFalse(canvas.outerBounceActive)
            XCTAssertEqual(canvas.offset,0.2,accuracy:0.005)
            try input.send(canvas,phase:2,dx:-0.4*width)
            XCTAssertEqual(canvas.offset,0.6,accuracy:0.005)
            try input.send(canvas,phase:4)
            try await wait("Pullback did not reach page one") { canvas.settledPage == 1 }
            XCTAssertNil(canvas.pageLayout.preparedPageRange)

            canvas.modePicker.choose(.list)
            try await wait("List did not open") { canvas.verticalList && !canvas.browseTransition.active }
            try input.pull(canvas,direction:1)
            XCTAssertTrue(canvas.outerBounceActive)
            try input.key(canvas,code:121)
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:4,dx:-5)
            XCTAssertFalse(canvas.outerBounceActive)
            XCTAssertNil(canvas.scroll.layer?.animation(forKey:ShelfCanvas.outerBounceAnimationKey))
            let y = canvas.listScrollY
            XCTAssertGreaterThan(y,0)
            try input.pull(canvas,direction:1)
            XCTAssertLessThan(try XCTUnwrap(canvas.scroll.layer).transform.m41,0)
            XCTAssertEqual(canvas.listScrollY,y,accuracy:0.5)
            try input.send(canvas,phase:4)
            try input.send(canvas,phase:128) // kCGScrollPhaseMayBegin
            XCTAssertTrue(canvas.outerBounceActive)
            XCTAssertNotNil(canvas.scroll.layer?.animation(forKey:ShelfCanvas.outerBounceAnimationKey))
            try input.send(canvas,phase:1,dx:-5)
            XCTAssertNil(canvas.scroll.layer?.animation(forKey:ShelfCanvas.outerBounceAnimationKey))
            XCTAssertLessThan(canvas.displayedOuterBounceTranslation,-5)
            try input.send(canvas,phase:4)
            try await wait("List bounce did not settle") { !canvas.outerBounceActive }
            XCTAssertEqual(canvas.scroll.layer?.transform.m41,0)
            XCTAssertEqual(canvas.listScrollY,y,accuracy:0.5)

            try input.pull(canvas,direction:1)
            try input.send(canvas,phase:4)
            try input.pull(canvas,direction:-1,steps:1)
            XCTAssertTrue(canvas.browseTransition.previewing)
            XCTAssertFalse(canvas.outerBounceActive)
            try input.send(canvas,phase:8)
            try await wait("List preview did not cancel") { !canvas.browseTransition.active }
            XCTAssertTrue(canvas.verticalList)
            XCTAssertFalse(canvas.outerBounceActive)
        }
    }

    @MainActor func testProductionPreviewCancelsWithoutStateChangesAndCommitsPreparedSceneWithBookmarks() async throws {
        for glass in [false,true] {
            try await withPortal(glass:glass) { portal,canvas,directory in
                let input = Input(), preferences = directory.appendingPathComponent("shelf-browse.json")
                let last = canvas.pages-1
                canvas.navigate?(last)
                try await wait("Home did not settle: pages=\(canvas.pages) settled=\(canvas.settledPage) target=\(canvas.targetPage) offset=\(canvas.offset) intent=\(portal.intent.page)/\(portal.intent.target)/\(portal.intent.offset)") { canvas.settledPage == last && canvas.offset == Double(last) }
                let source = canvas.content, scroll = canvas.scroll, scrollStage = canvas.browseStage
                let bookmark = portal.intent.focus, epoch = portal.intent.navigationEpoch
                let saved = try? Data(contentsOf:preferences)
                canvas.focusSearch(explicit:false)
                try await wait("Default empty search editor is not ready") { canvas.search.activeEditor != nil }
                let editor = try XCTUnwrap(canvas.search.activeEditor)
                try input.pull(canvas,direction:1,steps:2)
                XCTAssertTrue(canvas.browseTransition.previewing)
                if !ShelfInteractionMotion.reduced {
                    let layer = try XCTUnwrap(canvas.browseStage.layer)
                    XCTAssertLessThan(layer.sublayerTransform.m22,1)
                    XCTAssertGreaterThan(abs(layer.sublayerTransform.m13),0)
                    XCTAssertLessThan(layer.sublayerTransform.m41,0)
                }
                XCTAssertTrue(canvas.content === source); XCTAssertTrue(canvas.scroll === scroll)
                XCTAssertEqual(canvas.browseMode,.custom); XCTAssertEqual(portal.intent.navigationEpoch,epoch)
                XCTAssertEqual(portal.intent.focus,bookmark); XCTAssertEqual(try? Data(contentsOf:preferences),saved)
                XCTAssertTrue(canvas.window?.firstResponder === editor)
                let tile = try XCTUnwrap(source.preparedTiles.first)
                XCTAssertFalse(tile.activateItem(),"Retained AX cannot launch while the body previews")
                XCTAssertFalse(tile.showContextMenu(),"Retained AX menus cannot expose commands during a preview")
                for (code,characters) in [(UInt16(36),"\r"),(UInt16(125),String(UnicodeScalar(0xF701)!))] {
                    let key = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:canvas.window!.windowNumber,context:nil,characters:characters,charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code))
                    editor.keyDown(with:key)
                }
                canvas.search.submit?(); canvas.search.moveDown?()
                XCTAssertTrue(canvas.window?.firstResponder === editor)
                XCTAssertEqual(portal.intent.focus,bookmark); XCTAssertNil(portal.intent.launch)
                XCTAssertTrue(portal.intent.wantsVisible)
                let headerPoint = canvas.convert(NSPoint(x:canvas.settingsButton.frame.midX,y:canvas.settingsButton.frame.midY),to:canvas.superview)
                let headerHit = try XCTUnwrap(canvas.hitTest(headerPoint))
                XCTAssertTrue(headerHit === canvas.settingsButton || headerHit.isDescendant(of:canvas.settingsButton))
                canvas.escape?()
                XCTAssertFalse(canvas.browseTransition.active)
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.browseStage.layer).sublayerTransform))
                XCTAssertEqual(canvas.browseStage.layer?.opacity,1)
                XCTAssertTrue(canvas.content === source); XCTAssertEqual(canvas.offset,Double(last))
                XCTAssertEqual(try? Data(contentsOf:preferences),saved)
                try input.send(canvas,phase:4)
                try input.pull(canvas,direction:1,steps:1)
                XCTAssertTrue(canvas.browseTransition.previewing)
                XCTAssertNil(canvas.beginDrag?(try XCTUnwrap(tile.content?.id)),"A retained press cannot begin a drag during preview")
                editor.setMarkedText("中",selectedRange:NSRange(location:1,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
                XCTAssertTrue(canvas.composing)
                try input.send(canvas,phase:4)
                XCTAssertFalse(canvas.browseTransition.active,"Beginning composition cannot orphan the preview's terminal event")
                editor.setMarkedText("",selectedRange:NSRange(location:0,length:0),replacementRange:NSRange(location:0,length:editor.string.utf16.count))
                editor.unmarkText(); canvas.search.text = ""
                try input.pull(canvas,direction:1,steps:1)
                XCTAssertTrue(canvas.browseTransition.previewing)
                canvas.project(canvas.items,scope:nil,title:"",searching:false,selection:canvas.selected)
                XCTAssertFalse(canvas.browseTransition.active)
                try input.send(canvas,phase:2,dx:-Double(canvas.pageLayout.geometry.width)*0.08)
                XCTAssertFalse(canvas.browseTransition.active,"A cancelled stream cannot reacquire edge ownership without a new gesture")
                try input.send(canvas,phase:4)
                try input.pull(canvas,direction:1)
                try input.send(canvas,phase:4)
                XCTAssertEqual(canvas.browseMode,.categories)
                XCTAssertFalse(canvas.content === source)
                XCTAssertTrue(canvas.browseTransition.active)
                if !ShelfInteractionMotion.reduced {
                    XCTAssertNotNil(canvas.browseStage.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
                }
                XCTAssertEqual(canvas.browseStage.layer?.opacity,1)
                XCTAssertFalse(tile.activateItem(),"The retained opposite scene cannot expose AX actions through its temporary owner")
                XCTAssertFalse(tile.showContextMenu())
                let committed = canvas.content
                try await wait("Committed transition did not retire") { !canvas.browseTransition.active }
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.browseStage.layer).sublayerTransform))
                XCTAssertEqual(canvas.browseStage.layer?.opacity,1)
                XCTAssertTrue(scrollStage.superview === canvas.parkedBrowseHost)
                XCTAssertTrue(canvas.content === committed)
                XCTAssertTrue(committed.preparedTiles.allSatisfy { $0.canvas === canvas })
                try input.pull(canvas,direction:-1); try input.send(canvas,phase:4)
                XCTAssertEqual(canvas.browseMode,.custom)
                XCTAssertEqual(canvas.targetPage,last); XCTAssertEqual(canvas.selected,bookmark)
                try await wait("Bookmark return did not retire") { !canvas.browseTransition.active }
            }
        }
    }

    @MainActor func testLinearLastToFirstContinuityTriggerParityAndChromeCoordination() async throws {
        let categoryKeys = [
            "business","developer-tools","education","entertainment","finance","games",
            "graphics-design","healthcare-fitness","lifestyle","medical","music","news",
            "photography","productivity","reference","social-networking","sports","travel",
            "utilities","video","weather"
        ].map { "public.app-category."+$0 }
        try await withPortal(glass:true,categories:categoryKeys) { portal,canvas,directory in
            let input = Input()
            let homeLast = canvas.pages-1
            XCTAssertGreaterThan(homeLast,0)

            // Outer left bound at Home page 0 does not wrap.
            try input.pull(canvas,direction:-1); try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.custom); XCTAssertEqual(canvas.targetPage,0)
            try input.key(canvas,code:123,modifiers:[.command])
            XCTAssertEqual(canvas.browseMode,.custom); XCTAssertEqual(canvas.targetPage,0)

            // Chained swipe while internal pagePlayback settles onto Home's last page preserves displayed offset without teleporting, and recovers cleanly if cancelled.
            canvas.navigate?(homeLast-1)
            try await wait("Home did not reach penultimate page") { canvas.settledPage == homeLast-1 && canvas.offset == Double(homeLast-1) }
            try input.pull(canvas,direction:1,steps:3)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.targetPage,homeLast)
            XCTAssertEqual(canvas.settledPage,homeLast-1,"Test assumes pagePlayback is still settling toward last page")
            XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            try input.pull(canvas,direction:1,steps:2)
            XCTAssertTrue(canvas.browseTransition.previewing,"Outward swipe while settling onto edge page must immediately start cross-section preview")
            let interruptedMinX = canvas.scroll.contentView.bounds.minX
            XCTAssertLessThan(interruptedMinX,CGFloat(homeLast)*canvas.pageLayout.geometry.width)
            try input.send(canvas,phase:8)
            try await wait("Cancelled preview did not finish settling interrupted pagePlayback") {
                !canvas.browseTransition.active && canvas.settledPage == homeLast && canvas.offset == Double(homeLast)
            }
            canvas.navigate?(homeLast-1)
            try await wait("Home did not return to penultimate page for Cmd+F check") { canvas.settledPage == homeLast-1 && canvas.offset == Double(homeLast-1) }
            try input.pull(canvas,direction:1,steps:3)
            try input.send(canvas,phase:4)
            try input.pull(canvas,direction:1,steps:2)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.key(canvas,code:3,modifiers:[.command],characters:"f")
            XCTAssertFalse(canvas.browseTransition.active)
            try input.send(canvas,phase:4)
            try await wait("Cmd+F cancel did not finish settling interrupted pagePlayback") {
                canvas.settledPage == homeLast && canvas.offset == Double(homeLast)
            }
            canvas.navigate?(homeLast-1)
            try await wait("Home did not return to penultimate page") { canvas.settledPage == homeLast-1 && canvas.offset == Double(homeLast-1) }
            try input.pull(canvas,direction:1,steps:3)
            try input.send(canvas,phase:4)
            try input.pull(canvas,direction:1,steps:2)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertEqual(canvas.targetPage,0,"Entering Categories from Home must land on Categories first page")

            // Onward chained swipe during Categories transition settle immediately advances to Categories page 1.
            XCTAssertTrue(canvas.browseTransition.active)
            let categoriesLast = canvas.pages-1
            XCTAssertGreaterThan(categoriesLast,0,"Fixture should have multiple Categories pages")
            let width = Double(canvas.pageLayout.geometry.width)
            try input.send(canvas,phase:1,dx:-0.004*width)
            XCTAssertTrue(canvas.browseTransition.active)
            try input.send(canvas,phase:2,dx:-0.01*width)
            XCTAssertFalse(canvas.browseTransition.active,"Onward swipe during transition settle must retire the transition and chain")
            XCTAssertEqual(canvas.offset,0.014,accuracy:0.003)
            try input.send(canvas,phase:2,dx:-0.16*width)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertEqual(canvas.targetPage,1)
            try await wait("Categories page 1 did not settle") { canvas.settledPage == 1 && canvas.offset == 1 }

            // Header bookmark vs edge entry: jump to Categories last page and cross into List.
            canvas.navigate?(categoriesLast)
            try await wait("Categories did not settle on last page") { canvas.settledPage == categoriesLast && canvas.offset == Double(categoriesLast) }
            try input.key(canvas,code:124,modifiers:[.command])
            XCTAssertEqual(canvas.browseMode,.list)
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton],transitionOpacity:0)
            try await wait("Categories -> List transition did not retire") { !canvas.browseTransition.active }
            XCTAssertFalse(canvas.letterIndex.isHidden)
            XCTAssertEqual(canvas.letterIndex.layer?.opacity ?? 0,1,accuracy:0.001)
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton],hidden:true)

            // List outer right bound does not wrap; vertical PageDown/wheel scroll vertically while Cmd+Left crosses to Categories last page.
            try input.key(canvas,code:124,modifiers:[.command])
            XCTAssertEqual(canvas.browseMode,.list)
            try input.key(canvas,code:121) // PageDown
            XCTAssertEqual(canvas.browseMode,.list)
            XCTAssertGreaterThan(canvas.listScrollY,0)
            let savedListY = canvas.listScrollY

            // Header switch to Home restores Home's bookmark (homeLast), then header switch back to List preserves savedListY.
            portal.switchBrowseMode(.custom)
            XCTAssertEqual(canvas.browseMode,.custom)
            XCTAssertEqual(canvas.targetPage,homeLast)
            try await wait("Header switch to Home did not retire") { !canvas.browseTransition.active }
            portal.switchBrowseMode(.list)
            XCTAssertEqual(canvas.browseMode,.list)
            XCTAssertEqual(canvas.listScrollY,savedListY,accuracy:1.0)
            try await wait("Header switch to List did not retire") { !canvas.browseTransition.active }

            // Horizontal wheel leftward from List crosses to Categories last page.
            try input.wheelNotch(canvas,dx:3,dy:0)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertEqual(canvas.targetPage,categoriesLast,"Entering Categories backward from List must land on Categories last page")
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton],transitionOpacity:1)
            try await wait("Wheel return to Categories did not retire") { !canvas.browseTransition.active }
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton],hidden:false)
            XCTAssertTrue(canvas.letterIndex.isHidden)
            XCTAssertEqual(canvas.letterIndex.layer?.opacity ?? 0,1,accuracy:0.001)

            // Reverse pullback takeover while settling: commit Categories page 0 -> Home, then pull back to Categories without recreating Categories content.
            canvas.navigate?(0)
            try await wait("Categories did not settle on page 0") { canvas.settledPage == 0 && canvas.offset == 0 }
            let categoriesContent = canvas.content
            try input.pull(canvas,direction:-1,steps:3); try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.custom)
            XCTAssertEqual(canvas.targetPage,homeLast)
            XCTAssertTrue(canvas.browseTransition.active)
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton],transitionOpacity:0)
            XCTAssertFalse(canvas.densityPicker.isHidden)
            XCTAssertFalse(canvas.categoryManagerButton.isHidden)
            try input.send(canvas,phase:1,dx:-0.007*width)
            XCTAssertTrue(canvas.browseTransition.active)
            XCTAssertFalse(canvas.browseTransition.previewing,"Small eligible reverse delta below 0.008 must stay pending for takeover")
            try input.send(canvas,phase:2,dx:-0.18*width)
            XCTAssertTrue(canvas.browseTransition.previewing,"Opposite-direction pull during settle must take over the live pair")
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertTrue(canvas.content === categoriesContent,"Taken-over reversal must restore the original Categories content")
            try await wait("Takeover return did not retire") { !canvas.browseTransition.active }

            // Interrupted reverse header switches reclaim the live retiring scene, keep category buttons free of stray animations, and maintain corridor separation mid-flight.
            portal.switchBrowseMode(.custom)
            try await wait("Header switch to Home did not retire") { !canvas.browseTransition.active }
            let originalHome = canvas.scroll, originalHomeStage = canvas.browseStage
            portal.switchBrowseMode(.categories)
            let displacedCategoriesStage = canvas.browseStage
            portal.switchBrowseMode(.custom)
            XCTAssertEqual(canvas.browseMode,.custom)
            XCTAssertTrue(canvas.scroll === originalHome,"Rapid reverse header switch must reclaim the live displaced Home scene")
            let displacedFade = try XCTUnwrap((displacedCategoriesStage.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)?.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "opacity" })
            XCTAssertEqual(try XCTUnwrap(displacedFade.values?.last as? NSNumber).doubleValue,0,accuracy:0.001)
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton])
            try await wait("Interrupted reverse header switch did not retire") { !canvas.browseTransition.active }
            assertButtonsOpacityAnimationCleared([canvas.densityPicker,canvas.categoryManagerButton],hidden:true)

            func centeredX(_ frame:CGRect,_ transform:CATransform3D) -> CGFloat {
                let cx = frame.midX, cy = frame.midY
                let w = max(0.001,cx*transform.m14+cy*transform.m24+transform.m44)
                return (cx*transform.m11+cy*transform.m21+transform.m41)/w-cx
            }
            let pageWidth = max(canvas.pageLayout.geometry.width,canvas.bounds.width)
            let distance = pageWidth+CGFloat(ShelfBrowseMotion.gap)
            portal.switchBrowseMode(.categories)
            let midCategories = canvas.scroll, midCategoriesStage = canvas.browseStage
            try await wait("Home -> Categories did not reach mid-flight presentation") {
                guard let homeT = originalHomeStage.layer?.presentation()?.sublayerTransform,
                      let catT = midCategoriesStage.layer?.presentation()?.sublayerTransform else { return false }
                return centeredX(originalHome.frame,homeT) < -20 && centeredX(midCategories.frame,catT) > 20
            }
            portal.switchBrowseMode(.custom)
            XCTAssertEqual(canvas.browseMode,.custom)
            XCTAssertTrue(canvas.scroll === originalHome,"Mid-flight reverse header switch must reclaim the live Home scene")
            let homeValues = try XCTUnwrap((originalHomeStage.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)?.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "sublayerTransform" }?.values as? [NSValue])
            let catValues = try XCTUnwrap((midCategoriesStage.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)?.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "sublayerTransform" }?.values as? [NSValue])
            let homeXs = homeValues.map { centeredX(originalHome.frame,$0.caTransform3DValue) }
            let catXs = catValues.map { centeredX(midCategories.frame,$0.caTransform3DValue) }
            XCTAssertEqual(homeXs.count,catXs.count)
            XCTAssertFalse(homeXs.isEmpty)
            XCTAssertLessThan(try XCTUnwrap(homeXs.first),-10)
            XCTAssertGreaterThan(try XCTUnwrap(homeXs.first),-distance+10)
            XCTAssertEqual(try XCTUnwrap(homeXs.last),0,accuracy:0.001)
            XCTAssertGreaterThan(try XCTUnwrap(catXs.first),10)
            XCTAssertEqual(try XCTUnwrap(catXs.last),distance,accuracy:0.001)
            for i in homeXs.indices {
                XCTAssertGreaterThanOrEqual(catXs[i]-homeXs[i],pageWidth-1,"Reclaimed Home and outgoing Categories overlapped at keyframe \(i)")
            }
            try await wait("Mid-flight reverse header switch did not retire") { !canvas.browseTransition.active }

            // Reversing a Categories -> List edge swipe that interrupted Categories paging preserves fractional offset and finishes settling.
            portal.switchBrowseMode(.categories)
            try await wait("Categories did not reopen") { canvas.browseMode == .categories && !canvas.browseTransition.active }
            canvas.navigate?(categoriesLast-1)
            try await wait("Categories did not reach penultimate page") { canvas.settledPage == categoriesLast-1 && canvas.offset == Double(categoriesLast-1) }
            try input.pull(canvas,direction:1,steps:3)
            try input.send(canvas,phase:4)
            XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            try input.pull(canvas,direction:1,steps:3)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.list)
            try input.pull(canvas,direction:-1,steps:3)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertLessThan(canvas.offset,Double(categoriesLast))
            try await wait("Taken-over Categories did not finish settling") {
                !canvas.browseTransition.active && canvas.settledPage == categoriesLast &&
                canvas.offset == Double(categoriesLast) &&
                canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) == nil
            }

            // Escaping while paginated search results are settling restores Home's bookmark cleanly without restarting pagePlayback.
            portal.switchBrowseMode(.custom)
            try await wait("Home did not reopen for search Esc check") { canvas.browseMode == .custom && !canvas.browseTransition.active }
            let catalogueData = try Data(contentsOf:directory.appendingPathComponent("shelf-catalogue.json"))
            let searchable = try JSONDecoder().decode([ShelfApplication].self,from:catalogueData).map {
                ShelfApplication(id:$0.id,name:$0.name,url:$0.url,alternatives:$0.alternatives,revision:$0.revision,keys:["a"],category:$0.category)
            }
            portal.applyCatalogue(searchable)
            canvas.navigate?(homeLast)
            try await wait("Home did not settle on last page for search Esc check") { canvas.settledPage == homeLast && canvas.offset == Double(homeLast) }
            canvas.search.text = "a"; canvas.queryChanged?("a")
            try await wait("Paginated search did not project") {
                portal.intent.query == "a" && canvas.pages > 1 && canvas.settledPage == 0 && canvas.offset == 0
            }
            try input.pull(canvas,direction:1,steps:3); try input.send(canvas,phase:4)
            let searchPlayback = try XCTUnwrap(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) as? CAKeyframeAnimation)
            let searchStartX = try XCTUnwrap(searchPlayback.values?.first as? NSNumber).doubleValue
            XCTAssertEqual(canvas.settledPage,0)
            XCTAssertLessThan(searchStartX/Double(canvas.pageLayout.geometry.width),0.9)
            try input.key(canvas,code:53)
            XCTAssertTrue(portal.intent.query.isEmpty)
            XCTAssertEqual(canvas.targetPage,homeLast)
            XCTAssertEqual(canvas.settledPage,homeLast)
            XCTAssertEqual(canvas.offset,Double(homeLast),accuracy:0.001)
            XCTAssertNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
        }
    }

    @MainActor func testReverseGlassReopenResumesInterruptedPageSettle() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:true,animation:.genie) { portal,canvas,_ in
            let input = Input()
            let screen = try XCTUnwrap(NSScreen.main)
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32)
            let style = TaskbarStyle(renderingMode:.liquidGlass)
            XCTAssertGreaterThan(canvas.pages,1)
            try input.pull(canvas,direction:1,steps:3); try input.send(canvas,phase:4)
            XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            portal.dismiss(.escape)
            try await wait("Genie close did not start") { portal.presentationAnimating && !portal.intent.wantsVisible }
            portal.toggle(at:anchor,on:screen,style:style)
            try await wait("Reverse-glass reopen did not finish settling interrupted page") {
                !portal.presentationAnimating && portal.intent.wantsVisible &&
                canvas.settledPage == 1 && canvas.offset == 1 &&
                canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) == nil
            }
        }
    }

    @MainActor func testPreviewPreservesIncomingOffscreenTransformAcrossAppKitLayoutPass() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        try await withPortal(glass:false) { _,canvas,_ in
            @MainActor func stageCenteredX(_ stage:ShelfBrowseStage) -> CGFloat {
                let frame = stage.subviews.first?.frame ?? stage.bounds
                let t = stage.layer?.sublayerTransform ?? CATransform3DIdentity
                let cx = frame.midX, cy = frame.midY
                let w = max(0.001,cx*t.m14+cy*t.m24+t.m44)
                return (cx*t.m11+cy*t.m21+t.m41)/w-cx
            }
            let input = Input()
            let last = canvas.pages-1
            canvas.navigate?(last)
            try await wait("Home did not reach last page") { canvas.settledPage == last && canvas.offset == Double(last) }
            let width = canvas.pageLayout.geometry.width

            // Verify both cold/warmed first pull and post-retire parked pull keep incoming stage offscreen across AppKit layout/display passes.
            for attempt in 0..<2 {
                try input.pull(canvas,direction:1,steps:1,stepFraction:0.02)
                XCTAssertTrue(canvas.browseTransition.previewing)
                let incomingStage = try XCTUnwrap(canvas.rootBackdrop.subviews.compactMap { $0 as? ShelfBrowseStage }.first { $0 !== canvas.browseStage })
                let initialX = stageCenteredX(incomingStage)
                XCTAssertGreaterThan(initialX,width*0.85,"Attempt \(attempt): incoming stage must start offscreen right")
                canvas.layoutSubtreeIfNeeded()
                canvas.window?.layoutIfNeeded()
                canvas.window?.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(25))
                let afterX = stageCenteredX(incomingStage)
                XCTAssertEqual(afterX,initialX,accuracy:1,"Attempt \(attempt): AppKit layout/display pass must not reset incoming transform to 0")
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(incomingStage.subviews.first?.layer).transform))
                try input.send(canvas,phase:8)
                try await wait("Preview cancel did not finish") { !canvas.browseTransition.active }
            }
        }
    }

    @MainActor func testChainedOnwardSwipePreservesSettlingPoseWithoutSnapping() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        // Part 1: Multi-page Categories onward swipe hands off residual stage pose smoothly while page dragging begins immediately.
        let manyCategories = [
            "business","developer-tools","education","entertainment","finance","games",
            "graphics-design","healthcare-fitness","lifestyle","medical","music","news",
            "photography","productivity","reference","social-networking","sports","travel",
            "utilities","video","weather"
        ].map { "public.app-category."+$0 }
        try await withPortal(glass:false,categories:manyCategories) { _,canvas,_ in
            func centeredX(_ frame:CGRect,_ transform:CATransform3D) -> CGFloat {
                let cx = frame.midX, cy = frame.midY
                let w = max(0.001,cx*transform.m14+cy*transform.m24+transform.m44)
                return (cx*transform.m11+cy*transform.m21+transform.m41)/w-cx
            }
            let input = Input()
            let last = canvas.pages-1
            canvas.navigate?(last)
            try await wait("Home did not reach last page") { canvas.settledPage == last && canvas.offset == Double(last) }
            try input.pull(canvas,direction:1,steps:2,stepFraction:0.08)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertGreaterThan(canvas.pages,1)
            let catStage = canvas.browseStage, catScroll = canvas.scroll
            try await wait("Categories transition never showed mid-flight pose") {
                guard let t = catStage.layer?.presentation()?.sublayerTransform else { return false }
                let x = centeredX(catScroll.frame,t)
                return x > 20 && x < canvas.pageLayout.geometry.width*0.92
            }
            let midX = centeredX(catScroll.frame,try XCTUnwrap(catStage.layer?.presentation()).sublayerTransform)
            let width = Double(canvas.pageLayout.geometry.width)
            try input.send(canvas,phase:1,dx:-0.014*width)
            XCTAssertFalse(canvas.browseTransition.active)
            XCTAssertTrue(canvas.browseTransition.liveStageAnimating)
            XCTAssertTrue(canvas.bodyInputBlocked,"Tile input must remain blocked while live stage handoff is displaced")
            if let tile = canvas.content.preparedTiles.first {
                let point = tile.convert(NSPoint(x:tile.bounds.midX,y:tile.bounds.midY),to:canvas.superview)
                XCTAssertTrue(canvas.hitTest(point) === canvas,"Hit testing must not target resting tiles while live stage handoff is displaced")
            }
            XCTAssertEqual(canvas.offset,0.014,accuracy:0.003)
            let handoffGroup = try XCTUnwrap(catStage.layer?.animation(forKey:ShelfBrowseTransition.handoffAnimationKey) as? CAAnimationGroup)
            let handoffTrack = try XCTUnwrap(handoffGroup.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "sublayerTransform" })
            let firstX = centeredX(catScroll.frame,try XCTUnwrap((handoffTrack.values?.first as? NSValue)?.caTransform3DValue))
            let lastX = centeredX(catScroll.frame,try XCTUnwrap((handoffTrack.values?.last as? NSValue)?.caTransform3DValue))
            XCTAssertEqual(firstX,midX,accuracy:35,"Handoff must begin near live settling offset instead of snapping to 0")
            XCTAssertEqual(lastX,0,accuracy:0.01)
            // Keep dragging past the 180 ms handoff completion: handoff retirement must not trigger animatePage() mid-drag.
            try input.send(canvas,phase:2,dx:-0.10*width)
            let draggedOffset = canvas.offset
            XCTAssertGreaterThan(draggedOffset,0.10)
            try await wait("Handoff did not complete while dragging") { !canvas.browseTransition.hasHandoff }
            XCTAssertNil(catScroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key),"Handoff retirement must not interrupt an active page drag")
            XCTAssertEqual(canvas.offset,draggedOffset,accuracy:0.001)
            XCTAssertFalse(canvas.bodyInputBlocked)
            try input.send(canvas,phase:4)
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(catStage.layer).sublayerTransform))
        }

        // Part 2: Single-page Categories onward swipe chains directly into List preview from live pose, and cancelling returns cleanly to identity.
        try await withPortal(glass:false,categories:["public.app-category.utilities"]) { _,canvas,_ in
            func centeredX(_ frame:CGRect,_ transform:CATransform3D) -> CGFloat {
                let cx = frame.midX, cy = frame.midY
                let w = max(0.001,cx*transform.m14+cy*transform.m24+transform.m44)
                return (cx*transform.m11+cy*transform.m21+transform.m41)/w-cx
            }
            let input = Input()
            let last = canvas.pages-1
            canvas.navigate?(last)
            try await wait("Home did not reach last page") { canvas.settledPage == last && canvas.offset == Double(last) }
            let homeStage = canvas.browseStage
            try input.pull(canvas,direction:1,steps:2,stepFraction:0.08)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertEqual(canvas.pages,1)
            let catStage = canvas.browseStage, catScroll = canvas.scroll
            try await wait("Single-page Categories transition never showed mid-flight pose") {
                guard let t = catStage.layer?.presentation()?.sublayerTransform else { return false }
                let x = centeredX(catScroll.frame,t)
                return x > 40 && x < canvas.pageLayout.geometry.width*0.92
            }
            let midX = centeredX(catScroll.frame,try XCTUnwrap(catStage.layer?.presentation()).sublayerTransform)
            let width = Double(canvas.pageLayout.geometry.width)
            try input.send(canvas,phase:1,dx:-0.012*width)
            XCTAssertTrue(canvas.browseTransition.previewing,"Onward swipe on single-page settling Categories must chain directly into List preview")
            let chainedCatX = centeredX(catScroll.frame,try XCTUnwrap(catStage.layer).sublayerTransform)
            XCTAssertGreaterThan(chainedCatX,midX-40,"Chained preview must preserve Categories settling pose instead of snapping to 0")
            // Hold the chained preview past 180 ms: displaced Home stays mounted beside Categories so the viewport never goes blank.
            try await Task.sleep(for:.milliseconds(220))
            XCTAssertTrue(homeStage.superview === canvas.rootBackdrop,"Displaced Home must remain visible while chained preview is held")
            try input.send(canvas,phase:8)
            try await wait("Cancelled chained preview did not settle") { !canvas.browseTransition.active && !canvas.browseTransition.hasHandoff }
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertTrue(homeStage.superview === canvas.parkedBrowseHost)
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(catStage.layer).sublayerTransform))
            XCTAssertEqual(catStage.layer?.opacity,1)
        }
    }
}
