import AppKit
import XCTest
import TaskbarCore
import ScreenCaptureKit
import CoreMedia
@testable import MacTaskbar

final class ShelfPagePlaybackTests: XCTestCase {
    @MainActor private func fixture() -> (NSPanel,ShelfCanvas) {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:NSRect(x:160,y:150,width:1000,height:720),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:panel.frame.size))
        panel.contentView = canvas; panel.level = .statusBar; panel.hasShadow = false
        let names = ["Calculator","Notes","Music","Preview"]
        let art = names.map { NSWorkspace.shared.icon(forFile:"/System/Applications/\($0).app").cgImage(forProposedRect:nil,context:nil,hints:nil)! }
        canvas.project((0..<160).map { ShelfTileContent(id:"a\($0)",name:"Page \($0/40+1) • \($0)",detail:"",folder:false,available:true,artwork:[art[$0/40]]) },scope:nil,title:"",searching:false,selection:nil)
        panel.orderFrontRegardless(); canvas.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
        return (panel,canvas)
    }
    @MainActor func testPresentationHandoffAndDirectInputHaveNoJump() async throws {
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil) }
        canvas.setOffset(0.2); CATransaction.flush()
        try await Task.sleep(nanoseconds:30_000_000)
        var completed = false
        let playback = ShelfPagePlayback(canvas:canvas,motion:ShelfPageMotion(position:0.2,velocity:1,target:1)) { completed = true }
        XCTAssertNotNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
        XCTAssertNotNil(canvas.content.tile(at:7),"Source page must remain drawn during CA playback")
        XCTAssertNotNil(canvas.content.tile(at:40))
        try await Task.sleep(nanoseconds:100_000_000)
        let shown = playback.current.position
        XCTAssertGreaterThan(shown,0.2); XCTAssertLessThan(shown,1)
        print("page-ca shown",shown,"model",canvas.scroll.contentView.bounds.minX,"views",canvas.content.preparedTiles.count)
        let frozen = playback.cancel()
        XCTAssertEqual(frozen.position,shown,accuracy:0.02)
        XCTAssertEqual(canvas.scroll.contentView.bounds.minX,frozen.position*1000,accuracy:0.01)
        canvas.setOffset(frozen.position-0.03)
        XCTAssertEqual(canvas.scroll.contentView.bounds.minX,(frozen.position-0.03)*1000,accuracy:0.01)
        try await Task.sleep(nanoseconds:600_000_000)
        XCTAssertFalse(completed); XCTAssertNil(canvas.pageLayout.preparedPageRange)
    }
    @MainActor func testFarPagePlaybackPreparesIntermediateCellsAndSettlesInBothDirections() async throws {
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil) }
        var completions = 0
        for target in [3.0,0.0] {
            let playback = ShelfPagePlayback(canvas:canvas,motion:ShelfPageMotion(position:canvas.offset,target:target)) { completions += 1 }
            XCTAssertEqual(canvas.pageLayout.preparedPageRange,0...3)
            for page in 0..<4 { XCTAssertNotNil(canvas.content.tile(at:page*40)) }
            try await Task.sleep(nanoseconds:650_000_000)
            XCTAssertEqual(canvas.offset,target)
            XCTAssertNil(canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key))
            XCTAssertNil(canvas.pageLayout.preparedPageRange)
            _ = playback
        }
        XCTAssertEqual(completions,2)
    }
    @MainActor func testSwipeTakeoverUsesTheCompositorPositionAtAnOutermostPage() async throws {
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil) }
        let playback = ShelfPagePlayback(canvas:canvas,motion:ShelfPageMotion(position:2.95,velocity:6,target:3)) {}
        try await Task.sleep(nanoseconds:55_000_000)
        let takeover = playback.takeOver(scrollingBy:-0.03)
        XCTAssertEqual(takeover.position,3,accuracy:1e-9)
        XCTAssertEqual(takeover.velocity,0,accuracy:1e-9)
        XCTAssertEqual(canvas.offset,2.97,accuracy:1e-9)
    }
    @MainActor func testRetargetKeepsDisplayedPoseAndSuppressesOldCompletion() async throws {
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil) }
        var stale = false, completed = false
        let first = ShelfPagePlayback(canvas:canvas,motion:ShelfPageMotion(position:0,velocity:2,target:1)) { stale = true }
        try await Task.sleep(nanoseconds:100_000_000)
        var current = first.cancel()
        let displayed = current.position
        current.target = 0
        let reverse = ShelfPagePlayback(canvas:canvas,motion:current) { completed = true }
        let values = (canvas.scroll.contentView.layer?.animation(forKey:ShelfPagePlayback.key) as? CAKeyframeAnimation)?.values as? [Double]
        XCTAssertEqual(try XCTUnwrap(values?.first),displayed*1000,accuracy:0.001)
        XCTAssertTrue(try XCTUnwrap(values).allSatisfy { $0 >= 0 && $0 <= 3000 })
        try await Task.sleep(nanoseconds:700_000_000)
        XCTAssertFalse(stale); XCTAssertTrue(completed); XCTAssertEqual(canvas.offset,0)
        _ = reverse
    }
    @MainActor func testReopenAfterPagingMaterializesFirstPageInBothAnimationModes() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<160).map { "fixture:\($0)" }
        var tree = ShelfArrangement(root:ids); tree.applePresetVersion = 1
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let apps = ids.map { ShelfApplication(id:$0,name:$0,url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),alternatives:[],revision:"1",keys:[]) }
        let cache = directory.appendingPathComponent("shelf-catalogue.json")
        try JSONEncoder().encode(apps).write(to:cache)
        for mode in [ShelfAnimation.genie,.scale] {
            let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[cache]))
            portal.configure(.init(),alignment:.center,animation:mode)
            portal.start(); try await Task.sleep(nanoseconds:200_000_000)
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32)
            for (page,delay) in [(1,650_000_000),(3,650_000_000),(2,80_000_000),(0,650_000_000)] {
                portal.toggle(at:anchor,on:screen,style:.init())
                let canvas = try XCTUnwrap(portal.canvas)
                for index in canvas.pageLayout.geometry.indices(on:0) {
                    XCTAssertNotNil(canvas.content.tile(at:index),"First page must exist before the reveal starts")
                }
                try await Task.sleep(nanoseconds:650_000_000)
                XCTAssertEqual(canvas.offset,0)
                for index in canvas.pageLayout.geometry.indices(on:0) {
                    XCTAssertNotNil(canvas.content.tile(at:index),"\(mode) reopen must materialize first-page item \(index)")
                }
                canvas.navigate?(page)
                try await Task.sleep(nanoseconds:UInt64(delay))
                if delay > 100_000_000 { XCTAssertEqual(canvas.offset,Double(page)) }
                portal.dismiss(.escape)
                try await Task.sleep(nanoseconds:650_000_000)
            }
            try await portal.stop()
        }
    }
    @MainActor func testOptInMovingViewportCapture() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_PAGE_CA_VISUAL"] else { throw XCTSkip("Opt-in visual fixture") }
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil) }
        // Capture only this owned, opaque fixture region.
        panel.backgroundColor = .darkGray; panel.isOpaque = true
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let config = SCStreamConfiguration(); config.width = 2000; config.height = 1440; config.showsCursor = false
        canvas.setOffset(0.2)
        let playback = ShelfPagePlayback(canvas:canvas,motion:ShelfPageMotion(position:0.2,velocity:0.3,target:1)) {}
        try await Task.sleep(nanoseconds:65_000_000)
        let moving = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
        try NSBitmapImageRep(cgImage:moving).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:output).appendingPathComponent("moving.png"))
        _ = playback.cancel()
        let image = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
        try data.write(to:URL(fileURLWithPath:output).appendingPathComponent("handoff.png"))
        XCTAssertGreaterThan(canvas.offset,0.2); XCTAssertLessThan(canvas.offset,1)
    }
    private func blockProductionMainThreadForPixelProbe() { Thread.sleep(forTimeInterval:0.16) }
    @MainActor func testOptInProductionPagePixelsAdvanceDuringMainThreadStall() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_PAGE_CA_VISUAL"] else { throw XCTSkip("Opt-in rendered-pixel observation") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen capture access unavailable") }
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil); panel.contentView = nil }
        panel.backgroundColor = .darkGray; panel.isOpaque = true
        let context = try XCTUnwrap(CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,
                                            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:1,green:0,blue:1,alpha:1)); context.fill(CGRect(x:0,y:0,width:128,height:128))
        let marker = try XCTUnwrap(context.makeImage())
        canvas.applyArtwork([7:[marker]])
        try await Task.sleep(for:.milliseconds(200))
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let config = SCStreamConfiguration(); config.width = Int(canvas.bounds.width); config.height = Int(canvas.bounds.height)
        config.minimumFrameInterval = CMTime(value:1,timescale:60); config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(filter:SCContentFilter(desktopIndependentWindow:window),configuration:config,delegate:nil)
        let probe = ShelfFrameProbe()
        let queue = DispatchQueue(label:"app.mactaskbar.slice-frame-probe")
        try stream.addStreamOutput(probe,type:.screen,sampleHandlerQueue:queue)
        try await stream.startCapture()
        try await Task.sleep(for:.milliseconds(100))
        let playback = ShelfPagePlayback(canvas:canvas,motion:.init(position:0,target:1)) {}
        try await Task.sleep(for:.milliseconds(50))
        let stallStartTicks = mach_absolute_time()
        let stallStart = CMClockMakeHostTimeFromSystemUnits(stallStartTicks).seconds
        blockProductionMainThreadForPixelProbe()
        let stallEndTicks = mach_absolute_time()
        let stallEnd = CMClockMakeHostTimeFromSystemUnits(stallEndTicks).seconds
        try await Task.sleep(for:.milliseconds(300))
        try await stream.stopCapture()
        // Drain our own bounded capture consumer before exporting its results.
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        let (samples,images) = probe.result()
        let moving = samples.filter { sample in
            guard let ticks = sample.displayTicks else { return false }
            return ticks > stallStartTicks && ticks < stallEndTicks && sample.centroid != nil
        }
        let output = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(samples).write(to:output.appendingPathComponent("normal-stall-frames.json"))
        try JSONSerialization.data(withJSONObject:["start":stallStart,"end":stallEnd,"startTicks":stallStartTicks,"endTicks":stallEndTicks,"candidate":"production-page-surface"],options:[.prettyPrinted,.sortedKeys])
            .write(to:output.appendingPathComponent("normal-stall-window.json"))
        for (index,frame) in images.enumerated() where frame.0 >= stallStart-0.02 && frame.0 <= stallEnd+0.02 {
            try XCTUnwrap(NSBitmapImageRep(cgImage:frame.1).representation(using:.png,properties:[:]))
                .write(to:output.appendingPathComponent("stall-frame-\(index).png"))
        }
        _ = playback.cancel()
        XCTAssertGreaterThanOrEqual(moving.count,3,"Need independently captured frames during the blocked interval")
        let positions = moving.compactMap(\.centroid)
        XCTAssertGreaterThan((positions.max() ?? 0)-(positions.min() ?? 0),80,"The production foreground must visibly move during the main-thread stall")
    }
}
