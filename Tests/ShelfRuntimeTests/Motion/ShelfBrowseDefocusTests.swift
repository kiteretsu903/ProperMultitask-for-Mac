import AppKit
import CoreImage
import ScreenCaptureKit
import CoreMedia
import XCTest
import TaskbarCore
@testable import MacTaskbar

/// Opt-in candidate comparison. Public cacheDisplay omits SwiftUI's composited
/// blur, so the oracle is the owned WindowServer window, for both candidates.
/// Preprocessing stays in this fixture; there is no production renderer switch.
final class ShelfBrowseDefocusTests: XCTestCase {
    @MainActor func testOptInModeCarrierPixelsContinueDuringMainThreadStall() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_BROWSE_DEFOCUS_OUTPUT"], CGPreflightScreenCaptureAccess() else { throw XCTSkip("Owned mode-carrier frame probe") }
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy(); NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        let panel = ShelfPanel(contentRect:canvas.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false; panel.isOpaque = true; panel.backgroundColor = .darkGray
        panel.center(); panel.contentView = canvas; panel.orderFrontRegardless(); NSApp.activate(ignoringOtherApps:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        canvas.project([.init(id:"source",name:"Source",detail:"",folder:false,available:true)],scope:nil,title:"",searching:false,selection:nil)
        let bitmap = try XCTUnwrap(CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(red:1,green:0,blue:1,alpha:1)); bitmap.fill(CGRect(x:0,y:0,width:128,height:128))
        let marker = try XCTUnwrap(bitmap.makeImage())
        try await Task.sleep(for:.milliseconds(300))
        let shareable = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let window = try XCTUnwrap(shareable.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let config = SCStreamConfiguration(); config.width = 1000; config.height = 720
        config.minimumFrameInterval = CMTime(value:1,timescale:60); config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA; config.colorSpaceName = CGColorSpace.sRGB
        let probe = ShelfFrameProbe(), queue = DispatchQueue(label:"app.mactaskbar.browse-frame-probe")
        let stream = SCStream(filter:SCContentFilter(desktopIndependentWindow:window),configuration:config,delegate:nil)
        try stream.addStreamOutput(probe,type:.screen,sampleHandlerQueue:queue); try await stream.startCapture()
        let initialDeadline = CACurrentMediaTime()+2
        while probe.result().0.isEmpty && CACurrentMediaTime() < initialDeadline { try await Task.sleep(for:.milliseconds(20)) }
        canvas.performBrowseChange(to:.list,reduced:false) {
            canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
            canvas.project((0..<8).map { .init(id:"row:\($0)",name:"Row \($0)",detail:"",folder:false,available:true,
                artwork:$0 == 2 ? [marker] : [],presentation:.list) },scope:nil,title:"",searching:false,selection:nil)
        }
        try await Task.sleep(for:.milliseconds(35))
        let start = mach_absolute_time()
        Thread.sleep(forTimeInterval:0.16)
        let end = mach_absolute_time()
        try await Task.sleep(for:.milliseconds(250)); try await stream.stopCapture()
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        let (samples,images) = probe.result()
        let moving = samples.filter { sample in
            guard let ticks = sample.displayTicks else { return false }
            return ticks > start && ticks < end && sample.centroid != nil
        }
        let output = URL(fileURLWithPath:path); try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(samples).write(to:output.appendingPathComponent("mode-stall-frames.json"))
        try JSONSerialization.data(withJSONObject:probe.diagnostics(),options:[.prettyPrinted,.sortedKeys])
            .write(to:output.appendingPathComponent("mode-stall-capture-diagnostics.json"))
        try JSONSerialization.data(withJSONObject:["startTicks":start,"endTicks":end,"scope":"Normal production CA mode carrier; explicit SwiftUI defocus is not claimed to advance through the stall"],options:[.prettyPrinted,.sortedKeys])
            .write(to:output.appendingPathComponent("mode-stall-window.json"))
        for (index,image) in images.enumerated() {
            try XCTUnwrap(NSBitmapImageRep(cgImage:image.1).representation(using:.png,properties:[:]))
                .write(to:output.appendingPathComponent("mode-stall-\(index).png"))
        }
        XCTAssertGreaterThanOrEqual(moving.count,3)
        let positions = moving.compactMap(\.centroid)
        XCTAssertGreaterThan((positions.max() ?? 0)-(positions.min() ?? 0),1.5,"The short CA translation must continue in independently captured pixels")
    }
    @MainActor func testPublicBlurAndPreprocessedForegroundPreparation() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_BROWSE_DEFOCUS_OUTPUT"] else { throw XCTSkip("Requires an owned defocus evidence directory") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Requires existing Screen Recording authorization") }
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let output = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let context = CIContext(options:[.cacheIntermediates:false])
        let image = try XCTUnwrap(NSWorkspace.shared.icon(forFile:"/System/Applications/Calculator.app").cgImage(forProposedRect:nil,context:nil,hints:nil))
        let replacement = try XCTUnwrap(NSWorkspace.shared.icon(forFile:"/System/Applications/Chess.app").cgImage(forProposedRect:nil,context:nil,hints:nil))
        var records: [[String:Any]] = []
        for glass in [false,true] {
            for mode in ShelfBrowseMode.allCases {
                let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
                canvas.style(.init(renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
                canvas.configureBrowse(mode:mode,size:.nine,alphabet:false)
                let items = (0..<(mode == .categories ? 16 : 200)).map { i in
                    ShelfTileContent(id:"item:\(i)",name:"Calculator \(i)",detail:"",folder:mode == .categories,available:true,
                        artwork:Array(repeating:image,count:mode == .categories ? 9 : 1),size:mode == .categories ? .nine : .small,
                        previewIDs:mode == .categories ? (0..<9).map { "app:\($0)" } : [],presentation:mode == .list ? .list : .grid,category:mode == .categories)
                }
                canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
                let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
                panel.isReleasedWhenClosed = false; panel.center(); panel.contentView = canvas; panel.orderFrontRegardless()
                NSApp.activate(ignoringOtherApps:true)
                defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
                if mode == .list { canvas.restoreListScroll(400) }
                canvas.content.prepareForDisplay(); panel.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(for:.milliseconds(300))
                let shareable = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
                let ownedWindow = try XCTUnwrap(shareable.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
                let config = SCStreamConfiguration(); config.width = 2000; config.height = 1440; config.showsCursor = false
                if #available(macOS 15,*) { config.captureDynamicRange = .SDR }
                func capture() async throws -> CGImage {
                    panel.displayIfNeeded(); CATransaction.flush()
                    try await Task.sleep(for:.milliseconds(20))
                    return try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:ownedWindow),configuration:config)
                }
                let identifiers = canvas.content.hostingViewIdentities
                let foregroundIDs = stride(from:1,to:identifiers.count,by:3).map { identifiers[$0] }
                let foreground = try XCTUnwrap(canvas.content.subviews.first { view in
                    foregroundIDs.contains(ObjectIdentifier(view)) && view.frame.intersects(canvas.scroll.documentVisibleRect)
                })
                let viewport = foreground.convert(canvas.scroll.documentVisibleRect,from:canvas.content).intersection(foreground.bounds)
                // Include the filter's off-viewport support and mount the
                // candidate inside the same native scroll/edge-mask boundary.
                let sampleRect = viewport.insetBy(dx:-20,dy:-20).intersection(foreground.bounds)
                func sharpSnapshot() throws -> CGImage {
                    foreground.layoutSubtreeIfNeeded(); foreground.displayIfNeeded()
                    let rep = try XCTUnwrap(foreground.bitmapImageRepForCachingDisplay(in:sampleRect))
                    foreground.cacheDisplay(in:sampleRect,to:rep)
                    return try XCTUnwrap(rep.cgImage)
                }
                func save(_ image:CGImage,_ name:String) throws {
                    try XCTUnwrap(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
                        .write(to:output.appendingPathComponent("\(glass ? "glass" : "normal")-\(mode.rawValue)-\(name).png"))
                }
                let before = try await capture(); try save(before,"rest-before")
                for round in 0..<4 {
                    for candidate in round%2 == 0 ? ["public","preprocessed"] : ["preprocessed","public"] {
                        canvas.content.setForegroundDefocus(0); panel.displayIfNeeded(); CATransaction.flush()
                        let start = CACurrentMediaTime()
                        var overlay: NSImageView?
                        if candidate == "public" {
                            canvas.content.setForegroundDefocus(5)
                            canvas.content.prepareForDisplay(); panel.displayIfNeeded(); CATransaction.flush()
                        } else {
                            let sharp = try sharpSnapshot(), source = CIImage(cgImage:sharp)
                            let filtered = source.applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:5*CGFloat(sharp.width)/sampleRect.width]).cropped(to:source.extent)
                            let bitmap = try XCTUnwrap(context.createCGImage(filtered,from:source.extent))
                            let view = NSImageView(frame:foreground.convert(sampleRect,to:canvas.content))
                            view.image = NSImage(cgImage:bitmap,size:sampleRect.size); view.imageScaling = .scaleAxesIndependently
                            canvas.content.addSubview(view,positioned:.above,relativeTo:nil)
                            foreground.alphaValue = 0; overlay = view
                            panel.displayIfNeeded(); CATransaction.flush()
                        }
                        let prepared = CACurrentMediaTime()
                        let result = try await capture(), end = CACurrentMediaTime()
                        records.append(["glass":glass,"mode":mode.rawValue,"round":round,"candidate":candidate,
                            "preparationMilliseconds":(prepared-start)*1000,"captureFenceMilliseconds":(end-prepared)*1000,
                            "totalMilliseconds":(end-start)*1000,"width":result.width,"height":result.height,
                            "preparedItems":canvas.content.preparedTiles.count])
                        if round == 0 { try save(result,candidate+"-blur5") }
                        overlay?.removeFromSuperview(); foreground.alphaValue = 1
                    }
                }
                canvas.content.setForegroundDefocus(0)
                try save(try await capture(),"rest-after")
                canvas.content.setForegroundDefocus(5)
                try save(try await capture(),"arrival-before")
                let index = try XCTUnwrap(canvas.content.preparedIndices.first { index in
                    canvas.pageLayout.frame(at:index)?.intersects(canvas.scroll.documentVisibleRect) == true
                })
                canvas.applyArtwork([index:Array(repeating:replacement,count:mode == .categories ? 9 : 1)])
                try save(try await capture(),"arrival-after")
                canvas.content.setForegroundDefocus(2.5)
                try save(try await capture(),"reversal-mid")
                canvas.content.setForegroundDefocus(0)
                try save(try await capture(),"reversal-rest")
                XCTAssertEqual(canvas.content.hostingViewIdentities,identifiers,"Defocus and artwork arrival retain the persistent optical and foreground hosts")
            }
        }
        try JSONSerialization.data(withJSONObject:["records":records,"os":ProcessInfo.processInfo.operatingSystemVersionString,
            "scope":"Preparation API time plus a separate owned-window screenshot fence (including a fixed20ms wait). Capture is not physical display cadence or isolated GPU/WindowServer cost. Foreground cacheDisplay is used only for the sharp preprocessing input, never as the public blur oracle."],options:[.prettyPrinted,.sortedKeys])
            .write(to:output.appendingPathComponent("preparation.json"))
    }
}
