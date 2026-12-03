import AppKit
import CGSPrivate
import ScreenCaptureKit
import AVFoundation
import XCTest
@testable import MacTaskbar
@testable import GenieWarpMesh

private final class GenieFixtureView:NSView { override var isFlipped:Bool {true} }

final class GenieLayerMigrationTests:XCTestCase {
    @MainActor func testSettledLaunchRestoresBackdropAndReversalBeforeFirstFrameCompletes() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:.genie)
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:150_000_000)
        XCTAssertFalse(portal.occupied)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:650_000_000)
        XCTAssertEqual(portal.revealProgress,1)
        XCTAssertNotNil(portal.panel?.contentView as? ShelfGenieSurface)
        XCTAssertFalse(portal.canvas?.material.backdropVisible ?? true)
        portal.dismiss(.appLaunch)
        XCTAssertNotNil(portal.panel?.contentView as? ShelfRevealHost)
        XCTAssertTrue(portal.canvas?.material.backdropVisible ?? false)
        try await Task.sleep(nanoseconds:650_000_000)
        XCTAssertFalse(portal.occupied)
        try await portal.stop()
    }
    @MainActor func testTrajectoryIdentityAndTerminalAreFiniteInEveryDirection() throws {
        let source=CGRect(x:120,y:150,width:700,height:500)
        let viewport=CGRect(x:0,y:0,width:1000,height:800)
        for direction in [GenieDirection.bottom,.top,.left,.right] {
            let target:CGRect
            switch direction {
            case .bottom:target=CGRect(x:300,y:70,width:24,height:0.25)
            case .top:target=CGRect(x:300,y:720,width:24,height:0.25)
            case .left:target=CGRect(x:70,y:300,width:0.25,height:24)
            default:target=CGRect(x:900,y:300,width:0.25,height:24)
            }
            let t=GenieLayerTrajectory(source:source,viewport:viewport,target:target,direction:direction,corrected:nil,pixel:0.5,easing:.easeInOutQuart)
            for (a,b) in zip(t.from,t.points(at:0)) {
                XCTAssertEqual(a.x,b.x,accuracy:0.000001);XCTAssertEqual(a.y,b.y,accuracy:0.000001)
            }
            for i in 0...120 {
                let points=t.points(at:Double(i)/120)
                XCTAssertEqual(points.count,40)
                XCTAssertTrue(points.allSatisfy{$0.x.isFinite && $0.y.isFinite})
            }
            XCTAssertNotNil(t.mesh(at:0));XCTAssertNotNil(t.mesh(at:1))
        }
    }
    @available(macOS 15.0, *)
    @MainActor func testLiveMaterialAndMeshKeyframes() async throws {
        guard let path=ProcessInfo.processInfo.environment["TASKBAR_CA_VISUAL_OUTPUT"] else {throw XCTSkip("Opt-in owned visual fixture")}
        _ = NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.screens.first)
        let viewport=CGRect(x:screen.frame.minX+80,y:screen.frame.minY+70,width:1000,height:760)
        let source=CGRect(x:viewport.minX+40,y:viewport.minY+100,width:864,height:604)
        let panel=NSPanel(contentRect:viewport,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.backgroundColor = .clear;panel.isOpaque=false;panel.hasShadow=false;panel.level = .statusBar
        let bg=NSPanel(contentRect:viewport,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        bg.level=NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue-1);bg.hasShadow=false;bg.backgroundColor = .white
        let bv=NSView(frame:CGRect(origin:.zero,size:viewport.size));bv.wantsLayer=true
        for i in 0..<10 {let l=CALayer();l.frame=CGRect(x:i*100,y:0,width:50,height:760);l.backgroundColor=NSColor.systemBlue.cgColor;bv.layer?.addSublayer(l)}
        bg.contentView=bv;bg.orderFrontRegardless()
        let canvas=ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540));let host=ShelfRevealHost(canvas:canvas,shadowInset:32)
        let wrapper=GenieFixtureView(frame:CGRect(origin:.zero,size:viewport.size));wrapper.wantsLayer=true
        let liveBlur=MaterialSurface(frame:wrapper.bounds);liveBlur.appearance=NSAppearance(named:.darkAqua);liveBlur.tintColor = .clear
        let blurMask=CAShapeLayer();liveBlur.wantsLayer=true;liveBlur.layer?.mask=blurMask
        wrapper.addSubview(liveBlur)
        let plane=GenieFixtureView(frame:wrapper.bounds);plane.wantsLayer=true;wrapper.addSubview(plane)
        plane.addSubview(host);host.frame=CGRect(x:source.minX-viewport.minX,y:viewport.maxY-source.maxY,width:source.width,height:source.height);panel.contentView=wrapper
        let names=["Calculator","Notes","Music","Preview","Maps","Dictionary","Shortcuts","Photos"]
        let arts=names.map{NSWorkspace.shared.icon(forFile:"/System/Applications/\($0).app").cgImage(forProposedRect:nil,context:nil,hints:nil)!}
        canvas.project((0..<24).map{ShelfTileContent(id:"a\($0)",name:names[$0%8],detail:"",folder:false,available:true,artwork:[arts[$0%8]])},scope:nil,title:"",searching:false,selection:nil)
        canvas.style(.init(),appearance:.dark);canvas.material.backdropSamplingOutset=32;canvas.material.setShape(radius:18);canvas.material.setBackdropVisible(false)
        host.present(CGRect(x:0,y:0,width:800,height:540))
        host.layoutSubtreeIfNeeded();panel.orderFrontRegardless();panel.displayIfNeeded();CATransaction.flush()
        let layer=try XCTUnwrap(plane.layer)
        layer.shouldRasterize=true;layer.rasterizationScale=screen.backingScaleFactor
        let target=CGRect(x:viewport.minX+150,y:viewport.minY+40,width:24,height:0.25)
        let t=GenieLayerTrajectory(source:source,viewport:viewport,target:target,direction:.bottom,corrected:GenieEffect().computeCorrectedFrame(sourceFrame:source,targetFrame:target,direction:.bottom),pixel:0.5,easing:.easeInOutQuart)
        let engine=GenieLayerEffect()
        defer {engine.cancel();panel.orderOut(nil);bg.orderOut(nil)}
        let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let displayID=(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        let display=try XCTUnwrap(content.displays.first{$0.displayID==displayID})
        let cfg=SCStreamConfiguration();cfg.sourceRect=CGRect(x:viewport.minX-screen.frame.minX,y:screen.frame.maxY-viewport.maxY,width:viewport.width,height:viewport.height);cfg.width=2000;cfg.height=1520;cfg.showsCursor=false;cfg.colorSpaceName=CGColorSpace.sRGB
        for p in [0.0,0.35,0.65,0.90] {
            CATransaction.begin();CATransaction.setDisableActions(true)
            XCTAssertTrue(GWMApplyLayerMesh(layer,t.mesh(at:p)));var flip=CGAffineTransform(a:1,b:0,c:0,d:-1,tx:0,ty:viewport.height);blurMask.path=t.materialOutline(at:p,inset:32,radius:18).copy(using:&flip);CATransaction.commit();CATransaction.flush()
            try await Task.sleep(nanoseconds:200_000_000)
            let image=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:cfg)
            let png=try XCTUnwrap(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
            try png.write(to:URL(fileURLWithPath:path).appendingPathComponent("pose-\(p).png"))
        }
        cfg.minimumFrameInterval = CMTime(value:1,timescale:60)
        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = URL(fileURLWithPath:path).appendingPathComponent("ca-mesh.mp4")
        recordingConfig.videoCodecType = .h264; recordingConfig.outputFileType = .mp4
        let recorder = GenieCARecordingDelegate()
        let stream = SCStream(filter:SCContentFilter(display:display,excludingWindows:[]),configuration:cfg,delegate:nil)
        try stream.addRecordingOutput(SCRecordingOutput(configuration:recordingConfig,delegate:recorder))
        try await stream.startCapture()
        try await Task.sleep(nanoseconds:200_000_000)
        var completed=0
        XCTAssertTrue(engine.play(layer:layer,source:source,viewport:viewport,target:target,direction:.bottom,opening:true,backdropMask:blurMask){completed += 1})
        XCTAssertNotNil(layer.animation(forKey:"genie-layer-mesh"))
        try await Task.sleep(nanoseconds:150_000_000)
        XCTAssertTrue(engine.isAnimating)
        XCTAssertTrue(engine.reverse(opening:false){completed += 1})
        try await Task.sleep(nanoseconds:650_000_000)
        XCTAssertFalse(engine.isAnimating);XCTAssertEqual(completed,1)
        for _ in 0..<12 {
            for opening in [true,false] {
                XCTAssertTrue(engine.play(layer:layer,source:source,viewport:viewport,target:target,direction:.bottom,opening:opening,backdropMask:blurMask){completed += 1})
                try await Task.sleep(nanoseconds:600_000_000)
                XCTAssertFalse(engine.isAnimating)
            }
        }
        try await stream.stopCapture()
        for _ in 0..<30 { if recorder.finished { break }; try await Task.sleep(nanoseconds:100_000_000) }
        XCTAssertTrue(recorder.finished); XCTAssertNil(recorder.failure)
        XCTAssertEqual(completed,25)
        engine.cancel();XCTAssertNil(layer.animation(forKey:"genie-layer-mesh"))
    }
}

@available(macOS 15.0, *)
private final class GenieCARecordingDelegate:NSObject,SCRecordingOutputDelegate {
    var finished = false
    var failure: Error?
    func recordingOutputDidFinishRecording(_ recordingOutput:SCRecordingOutput) { finished = true }
    func recordingOutput(_ recordingOutput:SCRecordingOutput,didFailWithError error:Error) { failure = error }
}
