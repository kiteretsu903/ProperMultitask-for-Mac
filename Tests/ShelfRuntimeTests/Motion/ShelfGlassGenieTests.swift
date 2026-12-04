import AppKit
import SwiftUI
import ScreenCaptureKit
import CGSPrivate
import XCTest
import TaskbarCore
@testable import MacTaskbar
@testable import GenieWarpMesh

@MainActor private final class GenieRefreshCounter: NSObject {
    var value = 0
    @objc func tick(_ link: CADisplayLink) { value += 1 }
}

@MainActor final class ShelfGlassGenieTests: XCTestCase {
    func testOptInCompleteBadgeStaysAboveWhiteArtworkThroughGenieAndReturn() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_PAGE_CA_VISUAL"], CGPreflightScreenCaptureAccess(), #available(macOS 26.0,*) else { throw XCTSkip("Owned Glass badge capture requires opt-in and existing permission") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let directory = URL(fileURLWithPath:output)
        let white = CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:512,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        white.setFillColor(CGColor(gray:1,alpha:1)); white.fill(CGRect(x:0,y:0,width:128,height:128))
        let image = white.makeImage()!
        var observations = [[String:Any]]()
        for appearance in [ShelfAppearance.light,.dark] {
            let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
            canvas.style(.init(renderingMode:.liquidGlass),appearance:appearance)
            canvas.removalKind = { _ in .ordinary }
            canvas.project((0..<80).map { .init(id:"app:\($0)",name:"White",detail:"",folder:false,available:true,artwork:[image]) },scope:nil,title:"",searching:false,selection:nil)
            canvas.setEditingApps(true)
            let tile = canvas.content.tile(at:0)!, ids = canvas.content.hostingViewIdentities
            let badgeHost = canvas.content.subviews.first { ObjectIdentifier($0) == ids[2] }!
            let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
            let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1064,height:784))
            let panel = ShelfPanel(contentRect:CGRect(x:160,y:150,width:surface.frame.width,height:surface.frame.height),styleMask:.borderless,backing:.buffered,defer:false)
            panel.contentView = surface; panel.hasShadow = false; panel.backgroundColor = .black; panel.isOpaque = true; panel.level = .screenSaver
            defer { _ = GWMApplyLayerMesh(surface.motionLayer,nil); surface.detach(); panel.orderOut(nil); panel.contentView = nil }
            surface.prepare(host:host,source:surface.bounds,viewport:surface.bounds,scale:2)
            NSApp.activate(ignoringOtherApps:true); panel.orderFrontRegardless(); panel.displayIfNeeded(); CATransaction.flush()
            try await Task.sleep(for:.milliseconds(150))
            // This oracle isolates layer order. Keep the logical editing state
            // and visible badges, but hold artwork still behind the live rim.
            canvas.content.preparedTiles.forEach { $0.visual.setEditing(false,animated:false) }
            canvas.content.prepareForDisplay(); CATransaction.flush()
            let sourcePoint = tile.removeButton.convert(CGPoint(x:17,y:17),to:surface)
            let trajectory = GenieLayerTrajectory(source:surface.bounds,viewport:surface.bounds,target:CGRect(x:400,y:-40,width:24,height:0.25),direction:.bottom,
                corrected:GenieEffect().computeCorrectedFrame(sourceFrame:surface.bounds,targetFrame:CGRect(x:400,y:-40,width:24,height:0.25),direction:.bottom),pixel:0.5,easing:.easeInOutQuart)
            let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
            let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid() })
            let config = SCStreamConfiguration(); config.width = 2128; config.height = 1568; config.showsCursor = false; config.colorSpaceName = CGColorSpace.sRGB
            var captured: NSBitmapImageRep!
            func luminance(_ bitmap:NSBitmapImageRep,_ point:CGPoint) -> Double {
                let color = bitmap.colorAt(x:Int(point.x*2),y:Int(point.y*2))!.usingColorSpace(.sRGB)!
                return (color.redComponent+color.greenComponent+color.blueComponent)/3
            }
            func mappedPoint(_ source:CGPoint,progress:Double) -> CGPoint {
                let rect = trajectory.nativeMaterialOutline(CGPath(rect:CGRect(x:source.x-0.1,y:source.y-0.1,width:0.2,height:0.2),transform:nil),at:progress).boundingBoxOfPath
                return CGPoint(x:rect.midX,y:rect.midY)
            }
            func rimPoints(_ progress:Double) -> [[CGPoint]] {
                let center = CGPoint(x:sourcePoint.x-5,y:sourcePoint.y-5)
                return (0..<5).map { index in
                    let angle = Double(index)*Double.pi/8
                    return [9.5,10.0,10.5].map { radius in
                        mappedPoint(CGPoint(x:center.x+radius*cos(angle),y:center.y+radius*sin(angle)),progress:progress)
                    }
                }
            }
            func signals(_ image:NSBitmapImageRep,_ baseline:NSBitmapImageRep,_ points:[[CGPoint]]) -> [Double] {
                points.map { band in band.map { abs(luminance(image,$0)-luminance(baseline,$0)) }.max()! }
            }
            func capture(_ name:String,point:CGPoint) async throws -> Double {
                let frame = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
                let bitmap = NSBitmapImageRep(cgImage:frame); captured = bitmap
                try bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent("badge-\(appearance.rawValue)-\(name).png"))
                let value = luminance(bitmap,point)
                observations.append(["appearance":appearance.rawValue,"name":name,"luminance":value,"x":point.x,"y":point.y])
                return value
            }
            var control = 0.0
            var identityControl: NSBitmapImageRep!
            for (index,progress) in [0.0,0.30,0.60,0.30,0.0].enumerated() {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                XCTAssertTrue(GWMApplyLayerMesh(surface.motionLayer,trajectory.mesh(at:progress)))
                surface.presentNativeMaterials({ trajectory.nativeMaterialOutline($0,at:progress) },visible:true)
                badgeHost.alphaValue = 0
                CATransaction.commit(); CATransaction.flush(); try await Task.sleep(for:.milliseconds(100))
                let point = trajectory.nativeMaterialOutline(CGPath(rect:CGRect(x:sourcePoint.x-0.1,y:sourcePoint.y-0.1,width:0.2,height:0.2),transform:nil),at:progress).boundingBoxOfPath
                let sample = CGPoint(x:point.midX,y:point.midY)
                control = try await capture("missing-\(index)-\(progress)",point:sample)
                XCTAssertGreaterThan(control,0.98,"Each warped probe must expose overlapping white artwork when its badge is absent")
                let hidden = captured!, points = rimPoints(progress)
                _ = try await capture("missing-repeat-\(index)-\(progress)",point:sample)
                let noise = signals(captured,hidden,points).max()!
                let threshold = max(0.02,noise*4+0.01)
                XCTAssertTrue(points.flatMap { $0 }.allSatisfy { luminance(hidden,$0) > 0.97 },"The observed rim arc must overlap opaque white artwork")
                if progress == 0 { identityControl = hidden }
                CATransaction.begin(); CATransaction.setDisableActions(true); badgeHost.alphaValue = 1; CATransaction.commit(); CATransaction.flush()
                try await Task.sleep(for:.milliseconds(80))
                let actual = try await capture("pose-\(index)-\(progress)",point:sample)
                let rim = signals(captured,hidden,points)
                XCTAssertGreaterThanOrEqual(rim.filter { $0 > threshold }.count,3,"A coherent circular rim must remain above white artwork")
                observations.append(["appearance":appearance.rawValue,"name":"rim-\(index)-\(progress)","signals":rim,"noise":noise,"threshold":threshold])
                if index == 0 {
                    let foreground = surface.subviews.first { $0.layer === surface.motionLayer }!
                    surface.addSubview(badgeHost,positioned:.below,relativeTo:foreground)
                    CATransaction.flush(); try await Task.sleep(for:.milliseconds(80))
                    _ = try await capture("below-foreground-control",point:sample)
                    let below = signals(captured,hidden,points)
                    XCTAssertLessThan(below.filter { $0 > threshold }.count,3,"The same host below artwork must fail the rim oracle")
                    observations.append(["appearance":appearance.rawValue,"name":"below-rim","signals":below,"threshold":threshold])
                    surface.addSubview(badgeHost,positioned:.above,relativeTo:foreground)
                    CATransaction.flush(); try await Task.sleep(for:.milliseconds(80))
                }
                let center = CGPoint(x:sourcePoint.x-5,y:sourcePoint.y-5)
                let mappedCenter = trajectory.nativeMaterialOutline(CGPath(rect:CGRect(x:center.x-0.1,y:center.y-0.1,width:0.2,height:0.2),transform:nil),at:progress).boundingBoxOfPath
                let glyph = try await capture("glyph-\(index)-\(progress)",point:CGPoint(x:mappedCenter.midX,y:mappedCenter.midY))
                if appearance == .dark { XCTAssertGreaterThan(glyph,actual+0.07,"The vector cross must stay visible above its glass backing") }
                else { XCTAssertLessThan(glyph,actual-0.1,"The vector cross must stay visible above its glass backing") }
                let gap = CGPoint(x:center.x,y:center.y+2.5)
                let mappedGap = trajectory.nativeMaterialOutline(CGPath(rect:CGRect(x:gap.x-0.1,y:gap.y-0.1,width:0.2,height:0.2),transform:nil),at:progress).boundingBoxOfPath
                let gapPixel = try await capture("gap-\(index)-\(progress)",point:CGPoint(x:mappedGap.midX,y:mappedGap.midY))
                XCTAssertEqual(gapPixel,actual,accuracy:0.10,"The open space between cross arms must remain material, not a joined multi-contour blob")
            }
            _ = GWMApplyLayerMesh(surface.motionLayer,nil); surface.settled(); CATransaction.flush()
            try await Task.sleep(for:.milliseconds(100))
            XCTAssertEqual(canvas.content.hostingViewIdentities,ids)
            XCTAssertTrue(badgeHost.superview === canvas.content)
            let restored = try await capture("restored",point:sourcePoint)
            XCTAssertGreaterThanOrEqual(signals(captured,identityControl,rimPoints(0)).filter { $0 > 0.02 }.count,3,"Restored badges retain their complete upper rim")
            let restoredGlyph = try await capture("restored-glyph",point:CGPoint(x:sourcePoint.x-5,y:sourcePoint.y-5))
            if appearance == .dark { XCTAssertGreaterThan(restoredGlyph,restored+0.07) }
            else { XCTAssertLessThan(restoredGlyph,restored-0.1) }
        }
        try JSONSerialization.data(withJSONObject:observations,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("badge-layering.json"))
    }

    func testPageOpticalPoseDoesNotRemapDuringForegroundOrAppearanceRefresh() throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        canvas.project((0..<8).map { .init(id:"folder:\($0)",name:"Folder",detail:"",folder:true,available:true,artwork:[]) },
                       scope:nil,title:"",searching:false,selection:nil)
        let destination = NSView(frame:canvas.bounds); destination.wantsLayer = true
        let playback = try XCTUnwrap(canvas.content.beginOpticalPlayback(in:destination,sourcePlane:canvas,sourceFrame:.zero).first)
        defer { playback.restore() }
        var mappings = 0
        playback.present(ShelfOpticalWarp(map:{ path in
            mappings += 1
            var transform = CGAffineTransform(scaleX:0.8,y:0.9)
            return path.copy(using:&transform)!
        },time:CACurrentMediaTime()),visible:true)
        let count = mappings
        XCTAssertGreaterThan(count,1,"Prepare visible plates and their clip before rendering")
        let tile = try XCTUnwrap(canvas.content.preparedTiles.first)
        var face = try XCTUnwrap(tile.visual.state.face)
        face.pressed.toggle(); tile.visual.state.face = face
        for plane in playback.planes {
            plane.view.appearance = NSAppearance(named:.darkAqua)
            plane.view.needsLayout = true; plane.view.layoutSubtreeIfNeeded()
            if let bitmap = plane.view.bitmapImageRepForCachingDisplay(in:plane.view.bounds) {
                plane.view.cacheDisplay(in:plane.view.bounds,to:bitmap)
            }
        }
        XCTAssertEqual(mappings,count,"A retained optical pose must not recompute geometry on unrelated SwiftUI refreshes")
        let original = try XCTUnwrap(tile.visual.state.opticalOutline)
        XCTAssertTrue(original === tile.visual.state.opticalOutline)
        face = ShelfTileFace(item:face.item,size:CGSize(width:face.size.width+100,height:face.size.height))
        tile.visual.state.face = face
        let resized = try XCTUnwrap(tile.visual.state.opticalOutline)
        XCTAssertFalse(original === resized)
        XCTAssertEqual(resized.boundingBoxOfPath.width,face.geometry.visibleArtworkFrame.width,accuracy:0.001)
    }

    func testControlGlassTracksMultipleSourcesAndRestoresAfterSettlement() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let folders = [CGRect(x:100,y:150,width:140,height:120),CGRect(x:350,y:280,width:180,height:160)].map { frame in
            let folder = MaterialSurface(frame:frame)
            folder.renderingMode = .liquidGlass
            folder.setFolderShape(cornerReferenceSize:72)
            canvas.addSubview(folder)
            return folder
        }
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.contentView = surface
        defer { surface.detach(); panel.orderOut(nil) }
        func prepare() {
            surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        }
        prepare()
        let backing = try XCTUnwrap(surface.nativeBackdrop)
        let controls = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSHostingView<ShelfGlassControls> }.first)
        XCTAssertNil(controls.hitTest(CGPoint(x:200,y:200)),"Optical replacements must not intercept input")
        let original = folders.map { $0.convert($0.bounds,to:surface) }
        let ids: [Int] = {
            surface.presentNativeMaterials({ $0 },visible:true)
            return controls.rootView.state.poses.map(\.id)
        }()
        for scale in [CGFloat(0.5),0.8] {
            let transform = CGAffineTransform(a:scale,b:0,c:0,d:0.75,tx:17,ty:29)
            var mapping = CGAffineTransform(a:scale,b:0,c:0,d:0.75,
                tx:host.frame.minX*scale+17,ty:host.frame.minY*0.75+29)
            surface.presentNativeMaterials({ $0.copy(using:&mapping)! },visible:true)
            let poses = controls.rootView.state.poses
            XCTAssertEqual(poses.map(\.id),ids,"Reversal must update the existing optical identities")
            for expected in original.map({ $0.applying(transform) }) {
                XCTAssertTrue(poses.contains { pose in
                    abs(pose.frame.minX-expected.minX) < 0.01 && abs(pose.frame.minY-expected.minY) < 0.01 &&
                    abs(pose.frame.width-expected.width) < 0.01 && abs(pose.frame.height-expected.height) < 0.01
                },"Each source must retain its own tight bounds in the shared host")
            }
            XCTAssertTrue(poses.allSatisfy { abs($0.outline.boundingRect.minX) < 0.01 && abs($0.outline.boundingRect.minY) < 0.01 })
        }
        surface.presentNativeMaterials({ $0 },visible:false)
        XCTAssertTrue(controls.isHidden)
        surface.settled()
        XCTAssertNil(controls.superview)
        XCTAssertTrue(surface.nativeBackdrop === backing)
        XCTAssertTrue(folders.allSatisfy { $0.subviews.allSatisfy { !$0.isHidden } })
        folders[1].removeFromSuperview()
        prepare()
        let next = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSHostingView<ShelfGlassControls> }.first)
        surface.presentNativeMaterials({ $0 },visible:true)
        XCTAssertEqual(next.rootView.state.poses.count,ids.count-1,"A later presentation must not retain a removed card")
    }

    func testSettlingKeepsTheMainNativeGlassInstance() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let track = canvas.modePicker.trackOptics
        let trackHost = try XCTUnwrap(track.subviews.first)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        surface.appearance = NSAppearance(named:.darkAqua)
        panel.contentView = surface
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        panel.layoutIfNeeded()
        let before = try XCTUnwrap(surface.nativeBackdrop)
        let shadowPlane = try XCTUnwrap(surface.nativeShadowLayer)
        XCTAssertNotNil(host.softShadow.superlayer)
        XCTAssertFalse(host.softShadow.superlayer === host.layer)
        let shadowView = try XCTUnwrap(surface.subviews.first { $0.layer === shadowPlane })
        XCTAssertLessThan(try XCTUnwrap(surface.subviews.firstIndex(of:shadowView)),
                          try XCTUnwrap(surface.subviews.firstIndex(of:before)))
        let selection = canvas.modePicker.selectionOptics
        XCTAssertTrue(track.superview === selection.superview,"The flat track must stay behind the Glass selection outside the foreground mesh")
        if let parent = selection.superview, let trackIndex = parent.subviews.firstIndex(of:track), let selectionIndex = parent.subviews.firstIndex(of:selection) {
            XCTAssertLessThan(trackIndex,selectionIndex)
        }
        let opticalHost = try XCTUnwrap(selection.subviews.first)
        XCTAssertEqual(selection.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua,
                       "An optical carrier must keep the Canvas theme after leaving its hierarchy")
        surface.appearance = NSAppearance(named:.aqua)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark); surface.refreshBackdrop()
        XCTAssertEqual(selection.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.darkAqua)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light); surface.refreshBackdrop()
        XCTAssertEqual(selection.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua)
        XCTAssertTrue(selection.superview === surface,"The persistent optical host leaves the foreground mesh")
        surface.presentNativeMaterials({ path in
            var scale = CGAffineTransform(scaleX:0.5,y:0.5)
            return path.copy(using:&scale)!
        },visible:true)
        surface.presentNativeMaterials({ path in
            var offset = CGAffineTransform(translationX:host.frame.minX,y:host.frame.minY)
            return path.copy(using:&offset)!
        },visible:true)
        let restingSelection = selection.convert(selection.outline.boundingBoxOfPath,to:surface)
        surface.settled()
        XCTAssertTrue(selection.subviews.first === opticalHost,"Retain the actual SwiftUI optical host")
        XCTAssertTrue(canvas.modePicker.trackOptics === track)
        XCTAssertTrue(track.subviews.first === trackHost)
        XCTAssertTrue(track.superview === canvas.modePicker)
        XCTAssertLessThan(try XCTUnwrap(canvas.modePicker.subviews.firstIndex(of:track)),
                          try XCTUnwrap(canvas.modePicker.subviews.firstIndex(of:selection)))
        let settledSelection = selection.convert(selection.outline.boundingBoxOfPath,to:surface)
        XCTAssertEqual(settledSelection.minX,restingSelection.minX,accuracy:0.001)
        XCTAssertEqual(settledSelection.minY,restingSelection.minY,accuracy:0.001)
        XCTAssertEqual(settledSelection.size,restingSelection.size)
        XCTAssertTrue(surface.nativeBackdrop === before)
        XCTAssertTrue(canvas.modePicker.selectionOptics === selection)
        XCTAssertTrue(selection.superview === canvas.modePicker,"Settlement returns the same host")
        XCTAssertNil(selection.appearance,"Return to inherited Canvas appearance")
        XCTAssertEqual(before.frame,surface.bounds)
        let frame = try XCTUnwrap(surface.nativeBackdropMaterialFrame)
        XCTAssertEqual(frame.minX,82,accuracy:0.001); XCTAssertEqual(frame.minY,168,accuracy:0.001)
        XCTAssertEqual(frame.width,800,accuracy:0.001); XCTAssertEqual(frame.height,540,accuracy:0.001)
        XCTAssertFalse(canvas.material.backdropVisible,"Do not switch back to a different native material at the endpoint")
        surface.detach()
        XCTAssertTrue(host.softShadow.superlayer === host.layer)
        XCTAssertTrue(canvas.material.backdropVisible)
    }

    func testHeaderActionsRetainOpticalAndGlyphHostsAcrossGenieAndThemeRefresh() throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project([.init(id:"folder:f",name:"Folder",detail:"",folder:true,available:true)],scope:nil,title:"",searching:false,selection:nil)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        let actions: [NSView] = [canvas.settingsButton,canvas.densityPicker,canvas.categoryManagerButton,canvas.search]
        let optics = [canvas.settingsButton.optics,canvas.densityPicker.optics,canvas.categoryManagerButton.optics,canvas.search.optics]
        let opticalHosts = try optics.map { try XCTUnwrap($0.subviews.first) }
        let glyphHosts = try actions.map { try XCTUnwrap($0.subviews.last) }
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        surface.appearance = NSAppearance(named:.darkAqua)
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = surface
        defer { surface.detach(); panel.orderOut(nil) }
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        for (index,action) in actions.enumerated() {
            let optical = optics[index]
            XCTAssertTrue(optical.superview === surface)
            XCTAssertTrue(action.subviews.last === glyphHosts[index])
            XCTAssertEqual(optical.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua)
        }
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark); surface.refreshBackdrop()
        for optical in optics { XCTAssertEqual(optical.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.darkAqua) }
        let carriers = optics+[canvas.modePicker.trackOptics,canvas.modePicker.selectionOptics]
        let backing = try XCTUnwrap(surface.nativeBackdrop)
        for scale in [CGFloat(0.45),0.8] {
            surface.presentNativeMaterials({ path in
                var pose = CGAffineTransform(translationX:host.frame.minX,y:host.frame.minY)
                    .concatenating(CGAffineTransform(scaleX:scale,y:scale))
                return path.copy(using:&pose)!
            },visible:true)
            XCTAssertEqual(backing.frame,surface.bounds,"The main material must not resize its native carrier for each pose")
            for optical in carriers {
                XCTAssertEqual(optical.frame,surface.bounds,"All borrowed header carriers must stay fixed while their authored outlines move")
                XCTAssertEqual(try XCTUnwrap(optical.subviews.first).frame,optical.bounds)
                XCTAssertNil(optical.hitTest(.zero),"A full-viewport optical carrier must remain passive")
            }
        }
        surface.presentNativeMaterials({ path in
            var offset = CGAffineTransform(translationX:host.frame.minX,y:host.frame.minY)
            return path.copy(using:&offset)!
        },visible:true)
        let before = optics.map { $0.convert($0.outline.boundingBoxOfPath,to:surface) }
        surface.settled()
        for (index,action) in actions.enumerated() {
            let optical = optics[index]
            XCTAssertTrue(optical.subviews.first === opticalHosts[index])
            XCTAssertTrue(action.subviews.last === glyphHosts[index]); XCTAssertTrue(optical.superview === action)
            XCTAssertNil(optical.appearance); XCTAssertEqual(optical.faceFrame,action.bounds)
            let after = optical.convert(optical.outline.boundingBoxOfPath,to:surface)
            XCTAssertEqual(after.minX,before[index].minX,accuracy:0.001)
            XCTAssertEqual(after.minY,before[index].minY,accuracy:0.001)
            XCTAssertEqual(after.size,before[index].size)
        }
    }
    func testGenieResumesInterruptedModeSelectionInPickerCoordinates() async throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.contentView = surface; panel.orderFrontRegardless()
        defer { surface.detach(); panel.orderOut(nil) }
        func prepare() {
            surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        }
        prepare(); surface.settled()
        let picker = canvas.modePicker, optical = picker.selectionOptics
        picker.select(.list)
        CATransaction.flush()
        try await Task.sleep(for:.milliseconds(40))
        XCTAssertNotNil(optical.layer?.animation(forKey:"shelf-position"))
        prepare()
        let anchor = try XCTUnwrap(optical.layer).anchorPoint
        let opticalArea = optical.outline.boundingBoxOfPath.insetBy(dx:-ShelfControlPlate.shadowInset,dy:-ShelfControlPlate.shadowInset)
        let frozenAnchor = picker.convert(CGPoint(x:opticalArea.minX+anchor.x*opticalArea.width,
                                                  y:opticalArea.minY+anchor.y*opticalArea.height),from:optical)
        surface.presentNativeMaterials({ path in
            var transform = CGAffineTransform(a:0.6,b:0,c:0,d:0.7,tx:80,ty:140)
            return path.copy(using:&transform)!
        },visible:true)
        CATransaction.flush()
        try await Task.sleep(for:.milliseconds(30))
        surface.settled()
        let resumed = try XCTUnwrap(optical.layer?.animation(forKey:"shelf-position") as? CABasicAnimation)
        let origin = try XCTUnwrap(resumed.fromValue as? NSValue).pointValue
        XCTAssertEqual(origin.x,frozenAnchor.x,accuracy:0.001,"The resumed clip starts in picker coordinates")
        XCTAssertEqual(origin.y,frozenAnchor.y,accuracy:0.001)
        XCTAssertEqual(optical.faceFrame,picker.frame(for:.list))
    }
    func testGestureAndLaunchKeepTheVisibleGenieBackdropAttached() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.liquidGlass)
        let anchor = CGRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+8,width:58.1,height:22.4)
        portal.configure(.init(),alignment:.center,animation:.genie,style:style); portal.start()
        for gesture in [true,false] {
            portal.toggle(at:anchor,on:screen,style:style)
            try await Task.sleep(for:.milliseconds(650))
            let panel = try XCTUnwrap(portal.panel)
            let surface = try XCTUnwrap(panel.contentView as? ShelfGenieSurface)
            let backing = try XCTUnwrap(surface.nativeBackdrop)
            if gesture {
                XCTAssertTrue(portal.trackGesture(.init(token:123,direction:.outward,ownsGesture:true,amount:0.3,phase:.tracking),at:anchor,on:screen,style:style))
                try await Task.sleep(for:.milliseconds(80))
                XCTAssertTrue(panel.contentView === surface)
                XCTAssertTrue(surface.nativeBackdrop === backing)
                XCTAssertTrue(backing.window === panel)
                let material = try XCTUnwrap(surface.nativeBackdropMaterialFrame)
                let actual = panel.convertToScreen(surface.convert(material,to:nil))
                let destination = ShelfPortal.frame(anchor:anchor,visible:screen.visibleFrame)
                let expected = ShelfGestureOverpull.presentationFrame(destination,progress:portal.revealProgress)
                XCTAssertEqual(actual.minX,expected.minX,accuracy:0.5); XCTAssertEqual(actual.minY,expected.minY,accuracy:0.5)
                XCTAssertEqual(actual.width,expected.width,accuracy:0.5); XCTAssertEqual(actual.height,expected.height,accuracy:0.5)
                XCTAssertTrue(portal.trackGesture(.init(token:123,direction:.outward,ownsGesture:true,amount:1,phase:.ended),at:anchor,on:screen,style:style))
            } else {
                portal.dismiss(.appLaunch)
                XCTAssertTrue(panel.contentView === surface)
                XCTAssertTrue(surface.nativeBackdrop === backing)
                XCTAssertTrue(backing.window === panel)
                XCTAssertNotNil(backing.layer?.animation(forKey:ShelfLaunchDeparture.animationKey))
                let material = try XCTUnwrap(surface.nativeBackdropMaterialFrame)
                XCTAssertEqual(backing.frame.midX,material.midX,accuracy:0.001,"Launch shrink must share the material's optical center")
                XCTAssertEqual(backing.frame.midY,material.midY,accuracy:0.001)
            }
            try await Task.sleep(for:.milliseconds(800))
            XCTAssertFalse(portal.occupied)
        }
        try await portal.stop()
    }

    func testGlassRemembersEveryAnimationIndependently() {
        let suite = "app.mactaskbar.glass-genie."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        settings.shelfAnimation = .scale
        settings.renderingMode = .liquidGlass
        for animation in ShelfAnimation.allCases {
            settings.shelfAnimation = animation
            XCTAssertEqual(Settings(suite:suite).shelfAnimation,animation)
            settings.renderingMode = .normal
            XCTAssertEqual(settings.shelfAnimation,.scale)
            settings.renderingMode = .liquidGlass
            XCTAssertEqual(settings.shelfAnimation,animation)
        }
        settings.defaults.set("unknown",forKey:"glassShelfAnimation")
        XCTAssertEqual(settings.shelfAnimation,.softFocusFast)
    }

    func testAffineMaterialOutlineKeepsLongStraightEdgesAsLines() {
        let source = CGRect(x:0,y:0,width:800,height:600)
        let trajectory = GenieLayerTrajectory(source:source,viewport:source,target:CGRect(x:300,y:0,width:40,height:1),
            direction:.bottom,corrected:nil,pixel:0.5,easing:.easeInOutQuart)
        let outline = CGPath(roundedRect:source.insetBy(dx:32,dy:32),cornerWidth:18,cornerHeight:18,transform:nil)
        let result = trajectory.nativeMaterialOutline(outline,at:0.5,mesh:trajectory.from)
        var lines = 0
        result.applyWithBlock { if $0.pointee.type == .addLineToPoint { lines += 1 } }
        XCTAssertGreaterThanOrEqual(lines,2,"Affine straight edges must not become runs of native cubic segments")
        XCTAssertEqual(result.boundingBoxOfPath.minX,32,accuracy:0.5)
        XCTAssertEqual(result.boundingBoxOfPath.maxX,768,accuracy:0.5)
    }

    func testNativeOutlinePreservesIdentityAndCannotReturnFullSizeWhenCollapsed() {
        let source = CGRect(x:100,y:130,width:864,height:604)
        let viewport = CGRect(x:0,y:0,width:1200,height:900)
        let outline = CGPath(roundedRect:CGRect(x:32,y:32,width:800,height:540),cornerWidth:18,cornerHeight:18,transform:nil)
        for direction in [GenieDirection.bottom,.top,.left,.right] {
            let trajectory = GenieLayerTrajectory(source:source,viewport:viewport,target:CGRect(x:450,y:40,width:46,height:0.25),direction:direction,corrected:nil,pixel:0.5,easing:.easeInOutQuart)
            let identity = trajectory.nativeMaterialOutline(outline,at:0).boundingBoxOfPath
            XCTAssertEqual(identity.minX,source.minX+32,accuracy:0.001)
            XCTAssertEqual(identity.minY,viewport.maxY-source.maxY+32,accuracy:0.001)
            XCTAssertEqual(identity.width,800,accuracy:0.001)
            XCTAssertEqual(identity.height,540,accuracy:0.001)
            for step in 0...100 {
                let path = trajectory.nativeMaterialOutline(outline,at:Double(step)/100)
                let box = path.boundingBoxOfPath
                XCTAssertTrue([box.minX,box.minY,box.width,box.height].allSatisfy(\.isFinite))
            }
            let collapsed = trajectory.nativeMaterialOutline(outline,at:1).boundingBoxOfPath
            XCTAssertLessThan(min(collapsed.width,collapsed.height),0.5)
        }
    }

    func testTemplateGlassOutlineStaysWithinOneDisplayPixelOfTheForegroundMesh() {
        _ = NSApplication.shared
        func lines(_ path:CGPath, flatness:CGFloat) -> [(CGPoint,CGPoint)] {
            var result: [(CGPoint,CGPoint)] = [], previous = CGPoint.zero, first = CGPoint.zero
            func midpoint(_ a:CGPoint,_ b:CGPoint) -> CGPoint { CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2) }
            func flatten(_ a:CGPoint,_ b:CGPoint,_ c:CGPoint,_ d:CGPoint) {
                if max(distance(b,(a,d)),distance(c,(a,d))) <= flatness {
                    result.append((a,d)); return
                }
                let ab = midpoint(a,b), bc = midpoint(b,c), cd = midpoint(c,d)
                let abc = midpoint(ab,bc), bcd = midpoint(bc,cd), middle = midpoint(abc,bcd)
                flatten(a,ab,abc,middle); flatten(middle,bcd,cd,d)
            }
            path.applyWithBlock { pointer in
                let e = pointer.pointee
                switch e.type {
                case .moveToPoint: previous = e.points[0]; first = previous
                case .addLineToPoint: result.append((previous,e.points[0])); previous = e.points[0]
                case .addCurveToPoint:
                    flatten(previous,e.points[0],e.points[1],e.points[2]); previous = e.points[2]
                case .closeSubpath: result.append((previous,first)); previous = first
                default: XCTFail("Unexpected contour element")
                }
            }
            return result
        }
        func distance(_ p:CGPoint, _ line:(CGPoint,CGPoint)) -> CGFloat {
            let a = line.0, b = line.1, dx = b.x-a.x, dy = b.y-a.y
            let length = dx*dx+dy*dy
            let t = length == 0 ? 0 : min(1,max(0,((p.x-a.x)*dx+(p.y-a.y)*dy)/length))
            return hypot(p.x-a.x-t*dx,p.y-a.y-t*dy)
        }
        let source = CGRect(x:100,y:130,width:1064,height:784), viewport = CGRect(x:0,y:0,width:1300,height:1000)
        for direction in [GenieDirection.bottom,.top,.left,.right] {
            let target: CGRect
            switch direction {
            case .left: target = CGRect(x:30,y:400,width:0.25,height:46)
            case .right: target = CGRect(x:1220,y:400,width:0.25,height:46)
            case .top: target = CGRect(x:500,y:950,width:46,height:0.25)
            default: target = CGRect(x:500,y:40,width:46,height:0.25)
            }
            for pixel in [CGFloat(1),0.5] {
                let trajectory = GenieLayerTrajectory(source:source,viewport:viewport,target:target,direction:direction,corrected:nil,pixel:pixel,easing:.easeInOutQuart)
                for progress in [0.0001,0.15,0.35,0.55,0.7,0.9,0.98,1] {
                    let mesh = trajectory.points(at:progress), columns = trajectory.columns, rows = trajectory.rows
                    func map(_ p:CGPoint) -> CGPoint {
                        let x = min(1,max(0,p.x/source.width))*CGFloat(columns-1), y = min(1,max(0,p.y/source.height))*CGFloat(rows-1)
                        let col = min(columns-2,Int(x)), row = min(rows-2,Int(y)), tx = x-CGFloat(col), ty = y-CGFloat(row)
                        let a = mesh[row*columns+col], b = mesh[row*columns+col+1], c = mesh[(row+1)*columns+col], d = mesh[(row+1)*columns+col+1]
                        return CGPoint(x:((a.x+(b.x-a.x)*tx)*(1-ty)+(c.x+(d.x-c.x)*tx)*ty)*viewport.width,
                                       y:((a.y+(b.y-a.y)*tx)*(1-ty)+(c.y+(d.y-c.y)*tx)*ty)*viewport.height)
                    }
                    for rect in [CGRect(x:32,y:32,width:1000,height:720),CGRect(x:80,y:110,width:150,height:150),CGRect(x:720,y:470,width:280,height:210)] {
                        let outline = TemplateCapsule.path(in:rect,cornerReferenceSize:72)
                        let actual = lines(trajectory.nativeMaterialOutline(outline,at:progress,mesh:mesh),flatness:pixel/32)
                        XCTAssertFalse(actual.isEmpty)
                        var error: CGFloat = 0, reference: [CGPoint] = []
                        for (a,b) in lines(outline,flatness:pixel/32) {
                            let count = max(1,Int(ceil(hypot(b.x-a.x,b.y-a.y))))
                            for i in 0...count {
                                let t = CGFloat(i)/CGFloat(count), p = map(CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t))
                                reference.append(p)
                                error = max(error,actual.map { distance(p,$0) }.min() ?? .infinity)
                            }
                        }
                        let referenceEdges = Array(zip(reference,reference.dropFirst()))
                        for (a,b) in actual {
                            for p in [a,CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2),b] {
                                error = max(error,referenceEdges.map { distance(p,$0) }.min() ?? .infinity)
                            }
                        }
                        XCTAssertLessThanOrEqual(error,pixel,"\(direction) p=\(progress) rect=\(rect) pixel=\(pixel)")
                    }
                }
            }
        }
    }

    func testLiveReversalUsesSubmittedPoseAndCancelsOldCompletion() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let engine = GenieLayerEffect(), layer = CALayer()
        var completed = 0, callbacks = 0
        let outline = CGPath(roundedRect:CGRect(x:32,y:32,width:600,height:400),cornerWidth:18,cornerHeight:18,transform:nil)
        XCTAssertTrue(engine.play(layer:layer,source:CGRect(x:100,y:100,width:664,height:464),viewport:CGRect(x:0,y:0,width:1000,height:800),target:CGRect(x:400,y:40,width:46,height:0.25),direction:.bottom,opening:true,screen:screen,liveMaterial:{ map, _ in
            callbacks += 1
            XCTAssertTrue(map(outline).boundingBoxOfPath.width.isFinite)
        }) { completed += 100 })
        try await Task.sleep(for:.milliseconds(160))
        let pose = engine.progress
        XCTAssertTrue(engine.reverse(opening:false) { completed += 1 })
        XCTAssertEqual(engine.progress,pose,accuracy:0.000001)
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertFalse(engine.isAnimating); XCTAssertEqual(completed,1)
        XCTAssertGreaterThan(callbacks,2)
        engine.cancel()
    }

    func testSlowLiveMaterialYieldsBeforePublishingItsTerminalPose() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), counter = GenieRefreshCounter()
        let clock = screen.displayLink(target:counter,selector:#selector(GenieRefreshCounter.tick(_:)))
        clock.add(to:.main,forMode:.common)
        defer { clock.invalidate() }
        for opening in [true,false] {
            let engine = GenieLayerEffect(), layer = CALayer()
            defer { engine.cancel() }
            var sampling = false, completed = 0, frames: [Int] = []
            let outline = CGPath(roundedRect:CGRect(x:32,y:32,width:600,height:400),cornerWidth:18,cornerHeight:18,transform:nil)
            let source = CGRect(x:100,y:100,width:664,height:464), viewport = CGRect(x:0,y:0,width:1000,height:800)
            var lastOutline = CGRect.zero
            XCTAssertTrue(engine.play(layer:layer,source:source,viewport:viewport,target:CGRect(x:400,y:40,width:46,height:0.25),direction:.bottom,opening:opening,duration:0.03,screen:screen,liveMaterial:{ map, _ in
                lastOutline = map(outline).boundingBoxOfPath
                guard sampling else { return }
                frames.append(counter.value)
                // Cross the deadline inside actual material work, as a slow
                // SwiftUI/CA submission does, without stalling the first prime.
                if frames.count == 1 { Thread.sleep(forTimeInterval:0.08) }
            }) { completed += 1 })
            sampling = true
            let deadline = CACurrentMediaTime()+1
            while engine.isAnimating && CACurrentMediaTime() < deadline { try await Task.sleep(for:.milliseconds(5)) }
            XCTAssertFalse(engine.isAnimating)
            XCTAssertEqual(completed,1)
            XCTAssertEqual(engine.progress,opening ? 0 : 1)
            XCTAssertEqual(frames.count,2,"The slow moving pose must be followed by the exact endpoint")
            XCTAssertEqual(Set(frames).count,frames.count,"Two optical poses must not consume one display refresh")
            if opening { XCTAssertEqual(lastOutline,outline.boundingBoxOfPath.offsetBy(dx:source.minX,dy:viewport.maxY-source.maxY)) }
            else { XCTAssertLessThan(lastOutline.height,1) }
        }
    }

    func testLiveTerminalCallbackCanReverseWithoutCompletingTheReplacement() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), engine = GenieLayerEffect(), layer = CALayer()
        defer { engine.cancel() }
        var armed = false, reversed = false, obsolete = 0, completed = 0
        var replacementPrimedPose: Double?
        XCTAssertTrue(engine.play(layer:layer,source:CGRect(x:100,y:100,width:664,height:464),viewport:CGRect(x:0,y:0,width:1000,height:800),target:CGRect(x:400,y:40,width:46,height:0.25),direction:.bottom,opening:false,duration:0.03,screen:screen,liveMaterial:{ _, visible in
            guard armed, !visible, !reversed else { return }
            reversed = true
            XCTAssertTrue(engine.reverse(opening:true,duration:0.08) { completed += 1 })
            replacementPrimedPose = engine.progress
            DispatchQueue.main.async {
                XCTAssertEqual(engine.progress,replacementPrimedPose,"The old callback must not overwrite the replacement's submitted pose")
                XCTAssertEqual(completed,0,"The replacement must keep its own display-link completion")
            }
        }) { obsolete += 1 })
        armed = true
        let deadline = CACurrentMediaTime()+1
        while engine.isAnimating && CACurrentMediaTime() < deadline { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertTrue(reversed); XCTAssertFalse(engine.isAnimating)
        XCTAssertEqual(obsolete,0); XCTAssertEqual(completed,1); XCTAssertEqual(engine.progress,0)
    }

    func testGlassPortalKeepsHeaderOpticsAtRestAndAfterInterruption() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        let screen = try XCTUnwrap(NSScreen.main)
        let style = TaskbarStyle(renderingMode:.liquidGlass)
        let anchor = CGRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+8,width:58.1,height:22.4)
        portal.start()
        for animation in [ShelfAnimation.genie,.genieFast] {
            portal.configure(.init(),alignment:.center,animation:animation,style:style)
            portal.toggle(at:anchor,on:screen,style:style)
            try await Task.sleep(for:.milliseconds(650))
            let canvas = try XCTUnwrap(portal.canvas)
            XCTAssertEqual(portal.revealProgress,1)
            XCTAssertFalse(canvas.material.backdropVisible)
            XCTAssertTrue(canvas.settingsButton.usesLiquidGlass)
            XCTAssertTrue(try XCTUnwrap(portal.panel?.contentView as? ShelfGenieSurface).usesNativeMaterial)
            portal.dismiss(.escape)
            try await Task.sleep(for:.milliseconds(80))
            let reversingPose = portal.revealProgress
            portal.toggle(at:anchor,on:screen,style:style)
            XCTAssertEqual(portal.revealProgress,reversingPose,accuracy:0.000001)
            try await Task.sleep(for:.milliseconds(650))
            XCTAssertEqual(portal.revealProgress,1)
            XCTAssertFalse(canvas.material.backdropVisible)
            portal.dismiss(.escape)
            try await Task.sleep(for:.milliseconds(650))
            XCTAssertFalse(portal.occupied)
            XCTAssertTrue(portal.panel?.contentView is ShelfRevealHost)
            portal.toggle(at:anchor,on:screen,style:style)
            let reopening = try XCTUnwrap(portal.canvas).settingsButton
            XCTAssertTrue(reopening.usesLiquidGlass)
            XCTAssertTrue(reopening.optics.superview === portal.panel?.contentView)
            try await Task.sleep(for:.milliseconds(650))
            XCTAssertTrue(try XCTUnwrap(portal.canvas).settingsButton.usesLiquidGlass)
            portal.dismiss(.settings)
        }
        portal.configure(.init(),alignment:.center,animation:.genie,style:style)
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(for:.milliseconds(80))
        let canvas = try XCTUnwrap(portal.canvas)
        canvas.focusSearch()
        let editor = try XCTUnwrap(canvas.search.activeEditor)
        editor.insertText("Maps")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertFalse(portal.genieAnimating)
        XCTAssertTrue(canvas.searching); XCTAssertEqual(canvas.search.text,"Maps")
        XCTAssertTrue(canvas.search.activeEditor === editor)
        editor.insertText(" Test")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(canvas.search.text,"Maps Test")
        XCTAssertTrue(canvas.search.activeEditor === editor)
        XCTAssertTrue(canvas.settingsButton.usesLiquidGlass)
        XCTAssertFalse(canvas.material.backdropVisible)
        portal.dismiss(.escape)
        try await Task.sleep(for:.milliseconds(80))
        let searchedPose = portal.revealProgress
        portal.toggle(at:anchor,on:screen,style:style)
        XCTAssertEqual(portal.revealProgress,searchedPose,accuracy:0.000001)
        XCTAssertEqual(portal.intent.query,"Maps Test")
        XCTAssertEqual(canvas.search.text,portal.intent.query)
        try await Task.sleep(for:.milliseconds(650))
        portal.dismiss(.settings)
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(for:.milliseconds(80))
        portal.configure(.init(),alignment:.center,animation:.softFocusFast,style:.init())
        XCTAssertFalse(try XCTUnwrap(portal.canvas).settingsButton.usesLiquidGlass)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(650))
        XCTAssertFalse(try XCTUnwrap(portal.canvas).settingsButton.usesLiquidGlass)
        XCTAssertTrue(portal.panel?.contentView is ShelfRevealHost)
        try await portal.stop()
    }
}
