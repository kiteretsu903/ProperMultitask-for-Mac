import AppKit
import XCTest
import ScreenCaptureKit
import AVFoundation
@testable import MacTaskbar

final class ShelfGestureOverpullTests: XCTestCase {
    @MainActor private func waitForRest(_ portal: ShelfPortal) async throws {
        for _ in 0..<400 {
            if !portal.presentationAnimating { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        XCTAssertFalse(portal.presentationAnimating,"Timed out waiting for paced return")
    }

    private func points(_ scale: Double) -> [ShelfPinchContact] {
        [(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)].enumerated().map {
            .init(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale)
        }
    }

    func testSaturatedInputKeepsPublishingTravelAndFreezesAtFirstLift() {
        let source = ShelfTrackpadSource(acceptingFrames:true)
        defer { source.stop() }
        var values: [ShelfPinchSnapshot] = []
        func frame(_ scale: Double, _ time: Double, count: Int = 4) {
            let epoch = source.beginCallback()!
            source.receive(device:1,contacts:Array(points(scale).prefix(count)),time:time,expectedGeneration:epoch)
            source.endCallback()
            values.append(source.snapshot())
        }
        frame(1,0); frame(0.65,0.03); frame(0.5,0.06)
        XCTAssertEqual(values.suffix(2).map(\.amount),[1,1])
        XCTAssertGreaterThan(values.last!.rawAmount!,values[values.count-2].rawAmount!)
        XCTAssertNotEqual(values.last!,values[values.count-2],"Saturated poses must survive Equatable deduplication")
        frame(0.5,0.07,count:3)
        let ended = source.snapshot()
        XCTAssertEqual(ended.phase,.ended); XCTAssertGreaterThan(ended.rawAmount!,1)
        frame(0.8,0.08,count:2); frame(1,0.09,count:0)
        XCTAssertEqual(source.snapshot(),ended)
    }

    func testCurrentOverpullMappingKeepsContinuousShoulderAndHardLimit() {
        let limit = ShelfGestureOverpull.limit(frame:CGRect(x:0,y:0,width:1000,height:720))
        XCTAssertEqual(limit,0.10)
        let full = ShelfGestureOverpull.fullTravel, delta = 0.000001
        XCTAssertEqual(full,0.4)
        func progress(_ raw: Double, origin: Double = 0) -> Double {
            ShelfGestureOverpull.progress(rawAmount:raw,origin:origin,limit:limit)
        }
        func stretch(_ raw: Double) -> Double {
            ShelfGestureOverpull.offset(progress:progress(raw),limit:limit)
        }
        for origin in [ShelfGestureOverpull.minimumProgress,0,0.4,1] {
            XCTAssertEqual(progress(full,origin:origin),1,accuracy:1e-12)
            let left = (progress(full,origin:origin)-progress(full-delta,origin:origin))/delta
            let right = (progress(full+delta,origin:origin)-progress(full,origin:origin))/delta
            XCTAssertEqual(left,right,accuracy:0.0002,"Full size must not introduce a sudden gain change")
            var previous = origin
            for index in 0...300 {
                let value = progress(Double(index)/100,origin:origin)
                XCTAssertGreaterThanOrEqual(value,previous-1e-12)
                XCTAssertLessThanOrEqual(value,2.25+1e-12)
                previous = value
            }
        }
        XCTAssertGreaterThan(stretch(full+0.2),0.01)
        XCTAssertLessThan(stretch(full+0.2),0.03)
        let shoulder = full+0.28
        XCTAssertEqual(stretch(shoulder),0.03,accuracy:1e-12)
        let left = (progress(shoulder)-progress(shoulder-delta))/delta
        let right = (progress(shoulder+delta)-progress(shoulder))/delta
        XCTAssertEqual(left,right,accuracy:0.0002)
        XCTAssertGreaterThan(right,0)
        XCTAssertLessThan(right,0.25,"The shoulder resists continued travel without a dead zone")
        XCTAssertGreaterThan(stretch(full+0.6),0.03)
        XCTAssertLessThan(stretch(full+0.6),0.033)
        XCTAssertGreaterThan(stretch(full+2.4),0.09)
        XCTAssertLessThan(stretch(full+2.4),0.10)
        XCTAssertEqual(stretch(30),0.10,accuracy:1e-12)
    }

    func testRevealAndStretchFollowOneCenteredScalePath() {
        let frame = CGRect(x:300,y:180,width:1000,height:720)
        let envelope = ShelfGestureOverpull.envelope(frame:frame,limit:0.1,shadowInset:ShelfGestureOverpull.shadowPadding)
        for visibility in [0.0,0.5,0.99999,1] {
            for overpull in [-0.003,0,0.00001,0.05,0.1] {
                let pose = ShelfGestureOverpull.presentationFrame(frame,visibility:visibility,overpull:overpull)
                XCTAssertEqual(pose.midX,frame.midX,accuracy:1e-8)
                XCTAssertEqual(pose.midY,frame.midY,accuracy:1e-8)
                XCTAssertEqual(pose.width/frame.width,pose.height/frame.height,accuracy:1e-10)
                XCTAssertTrue(envelope.contains(pose.insetBy(dx:-47,dy:-47)))
            }
        }
        let expanded = ShelfGestureOverpull.presentationFrame(frame,overpull:0.1)
        XCTAssertEqual(expanded.minY,frame.minY-36,accuracy:1e-8)
        XCTAssertEqual(expanded.maxY,frame.maxY+36,accuracy:1e-8)
    }

    func testTaskbarAndDisplayEdgesDoNotAlterStretch() {
        let screen = CGRect(x:0,y:0,width:1000,height:720)
        let frames = [screen,screen.offsetBy(dx:-50,dy:-50),screen.offsetBy(dx:50,dy:50)]
        for frame in frames {
            let limit = ShelfGestureOverpull.limit(frame:frame)
            XCTAssertEqual(limit,0.1,accuracy:1e-10)
            let offset = ShelfGestureOverpull.offset(progress:ShelfGestureOverpull.progress(rawAmount:2,origin:0,limit:limit),limit:limit)
            let expanded = ShelfGestureOverpull.presentationFrame(frame,overpull:offset)
            XCTAssertLessThan(expanded.minY,frame.minY)
            XCTAssertGreaterThan(expanded.maxY,frame.maxY)
            XCTAssertFalse(screen.contains(expanded),"Extra scale may extend offscreen instead of changing its path")
        }
    }

    func testLargeStretchReturnsWithoutAnAbruptTerminalSnap() {
        var playback = ShelfGesturePlayback(visibility:1,overpull:0.1)
        playback.settle(to:1,velocity:0,reduced:false)
        var elapsed = 0.0, finished = false, minimum = 0.1
        while !finished && elapsed < 2.0 {
            let previous = playback.overpull
            finished = playback.advance(seconds:1.0/120)
            elapsed += 1.0/120
            minimum = min(minimum,playback.overpull)
            if finished { XCTAssertLessThan(abs(previous),0.0005) }
        }
        XCTAssertTrue(finished); XCTAssertLessThanOrEqual(elapsed,2.0)
        // The new release damps into native rest; a negative overshoot is no
        // longer required. Retain the important bounded tail and no-snap checks.
        XCTAssertLessThanOrEqual(minimum,0.0005); XCTAssertGreaterThan(minimum,-0.002)
        XCTAssertEqual(playback.overpull,0)
    }

    @MainActor func testNativeOverpullReleaseTakeoverCancelAndSearchReadiness() async throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Native stretch requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
            func pose(_ token: UInt, _ direction: ShelfPinchDirection, _ amount: Double, raw: Double? = nil,
                      phase: ShelfPinchSnapshot.Phase = .tracking, on display: NSScreen? = nil, velocity: Double = 0) {
                XCTAssertTrue(portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:amount,velocity:velocity,phase:phase,rawAmount:raw),at:anchor,on:display ?? screen,style:style))
            }
            pose(1,.inward,1,raw:2)
            let rest = ShelfPortal.frame(anchor:anchor,visible:screen.visibleFrame)
            let panel = try XCTUnwrap(portal.panel)
            let host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            let frame = panel.frame
            try await Task.sleep(for:.milliseconds(350))
            XCTAssertEqual(panel.alphaValue,1)
            let transform = host.softShadow.affineTransform()
            let scale = transform.a
            XCTAssertEqual(transform.tx,host.canvas.bounds.width*(1-scale)/2,accuracy:1e-7)
            XCTAssertEqual(transform.ty,host.canvas.bounds.height*(1-scale)/2,accuracy:1e-7)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { XCTAssertGreaterThan(scale,1) }
            let overlap = portal.visibleInteractionFrame.intersection(anchor)
            XCTAssertFalse(overlap.isEmpty,"The fixture must actually cover part of the taskbar opener")
            let coveredPoint = NSPoint(x:overlap.midX,y:overlap.midY)
            var openerMenuRequested = false
            portal.openerContextMenu = { openerMenuRequested = true; return nil }
            for type in [NSEvent.EventType.leftMouseDown,.rightMouseDown] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with:type,location:panel.convertPoint(fromScreen:coveredPoint),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0))
                XCTAssertFalse(portal.handleCoveredOpener(event),"A visible plate must block the opener beneath it")
            }
            XCTAssertFalse(openerMenuRequested)
            XCTAssertTrue(portal.intent.wantsVisible)
            let edge = NSPoint(x:rest.maxX+1,y:rest.midY)
            XCTAssertTrue(portal.visibleInteractionFrame.contains(edge))
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with:type,location:panel.convertPoint(fromScreen:edge),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0))
                NSApp.sendEvent(event)
            }
            XCTAssertTrue(portal.presentationAnimating,"Visible stretched edge is an inside click, with controls still blocked")
            if let other = NSScreen.screens.first(where: { $0 !== screen }) {
                XCTAssertTrue(portal.trackGesture(.init(token:1,direction:.inward,ownsGesture:true,amount:1,rawAmount:2),
                                                 at:anchor,on:other,style:style))
                try await Task.sleep(for:.milliseconds(50))
                XCTAssertGreaterThanOrEqual(host.softShadow.affineTransform().a,scale-0.00001,
                                            "Moving the pointer to another display must not change the session budget")
            }
            pose(1,.inward,1,raw:2,phase:.ended)
            XCTAssertTrue(portal.presentationAnimating,"Full visibility must not short-circuit the rebound")
            XCTAssertNil(host.hitTest(NSPoint(x:200,y:200)))
            try await Task.sleep(for:.milliseconds(25))
            let inherited = host.softShadow.affineTransform()
            pose(2,.outward,0.3)
            XCTAssertEqual(host.softShadow.affineTransform(),inherited)
            XCTAssertEqual(panel.frame,frame)
            pose(2,.outward,1,phase:.ended)
            try await waitForRest(portal)
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.presentationAnimating)
            for token in UInt(3)...UInt(5) {
                pose(token,.inward,1,raw:2)
                try await Task.sleep(for:.milliseconds(350))
                if token == 5 {
                    portal.dismiss(.spaceChanged)
                    XCTAssertFalse(portal.intent.wantsVisible)
                } else {
                    pose(token,.inward,1,raw:2,phase:.ended)
                    try await waitForRest(portal)
                    XCTAssertFalse(portal.presentationAnimating)
                    XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
                    XCTAssertEqual(host.bounds.origin,NSPoint(x:-32,y:-32))
                    XCTAssertEqual(portal.panel?.frame,rest.insetBy(dx:-32,dy:-32))
                    XCTAssertTrue(portal.canvas?.search.currentEditor() != nil)
                    if token == 3 {
                        // No main-actor yield: closing is still exactly at 1
                        // when the next inward pinch takes over.
                        pose(30,.outward,1,phase:.ended,on:NSScreen.screens.first { $0 !== screen })
                        pose(31,.inward,1,raw:2)
                        try await Task.sleep(for:.milliseconds(350))
                        XCTAssertGreaterThan(host.softShadow.affineTransform().a,1)
                        pose(31,.inward,1,raw:2,phase:.ended)
                        try await waitForRest(portal)
                        XCTAssertFalse(portal.presentationAnimating)
                    }
                    pose(token+10,.outward,1,phase:.ended)
                    try await waitForRest(portal)
                }
            }
            XCTAssertFalse(host.isTrackingGesture)
            XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
            pose(55,.inward,ShelfGestureOverpull.fullTravel,raw:ShelfGestureOverpull.fullTravel)
            let negligiblePanel = try XCTUnwrap(portal.panel)
            try await Task.sleep(for:.milliseconds(350))
            XCTAssertTrue(negligiblePanel.isVisible); XCTAssertTrue(portal.intent.wantsVisible)
            // Keep the requested display displacement below the existing
            // negligible-peak threshold at the normal-size boundary.
            let negligible = ShelfGestureOverpull.fullTravel+0.0000025
            XCTAssertLessThan(ShelfGestureOverpull.progress(rawAmount:negligible,origin:0,
                limit:ShelfGestureOverpull.limit(frame:rest))-1,0.0001)
            pose(55,.inward,negligible,raw:negligible,phase:.ended,velocity:2)
            try await waitForRest(portal)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(negligiblePanel.isVisible,"Full-size appearance and release confirmation now align")
            XCTAssertTrue(portal.intent.wantsVisible)
            pose(59,.outward,1,phase:.ended)
            try await waitForRest(portal)
            pose(6,.inward,0.6,raw:0.6)
            try await Task.sleep(for:.milliseconds(350))
            XCTAssertGreaterThan(host.softShadow.affineTransform().a,1.01)
            XCTAssertLessThan(host.softShadow.affineTransform().a,1.03)
            pose(6,.inward,0.6,raw:0.6,phase:.ended,velocity:2)
            try await waitForRest(portal)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
            pose(60,.outward,1,phase:.ended)
            try await Task.sleep(for:.milliseconds(350))
            pose(7,.inward,0.9,raw:0.9,velocity:8)
            let laggedPanel = try XCTUnwrap(portal.panel)
            let laggedHost = try XCTUnwrap(laggedPanel.contentView as? ShelfRevealHost)
            for _ in 0..<40 {
                if laggedPanel.alphaValue >= 0.5 { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertGreaterThanOrEqual(laggedPanel.alphaValue,0.5)
            XCTAssertLessThan(laggedPanel.alphaValue,1)
            let displayedStretch = laggedHost.softShadow.affineTransform().a
            XCTAssertGreaterThanOrEqual(displayedStretch,0.85)
            XCTAssertLessThan(displayedStretch,1,"The larger fresh reveal remains below full size during its early fade")
            pose(7,.inward,0.9,raw:0.9,phase:.ended,velocity:8)
            var peak = laggedHost.softShadow.affineTransform().a
            for _ in 0..<160 {
                peak = max(peak,laggedHost.softShadow.affineTransform().a)
                if !portal.presentationAnimating { break }
                try await Task.sleep(for:.milliseconds(8))
            }
            XCTAssertGreaterThan(peak,1.005,"The advancing release must retain a visible natural stretch")
            XCTAssertLessThan(peak,1.03,"This moderate input no longer has to finish its mapped target")
            XCTAssertGreaterThanOrEqual(peak,displayedStretch)
            XCTAssertLessThanOrEqual(peak,1+ShelfGestureOverpull.limit(frame:rest)+1e-8)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(laggedHost.softShadow.affineTransform().isIdentity)
            XCTAssertTrue(portal.canvas?.search.currentEditor() != nil)
            try await portal.stop()
        }
    }

    @MainActor func testNativeEnvelopeCrossesScreenEdgesWithoutMovingTheCenter() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let size = NSSize(width:600,height:400)
        for glass in [false,true] {
            for origin in [screen.frame.origin,NSPoint(x:screen.frame.maxX-size.width,y:screen.frame.maxY-size.height)] {
                let frame = NSRect(origin:origin,size:size)
                let limit = ShelfGestureOverpull.limit(frame:frame)
                let envelope = ShelfGestureOverpull.envelope(frame:frame,limit:limit,shadowInset:ShelfGestureOverpull.shadowPadding)
                XCTAssertFalse(screen.frame.contains(envelope))
                let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:size))
                let host = ShelfRevealHost(canvas:canvas,shadowInset:ShelfReveal.shadowInset)
                let panel = ShelfPanel(contentRect:envelope,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                panel.isReleasedWhenClosed = false
                panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.contentView = host
                panel.level = NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue+2)
                canvas.style(.init(dark:true,renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
                defer { panel.orderOut(nil); panel.close() }
                host.place(frame,in:envelope,opacity:1)
                panel.orderFrontRegardless()
                host.beginGesturePresentation(reduced:false)
                for offset in [0,limit/2,limit,-0.001,0] {
                    host.setGestureVisibility(1,overpull:offset)
                    CATransaction.flush()
                    try await Task.sleep(for:.milliseconds(30))
                    XCTAssertEqual(panel.frame,envelope,"The native window must retain its offscreen envelope")
                    let pose = host.softShadow.affineTransform()
                    XCTAssertEqual(pose.tx,size.width*(1-pose.a)/2,accuracy:1e-7)
                    XCTAssertEqual(pose.ty,size.height*(1-pose.a)/2,accuracy:1e-7)
                    XCTAssertEqual(host.bounds.origin,NSPoint(x:envelope.minX-frame.minX,y:frame.maxY-envelope.maxY))
                }
                host.place(frame,in:frame.insetBy(dx:-32,dy:-32),opacity:1)
                XCTAssertTrue(host.softShadow.affineTransform().isIdentity)
                XCTAssertEqual(host.bounds.origin,NSPoint(x:-32,y:-32))
            }
        }
    }

    @MainActor func testRenderedOverpullOnNativeGlassAndNormal() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_OVERPULL_CAPTURE"] else { throw XCTSkip("Opt-in native stretch captures") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen recording is required") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let screen = try XCTUnwrap(NSScreen.screens.max { $0.visibleFrame.width*$0.visibleFrame.height < $1.visibleFrame.width*$1.visibleFrame.height })
        let root = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var records: [[String:Any]] = []
        for requestedSize in [NSSize(width:760,height:570),NSSize(width:1000,height:720),NSSize(width:1440,height:1000)] {
            let size = NSSize(width:requestedSize.width,
                              height:min(requestedSize.height,screen.visibleFrame.height-220))
            guard screen.visibleFrame.width >= size.width+224, screen.visibleFrame.height >= size.height+220 else {
                records.append(["width":size.width,"height":size.height,"skipped":"Owned backdrop does not fit display"])
                continue
            }
            for glass in [false,true] {
                let logical = NSRect(origin:.zero,size:size)
                let frame = NSRect(x:screen.visibleFrame.midX-size.width/2,y:screen.visibleFrame.midY-size.height/2-40,width:size.width,height:size.height)
                let limit = ShelfGestureOverpull.limit(frame:frame)
                let envelope = ShelfGestureOverpull.envelope(frame:frame,limit:limit,shadowInset:ShelfGestureOverpull.shadowPadding)
                let restEnvelope = frame.insetBy(dx:-32,dy:-32)
                let backdrop = NSWindow(contentRect:envelope.insetBy(dx:-20,dy:-20),styleMask:.borderless,backing:.buffered,defer:false)
                backdrop.isReleasedWhenClosed = false; backdrop.level = .screenSaver
                backdrop.backgroundColor = NSColor(calibratedRed:0.16,green:0.27,blue:0.39,alpha:1)
                backdrop.orderFrontRegardless()
                defer { backdrop.orderOut(nil); backdrop.close() }
                let canvas = ShelfCanvas(frame:logical)
                let host = ShelfRevealHost(canvas:canvas,shadowInset:ShelfReveal.shadowInset)
                let panel = NSPanel(contentRect:envelope,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                panel.isReleasedWhenClosed = false
                panel.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue+1)
                panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.contentView = host
                canvas.style(.init(dark:true,renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
                let icon = try XCTUnwrap(ArtworkQueue.prepare(URL(fileURLWithPath:"/System/Applications/Messages.app"),pixels:128))
                canvas.project((0..<24).map { ShelfTileContent(id:"fixture\($0)",name:"Application \($0)",detail:"",folder:false,available:true,artwork:[icon]) },scope:nil,title:"",searching:false,selection:nil)
                host.place(frame,in:envelope,opacity:1); canvas.layoutSubtreeIfNeeded(); host.setHeaderVisible(true)
                panel.orderFrontRegardless(); panel.displayIfNeeded()
                defer { host.cancelDeparture(); panel.orderOut(nil); panel.close() }
                try await Task.sleep(for:.milliseconds(200))
                host.beginGesturePresentation(reduced:false)
                let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
                let number = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).uint32Value
                let display = try XCTUnwrap(content.displays.first { $0.displayID == number })
                let windows = content.windows.filter { $0.windowID == CGWindowID(panel.windowNumber) || $0.windowID == CGWindowID(backdrop.windowNumber) }
                XCTAssertEqual(windows.count,2)
                let filter = SCContentFilter(display:display,including:windows)
                XCTAssertGreaterThan(limit,0)
                for (index,offset) in [0,limit/2,limit,-0.001,0].enumerated() {
                    host.setGestureVisibility(1,overpull:offset)
                    CATransaction.flush(); try await Task.sleep(for:.milliseconds(180))
                    let config = SCStreamConfiguration()
                    config.width = Int(panel.frame.width*2); config.height = Int(panel.frame.height*2)
                    config.sourceRect = NSRect(x:panel.frame.minX-screen.frame.minX,y:screen.frame.maxY-panel.frame.maxY,width:panel.frame.width,height:panel.frame.height)
                    config.showsCursor = false; config.pixelFormat = kCVPixelFormatType_32BGRA
                    config.colorSpaceName = CGColorSpace.sRGB
                    if #available(macOS 15, *) { config.captureDynamicRange = .SDR }
                    let cg = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
                    let name = "\(glass ? "glass" : "normal")-\(Int(size.width))-\(index).png"
                    let bitmap = NSBitmapImageRep(cgImage:cg)
                    try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:root.appendingPathComponent(name))
                    records.append(["file":name,"offset":offset,"limit":limit,"logicalWidth":size.width,"logicalHeight":size.height,
                                    "requestedHeight":requestedSize.height,"windowFrameUnchanged":panel.frame == envelope])
                }
                if requestedSize.width == 1000, #available(macOS 15, *) {
                    let config = SCStreamConfiguration()
                    config.width = Int(panel.frame.width*2); config.height = Int(panel.frame.height*2)
                    config.sourceRect = NSRect(x:panel.frame.minX-screen.frame.minX,y:screen.frame.maxY-panel.frame.maxY,width:panel.frame.width,height:panel.frame.height)
                    config.minimumFrameInterval = CMTime(value:1,timescale:60)
                    config.showsCursor = false; config.colorSpaceName = CGColorSpace.sRGB; config.captureDynamicRange = .SDR
                    let recordingConfig = SCRecordingOutputConfiguration()
                    let name = glass ? "glass-rebound.mp4" : "normal-rebound.mp4"
                    recordingConfig.outputURL = root.appendingPathComponent(name)
                    recordingConfig.videoCodecType = .h264; recordingConfig.outputFileType = .mp4
                    let recorder = OverpullRecordingDelegate()
                    let stream = SCStream(filter:filter,configuration:config,delegate:nil)
                    try stream.addRecordingOutput(SCRecordingOutput(configuration:recordingConfig,delegate:recorder))
                    try await stream.startCapture()
                    for _ in 0..<30 {
                        if recorder.started > 0 { break }
                        try await Task.sleep(for:.milliseconds(20))
                    }
                    XCTAssertGreaterThan(recorder.started,0)
                    var playback = ShelfGesturePlayback(visibility:0)
                    var trace: [[String:Double]] = []
                    var last = CACurrentMediaTime()
                    var handoffDone = false
                    let pulse = ShelfDisplayPulse(window:panel) { link in
                        let finished = playback.advance(seconds:link.targetTimestamp-last)
                        last = link.targetTimestamp
                        trace.append(["time":CACurrentMediaTime()-recorder.started,"visibility":playback.visibility,"overpull":playback.overpull])
                        if finished {
                            if !handoffDone {
                                host.place(frame,in:restEnvelope,opacity:1)
                                handoffDone = true
                            }
                        } else { host.setGesturePose(progress:playback.progress,alpha:playback.visibility) }
                    }
                    defer { pulse.invalidate() }
                    for (cycle,raw) in [0.85,2.0,0.9].enumerated() {
                        playback = ShelfGesturePlayback(visibility:0)
                        host.place(frame,in:envelope,opacity:0)
                        host.beginGesturePresentation(reduced:false)
                        handoffDone = false
                        let speed = cycle == 0 ? 3.0 : 8
                        playback.trackInward(rawAmount:raw,origin:0,velocity:speed,limit:limit)
                        if cycle == 2 {
                            for _ in 0..<40 {
                                if playback.visibility >= 0.5 { break }
                                try await Task.sleep(for:.milliseconds(5))
                            }
                            XCTAssertLessThan(playback.visibility,1)
                        } else {
                            try await Task.sleep(for:.milliseconds(350))
                            let expected = ShelfGestureOverpull.offset(progress:ShelfGestureOverpull.progress(rawAmount:raw,origin:0,limit:limit),limit:limit)
                            XCTAssertEqual(playback.overpull,expected,accuracy:0.0001)
                            XCTAssertGreaterThan(host.softShadow.affineTransform().a,1.001)
                        }
                        records.append(["movie":name,"cycle":cycle,"raw":raw,"displayedVisibility":playback.visibility,
                                        "displayedOverpull":playback.overpull,"releaseOffset":CACurrentMediaTime()-recorder.started])
                        playback.settle(to:1,velocity:speed,paceVelocity:speed,reduced:false)
                        for _ in 0..<400 {
                            if handoffDone { break }
                            try await Task.sleep(for:.milliseconds(5))
                        }
                        XCTAssertEqual(playback.overpull,0)
                        XCTAssertTrue(handoffDone)
                        XCTAssertEqual(panel.frame,restEnvelope)
                    }
                    pulse.invalidate()
                    try await stream.stopCapture()
                    for _ in 0..<30 {
                        if recorder.finished { break }
                        try await Task.sleep(for:.milliseconds(50))
                    }
                    XCTAssertNil(recorder.failure); XCTAssertTrue(recorder.finished)
                    try JSONSerialization.data(withJSONObject:trace,options:[.prettyPrinted,.sortedKeys])
                        .write(to:root.appendingPathComponent(name+".json"))
                }
            }
        }
        XCTAssertTrue(records.contains { $0["file"] != nil },"At least one owned fixture must fit")
        try JSONSerialization.data(withJSONObject:records,options:[.prettyPrinted,.sortedKeys]).write(to:root.appendingPathComponent("poses.json"))
    }
}

@available(macOS 15, *)
private final class OverpullRecordingDelegate: NSObject, SCRecordingOutputDelegate {
    private let lock = NSLock()
    private var start = 0.0
    private var done = false
    private var error: Error?
    var started: Double { lock.lock(); defer { lock.unlock() }; return start }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return done }
    var failure: Error? { lock.lock(); defer { lock.unlock() }; return error }
    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        lock.lock(); start = CACurrentMediaTime(); lock.unlock()
    }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        lock.lock(); done = true; lock.unlock()
    }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        lock.lock(); self.error = error; lock.unlock()
    }
}
