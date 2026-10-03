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
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            host.present(final); canvas.style(.init(renderingMode:mode),appearance:.dark)
            canvas.layoutSubtreeIfNeeded(); host.setHeaderVisible(true)
            let recording = SCRecordingOutputConfiguration()
            recording.outputURL = directory.appendingPathComponent(mode.rawValue+".mp4")
            XCTAssertFalse(FileManager.default.fileExists(atPath:recording.outputURL.path))
            recording.videoCodecType = .h264; recording.outputFileType = .mp4
            let delegate = SoftFocusRecordingDelegate()
            let stream = SCStream(filter:SCContentFilter(display:display,excludingWindows:[]),configuration:config,delegate:nil)
            try stream.addRecordingOutput(SCRecordingOutput(configuration:recording,delegate:delegate))
            try await stream.startCapture()
            for open in [false,true,false,true] {
                host.softFocusMotion = .init(from:open ? 0:1,to:open ? 1:0,velocity:0)
                let duration = host.softFocusMotion.duration
                host.animate(from:open ? seed:final,to:open ? final:seed,fromOpacity:open ? 0:1,toOpacity:open ? 1:0,
                             duration:duration,destination:final,origin:seed)
                CATransaction.flush()
                try await Task.sleep(for:.seconds(duration+0.12))
                if open { XCTAssertTrue(host.settleFlatReveal()) }
            }
            try await stream.stopCapture()
            for _ in 0..<30 {
                if delegate.finished { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            XCTAssertTrue(delegate.finished); XCTAssertNil(delegate.failure)
            host.cancelReveal()
        }
    }
}

@available(macOS 15.0, *) private final class SoftFocusRecordingDelegate: NSObject, SCRecordingOutputDelegate {
    var finished = false
    var failure: Error?
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { finished = true }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { failure = error }
}
