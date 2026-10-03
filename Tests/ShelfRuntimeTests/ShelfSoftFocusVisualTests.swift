import AppKit
import AVFoundation
import ScreenCaptureKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class ShelfSoftFocusVisualTests: XCTestCase {
    @available(macOS 15.0, *)
    @MainActor func testOptInNativeMaterialAndForegroundMovie() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_SOFT_FOCUS_VISUAL"] else {
            throw XCTSkip("Opt-in bounded Soft Focus recording")
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps:true)
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let viewport = NSRect(x:screen.visibleFrame.minX+40,y:screen.visibleFrame.minY+40,width:960,height:760)
        let background = NSPanel(contentRect:viewport,styleMask:.borderless,backing:.buffered,defer:false)
        background.isOpaque = true; background.backgroundColor = NSColor(srgbRed:0.22,green:0.28,blue:0.36,alpha:1)
        background.level = .screenSaver; background.hasShadow = false
        let panel = NSPanel(contentRect:viewport,styleMask:.borderless,backing:.buffered,defer:false)
        panel.level = NSWindow.Level(rawValue:background.level.rawValue+1)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:800,height:600))
        let host = ShelfRevealHost(canvas:canvas)
        host.revealStyle = .softFocus; panel.contentView = host
        defer { host.cancelReveal(); panel.orderOut(nil); background.orderOut(nil) }
        let names = ["Calculator","Notes","Music","Preview","Maps","Dictionary","Shortcuts","Photos"]
        let arts = names.map { NSWorkspace.shared.icon(forFile:"/System/Applications/\($0).app").cgImage(forProposedRect:nil,context:nil,hints:nil)! }
        canvas.project((0..<32).map { ShelfTileContent(id:"a\($0)",name:names[$0%8],detail:"",folder:false,available:true,artwork:[arts[$0%8]]) },scope:nil,title:"",searching:false,selection:nil)
        background.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        background.orderFrontRegardless(); panel.orderFrontRegardless()
        panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(300))
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let ownedWindows = content.windows.filter {
            $0.windowID == CGWindowID(panel.windowNumber) || $0.windowID == CGWindowID(background.windowNumber)
        }
        guard ownedWindows.count == 2 else {
            XCTFail("Both fixture windows must be visible before recording"); return
        }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        let display = try XCTUnwrap(content.displays.first { $0.displayID == displayID })
        let config = SCStreamConfiguration()
        config.sourceRect = NSRect(x:viewport.minX-screen.frame.minX,y:screen.frame.maxY-viewport.maxY,width:viewport.width,height:viewport.height)
        config.width = 1440; config.height = 1140
        config.minimumFrameInterval = CMTime(value:1,timescale:60)
        config.showsCursor = false; config.colorSpaceName = CGColorSpace.sRGB
        let final = NSRect(x:80,y:50,width:800,height:600), seed = NSRect(x:460,y:704,width:40,height:34)
        for (mode,fast) in [SurfaceRenderingMode.normal,.liquidGlass].flatMap({ mode in
            [false,true].map { (mode,$0) }
        }) {
            host.present(final); canvas.style(.init(renderingMode:mode),appearance:.dark)
            canvas.layoutSubtreeIfNeeded(); host.setHeaderVisible(true)
            // Keep the pre-opening recording blank without installing/warming
            // the animated blur. The first visible reveal must be a fresh open.
            canvas.isHidden = true; host.softShadow.opacity = 0
            CATransaction.flush()
            let recording = SCRecordingOutputConfiguration()
            let name = mode.rawValue+(fast ? "-fast" : "-standard")
            recording.outputURL = directory.appendingPathComponent(name+".mp4")
            XCTAssertFalse(FileManager.default.fileExists(atPath:recording.outputURL.path))
            recording.videoCodecType = .h264; recording.outputFileType = .mp4
            let delegate = SoftFocusRecordingDelegate()
            let stream = SCStream(filter:SCContentFilter(display:display,excludingWindows:[]),configuration:config,delegate:nil)
            try stream.addRecordingOutput(SCRecordingOutput(configuration:recording,delegate:delegate))
            try await stream.startCapture()
            for _ in 0..<50 {
                if delegate.started != nil { break }
                try await Task.sleep(for:.milliseconds(10))
            }
            let recordingStart = try XCTUnwrap(delegate.started)
            var markers: [[String:Any]] = []
            // Record a fresh opening first so cold blur/setup work cannot be
            // hidden by warming the renderer with an initial close animation.
            for open in [true,false,true,false] {
                canvas.isHidden = false
                host.softFocusMotion = .init(from:open ? 0:1,to:open ? 1:0,fast:fast)
                let duration = host.softFocusMotion.duration
                let began = CACurrentMediaTime()
                host.animate(from:open ? seed:final,to:open ? final:seed,fromOpacity:open ? 0:1,toOpacity:open ? 1:0,
                             duration:duration,destination:final,origin:seed)
                CATransaction.flush()
                // Inspect displayed intermediate poses, not only the settled
                // model. Soft Focus must never invoke the retired depth/tilt
                // candidates, and its foreground must remain at native scale.
                var poses: [[String:Any]] = []
                while CACurrentMediaTime()-began < duration {
                    try await Task.sleep(for:.milliseconds(16))
                    if let foreground = canvas.layer?.presentation(),
                       let plane = canvas.superview?.layer?.presentation() {
                        for transform in [foreground.transform,plane.transform] {
                            XCTAssertTrue(CATransform3DIsIdentity(transform),"Soft Focus content/parent must stay flat and unscaled")
                        }
                        poses.append(["time":CACurrentMediaTime()-began,
                            "foregroundOpacity":foreground.opacity,
                            "foregroundScale":foreground.transform.m11,
                            "parentScale":plane.transform.m11,
                            "foregroundDepth":foreground.transform.m44,
                            "parentDepth":plane.transform.m44])
                    }
                }
                XCTAssertGreaterThan(poses.count,8,"Need intermediate presentation evidence")
                let handoff = CACurrentMediaTime()
                if open { XCTAssertTrue(host.settleFlatReveal()) }
                CATransaction.flush()
                markers.append(["opening":open,"begin":began-recordingStart,"duration":duration,"handoff":handoff-recordingStart,
                    "presentationPoses":poses])
                try await Task.sleep(for:.milliseconds(250))
            }
            try await stream.stopCapture()
            for _ in 0..<30 {
                if delegate.finished { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            XCTAssertTrue(delegate.finished); XCTAssertNil(delegate.failure)
            // Sample an empty foreground region around each opening handoff.
            // A cold rasterized CI foreground previously painted this region
            // opaque until settlement, even though geometry assertions passed.
            let generator = AVAssetImageGenerator(asset:AVURLAsset(url:recording.outputURL))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for index in markers.indices where markers[index]["opening"] as? Bool == true {
                let handoff = try XCTUnwrap(markers[index]["handoff"] as? Double)
                let before = try await generator.image(at:CMTime(seconds:handoff-0.05,preferredTimescale:600)).image
                let after = try await generator.image(at:CMTime(seconds:handoff+0.10,preferredTimescale:600)).image
                // Encoded pixels: final frame is (120,75,1200,900); this patch
                // is below the icon rows and clear of controls and corners.
                let patch = CGRect(x:700,y:820,width:40,height:40)
                let pre = try backgroundRGB(before,patch:patch)
                let post = try backgroundRGB(after,patch:patch)
                let delta = zip(pre,post).map { abs($0-$1) }.max() ?? 0
                XCTAssertLessThanOrEqual(delta,4,
                    "\(name) background must not flash at opening handoff (RGB delta \(delta)/255)")
                markers[index]["backgroundBeforeHandoffRGB"] = pre
                markers[index]["backgroundAfterHandoffRGB"] = post
                markers[index]["backgroundHandoffMaxDelta"] = delta
            }
            try JSONSerialization.data(withJSONObject:markers,options:[.prettyPrinted,.sortedKeys])
                .write(to:directory.appendingPathComponent(name+".json"))
            host.cancelReveal()
        }
    }

    private func backgroundRGB(_ image: CGImage, patch: CGRect) throws -> [Double] {
        let crop = try XCTUnwrap(image.cropping(to:patch))
        let width = crop.width, height = crop.height
        var pixels = [UInt8](repeating:0,count:width*height*4)
        let colorSpace = try XCTUnwrap(CGColorSpace(name:CGColorSpace.sRGB))
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data:storage.baseAddress,width:width,height:height,
                bitsPerComponent:8,bytesPerRow:width*4,space:colorSpace,
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(crop,in:CGRect(x:0,y:0,width:width,height:height))
        }
        return (0..<3).map { channel in
            Double(stride(from:channel,to:pixels.count,by:4).reduce(0) { $0+Int(pixels[$1]) })/Double(width*height)
        }
    }
}

@available(macOS 15.0, *) private final class SoftFocusRecordingDelegate: NSObject, SCRecordingOutputDelegate {
    var started: TimeInterval?
    var finished = false
    var failure: Error?
    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) { started = CACurrentMediaTime() }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { finished = true }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { failure = error }
}
