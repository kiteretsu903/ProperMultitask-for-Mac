import AppKit
import XCTest
import ScreenCaptureKit
import TaskbarCore
@testable import MacTaskbar

final class ShelfGestureMotionTests: XCTestCase {
    func points(_ scale:Double) -> [ShelfPinchContact] {
        [(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map { .init(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale) }
    }
    func testReversalTracksSpreadWithoutGivingUpOwnedDirection() {
        var r=ShelfPinchRecognizer()
        _=r.receive(device:1,contacts:points(1),time:0,visible:false)
        let forward=r.receive(device:1,contacts:points(0.77),time:0.03,visible:false)
        let reversed=r.receive(device:1,contacts:points(0.94),time:0.06,visible:true)
        XCTAssertTrue(reversed.ownsGesture); XCTAssertEqual(reversed.direction,.inward)
        XCTAssertLessThan(reversed.amount,forward.amount); XCTAssertLessThan(reversed.velocity,0)
        XCTAssertNil(r.receive(device:1,contacts:points(0.65),time:0.09,visible:true).trigger)
    }
    func testPartialReleaseBeforeLegacyThresholdCompletesAndStaleFlickExpires() {
        for releaseTime in [0.04,0.20] {
            var r=ShelfPinchRecognizer()
            _=r.receive(device:1,contacts:points(1),time:0,visible:false)
            _=r.receive(device:1,contacts:points(0.95),time:0.01,visible:false)
            let motion=r.receive(device:1,contacts:points(0.85),time:0.03,visible:false)
            XCTAssertNil(motion.trigger); XCTAssertGreaterThan(motion.velocity,1.6)
            let ended=r.receive(device:1,contacts:Array(points(0.85).prefix(3)),time:releaseTime,visible:false)
            XCTAssertEqual(ended.phase,.ended); XCTAssertTrue(ended.ownsGesture); XCTAssertFalse(r.isBlocked)
            XCTAssertEqual(ended.amount,0.5,accuracy:0.001)
            XCTAssertEqual(r.receive(device:1,contacts:Array(points(0.85).prefix(2)),time:releaseTime+0.2,visible:false),ended,"Freeze first release velocity across remaining lift frames")
            if releaseTime > 0.1 { XCTAssertEqual(ended.velocity,0) } else { XCTAssertGreaterThan(ended.velocity,1.6) }
        }
    }
    @MainActor func testMailboxTerminalDominatesLateTrackingPublication() async {
        for terminal in [ShelfPinchSnapshot.Phase.ended,.cancelled] {
            let box=ShelfGestureMailbox(); var values:[ShelfPinchSnapshot]=[]
            box.deliver={ sample,_ in values.append(sample) }
            box.publish(.init(token:9,direction:.inward,ownsGesture:true,amount:0.6,phase:terminal))
            box.publish(.init(token:9,direction:.inward,ownsGesture:true,amount:0.5))
            box.publish(.init(token:9,direction:.inward,ownsGesture:true,amount:0.2,phase:.ended))
            try? await Task.sleep(for:.milliseconds(20))
            XCTAssertEqual(values.count,1); XCTAssertEqual(values.first?.phase,terminal)
        }
    }
    func testNativeCaptureRetirementCannotLoseRawLiftCompletion() {
        let source=ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        var values:[ShelfPinchSnapshot]=[]; source.update={ values.append($0) }
        func frame(_ scale:Double?,_ time:Double) { let epoch=source.beginCallback()!; source.receive(device:1,contacts:scale.map(points) ?? [],time:time,expectedGeneration:epoch); source.endCallback() }
        frame(1,0); frame(0.7,0.03); let token=source.snapshot().token
        source.finishCapture(token); frame(nil,0.05)
        XCTAssertEqual(values.last?.phase,.ended); XCTAssertEqual(values.last?.token,token)
        XCTAssertNil(source.snapshot().direction,"Native capture retirement must remain effective")
    }
    @MainActor func testRealPortalReversalReleaseCancelAndExternalInterruption() async throws {
        _=NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            let portal=ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            let style=TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor=NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
            func pose(_ token:UInt,_ direction:ShelfPinchDirection,_ amount:Double,_ phase:ShelfPinchSnapshot.Phase = .tracking) {
                portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:amount,velocity:0,phase:phase),at:anchor,on:screen,style:style)
            }
            pose(1,.inward,0.35)
            var panel=try XCTUnwrap(portal.panel)
            let host=try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            let frame=panel.frame
            XCTAssertTrue(portal.presentationAnimating); XCTAssertNotNil(host.gestureFade)
            XCTAssertNil(host.hitTest(NSPoint(x:200,y:200)))
            pose(1,.inward,0.75); pose(1,.inward,0.25)
            XCTAssertEqual(panel.frame,frame)
            pose(1,.inward,0.25,.ended); try await Task.sleep(for:.milliseconds(320))
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.intent.wantsVisible)
            XCTAssertNil(host.gestureFade); XCTAssertFalse(portal.presentationAnimating)
            pose(2,.inward,0.95); panel=try XCTUnwrap(portal.panel); pose(2,.inward,0.95,.ended); try await Task.sleep(for:.milliseconds(320))
            XCTAssertTrue(portal.intent.wantsVisible); XCTAssertTrue(panel.isVisible)
            XCTAssertNil(host.gestureFade); XCTAssertNil(host.glassDeparture)
            XCTAssertEqual(portal.canvas?.layer?.opacity,1)
            XCTAssertTrue(portal.canvas?.search.currentEditor() != nil,"Committed opening is ready to search")
            pose(3,.outward,0.8); pose(3,.outward,0.25); pose(3,.outward,0.25,.ended)
            try await Task.sleep(for:.milliseconds(320)); XCTAssertTrue(portal.intent.wantsVisible)
            pose(4,.outward,0.9); pose(4,.outward,0.9,.ended)
            try await Task.sleep(for:.milliseconds(320)); XCTAssertFalse(panel.isVisible)
            pose(5,.inward,0.55); portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.presentationAnimating); XCTAssertNil(host.gestureFade)
            try await portal.stop()
        }
    }
    @MainActor func testReducedMotionUsesOpacityAndRestoresLayerState() {
        let canvas=ShelfCanvas(frame:NSRect(x:0,y:0,width:700,height:500)); canvas.wantsLayer=true
        let original=canvas.layer!.transform,filters=canvas.layer!.filters
        let fade=ShelfGestureFade(canvas:canvas,reduced:true)
        fade.apply(visibility:0.4)
        XCTAssertEqual(canvas.layer?.opacity,0.4); XCTAssertTrue(CATransform3DEqualToTransform(canvas.layer!.transform,original))
        XCTAssertEqual(canvas.layer?.filters?.count,filters?.count)
        fade.cancel(); XCTAssertEqual(canvas.layer?.opacity,1)
    }
    @MainActor func testRenderedContinuousPosesAndReverseOnNativeGlassAndNormal() async throws {
        guard let path=ProcessInfo.processInfo.environment["TASKBAR_GESTURE_MOTION_CAPTURE"] else { throw XCTSkip("Opt-in native rendered gesture fixture") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen recording is required for native rendered poses") }
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory); NSApp.activate(ignoringOtherApps:true)
        let root=URL(fileURLWithPath:path); try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for glass in [false,true] {
            let backdrop=NSWindow(contentRect:NSRect(x:180,y:160,width:900,height:650),styleMask:.borderless,backing:.buffered,defer:false)
            backdrop.level = .screenSaver; backdrop.isReleasedWhenClosed=false; backdrop.backgroundColor=NSColor(calibratedRed:0.16,green:0.27,blue:0.39,alpha:1); backdrop.orderFrontRegardless()
            defer { backdrop.orderOut(nil) }
            let canvas=ShelfCanvas(frame:NSRect(x:0,y:0,width:860,height:610))
            let host=ShelfRevealHost(canvas:canvas)
            let panel=NSPanel(contentRect:NSRect(x:200,y:180,width:860,height:610),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue+1); panel.isOpaque=false; panel.backgroundColor = .clear; panel.contentView=host
            canvas.style(.init(dark:true,renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
            let icon=try XCTUnwrap(ArtworkQueue.prepare(URL(fileURLWithPath:"/System/Applications/Messages.app"),pixels:128))
            canvas.project((0..<24).map { ShelfTileContent(id:"fixture\($0)",name:"Application \($0)",detail:"",folder:false,available:true,artwork:[icon]) },scope:nil,title:"",searching:false,selection:nil)
            host.present(canvas.bounds); canvas.layoutSubtreeIfNeeded(); host.setHeaderVisible(true); panel.orderFrontRegardless(); panel.displayIfNeeded()
            defer { host.cancelDeparture(); panel.orderOut(nil) }
            try await Task.sleep(for:.milliseconds(220))
            host.beginGestureFade(reduced:false)
            let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
            let screen=try XCTUnwrap(panel.screen), number=try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).uint32Value
            let display=try XCTUnwrap(content.displays.first { $0.displayID == number })
            let windows=content.windows.filter { $0.windowID == CGWindowID(panel.windowNumber) || $0.windowID == CGWindowID(backdrop.windowNumber) }
            XCTAssertEqual(windows.count,2)
            let filter=SCContentFilter(display:display,including:windows)
            var records:[[String:Any]]=[]
            for (index,value) in [0.25,0.55,1.0,0.55,0.25].enumerated() {
                host.setGestureVisibility(value); CATransaction.flush(); try await Task.sleep(for:.milliseconds(220))
                let config=SCStreamConfiguration(); config.width=860; config.height=610; config.showsCursor=false; config.ignoreShadowsSingleWindow=true; config.pixelFormat=kCVPixelFormatType_32BGRA
                config.sourceRect=NSRect(x:panel.frame.minX-screen.frame.minX,y:screen.frame.maxY-panel.frame.maxY,width:panel.frame.width,height:panel.frame.height)
                if #available(macOS 15, *) { config.captureDynamicRange = .SDR }
                config.colorSpaceName = CGColorSpace.sRGB
                let cg=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
                let bitmap=NSBitmapImageRep(cgImage:cg); try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:root.appendingPathComponent("\(glass ? "glass" : "normal")-\(index)-\(value).png"))
                records.append(["index":index,"visibility":value,"width":cg.width,"height":cg.height])
            }
            try JSONSerialization.data(withJSONObject:records,options:.prettyPrinted).write(to:root.appendingPathComponent("\(glass ? "glass" : "normal")-poses.json"))
            host.cancelDeparture(); XCTAssertEqual(canvas.layer?.opacity,1)
        }
    }
}
