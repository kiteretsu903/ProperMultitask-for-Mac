import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfFeedbackTests: XCTestCase {
    private enum WaitFailure: Error { case timeout }

    @MainActor private func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = CACurrentMediaTime()+3
        while !condition() {
            guard CACurrentMediaTime() < deadline else {
                XCTFail(message)
                throw WaitFailure.timeout
            }
            try await Task.sleep(for:.milliseconds(5))
        }
    }

    private func artwork() -> CGImage {
        let c = CGContext(data:nil,width:32,height:32,bitsPerComponent:8,bytesPerRow:128,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red:1,green:0.4,blue:0.1,alpha:1));c.fill(CGRect(x:8,y:8,width:16,height:16));return c.makeImage()!
    }
    @MainActor private func pixel(_ image:CGImage, at point:CGPoint) -> NSColor {
        let bitmap = NSBitmapImageRep(cgImage:image)
        return bitmap.colorAt(x:min(bitmap.pixelsWide-1,max(0,Int(point.x))),y:min(bitmap.pixelsHigh-1,max(0,Int(point.y))))!.usingColorSpace(.deviceRGB)!
    }
    @MainActor func testSwiftUIPressDarkensDrawnArtworkWithoutReplacingItsImage() throws {
        _ = NSApplication.shared
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:120)), image = artwork()
        tile.content = ShelfTileContent(id:"a",name:"A",detail:"",folder:false,available:true,artwork:[image])
        tile.rebuildVisual()
        let before = try XCTUnwrap(tile.visual.artworkImage(scale:2,appearance:tile.effectiveAppearance))
        tile.pressed = true
        let pressed = try XCTUnwrap(tile.visual.artworkImage(scale:2,appearance:tile.effectiveAppearance))
        let center = CGPoint(x:CGFloat(before.width)/2,y:CGFloat(before.height)/2)
        XCTAssertLessThan(pixel(pressed,at:center).redComponent,pixel(before,at:center).redComponent*0.96)
        XCTAssertTrue(tile.content?.artwork.first === image)
        tile.pressed = false
        let released = try XCTUnwrap(tile.visual.artworkImage(scale:2,appearance:tile.effectiveAppearance))
        XCTAssertEqual(pixel(released,at:center).redComponent,pixel(before,at:center).redComponent,accuracy:0.01)
    }
    @MainActor func testSwiftUIPreviewPressDarkensOnlyTheTargetIcon() throws {
        _ = NSApplication.shared
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:238,height:238))
        let panel = NSPanel(contentRect:tile.frame,styleMask:.borderless,backing:.buffered,defer:false); panel.contentView = tile
        defer { panel.contentView = nil }
        tile.content = ShelfTileContent(id:"folder:f",name:"Folder",detail:"",folder:true,available:true,artwork:Array(repeating:artwork(),count:12),size:.nine,previewIDs:(0..<12).map { "app:\($0)" })
        tile.rebuildVisual()
        let before = try XCTUnwrap(tile.visual.artworkImage(scale:2,appearance:tile.effectiveAppearance))
        let body = tile.previewFrame(0), point = tile.convert(NSPoint(x:body.midX,y:body.midY),to:nil)
        tile.mouseDown(with:NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:1,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
        defer { tile.cancelLongPress() }
        let pressed = try XCTUnwrap(tile.visual.artworkImage(scale:2,appearance:tile.effectiveAppearance))
        for slot in 0..<8 {
            let rect = tile.previewFrame(slot), art = tile.artworkFrame
            let center = CGPoint(x:(rect.midX-art.minX)*2,y:(rect.midY-art.minY)*2)
            let old = pixel(before,at:center), new = pixel(pressed,at:center)
            if slot == 0 { XCTAssertLessThan(new.redComponent,old.redComponent*0.96) }
            else { XCTAssertEqual(new.redComponent,old.redComponent,accuracy:0.01) }
        }
    }
    @MainActor private func withPagingPortal(
        _ body: @MainActor (ShelfPortal,ShelfCanvas) async throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<200).map { "app:\($0)" }
        var tree = ShelfArrangement(root:ids)
        tree.applePresetVersion = 1
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let cache = directory.appendingPathComponent("shelf-catalogue.json")
        let appURL = URL(fileURLWithPath:"/System/Applications/Calculator.app")
        let records = ids.map { ShelfApplication(id:$0,name:$0,url:appURL,alternatives:[],revision:"1",keys:[]) }
        try JSONEncoder().encode(records).write(to:cache)
        let suite = "app.mactaskbar.feedback."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[cache]))
        portal.configure(settings.shelfConfiguration,alignment:settings.alignment,
                         appearance:settings.shelfAppearance,animation:settings.shelfAnimation,style:settings.style)
        portal.start()
        do {
            portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:settings.style)
            try await waitUntil("Paging fixture did not finish loading and opening") {
                portal.canvas?.items.count == ids.count && portal.panel?.isVisible == true &&
                portal.revealProgress == 1 && !portal.presentationAnimating && portal.canvas?.contentMotionActive == false
            }
            let canvas = try XCTUnwrap(portal.canvas)
            try await body(portal,canvas)
        } catch {
            try? await portal.stop()
            throw error
        }
        try await portal.stop()
    }

    @MainActor func testNativeWheelEventsAndShortTrackpadFlickReachPagingController() async throws {
        try await withPagingPortal { portal,canvas in
            for (delta,target) in [(Int32(-1),1),(Int32(1),0)] {
                let cg = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0)!
                canvas.scrollWheel(with:NSEvent(cgEvent:cg)!)
                XCTAssertEqual(canvas.targetPage,target)
                canvas.layoutSubtreeIfNeeded()
                XCTAssertFalse(canvas.scroll.hasVerticalScroller); XCTAssertFalse(canvas.scroll.hasHorizontalScroller)
                try await self.waitUntil("Wheel navigation did not settle on page \(target)") {
                    canvas.settledPage == target && portal.intent.offset == Double(target) &&
                    canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) == nil
                }
            }
            let start = ProcessInfo.processInfo.systemUptime
            // Route a short flick clearly above the travel boundary; the core
            // gesture tests cover acceptance on either side of that boundary.
            let step = Int32(ceil(Double(canvas.pageLayout.geometry.width)*0.012))
            for (time,dx,phase) in [(0.0,Int32(0),Int64(1)),(0.01,-step,Int64(2)),(0.02,-step,Int64(2)),(0.021,Int32(0),Int64(4))] {
                let cg = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:0,wheel2:dx,wheel3:0)!
                cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:phase);cg.timestamp = UInt64((start+time)*1e9)
                canvas.scrollWheel(with:NSEvent(cgEvent:cg)!)
            }
            XCTAssertEqual(canvas.targetPage,1,"A short trackpad flick must reach the native paging controller")
            try await self.waitUntil("Trackpad flick did not settle on page 1") {
                canvas.settledPage == 1 && portal.intent.offset == 1 &&
                canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) == nil
            }
            for (delta,target) in [(Int32(-1),2),(Int32(-1),3),(Int32(1),2),(Int32(1),1)] {
                let cg = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0)!
                canvas.scrollWheel(with:NSEvent(cgEvent:cg)!)
                XCTAssertEqual(canvas.targetPage,target,"Every wheel notch must update the destination without waiting for the animation")
            }
        }
    }

    @MainActor func testNativeScrollPhasesKeepSettlingUntilChainedSwipesTakeOver() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            throw XCTSkip("Requires enabled system animations")
        }
        try await withPagingPortal { portal,canvas in
            guard canvas.pages >= 4 else { XCTFail("Paging fixture requires at least four pages"); return }
            let step = Int32(ceil(Double(canvas.pageLayout.geometry.width)*0.10/3))
            var timestamp = ProcessInfo.processInfo.systemUptime

            @MainActor func event(_ phase: Int64, dx: Int32 = 0, dy: Int32 = 0) throws {
                let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:dy,wheel2:dx,wheel3:0))
                cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:phase)
                timestamp += 0.12 // No release velocity. Test the displacement threshold directly.
                cg.timestamp = UInt64(timestamp*1e9)
                canvas.scrollWheel(with:try XCTUnwrap(NSEvent(cgEvent:cg)))
            }
            @MainActor func nextDrag(direction: Int32) throws {
                for _ in 0..<3 { try event(2,dx:-direction*step) }
                try event(4)
            }

            for (start,direction) in [(0,Int32(1)),(3,Int32(-1))] {
                canvas.navigate?(start)
                try await Task.sleep(nanoseconds:650_000_000)
                XCTAssertEqual(canvas.settledPage,start)
                canvas.armInput?("app:\(start*40)")
                XCTAssertNotNil(portal.intent.armed)
                try event(128)
                XCTAssertNil(portal.intent.armed,"A scroll cannot leave a tile armed for mouse-up")
                try event(1)
                try nextDrag(direction:direction)
                let first = start+Int(direction)
                XCTAssertEqual(canvas.targetPage,first,"~10% slow drag must commit")
                let clip = try XCTUnwrap(canvas.scroll.contentView.layer)
                let settlingEpoch = portal.intent.navigationEpoch
                try event(128) // Quartz mayBegin
                try event(1)
                try event(2,dy:12)
                try event(4)
                XCTAssertEqual(portal.intent.navigationEpoch,settlingEpoch,"Vertical intent must leave the previous settle alone")
                try event(128)
                try event(1)
                try event(2,dx:-direction)
                XCTAssertEqual(portal.intent.navigationEpoch,settlingEpoch,"Pending input must leave the previous settle alone")
                XCTAssertNotNil(clip.animation(forKey:ShelfPagePlayback.key))
                let width = Double(canvas.pageLayout.geometry.width)
                var visible = Double(start)
                for _ in 0..<30 {
                    if let frame = clip.presentation()?.bounds {
                        visible = frame.minX/width
                        if (visible-Double(start))*Double(direction) >= 0.20 { break }
                    }
                    try await Task.sleep(nanoseconds:4_000_000)
                }
                let progress = (visible-Double(start))*Double(direction)
                XCTAssertGreaterThanOrEqual(progress,0.20,"The previous settle must continue while intent is pending")
                XCTAssertLessThan(progress,0.65,"Observe a partial A-to-B frame before the next horizontal delta")
                let beforeHosts = canvas.content.hostingViewIdentities
                let takeoverStart = CACurrentMediaTime()
                try event(2,dx:-direction*step)
                print("page-takeover",start,direction,"elapsed",CACurrentMediaTime()-takeoverStart,"visible",visible,"taken",canvas.offset,"retainedHosts",Set(beforeHosts).isSubset(of:Set(canvas.content.hostingViewIdentities)))
                let stepFromPresentation = (canvas.offset-visible)*Double(direction)
                let input = Double(step+1)/width
                XCTAssertGreaterThanOrEqual(stepFromPresentation,input-0.005)
                XCTAssertLessThan(stepFromPresentation,input+0.20,
                                  "Takeover can include a queued frame, within the current transition")
                XCTAssertNil(clip.animation(forKey:ShelfPagePlayback.key))
                for _ in 0..<2 { try event(2,dx:-direction*step) }
                try event(4)
                let second = first+Int(direction)
                XCTAssertEqual(canvas.targetPage,second)
                XCTAssertEqual(canvas.settledPage,start,"The second swipe must commit before the first settle finishes")
                try event(1)
                try nextDrag(direction:direction)
                let third = second+Int(direction)
                XCTAssertEqual(canvas.targetPage,third)
                try await Task.sleep(nanoseconds:700_000_000)
                XCTAssertEqual(canvas.settledPage,third)
                XCTAssertEqual(canvas.offset,Double(third),accuracy:0.001)
                XCTAssertNil(clip.animation(forKey:ShelfPagePlayback.key))
            }
        }
    }
}
