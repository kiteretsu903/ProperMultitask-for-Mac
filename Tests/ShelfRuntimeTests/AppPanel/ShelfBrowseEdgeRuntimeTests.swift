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
    @MainActor private func withPortal(glass:Bool,categories:[String] = ["public.app-category.utilities"],_ body:(ShelfPortal,ShelfCanvas,URL) async throws -> Void) async throws {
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
        let prefixes = ["Alpha","Bravo","Charlie","Delta","Echo","Foxtrot","Golf","Hotel","India","Juliet"]
        let records = ids.enumerated().map { index,id in
            ShelfApplication(id:id,name:"\(prefixes[index%prefixes.count]) \(index)",
                             url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),
                             alternatives:[],revision:"1",keys:[],category:categories[index%categories.count])
        }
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
        func pull(_ canvas:ShelfCanvas,direction:Double,steps:Int = 3,stepFraction:Double = 0.06) throws {
            try send(canvas,phase:1)
            for _ in 0..<steps { try send(canvas,phase:2,dx:-direction*Double(canvas.pageLayout.geometry.width)*stepFraction) }
        }
        func wheelNotch(_ canvas:ShelfCanvas,dx:Double = 0,dy:Double = 0) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:Int32(dy),wheel2:Int32(dx),wheel3:0))
            timestamp += interval; cg.timestamp = UInt64(timestamp*1e9)
            canvas.scroll.scrollWheel(with:try XCTUnwrap(NSEvent(cgEvent:cg)))
        }
        func key(_ canvas:ShelfCanvas,code:UInt16,modifiers:NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:canvas.window?.windowNumber ?? 0,
                context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code))
            _ = canvas.key(event)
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
                XCTAssertNil(canvas.content.foregroundLayer.filters,"Route A must not attach live Core Image filters during browse preview")
                if !ShelfInteractionMotion.reduced {
                    XCTAssertTrue(canvas.content.defocusActive)
                    let contents = try XCTUnwrap(canvas.content.defocusLayer.contents)
                    XCTAssertEqual(CFGetTypeID(contents as CFTypeRef),CGImage.typeID)
                    let blurCG = contents as! CGImage
                    let data = try XCTUnwrap(blurCG.dataProvider?.data) as Data
                    XCTAssertTrue(data.contains(where:{ $0 != 0 }),"Pre-baked defocus texture should contain rendered pixels")
                    XCTAssertGreaterThan(canvas.content.defocusLayer.opacity,0)
                    XCTAssertLessThan(canvas.content.foregroundLayer.opacity,1)
                }
                let homeFace = canvas.modePicker.frame(for:.custom)
                let categoriesFace = canvas.modePicker.frame(for:.categories)
                let homePillX = glass ? homeFace.midX : homeFace.minX-ShelfControlPlate.shadowInset
                let categoriesPillX = glass ? categoriesFace.midX : categoriesFace.minX-ShelfControlPlate.shadowInset
                XCTAssertGreaterThan(canvas.modePicker.plate.position.x,homePillX)
                XCTAssertLessThan(canvas.modePicker.plate.position.x,categoriesPillX)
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
                XCTAssertFalse(canvas.content.defocusActive)
                XCTAssertEqual(canvas.content.foregroundLayer.opacity,1)
                XCTAssertNil(canvas.content.defocusLayer.superlayer)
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
                    XCTAssertTrue(canvas.content.defocusActive)
                    let contents = try XCTUnwrap(canvas.content.defocusLayer.contents)
                    let blurCG = contents as! CGImage
                    let data = try XCTUnwrap(blurCG.dataProvider?.data) as Data
                    XCTAssertTrue(data.contains(where:{ $0 != 0 }),"Incoming scene defocus texture must contain rendered pixels")
                }
                XCTAssertFalse(tile.activateItem(),"The retained opposite scene cannot expose AX actions through its temporary owner")
                XCTAssertFalse(tile.showContextMenu())
                let committed = canvas.content, committedHosts = committed.hostingViewIdentities
                try await wait("Committed transition did not retire") { !canvas.browseTransition.active }
                XCTAssertFalse(canvas.content.defocusActive)
                XCTAssertEqual(canvas.content.foregroundLayer.opacity,1)
                XCTAssertNil(canvas.content.defocusLayer.superlayer)
                XCTAssertNil(canvas.content.foregroundLayer.filters)
                XCTAssertEqual(canvas.modePicker.plate.position.x,categoriesPillX,accuracy:0.5)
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

    @MainActor func testLinearLastToFirstContinuityTriggerParityAndChromeCoordination() async throws {
        let categoryKeys = [
            "business","developer-tools","education","entertainment","finance","games",
            "graphics-design","healthcare-fitness","lifestyle","medical","music","news",
            "photography","productivity","reference","social-networking","sports","travel",
            "utilities","video","weather"
        ].map { "public.app-category."+$0 }
        try await withPortal(glass:true,categories:categoryKeys) { portal,canvas,_ in
            let input = Input()
            let homeLast = canvas.pages-1
            XCTAssertGreaterThan(homeLast,0)

            // Outer left bound at Home page 0 does not wrap.
            try input.pull(canvas,direction:-1); try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.custom); XCTAssertEqual(canvas.targetPage,0)
            try input.key(canvas,code:123,modifiers:[.command])
            XCTAssertEqual(canvas.browseMode,.custom); XCTAssertEqual(canvas.targetPage,0)

            // Chained swipe while internal pagePlayback settles onto Home's last page immediately starts Categories preview.
            canvas.navigate?(homeLast-1)
            try await wait("Home did not reach penultimate page") { canvas.settledPage == homeLast-1 && canvas.offset == Double(homeLast-1) }
            try input.pull(canvas,direction:1,steps:3)
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.targetPage,homeLast)
            XCTAssertEqual(canvas.settledPage,homeLast-1,"Test assumes pagePlayback is still settling toward last page")
            XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            try input.pull(canvas,direction:1,steps:2)
            XCTAssertTrue(canvas.browseTransition.previewing,"Outward swipe while settling onto edge page must immediately start cross-section preview")
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertEqual(canvas.targetPage,0,"Entering Categories from Home must land on Categories first page")

            // Onward chained swipe during Categories transition settle immediately advances to Categories page 1.
            XCTAssertTrue(canvas.browseTransition.active)
            let categoriesLast = canvas.pages-1
            XCTAssertGreaterThan(categoriesLast,0,"Fixture should have multiple Categories pages")
            try input.pull(canvas,direction:1,steps:3)
            XCTAssertFalse(canvas.browseTransition.active,"Onward swipe during transition settle must retire the transition and chain")
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertEqual(canvas.targetPage,1)
            try await wait("Categories page 1 did not settle") { canvas.settledPage == 1 && canvas.offset == 1 }

            // Header bookmark vs edge entry: jump to Categories last page and cross into List.
            canvas.navigate?(categoriesLast)
            try await wait("Categories did not settle on last page") { canvas.settledPage == categoriesLast && canvas.offset == Double(categoriesLast) }
            try input.key(canvas,code:124,modifiers:[.command])
            XCTAssertEqual(canvas.browseMode,.list)
            for button in [canvas.densityPicker,canvas.categoryManagerButton] {
                XCTAssertNil(button.layer?.animation(forKey:"opacity"),"Committed Categories -> List transition must not spawn implicit opacity animation")
                XCTAssertNotNil(button.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
                XCTAssertEqual(button.layer?.opacity ?? -1,0,accuracy:0.001)
            }
            try await wait("Categories -> List transition did not retire") { !canvas.browseTransition.active }
            XCTAssertFalse(canvas.letterIndex.isHidden)
            XCTAssertEqual(canvas.letterIndex.layer?.opacity ?? 0,1,accuracy:0.001)
            XCTAssertTrue(canvas.densityPicker.isHidden)
            XCTAssertTrue(canvas.categoryManagerButton.isHidden)
            XCTAssertEqual(canvas.densityPicker.layer?.opacity ?? 0,1,accuracy:0.001)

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
            for button in [canvas.densityPicker,canvas.categoryManagerButton] {
                XCTAssertNil(button.layer?.animation(forKey:"opacity"),"Committed List -> Categories wheel transition must not spawn implicit opacity animation")
                XCTAssertNotNil(button.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
                XCTAssertEqual(button.layer?.opacity ?? -1,1,accuracy:0.001)
            }
            try await wait("Wheel return to Categories did not retire") { !canvas.browseTransition.active }
            XCTAssertFalse(canvas.densityPicker.isHidden)
            XCTAssertEqual(canvas.densityPicker.layer?.opacity ?? 0,1,accuracy:0.001)
            XCTAssertTrue(canvas.letterIndex.isHidden)
            XCTAssertEqual(canvas.letterIndex.layer?.opacity ?? 0,1,accuracy:0.001)

            // Reverse pullback takeover while settling: commit Categories page 0 -> Home, then pull back to Categories without recreating Categories hosts.
            canvas.navigate?(0)
            try await wait("Categories did not settle on page 0") { canvas.settledPage == 0 && canvas.offset == 0 }
            let categoriesContent = canvas.content
            let categoriesHosts = categoriesContent.hostingViewIdentities
            try input.pull(canvas,direction:-1,steps:3); try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.custom)
            XCTAssertEqual(canvas.targetPage,homeLast)
            XCTAssertTrue(canvas.browseTransition.active)
            for button in [canvas.densityPicker,canvas.categoryManagerButton] {
                XCTAssertNil(button.layer?.animation(forKey:"opacity"),"Committed Categories -> Home swipe must not spawn implicit opacity animation")
                XCTAssertNotNil(button.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
                XCTAssertFalse(button.isHidden)
                XCTAssertEqual(button.layer?.opacity ?? -1,0,accuracy:0.001)
            }
            try input.pull(canvas,direction:1,steps:3)
            XCTAssertTrue(canvas.browseTransition.previewing,"Opposite-direction pull during settle must take over the live pair")
            try input.send(canvas,phase:4)
            XCTAssertEqual(canvas.browseMode,.categories)
            XCTAssertTrue(canvas.content === categoriesContent,"Taken-over reversal must restore the original Categories hosts")
            XCTAssertEqual(canvas.content.hostingViewIdentities,categoriesHosts)
            try await wait("Takeover return did not retire") { !canvas.browseTransition.active }

            // Interrupted reverse header switches keep category buttons free of stray implicit opacity animations.
            portal.switchBrowseMode(.custom)
            try await wait("Header switch to Home did not retire") { !canvas.browseTransition.active }
            portal.switchBrowseMode(.categories)
            portal.switchBrowseMode(.custom)
            XCTAssertEqual(canvas.browseMode,.custom)
            for button in [canvas.densityPicker,canvas.categoryManagerButton] {
                XCTAssertNil(button.layer?.animation(forKey:"opacity"))
            }
            try await wait("Interrupted reverse header switch did not retire") { !canvas.browseTransition.active }
            for button in [canvas.densityPicker,canvas.categoryManagerButton] {
                XCTAssertNil(button.layer?.animation(forKey:"opacity"))
                XCTAssertTrue(button.isHidden)
                XCTAssertEqual(button.layer?.opacity ?? 0,1,accuracy:0.001)
            }

            // Entering List before letter headers exist must still restore pre-zeroed letterIndex opacity.
            canvas.performBrowseChange(to:.list,targetPages:1,targetPage:0,targetLetters:[],hasPreparedScene:false) {
                canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
                canvas.project([],scope:nil,title:"",searching:false,selection:nil)
            }
            try await wait("Empty List transition did not retire") { !canvas.browseTransition.active }
            XCTAssertTrue(canvas.letterIndex.isHidden)
            XCTAssertEqual(canvas.letterIndex.layer?.opacity ?? 0,1,accuracy:0.001)
        }
    }
}
