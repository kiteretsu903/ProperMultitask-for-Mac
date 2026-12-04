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
    @MainActor private func withPortal(glass:Bool,_ body:(ShelfPortal,ShelfCanvas,URL) async throws -> Void) async throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<200).map { "app:\($0)" }
        var tree = ShelfArrangement(root:ids); tree.applePresetVersion = 1
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let cache = directory.appendingPathComponent("shelf-catalogue.json")
        let records = ids.map { ShelfApplication(id:$0,name:$0,url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),alternatives:[],revision:"1",keys:[]) }
        try JSONEncoder().encode(records).write(to:cache)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[cache]),applicationLauncher:{ _, completion in completion(nil) })
        let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
        portal.configure(.init(),alignment:.center,animation:.scale,style:style)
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
        func pull(_ canvas:ShelfCanvas,direction:Double,steps:Int = 3) throws {
            try send(canvas,phase:1)
            for _ in 0..<steps { try send(canvas,phase:2,dx:-direction*Double(canvas.pageLayout.geometry.width)*0.04) }
        }
    }
    @MainActor func testProductionPreviewCancelsWithoutStateChangesAndCommitsPreparedSceneWithBookmarks() async throws {
        for glass in [false,true] {
            try await withPortal(glass:glass) { portal,canvas,directory in
                let input = Input(), preferences = directory.appendingPathComponent("shelf-browse.json")
                let last = canvas.pages-1
                canvas.navigate?(last)
                try await wait("Home did not settle: pages=\(canvas.pages) settled=\(canvas.settledPage) target=\(canvas.targetPage) offset=\(canvas.offset) intent=\(portal.intent.page)/\(portal.intent.target)/\(portal.intent.offset)") { canvas.settledPage == last && canvas.offset == Double(last) }
                let source = canvas.content, scroll = canvas.scroll, hosts = source.hostingViewIdentities
                let bookmark = portal.intent.focus, epoch = portal.intent.navigationEpoch
                let saved = try? Data(contentsOf:preferences)
                canvas.focusSearch(explicit:false)
                try await wait("Default empty search editor is not ready") { canvas.search.activeEditor != nil }
                let editor = try XCTUnwrap(canvas.search.activeEditor)
                try input.pull(canvas,direction:1,steps:2)
                XCTAssertTrue(canvas.browseTransition.previewing)
                XCTAssertTrue(canvas.content === source); XCTAssertTrue(canvas.scroll === scroll)
                XCTAssertEqual(canvas.browseMode,.custom); XCTAssertEqual(portal.intent.navigationEpoch,epoch)
                XCTAssertEqual(portal.intent.focus,bookmark); XCTAssertEqual(try? Data(contentsOf:preferences),saved)
                XCTAssertTrue(canvas.window?.firstResponder === editor)
                XCTAssertEqual(source.hostingViewIdentities,hosts)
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
                XCTAssertFalse(tile.activateItem(),"The retained opposite scene cannot expose AX actions through its temporary owner")
                XCTAssertFalse(tile.showContextMenu())
                let committed = canvas.content, committedHosts = committed.hostingViewIdentities
                try await wait("Committed transition did not retire") { !canvas.browseTransition.active }
                XCTAssertNil(scroll.superview)
                XCTAssertEqual(committed.hostingViewIdentities,committedHosts)
                XCTAssertTrue(committed.preparedTiles.allSatisfy { $0.canvas === canvas })
                try input.pull(canvas,direction:-1); try input.send(canvas,phase:4)
                XCTAssertEqual(canvas.browseMode,.custom)
                XCTAssertEqual(canvas.targetPage,last); XCTAssertEqual(canvas.selected,bookmark)
                try await wait("Bookmark return did not retire") { !canvas.browseTransition.active }
            }
        }
    }
    @MainActor func testFastReleaseCarriesAcceptedEventVelocityIntoTheCATrajectory() async throws {
        try await withPortal(glass:false) { _,canvas,_ in
            canvas.navigate?(canvas.pages-1)
            try await wait("Home did not settle") {
                canvas.settledPage == canvas.pages-1 && canvas.offset == Double(canvas.pages-1)
            }
            let input = Input(); input.interval = 1.0/120
            try input.pull(canvas,direction:1)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories,"The fast short flick commits from projected travel")
            let group = try XCTUnwrap(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)
            let track = try XCTUnwrap(group.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "transform.translation.x" })
            let values = try XCTUnwrap(track.values as? [Double])
            let dt = group.duration/Double(values.count-1)
            let speed = (values[1]-values[0])/dt
            XCTAssertLessThan(speed,-Double(canvas.pageLayout.geometry.width),"A zero-velocity spring would start nearly stationary; the accepted flick must carry its signed speed")
            try await wait("Fast release did not retire") { !canvas.browseTransition.active }
        }
    }

    @MainActor func testFinishingGestureCanBeGrabbedBackAndListAcceptsFreshVerticalInput() async throws {
        for glass in [false,true] {
            try await withPortal(glass:glass) { portal,canvas,_ in
                let input = Input(), last = canvas.pages-1
                canvas.navigate?(last)
                try await wait("Home did not settle") { canvas.settledPage == last && canvas.offset == Double(last) }
                let home = canvas.content, hosts = home.hostingViewIdentities
                try input.pull(canvas,direction:1); try input.send(canvas,phase:4)
                XCTAssertEqual(canvas.browseMode,.categories)
                XCTAssertTrue(canvas.browseTransition.canTakeOver)
                try await Task.sleep(for:.milliseconds(20))
                try input.pull(canvas,direction:-1,steps:10)
                XCTAssertTrue(canvas.browseTransition.previewing)
                XCTAssertEqual(canvas.browseTransition.progress,0,accuracy:0.0001)
                try input.send(canvas,phase:4)
                XCTAssertEqual(canvas.browseMode,.custom)
                XCTAssertTrue(canvas.content === home,"Reverse adopts the original live scene")
                XCTAssertEqual(home.hostingViewIdentities,hosts)
                XCTAssertEqual(canvas.targetPage,last)
                try await wait("Reverse did not retire") { !canvas.browseTransition.active }
                XCTAssertTrue(home.preparedTiles.allSatisfy { $0.canvas === canvas })
                canvas.browseModeChanged?(.list)
                XCTAssertTrue(canvas.browseTransition.active)
                let y = canvas.listScrollY
                try input.send(canvas,phase:1)
                try input.send(canvas,phase:2,dy:-60)
                try input.send(canvas,phase:4)
                try await wait("List swallowed fresh vertical input during finish") { canvas.listScrollY > y }
                try await wait("List did not retire") { !canvas.browseTransition.active }
                XCTAssertEqual(portal.intent.query,"")
                XCTAssertEqual(canvas.content.foregroundDefocus,0)
            }
        }
    }

    @MainActor func testPagingOwnershipListAxisAndFiniteModeEdgesUseProductionScrollRoute() async throws {
        try await withPortal(glass:false) { portal,canvas,_ in
            let input = Input(), last = canvas.pages-1
            canvas.navigate?(last-1)
            try await wait("Home did not settle: pages=\(canvas.pages) settled=\(canvas.settledPage) target=\(canvas.targetPage) offset=\(canvas.offset) intent=\(portal.intent.page)/\(portal.intent.target)/\(portal.intent.offset)") { canvas.settledPage == last-1 && canvas.offset == Double(last-1) }
            try input.pull(canvas,direction:1,steps:30)
            XCTAssertFalse(canvas.browseTransition.previewing,"Reaching an edge in the same gesture cannot switch modes")
            try input.send(canvas,phase:4)
            try await wait("Internal paging did not settle") { canvas.settledPage == last && canvas.offset == Double(last) }
            XCTAssertEqual(canvas.browseMode,.custom)
            try input.pull(canvas,direction:1); try input.send(canvas,phase:4)
            try await wait("Categories did not settle") { canvas.browseMode == .categories && !canvas.browseTransition.active }
            try input.pull(canvas,direction:1); try input.send(canvas,phase:4)
            try await wait("List did not settle") { canvas.browseMode == .list && !canvas.browseTransition.active }
            canvas.restoreListScroll(400)
            let y = canvas.listScrollY
            try input.send(canvas,phase:1); try input.send(canvas,phase:2,dx:1,dy:-40); try input.send(canvas,phase:4)
            try await wait("Vertical intent did not reach native List scrolling") { canvas.listScrollY != y }
            // NSScrollView animates precise-wheel delivery asynchronously even
            // when generated event timestamps have advanced. Observe settlement
            // before starting the next independent gesture.
            var previous = canvas.listScrollY, stableSince = CACurrentMediaTime()
            try await wait("Native List scrolling did not settle") {
                if canvas.listScrollY != previous { previous = canvas.listScrollY; stableSince = CACurrentMediaTime() }
                return CACurrentMediaTime()-stableSince > 0.08
            }
            XCTAssertEqual(canvas.browseMode,.list); XCTAssertFalse(canvas.browseTransition.active)
            let offset = canvas.listScrollY
            try input.pull(canvas,direction:1); try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.list,"List must not wrap to Home")
            XCTAssertEqual(canvas.listScrollY,offset)
            try input.pull(canvas,direction:-1,steps:1)
            XCTAssertTrue(canvas.browseTransition.previewing)
            try input.send(canvas,phase:2,dx:-Double(canvas.pageLayout.geometry.width)*0.09)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.list,"Reversal cancels instead of selecting the other neighbor")
            try await wait("Reversed preview did not retire") { !canvas.browseTransition.active }
            XCTAssertEqual(canvas.listScrollY,offset)
            try input.send(canvas,phase:0,dx:120,momentum:1)
            XCTAssertFalse(canvas.browseTransition.active,"Momentum is not a fresh edge gesture")
            XCTAssertEqual(portal.intent.query,"")
        }
    }
}
