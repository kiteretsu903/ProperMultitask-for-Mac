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
        canvas.project((0..<8).map { .init(id:"folder:\($0)",name:"Folder",detail:"",folder:$0 == 0,available:true,artwork:[]) },
                       scope:nil,title:"",searching:false,selection:nil)
        canvas.removalKind = { _ in .ordinary }
        canvas.setEditingApps(true)
        let destination = NSView(frame:canvas.bounds); destination.wantsLayer = true
        let playback = try XCTUnwrap(canvas.content.beginBadgeOpticalPlayback(in:destination,sourcePlane:canvas,sourceFrame:.zero).first)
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
        XCTAssertNil(surface.subviews.first { String(describing:type(of:$0)).contains("ShelfGlassControls") },
                     "A2-ii retires detached secondary Glass hosts")
        surface.presentNativeMaterials({ $0 },visible:true)
        XCTAssertFalse(backing.isHidden)
        let transformed = CGAffineTransform(a:0.5,b:0,c:0,d:0.75,tx:17,ty:29)
        var mapping = CGAffineTransform(a:0.5,b:0,c:0,d:0.75,tx:host.frame.minX*0.5+17,ty:host.frame.minY*0.75+29)
        surface.presentNativeMaterials({ $0.copy(using:&mapping)! },visible:true)
        let hostMaterial = try XCTUnwrap(surface.nativeBackdropMaterialFrame)
        let expectedHost = canvas.convert(canvas.bounds,to:surface).applying(transformed)
        XCTAssertEqual(hostMaterial.minX,expectedHost.minX,accuracy:0.5)
        XCTAssertEqual(hostMaterial.minY,expectedHost.minY,accuracy:0.5)
        XCTAssertEqual(hostMaterial.width,expectedHost.width,accuracy:0.5)
        XCTAssertEqual(hostMaterial.height,expectedHost.height,accuracy:0.5)
        surface.presentNativeMaterials({ $0 },visible:false)
        XCTAssertTrue(backing.isHidden)
        surface.settled()
        XCTAssertTrue(surface.nativeBackdrop === backing)
        XCTAssertTrue(folders.allSatisfy { $0.subviews.allSatisfy { !$0.isHidden } })
        folders[1].removeFromSuperview()
        prepare()
        XCTAssertEqual(canvas.content.borrowedOpticalPageCount,0)
    }

    func testSettlingKeepsTheMainNativeGlassInstance() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let picker = canvas.modePicker
        let track = picker.trackOptics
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
        let selection = picker.selectionOptics
        let nativeTabs = picker.retainedNativeTabsView
        let opticalHost = try XCTUnwrap(selection.subviews.first)
        XCTAssertTrue(picker.motionPlate,"Secondary plates render as SDR fills inside motionLayer during Genie")
        XCTAssertTrue(surface.motionLayer.shouldRasterize)
        surface.appearance = NSAppearance(named:.aqua)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark); surface.refreshBackdrop()
        XCTAssertEqual((nativeTabs ?? selection).effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.darkAqua)
        XCTAssertTrue(surface.motionLayer.shouldRasterize)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light); surface.refreshBackdrop()
        XCTAssertEqual((nativeTabs ?? selection).effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua)
        XCTAssertTrue(selection.superview === picker,"Secondary controls stay in canvas inside motionLayer")
        if picker.usesNativeGlassTabs {
            XCTAssertNotNil(nativeTabs)
            XCTAssertTrue(nativeTabs?.superview === picker)
            XCTAssertTrue(nativeTabs?.isHidden == true)
        } else {
            XCTAssertTrue(track.superview === selection.superview,"The flat track must stay behind the Glass selection inside the mode picker")
            if let parent = selection.superview, let trackIndex = parent.subviews.firstIndex(of:track), let selectionIndex = parent.subviews.firstIndex(of:selection) {
                XCTAssertLessThan(trackIndex,selectionIndex)
            }
            XCTAssertTrue(selection.motionPlate)
        }
        surface.presentNativeMaterials({ path in
            var scale = CGAffineTransform(scaleX:0.5,y:0.5)
            return path.copy(using:&scale)!
        },visible:true)
        surface.presentNativeMaterials({ path in
            var offset = CGAffineTransform(translationX:host.frame.minX,y:host.frame.minY)
            return path.copy(using:&offset)!
        },visible:true)
        let restingSelection = picker.convert(picker.selectedPillOutline.boundingBoxOfPath,to:surface)
        surface.settled()
        XCTAssertFalse(picker.motionPlate,"Settlement restores live Glass on secondary plates")
        XCTAssertFalse(surface.motionLayer.shouldRasterize,"Settlement disables motionLayer rasterization")
        surface.refreshBackdrop()
        XCTAssertFalse(surface.motionLayer.shouldRasterize,"Appearance refresh while settled must not re-enable rasterization")
        XCTAssertTrue(selection.subviews.first === opticalHost,"Retain the actual SwiftUI optical host")
        XCTAssertTrue(picker.trackOptics === track)
        XCTAssertTrue(track.subviews.first === trackHost)
        XCTAssertTrue(track.superview === picker)
        XCTAssertLessThan(try XCTUnwrap(picker.subviews.firstIndex(of:track)),
                          try XCTUnwrap(picker.subviews.firstIndex(of:selection)))
        if picker.usesNativeGlassTabs {
            XCTAssertTrue(picker.retainedNativeTabsView === nativeTabs)
            XCTAssertTrue(nativeTabs?.isHidden == false)
            XCTAssertNil(nativeTabs?.appearance,"Return to inherited Canvas appearance")
        }
        let settledSelection = picker.convert(picker.selectedPillOutline.boundingBoxOfPath,to:surface)
        XCTAssertEqual(settledSelection.minX,restingSelection.minX,accuracy:0.001)
        XCTAssertEqual(settledSelection.minY,restingSelection.minY,accuracy:0.001)
        XCTAssertEqual(settledSelection.size,restingSelection.size)
        XCTAssertTrue(surface.nativeBackdrop === before)
        XCTAssertTrue(picker.selectionOptics === selection)
        XCTAssertTrue(selection.superview === picker,"Settlement keeps the same host")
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
        let buttons = [canvas.settingsButton,canvas.densityPicker,canvas.categoryManagerButton]
        let buttonShadows = try buttons.map {
            XCTAssertGreaterThanOrEqual($0.subviews.count,2)
            return try XCTUnwrap($0.subviews.first)
        }
        let buttonForegrounds = try buttons.map { try XCTUnwrap($0.subviews.dropFirst().first) }
        let searchOptics = canvas.search.optics
        XCTAssertGreaterThanOrEqual(searchOptics.subviews.count,2)
        let searchShadow = try XCTUnwrap(searchOptics.subviews.first)
        let searchOpticalHost = try XCTUnwrap(searchOptics.subviews.dropFirst().first)
        let searchGlyphHost = try XCTUnwrap(canvas.search.subviews.last)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        surface.appearance = NSAppearance(named:.darkAqua)
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = surface
        defer { surface.detach(); panel.orderOut(nil) }
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        for (index,button) in buttons.enumerated() {
            XCTAssertTrue(button.motionPlate)
            XCTAssertTrue(button.subviews.first === buttonShadows[index])
            XCTAssertTrue(button.subviews.dropFirst().first === buttonForegrounds[index])
            XCTAssertTrue(buttonForegrounds[index].isHidden)
            XCTAssertEqual(button.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua)
        }
        XCTAssertTrue(searchOptics.superview === canvas.search,"Header plates stay attached to their owning control during Genie")
        XCTAssertTrue(searchOptics.motionPlate)
        XCTAssertTrue(canvas.search.subviews.last === searchGlyphHost)
        XCTAssertEqual(searchOptics.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark); surface.refreshBackdrop()
        for button in buttons { XCTAssertEqual(button.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.darkAqua) }
        XCTAssertEqual(searchOptics.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.darkAqua)
        let backing = try XCTUnwrap(surface.nativeBackdrop)
        for scale in [CGFloat(0.45),0.8] {
            surface.presentNativeMaterials({ path in
                var pose = CGAffineTransform(translationX:host.frame.minX,y:host.frame.minY)
                    .concatenating(CGAffineTransform(scaleX:scale,y:scale))
                return path.copy(using:&pose)!
            },visible:true)
            XCTAssertEqual(backing.frame,surface.bounds,"The main material must not resize its native carrier for each pose")
            for button in buttons {
                XCTAssertEqual(button.faceFrame,button.bounds)
                XCTAssertTrue(button.motionPlate)
            }
            XCTAssertEqual(searchOptics.faceFrame,canvas.search.bounds)
            XCTAssertTrue(searchOptics.motionPlate)
        }
        surface.presentNativeMaterials({ path in
            var offset = CGAffineTransform(translationX:host.frame.minX,y:host.frame.minY)
            return path.copy(using:&offset)!
        },visible:true)
        let beforeButtons = buttons.map { $0.convert($0.outline.boundingBoxOfPath,to:surface) }
        let beforeSearch = searchOptics.convert(searchOptics.outline.boundingBoxOfPath,to:surface)
        surface.settled()
        for (index,button) in buttons.enumerated() {
            XCTAssertFalse(button.motionPlate)
            XCTAssertTrue(button.subviews.first === buttonShadows[index])
            XCTAssertTrue(button.subviews.dropFirst().first === buttonForegrounds[index])
            XCTAssertFalse(buttonForegrounds[index].isHidden)
            XCTAssertNil(button.appearance); XCTAssertEqual(button.faceFrame,button.bounds)
            let after = button.convert(button.outline.boundingBoxOfPath,to:surface)
            XCTAssertEqual(after.minX,beforeButtons[index].minX,accuracy:0.001)
            XCTAssertEqual(after.minY,beforeButtons[index].minY,accuracy:0.001)
            XCTAssertEqual(after.size,beforeButtons[index].size)
        }
        XCTAssertFalse(searchOptics.motionPlate)
        XCTAssertTrue(searchOptics.subviews.first === searchShadow)
        XCTAssertTrue(searchOptics.subviews.dropFirst().first === searchOpticalHost)
        XCTAssertFalse(searchOpticalHost.isHidden)
        XCTAssertTrue(canvas.search.subviews.last === searchGlyphHost); XCTAssertTrue(searchOptics.superview === canvas.search)
        XCTAssertNil(searchOptics.appearance); XCTAssertEqual(searchOptics.faceFrame,canvas.search.bounds)
        let afterSearch = searchOptics.convert(searchOptics.outline.boundingBoxOfPath,to:surface)
        XCTAssertEqual(afterSearch.minX,beforeSearch.minX,accuracy:0.001)
        XCTAssertEqual(afterSearch.minY,beforeSearch.minY,accuracy:0.001)
        XCTAssertEqual(afterSearch.size,beforeSearch.size)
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
        let active: CABasicAnimation? = picker.usesNativeGlassTabs ? nil : try XCTUnwrap(optical.layer?.animation(forKey:"shelf-position") as? CABasicAnimation)
        prepare()
        XCTAssertTrue(picker.motionPlate)
        XCTAssertTrue((picker.usesNativeGlassTabs ? picker.retainedNativeTabsView : optical)?.superview === picker)
        if !picker.usesNativeGlassTabs {
            XCTAssertNotNil(optical.layer?.animation(forKey:"shelf-position"),"Selection keeps running in picker coordinates inside motionLayer")
        }
        surface.presentNativeMaterials({ path in
            var transform = CGAffineTransform(a:0.6,b:0,c:0,d:0.7,tx:80,ty:140)
            return path.copy(using:&transform)!
        },visible:true)
        CATransaction.flush()
        try await Task.sleep(for:.milliseconds(30))
        surface.settled()
        XCTAssertFalse(picker.motionPlate)
        XCTAssertEqual(picker.mode,.list)
        if let active {
            XCTAssertEqual(active.duration,ShelfInteractionMotion.reduced ? 0.10 : 0.24,accuracy:0.001)
            XCTAssertEqual(optical.faceFrame,picker.frame(for:.list))
        }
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
            XCTAssertTrue(reopening.motionPlate)
            try await Task.sleep(for:.milliseconds(650))
            XCTAssertTrue(try XCTUnwrap(portal.canvas).settingsButton.usesLiquidGlass)
            XCTAssertFalse(reopening.motionPlate)
            XCTAssertNotNil(try XCTUnwrap(portal.canvas).search.activeEditor,"Deferred search focus activates once Genie settles")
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
    func testNonEditingGenieUsesSingleMainGlassPlateAndSecondarySdrPlates() throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:true)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let folders = (0..<6).map { ShelfTileContent(id:"folder:\($0)",name:"Folder \($0)",detail:"",folder:true,available:true) }
        canvas.project(folders,scope:nil,title:"",searching:false,selection:"folder:0")
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1200,height:900))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.contentView = surface
        defer { surface.detach(); panel.orderOut(nil) }
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:1064,height:784),viewport:surface.bounds,scale:2)
        XCTAssertFalse(canvas.content.hasActiveMotion)
        XCTAssertEqual(canvas.content.borrowedOpticalPageCount,0)
        XCTAssertTrue(canvas.genieSecondaryPlates)
        let actions = [canvas.settingsButton,canvas.densityPicker,canvas.categoryManagerButton,canvas.letterButton]
        XCTAssertTrue(actions.allSatisfy { $0.motionPlate && $0.superview !== surface })
        XCTAssertTrue(canvas.search.optics.motionPlate && canvas.search.optics.superview !== surface)
        XCTAssertTrue(canvas.modePicker.motionPlate)
        XCTAssertTrue(canvas.listSelection.surface.motionPlate)
        XCTAssertTrue(canvas.folderSurface.motionPlate)
        XCTAssertNotNil(surface.nativeBackdrop)
        XCTAssertTrue(surface.motionLayer.shouldRasterize)
        surface.settled()
        XCTAssertFalse(canvas.genieSecondaryPlates)
        XCTAssertTrue(actions.allSatisfy { !$0.motionPlate })
        XCTAssertFalse(canvas.search.optics.motionPlate)
        XCTAssertFalse(canvas.modePicker.motionPlate)
        XCTAssertFalse(canvas.listSelection.surface.motionPlate)
        XCTAssertFalse(canvas.folderSurface.motionPlate)
        XCTAssertFalse(surface.motionLayer.shouldRasterize)
    }
    func testBackdropLayerTransformPreservesCarrierFrameAcrossGesturePoses() throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.contentView = surface
        defer { surface.detach(); panel.orderOut(nil) }
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        let backdrop = try XCTUnwrap(surface.nativeBackdrop)
        let carrier = try XCTUnwrap(backdrop.subviews.first)
        let baseBody = canvas.convert(canvas.bounds,to:surface)
        let setPose = try XCTUnwrap(host.gestureBackdropPose)
        for factor in [CGFloat(0.25),0.65] {
            let pose = CGAffineTransform(translationX:24*(1-factor),y:36*(1-factor)).scaledBy(x:factor,y:factor)
            setPose(pose)
            XCTAssertEqual(backdrop.frame,surface.bounds)
            XCTAssertEqual(carrier.frame,backdrop.bounds)
            XCTAssertFalse(try XCTUnwrap(backdrop.layer).affineTransform().isIdentity)
            let frame = try XCTUnwrap(surface.nativeBackdropMaterialFrame)
            let aroundOrigin = CGAffineTransform(translationX:-baseBody.minX,y:-baseBody.minY)
                .concatenating(pose)
                .concatenating(CGAffineTransform(translationX:baseBody.minX,y:baseBody.minY))
            let expected = baseBody.applying(aroundOrigin)
            XCTAssertEqual(frame.minX,expected.minX,accuracy:0.5)
            XCTAssertEqual(frame.minY,expected.minY,accuracy:0.5)
            XCTAssertEqual(frame.width,expected.width,accuracy:0.5)
            XCTAssertEqual(frame.height,expected.height,accuracy:0.5)
        }
        setPose(.identity)
        XCTAssertTrue(try XCTUnwrap(backdrop.layer).affineTransform().isIdentity)
        surface.settled()
    }
    func testMotionRateConfigures120HzFrameRateRangeOnAnimationsAndDisplayPulse() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:400,height:300))
        canvas.wantsLayer = true; canvas.material.wantsLayer = true
        let panel = ShelfPanel(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.contentView = canvas
        panel.layoutIfNeeded()
        defer { panel.orderOut(nil) }
        let departure = ShelfLaunchDeparture(canvas:canvas,reduced:false,speed:1,lead:0,elapsed:0,motionView:nil,nativeBackdrop:canvas.material) {}
        defer { departure.cancel() }
        let backingGroup = try XCTUnwrap(canvas.material.layer?.animation(forKey:ShelfLaunchDeparture.animationKey) as? CAAnimationGroup)
        let scaleAnim = try XCTUnwrap(backingGroup.animations?.last as? CAKeyframeAnimation)
        XCTAssertEqual(scaleAnim.values?.count,33)
        if #available(macOS 12.0,*) {
            XCTAssertEqual(ShelfMotionRate.range.minimum,80)
            XCTAssertEqual(ShelfMotionRate.range.maximum,120)
            XCTAssertEqual(ShelfMotionRate.range.preferred,120)
            XCTAssertEqual(backingGroup.preferredFrameRateRange.minimum,80)
            XCTAssertEqual(backingGroup.preferredFrameRateRange.maximum,120)
            XCTAssertEqual(backingGroup.preferredFrameRateRange.preferred,120)
            let pulse = ShelfDisplayPulse(window:panel) { _ in }
            let expectation = expectation(description:"pulse")
            expectation.isInverted = true
            pulse.invalidate()
            wait(for:[expectation],timeout:0.01)
        }
    }
    func testDisplayPulseInvalidatesWhenOwnerDeallocates() async throws {
        _ = NSApplication.shared
        final class Owner {}
        let panel = ShelfPanel(contentRect:CGRect(x:0,y:0,width:200,height:200),styleMask:[.borderless],backing:.buffered,defer:false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        var owner: Owner? = Owner()
        var ticksAfterDealloc = 0
        weak var weakPulse: ShelfDisplayPulse?
        do {
            let pulse = ShelfDisplayPulse(window:panel,owner:owner!) { _ in ticksAfterDealloc += 1 }
            weakPulse = pulse
            _ = pulse
        }
        owner = nil
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertNil(weakPulse,"ShelfDisplayPulse must invalidate when its owner deallocates")
        XCTAssertEqual(ticksAfterDealloc,0)
    }
    func testNormalGenieMidCloseReversalMakesPanelKeyAndFocusesSearchOnSettle() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.start()
        let style = TaskbarStyle(renderingMode:.normal)
        portal.configure(.init(),alignment:.center,appearance:.dark,animation:.genie,style:style)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(for:.milliseconds(550))
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(for:.milliseconds(70))
        let competing = NSPanel(contentRect:CGRect(x:20,y:20,width:100,height:40),styleMask:[.borderless],backing:.buffered,defer:false)
        competing.orderFrontRegardless(); competing.makeKey()
        defer { competing.orderOut(nil) }
        portal.toggle(at:anchor,on:screen,style:style)
        XCTAssertTrue(portal.panel?.isKeyWindow == true)
        try await Task.sleep(for:.milliseconds(550))
        XCTAssertNotNil(try XCTUnwrap(portal.canvas).search.activeEditor)
        try await portal.stop()
    }
    func testSettledCrossfadesSecondaryMotionPlatesAndCancelsCleanlyOnInterruption() async throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS 26") }
        guard !ShelfInteractionMotion.reduced else { throw XCTSkip("Requires enabled system animations") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let folders = (0..<6).map { ShelfTileContent(id:"folder:\($0)",name:"Folder \($0)",detail:"",folder:true,available:true) }
        canvas.project(folders,scope:nil,title:"",searching:false,selection:nil)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1200,height:900))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.contentView = surface
        panel.orderFrontRegardless()
        defer { surface.detach(); panel.orderOut(nil) }

        let plate = canvas.search.optics
        XCTAssertEqual(plate.subviews.count,2)
        let shadowHost = try XCTUnwrap(plate.subviews.first)
        let opticalHost = try XCTUnwrap(plate.subviews.dropFirst().first)
        let settingsButton = canvas.settingsButton
        let settingsShadowHost = try XCTUnwrap(settingsButton.subviews.first)
        let settingsForeground = try XCTUnwrap(settingsButton.subviews.dropFirst().first)
        let picker = canvas.modePicker
        let pickerNativeHost = picker.usesNativeGlassTabs ? try XCTUnwrap(picker.retainedNativeTabsView) : try XCTUnwrap(picker.selectionOptics.subviews.first)
        let folderSurface = canvas.folderSurface
        let folderOpticalHost = try XCTUnwrap(folderSurface.subviews.first)
        let hosts = canvas.content.hostingViewIdentities
        let baselineContentSubviews = canvas.content.subviews.count
        let pageOptical = try XCTUnwrap(canvas.content.subviews.first { ObjectIdentifier($0) == hosts.first })

        surface.prepare(host:host,source:CGRect(x:50,y:60,width:1064,height:784),viewport:surface.bounds,scale:2)
        XCTAssertTrue(plate.subviews.first === shadowHost)
        XCTAssertTrue(plate.subviews.dropFirst().first === opticalHost)
        XCTAssertFalse(shadowHost.isHidden)
        XCTAssertEqual(shadowHost.layer?.opacity,1)
        XCTAssertNil(shadowHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertFalse(settingsShadowHost.isHidden)
        XCTAssertEqual(settingsShadowHost.layer?.opacity,1)
        XCTAssertTrue(settingsButton.motionPlate)
        XCTAssertTrue(settingsForeground.isHidden)
        XCTAssertTrue(picker.motionPlate)
        XCTAssertTrue(pickerNativeHost.isHidden)
        XCTAssertTrue(opticalHost.isHidden)
        XCTAssertTrue(folderOpticalHost.isHidden)
        XCTAssertTrue(pageOptical.isHidden)
        XCTAssertEqual(canvas.content.hostingViewIdentities,hosts)
        XCTAssertEqual(canvas.content.subviews.count,baselineContentSubviews+1)
        let foregroundPlane = try XCTUnwrap(canvas.content.subviews.first { $0.layer === canvas.content.foregroundLayer })
        let pageOpticalIndex = try XCTUnwrap(canvas.content.subviews.firstIndex(of:pageOptical))
        let foregroundIndex = try XCTUnwrap(canvas.content.subviews.firstIndex(of:foregroundPlane))
        let pageMotionPlates = try XCTUnwrap(canvas.content.subviews.first {
            !($0 is ShelfTile) && $0 !== pageOptical && $0 !== foregroundPlane && !hosts.contains(ObjectIdentifier($0))
        })
        let motionPlatesIndex = try XCTUnwrap(canvas.content.subviews.firstIndex(of:pageMotionPlates))
        XCTAssertEqual(motionPlatesIndex,pageOpticalIndex+1)
        XCTAssertLessThan(motionPlatesIndex,foregroundIndex)
        XCTAssertEqual(folderSurface.subviews.count,4)
        XCTAssertTrue(folderSurface.subviews.first === folderOpticalHost)
        let folderOverlay = folderSurface.subviews[1]
        XCTAssertEqual(folderSurface.subviews.firstIndex(of:folderOverlay),1)

        surface.settled()
        XCTAssertFalse(plate.motionPlate)
        XCTAssertFalse(settingsButton.motionPlate)
        XCTAssertFalse(picker.motionPlate)
        XCTAssertFalse(folderSurface.motionPlate)
        XCTAssertFalse(shadowHost.isHidden)
        XCTAssertEqual(shadowHost.layer?.opacity,1)
        XCTAssertNil(shadowHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertFalse(settingsShadowHost.isHidden)
        XCTAssertEqual(settingsShadowHost.layer?.opacity,1)
        XCTAssertNil(settingsShadowHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertFalse(opticalHost.isHidden)
        XCTAssertFalse(settingsForeground.isHidden)
        XCTAssertFalse(pickerNativeHost.isHidden)
        XCTAssertFalse(folderOpticalHost.isHidden)
        XCTAssertFalse(pageOptical.isHidden)
        XCTAssertTrue(plate.subviews.first === shadowHost)
        XCTAssertTrue(plate.subviews.dropFirst().first === opticalHost)
        XCTAssertEqual(canvas.content.hostingViewIdentities,hosts)

        let plateOverlay = try XCTUnwrap(plate.subviews.dropFirst(2).first)
        let settingsOverlay = try XCTUnwrap(settingsButton.subviews.dropFirst(2).first)
        let settingsGlyphs = try XCTUnwrap(settingsButton.retainedGlyphOverlay)
        let pickerOverlay = picker.usesNativeGlassTabs ? try XCTUnwrap(picker.retainedNativeTabsMotionOverlay) : try XCTUnwrap(picker.selectionOptics.subviews.dropFirst().first)
        let pickerLabels = picker.usesNativeGlassTabs ? try XCTUnwrap(picker.retainedNativeTabsLabelsOverlay) : nil
        XCTAssertFalse(plateOverlay.isHidden)
        XCTAssertFalse(settingsOverlay.isHidden)
        XCTAssertFalse(settingsGlyphs.isHidden)
        XCTAssertEqual(settingsGlyphs.layer?.opacity,1)
        XCTAssertNil(settingsGlyphs.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertFalse(pickerOverlay.isHidden)
        if let pickerLabels {
            XCTAssertFalse(pickerLabels.isHidden)
            XCTAssertEqual(pickerLabels.layer?.opacity,1)
            XCTAssertNil(pickerLabels.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        }
        XCTAssertFalse(folderOverlay.isHidden)
        let revealAnim = try XCTUnwrap(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey) as? CAKeyframeAnimation)
        let concealAnim = try XCTUnwrap(plateOverlay.layer?.animation(forKey:ShelfGlassHandoff.animationKey) as? CAKeyframeAnimation)
        let rVals = try XCTUnwrap(revealAnim.values as? [Double])
        let cVals = try XCTUnwrap(concealAnim.values as? [Double])
        XCTAssertEqual(rVals.count,17)
        XCTAssertEqual(cVals.count,17)
        XCTAssertEqual(rVals.first ?? -1,0,accuracy:0.001)
        XCTAssertEqual(rVals.last ?? -1,1,accuracy:0.001)
        XCTAssertLessThan(rVals[1],0.02,"Cosine S-curve starts gently without a sharp onset step")
        XCTAssertGreaterThan(rVals[15],0.98,"Cosine S-curve eases smoothly into settled native Glass")
        XCTAssertEqual(cVals.first ?? -1,1,accuracy:0.001)
        XCTAssertEqual(cVals.last ?? -1,0,accuracy:0.001)
        XCTAssertGreaterThan(cVals[8],1-rVals[8],"Porter-Duff compensation keeps concealed opacity above complement mid-fade")
        for view in [opticalHost,plateOverlay,settingsForeground,settingsOverlay,pickerNativeHost,pickerOverlay,folderOpticalHost,folderOverlay,pageOptical] {
            let fade = try XCTUnwrap(view.layer?.animation(forKey:ShelfGlassHandoff.animationKey) as? CAKeyframeAnimation)
            XCTAssertEqual(fade.duration,ShelfGlassHandoff.duration,accuracy:0.001)
            XCTAssertEqual(fade.preferredFrameRateRange,ShelfMotionRate.range)
        }

        let deadline = CACurrentMediaTime() + 1.0
        while (!plateOverlay.isHidden || !settingsOverlay.isHidden || !pickerOverlay.isHidden) && CACurrentMediaTime() < deadline {
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertNil(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertEqual(opticalHost.layer?.opacity,1)
        XCTAssertTrue(plateOverlay.isHidden)
        XCTAssertEqual(plateOverlay.layer?.opacity,0,"Concealed SDR overlay must stay at 0 opacity when hidden")
        XCTAssertTrue(settingsOverlay.isHidden)
        XCTAssertEqual(settingsOverlay.layer?.opacity,0)
        XCTAssertTrue(settingsGlyphs.isHidden)
        XCTAssertTrue(pickerOverlay.isHidden)
        XCTAssertEqual(pickerOverlay.layer?.opacity,0)
        if let pickerLabels { XCTAssertTrue(pickerLabels.isHidden) }
        XCTAssertTrue(folderOverlay.isHidden)
        XCTAssertEqual(folderOverlay.layer?.opacity,0)
        XCTAssertNil(pageOptical.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertEqual(pageOptical.layer?.opacity,1)
        XCTAssertEqual(canvas.content.subviews.count,baselineContentSubviews)

        // Mid-crossfade interruption via re-prepare switches cleanly back to SDR motion overlays.
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:1064,height:784),viewport:surface.bounds,scale:2)
        surface.settled()
        XCTAssertNotNil(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        try await Task.sleep(for:.milliseconds(25))
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:1064,height:784),viewport:surface.bounds,scale:2)
        XCTAssertTrue(plate.motionPlate)
        XCTAssertTrue(settingsButton.motionPlate)
        XCTAssertTrue(picker.motionPlate)
        XCTAssertTrue(folderSurface.motionPlate)
        XCTAssertNil(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertNil(settingsForeground.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertNil(pickerNativeHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertFalse(plateOverlay.isHidden)
        XCTAssertEqual(plateOverlay.layer?.opacity,1)
        XCTAssertFalse(settingsOverlay.isHidden)
        XCTAssertEqual(settingsOverlay.layer?.opacity,1)
        XCTAssertFalse(pickerOverlay.isHidden)
        XCTAssertEqual(pickerOverlay.layer?.opacity,1)
        XCTAssertEqual(canvas.content.subviews.count,baselineContentSubviews+1)

        // Mid-crossfade interruption via restoreForMaterialChange cancels handoff and hides overlays synchronously.
        surface.settled()
        XCTAssertNotNil(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        try await Task.sleep(for:.milliseconds(25))
        surface.restoreForMaterialChange()
        XCTAssertFalse(plate.motionPlate)
        XCTAssertFalse(settingsButton.motionPlate)
        XCTAssertFalse(picker.motionPlate)
        XCTAssertFalse(folderSurface.motionPlate)
        XCTAssertTrue(plate.subviews.first === shadowHost)
        XCTAssertFalse(shadowHost.isHidden)
        XCTAssertEqual(shadowHost.layer?.opacity,1)
        XCTAssertNil(shadowHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        for view in [opticalHost,settingsForeground,pickerNativeHost,folderOpticalHost,pageOptical] {
            XCTAssertNil(view.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
            XCTAssertEqual(view.layer?.opacity,1)
        }
        for overlay in [plateOverlay,settingsOverlay,pickerOverlay,folderOverlay] {
            XCTAssertNil(overlay.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
            XCTAssertEqual(overlay.layer?.opacity,0)
            XCTAssertTrue(overlay.isHidden)
        }
        XCTAssertTrue(settingsGlyphs.isHidden)
        if let pickerLabels { XCTAssertTrue(pickerLabels.isHidden) }
        XCTAssertEqual(canvas.content.subviews.count,baselineContentSubviews)

        // Switching to Normal mode mid-crossfade must cancel the Glass overlay immediately.
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:1064,height:784),viewport:surface.bounds,scale:2)
        surface.settled()
        XCTAssertNotNil(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        try await Task.sleep(for:.milliseconds(25))
        canvas.style(.init(renderingMode:.normal),appearance:.dark)
        XCTAssertTrue(plate.subviews.first === shadowHost)
        XCTAssertFalse(shadowHost.isHidden)
        XCTAssertEqual(shadowHost.layer?.opacity,1)
        XCTAssertNil(shadowHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertNil(opticalHost.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertEqual(opticalHost.layer?.opacity,1)
        XCTAssertTrue(plateOverlay.isHidden)
        XCTAssertEqual(plateOverlay.layer?.opacity,0)
        XCTAssertNil(settingsForeground.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertEqual(settingsForeground.layer?.opacity,1)
        XCTAssertTrue(settingsOverlay.isHidden)
        XCTAssertEqual(settingsOverlay.layer?.opacity,0)
        XCTAssertTrue(settingsGlyphs.isHidden)
        XCTAssertFalse(picker.motionPlate)
        XCTAssertTrue(pickerOverlay.isHidden)
        XCTAssertEqual(pickerOverlay.layer?.opacity,0)
        if let pickerLabels { XCTAssertTrue(pickerLabels.isHidden) }
        XCTAssertNil(pageOptical.layer?.animation(forKey:ShelfGlassHandoff.animationKey))
        XCTAssertEqual(pageOptical.layer?.opacity,1)
        XCTAssertEqual(canvas.content.subviews.count,baselineContentSubviews)
    }

    func testColdGenieStartupCapturesNativeTabGeometryBeforeFirstDisplay() throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("Native .tabs requires macOS 27") }
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:CGRect(x:0,y:0,width:300,height:100),styleMask:.borderless,backing:.buffered,defer:false)
        let picker = ShelfModePicker(frame:CGRect(x:20,y:20,width:236,height:36))
        picker.renderingMode = .liquidGlass
        picker.select(.list,animated:false)
        panel.contentView?.addSubview(picker)
        defer { panel.orderOut(nil); panel.contentView = nil }

        picker.setMotionPlate(true)
        let pill = picker.selectedPillOutline.boundingBoxOfPath
        XCTAssertGreaterThan(pill.minX,165,"Cold Genie startup must capture native List pill origin instead of equal-thirds x=156")
        XCTAssertLessThan(pill.width,70,"Cold Genie startup must capture native List pill width instead of equal-thirds w=76")
    }

    func testGlassHandoffCurveAndVerticalSpanHandleLightDarkReduceTransparencyAndDegenerateBounds() throws {
        // Vertical span rejects empty, null, zero-height, and non-finite geometry.
        XCTAssertNil(ShelfGlassVerticalSpan.normalized(shapeBounds:.zero,containerSize:CGSize(width:48,height:48)))
        XCTAssertNil(ShelfGlassVerticalSpan.normalized(shapeBounds:.null,containerSize:CGSize(width:48,height:48)))
        XCTAssertNil(ShelfGlassVerticalSpan.normalized(shapeBounds:CGRect(x:24,y:24,width:100,height:38),containerSize:.zero))
        XCTAssertNil(ShelfGlassVerticalSpan.normalized(shapeBounds:CGRect(x:0,y:CGFloat.infinity,width:10,height:10),containerSize:CGSize(width:48,height:48)))
        let span = try XCTUnwrap(ShelfGlassVerticalSpan.normalized(shapeBounds:CGRect(x:24,y:24,width:320,height:38),containerSize:CGSize(width:368,height:86)))
        XCTAssertEqual(span.start.y,24.0 / 86.0,accuracy:0.0001)
        XCTAssertEqual(span.end.y,62.0 / 86.0,accuracy:0.0001)

        // Normal Light & Dark curves are monotonic S-curves with Porter-Duff compensation.
        for dark in [false,true] {
            let curve = ShelfGlassHandoff.curve(dark:dark,opaque:false)
            let r = try XCTUnwrap(curve.revealValues)
            let c = curve.concealValues
            XCTAssertEqual(r.count,17); XCTAssertEqual(c.count,17)
            XCTAssertLessThan(r[1],0.02); XCTAssertGreaterThan(r[15],0.98)
            XCTAssertGreaterThan(c[8],1 - r[8])
            for i in 1..<r.count {
                XCTAssertGreaterThanOrEqual(r[i],r[i - 1])
                XCTAssertLessThanOrEqual(c[i],c[i - 1])
            }
        }
        let lightCurve = ShelfGlassHandoff.curve(dark:false,opaque:false)
        let darkCurve = ShelfGlassHandoff.curve(dark:true,opaque:false)
        XCTAssertGreaterThan(lightCurve.concealValues[8],darkCurve.concealValues[8],"Light k=0.54 compensates more than Dark k=0.34")

        // Reduce Transparency keeps reveal opaque (nil fade) and dissolves conceal smoothly with zero end-snap.
        let opaqueCurve = ShelfGlassHandoff.curve(dark:false,opaque:true)
        XCTAssertNil(opaqueCurve.revealValues)
        XCTAssertEqual(opaqueCurve.concealValues.first ?? -1,1,accuracy:0.001)
        XCTAssertEqual(opaqueCurve.concealValues.last ?? -1,0,accuracy:0.001)
        XCTAssertGreaterThan(opaqueCurve.concealValues[1],0.98)
        XCTAssertLessThan(opaqueCurve.concealValues[15],0.02,"Reduce Transparency must not dump conceal fade into the final segment")

        // Exterior shadow padding rejects non-positive and non-finite inputs.
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0,radius:8,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:-0.1,radius:8,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:.nan,radius:8,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:.infinity,radius:8,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:0,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:-2,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:.nan,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:.infinity,y:3))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:8,y:.nan))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:8,y:.infinity))
        XCTAssertNil(ShelfExteriorShadow<Rectangle>.padding(opacity:0.1,radius:.greatestFiniteMagnitude,y:3))
        XCTAssertEqual(ShelfExteriorShadow<Rectangle>.padding(opacity:0.145,radius:15.5,y:4.5),36)
        XCTAssertEqual(ShelfExteriorShadow<Rectangle>.padding(opacity:0.048,radius:7.5,y:-4.5),20)
    }

    func testPageLargeContainerStateTracksVisibleLargeGlassTiles() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("Liquid Glass requires macOS 26")
        }
        _ = NSApplication.shared
        let smallOnly: [ShelfTileContent] = (0..<24).map { index in
            ShelfTileContent(id:"item:\(index)",name:"Item \(index)",detail:"",folder:index == 2,available:true,artwork:[])
        }
        let mixed: [ShelfTileContent] = (0..<24).map { index in
            ShelfTileContent(id:"item:\(index)",name:"Item \(index)",detail:"",folder:index == 2 || index == 3,available:true,artwork:[],size:index == 3 ? .four : .small)
        }
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)

        canvas.project(smallOnly,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertFalse(canvas.content.pageUsesLargeGlassContainer(page:0),"Small-only Liquid Glass page must use small container preset")

        canvas.project(mixed,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(canvas.content.pageUsesLargeGlassContainer(page:0),"Any visible >1x1 Liquid Glass folder promotes the page container preset")

        // Style changes without re-projecting must refresh page largeContainer state.
        canvas.style(.init(renderingMode:.normal),appearance:.dark)
        XCTAssertFalse(canvas.content.pageUsesLargeGlassContainer(page:0),"Normal mode tiles have glass == false")
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        XCTAssertTrue(canvas.content.pageUsesLargeGlassContainer(page:0),"Returning to Liquid Glass restores large container preset")

        canvas.project(smallOnly,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertFalse(canvas.content.pageUsesLargeGlassContainer(page:0),"Projecting back to small-only clears large container preset")

        // Container promotion is scoped per page (matching per-page GlassEffectContainer).
        let multiPage: [ShelfTileContent] = (0..<60).map { index in
            ShelfTileContent(id:"mp:\(index)",name:"Item \(index)",detail:"",folder:index == 2 || index == 50,available:true,artwork:[],size:index == 50 ? .four : .small)
        }
        canvas.project(multiPage,scope:nil,title:"",searching:false,selection:nil)
        let largePage = canvas.pageLayout.geometry.page(for:50)
        XCTAssertGreaterThan(largePage,0)
        XCTAssertFalse(canvas.content.pageUsesLargeGlassContainer(page:0),"Small-only page 0 stays unpromoted even when a later page has a large folder")
        canvas.setOffset(Double(largePage))
        XCTAssertTrue(canvas.content.pageUsesLargeGlassContainer(page:largePage),"Page containing a large folder uses large container preset")
    }

    func testOptInSecondaryMotionPlatesMatchSettledNativeGlass() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_GLASS_HANDOFF_VISUAL"],
              CGPreflightScreenCaptureAccess(), #available(macOS 26.0, *) else {
            throw XCTSkip("Owned Glass handoff capture requires opt-in and existing permission")
        }
        // Production ShelfPanel always renders Active Glass through TaskbarGlassAppearance.isShelfInstalled.
        guard TaskbarGlassAppearance.isShelfInstalled else {
            throw XCTSkip("Active Glass hook unavailable")
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let directory = URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let appNames = ["Calculator","Notes","Music","Preview","Maps","Dictionary","Shortcuts","Photos"]
        let arts = appNames.compactMap {
            NSWorkspace.shared.icon(forFile:"/System/Applications/\($0).app").cgImage(forProposedRect:nil,context:nil,hints:nil)
        }
        XCTAssertFalse(arts.isEmpty)
        let mixedItems: [ShelfTileContent] = (0..<24).map { index in
            if index == 2 {
                return ShelfTileContent(id:"folder:\(index)",name:"Folder \(index)",detail:"",folder:true,available:true,artwork:[arts[0],arts[1 % arts.count]])
            }
            if index == 3 {
                return ShelfTileContent(id:"folder:\(index)",name:"Folder \(index)",detail:"",folder:true,available:true,artwork:[arts[0],arts[1 % arts.count],arts[2 % arts.count],arts[3 % arts.count]],size:.four)
            }
            return ShelfTileContent(id:"app:\(index)",name:appNames[index % appNames.count],detail:"",folder:false,available:true,artwork:[arts[index % arts.count]])
        }
        let smallOnlyItems: [ShelfTileContent] = (0..<24).map { index in
            if index == 2 {
                return ShelfTileContent(id:"folder:\(index)",name:"Folder \(index)",detail:"",folder:true,available:true,artwork:[arts[0],arts[1 % arts.count]])
            }
            return ShelfTileContent(id:"app:\(index)",name:appNames[index % appNames.count],detail:"",folder:false,available:true,artwork:[arts[index % arts.count]])
        }

        final class BackdropCanvasView: NSView {
            var mode = "light"
            override var isFlipped: Bool { true }
            override func draw(_ dirtyRect: NSRect) {
                let bg: NSColor
                let stripe: NSColor
                let accent: NSColor
                switch mode {
                case "dark":
                    bg = NSColor(srgbRed:0.12,green:0.13,blue:0.15,alpha:1)
                    stripe = NSColor(srgbRed:0.80,green:0.83,blue:0.88,alpha:0.16)
                    accent = NSColor(srgbRed:0.20,green:0.42,blue:0.82,alpha:0.28)
                case "mid":
                    bg = NSColor(srgbRed:0.50,green:0.51,blue:0.53,alpha:1)
                    stripe = NSColor(srgbRed:0.95,green:0.96,blue:0.98,alpha:0.14)
                    accent = NSColor(srgbRed:0.32,green:0.52,blue:0.84,alpha:0.42)
                default:
                    bg = NSColor(srgbRed:0.965,green:0.968,blue:0.975,alpha:1)
                    stripe = NSColor(srgbRed:0.12,green:0.14,blue:0.18,alpha:0.12)
                    accent = NSColor(srgbRed:0.86,green:0.91,blue:0.98,alpha:0.85)
                }
                bg.setFill(); bounds.fill()
                stripe.setFill()
                for row in 0..<24 {
                    let y = CGFloat(120 + row * 48)
                    let w = CGFloat(420 + (row % 5) * 90)
                    NSBezierPath(roundedRect:CGRect(x:bounds.midX - 380,y:y,width:w,height:12),xRadius:6,yRadius:6).fill()
                }
                accent.setFill()
                NSBezierPath(roundedRect:CGRect(x:bounds.midX + 120,y:bounds.midY - 60,width:340,height:54),xRadius:16,yRadius:16).fill()
            }
        }

        let scale = screen.backingScaleFactor
        let surfW: CGFloat = 1064, surfH: CGFloat = 784
        let panelOrigin = CGPoint(x:floor(screen.frame.midX - surfW / 2),y:floor(screen.frame.midY - surfH / 2))
        let panelFrame = CGRect(origin:panelOrigin,size:CGSize(width:surfW,height:surfH))

        let bgView = BackdropCanvasView(frame:CGRect(origin:.zero,size:screen.frame.size))
        let bgPanel = NSPanel(contentRect:screen.frame,styleMask:.borderless,backing:.buffered,defer:false)
        bgPanel.contentView = bgView; bgPanel.isOpaque = true; bgPanel.hasShadow = false
        bgPanel.ignoresMouseEvents = true
        bgPanel.hidesOnDeactivate = false; bgPanel.isFloatingPanel = true
        bgPanel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        bgPanel.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue)

        let surface = ShelfGenieSurface(frame:CGRect(origin:.zero,size:CGSize(width:surfW,height:surfH)))
        let panel = ShelfPanel(contentRect:panelFrame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.contentView = surface; panel.hasShadow = false; panel.backgroundColor = .clear; panel.isOpaque = false
        panel.hidesOnDeactivate = false; panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue + 1)
        defer {
            _ = GWMApplyLayerMesh(surface.motionLayer,nil)
            surface.detach(); panel.orderOut(nil); panel.contentView = nil
            bgPanel.orderOut(nil); bgPanel.contentView = nil
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        let display = try XCTUnwrap(content.displays.first { $0.displayID == displayID })
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(x:panel.frame.minX - screen.frame.minX,y:screen.frame.maxY - panel.frame.maxY,width:surfW,height:surfH)
        cfg.width = Int(surfW * scale); cfg.height = Int(surfH * scale)
        cfg.showsCursor = false; cfg.colorSpaceName = CGColorSpace.sRGB

        func bitmapLuma(_ image: CGImage) -> ([Double], Int, Int) {
            let w = image.width, h = image.height
            var rgba = [UInt8](repeating:0,count:w * h * 4)
            let space = CGColorSpace(name:CGColorSpace.sRGB)!
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            rgba.withUnsafeMutableBytes { buf in
                let ctx = CGContext(data:buf.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w * 4,space:space,bitmapInfo:info)!
                ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            }
            var luma = [Double](repeating:0,count:w * h)
            for i in 0..<(w * h) {
                let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
                luma[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
            return (luma, w, h)
        }

        func convertOutline(_ path: CGPath, from view: NSView) -> CGPath {
            let o = view.convert(CGPoint.zero,to:surface)
            var t = CGAffineTransform(translationX:o.x,y:o.y)
            return path.copy(using:&t)!
        }

        struct BandStats {
            let meanA: Double
            let meanB: Double
            let mean: Double
            let p95: Double
            let count: Int
        }

        func measureROI(outline: CGPath, a: [Double], b: [Double], w: Int, h: Int) -> (bands: [String:BandStats], sectors: [(String, Double, Double)]) {
            let edgePath = outline.copy(strokingWithWidth:6,lineCap:.round,lineJoin:.round,miterLimit:4)
            let exteriorPath = outline.copy(strokingWithWidth:28,lineCap:.round,lineJoin:.round,miterLimit:4)
            let bbox = outline.boundingBoxOfPath.insetBy(dx:-16,dy:-16)
            let cx = outline.boundingBoxOfPath.midX, cy = outline.boundingBoxOfPath.midY
            let x0 = max(0,Int(floor(bbox.minX))), x1 = min(Int(surfW) - 1,Int(ceil(bbox.maxX)))
            let y0 = max(0,Int(floor(bbox.minY))), y1 = min(Int(surfH) - 1,Int(ceil(bbox.maxY)))
            var valsA: [String:[Double]] = ["interior":[],"edge":[],"exterior":[]]
            var valsB: [String:[Double]] = ["interior":[],"edge":[],"exterior":[]]
            var diffs: [String:[Double]] = ["interior":[],"edge":[],"exterior":[]]
            var sectorDiffs = [[Double]](repeating:[],count:8)
            var sectorAbsA = [[Double]](repeating:[],count:8)
            for py in stride(from:Double(y0) + 0.5,through:Double(y1) + 0.5,by:1.0) {
                let row = Int((py * Double(scale)).rounded())
                guard row >= 0 && row < h else { continue }
                for px in stride(from:Double(x0) + 0.5,through:Double(x1) + 0.5,by:1.0) {
                    let pt = CGPoint(x:px,y:py)
                    let inside = outline.contains(pt)
                    let band: String
                    if inside {
                        band = edgePath.contains(pt) ? "edge" : "interior"
                    } else if exteriorPath.contains(pt) {
                        band = "exterior"
                    } else {
                        continue
                    }
                    let col = Int((px * Double(scale)).rounded())
                    guard col >= 0 && col < w else { continue }
                    let idx = row * w + col
                    let diff = b[idx] - a[idx]
                    valsA[band]!.append(a[idx])
                    valsB[band]!.append(b[idx])
                    diffs[band]!.append(diff)
                    if band == "edge" {
                        var deg = atan2(py - cy,px - cx) * 180.0 / .pi
                        if deg < 0 { deg += 360.0 }
                        let sector = Int(((deg + 22.5).truncatingRemainder(dividingBy:360.0)) / 45.0)
                        sectorDiffs[sector].append(diff)
                        sectorAbsA[sector].append(a[idx])
                    }
                }
            }
            var out: [String:BandStats] = [:]
            for (band, vals) in diffs {
                guard !vals.isEmpty else { out[band] = BandStats(meanA:0,meanB:0,mean:0,p95:0,count:0); continue }
                let mA = valsA[band]!.reduce(0,+) / Double(vals.count)
                let mB = valsB[band]!.reduce(0,+) / Double(vals.count)
                let mean = vals.reduce(0,+) / Double(vals.count)
                let sortedAbs = vals.map(abs).sorted()
                let p95 = sortedAbs[min(sortedAbs.count - 1,Int(Double(sortedAbs.count) * 0.95))]
                out[band] = BandStats(meanA:mA,meanB:mB,mean:mean,p95:p95,count:vals.count)
            }
            let sectorNames = ["E","SE","S","SW","W","NW","N","NE"]
            let sectors = (0..<8).map { i -> (String, Double, Double) in
                let meanA = sectorAbsA[i].isEmpty ? 0 : sectorAbsA[i].reduce(0,+) / Double(sectorAbsA[i].count)
                let meanD = sectorDiffs[i].isEmpty ? 0 : sectorDiffs[i].reduce(0,+) / Double(sectorDiffs[i].count)
                return (sectorNames[i], meanA, meanD)
            }
            return (out, sectors)
        }

        var report: [[String:Any]] = []
        func verifyROIs(_ rois: [(String,CGPath)], appearance: ShelfAppearance, backdropName: String, tag: String, lumaA: [Double], lumaB: [Double], w: Int, h: Int) {
            let matched = appearance.rawValue == backdropName
            let interiorLimit = backdropName == "mid" ? 5.0 : 3.0
            let exteriorLimit = backdropName == "mid" ? 2.0 : 1.5
            for (name, path) in rois {
                let measured = measureROI(outline:path,a:lumaA,b:lumaB,w:w,h:h)
                // Light active Search edge needs W ≈ 267 > 255 (SDR white headroom ceiling), so Search Light allows 5.0 matched.
                let edgeLimit = (appearance == .light && name == "search" && backdropName != "mid") ? 5.0 : (matched ? 3.5 : 5.0)
                for band in ["interior","edge","exterior"] {
                    let s = measured.bands[band]!
                    let labelRoi = name.padding(toLength:12,withPad:" ",startingAt:0)
                    let labelBand = band.padding(toLength:8,withPad:" ",startingAt:0)
                    let aStr = String(Double((s.meanA * 100).rounded()) / 100)
                    let bStr = String(Double((s.meanB * 100).rounded()) / 100)
                    let meanStr = (s.mean >= 0 ? "+" : "") + String(Double((s.mean * 100).rounded()) / 100)
                    let p95Str = String(Double((s.p95 * 100).rounded()) / 100)
                    print("\(labelRoi) | \(labelBand) | A=\(aStr) B=\(bStr) | mean=\(meanStr) | p95=\(p95Str) | n=\(s.count)")
                    report.append(["appearance":appearance.rawValue,"backdrop":backdropName,"roi":name,"band":band,"meanA":s.meanA,"meanB":s.meanB,"mean":s.mean,"p95":s.p95,"count":s.count])
                    switch band {
                    case "interior":
                        XCTAssertLessThanOrEqual(abs(s.mean),interiorLimit,"\(tag) \(name) interior mean")
                        XCTAssertLessThanOrEqual(s.p95,10.0,"\(tag) \(name) interior p95")
                    case "edge":
                        XCTAssertLessThanOrEqual(abs(s.mean),edgeLimit,"\(tag) \(name) edge mean")
                    case "exterior":
                        XCTAssertLessThanOrEqual(abs(s.mean),exteriorLimit,"\(tag) \(name) exterior mean")
                        XCTAssertLessThanOrEqual(s.p95,10.0,"\(tag) \(name) exterior p95")
                    default: break
                    }
                }
                let sectorSummary = measured.sectors.map { sec, meanA, meanD in
                    let aStr = String(Double((meanA * 10).rounded()) / 10)
                    let dStr = (meanD >= 0 ? "+" : "") + String(Double((meanD * 10).rounded()) / 10)
                    return "\(sec)=\(aStr)(\(dStr))"
                }.joined(separator:" ")
                print("  sectors: \(sectorSummary)")
            }
        }

        for appearance in [ShelfAppearance.light,.dark] {
            for backdropName in ["light","dark","mid"] {
                bgView.mode = backdropName
                bgView.needsDisplay = true
                bgPanel.orderFrontRegardless(); bgPanel.displayIfNeeded()

                let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
                canvas.style(.init(renderingMode:.liquidGlass),appearance:appearance)
                canvas.project(mixedItems,scope:nil,title:"",searching:false,selection:nil)
                XCTAssertTrue(canvas.content.pageUsesLargeGlassContainer(page:0))
                let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
                surface.prepare(host:host,source:surface.bounds,viewport:surface.bounds,scale:scale)
                XCTAssertTrue(panel.prefersActiveGlass)
                panel.orderFrontRegardless()
                panel.displayIfNeeded(); CATransaction.flush()
                surface.settled()
                CATransaction.flush()
                try await Task.sleep(for:.milliseconds(Int((ShelfGlassHandoff.duration * 1000).rounded(.up)) + 200))
                CATransaction.flush()

                let tag = "\(appearance.rawValue)-on-\(backdropName)"
                let cgA = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:cfg)
                try NSBitmapImageRep(cgImage:cgA).representation(using:.png,properties:[:])!
                    .write(to:directory.appendingPathComponent("handoff-\(tag)-A-native.png"))
                let (lumaA, wA, hA) = bitmapLuma(cgA)

                host.canvas.setGenieSecondaryPlates(true)
                surface.motionLayer.shouldRasterize = true
                _ = GWMApplyLayerMesh(surface.motionLayer,nil)
                panel.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(for:.milliseconds(250))
                CATransaction.flush()

                let cgB = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:cfg)
                try NSBitmapImageRep(cgImage:cgB).representation(using:.png,properties:[:])!
                    .write(to:directory.appendingPathComponent("handoff-\(tag)-B-sdr.png"))
                let (lumaB, wB, hB) = bitmapLuma(cgB)
                XCTAssertEqual(wA,wB); XCTAssertEqual(hA,hB)

                let trackPath = CGPath(roundedRect:canvas.modePicker.bounds,cornerWidth:canvas.modePicker.bounds.height/2,cornerHeight:canvas.modePicker.bounds.height/2,transform:nil)
                var rois: [(String,CGPath)] = [
                    ("search",convertOutline(canvas.search.optics.outline,from:canvas.search.optics)),
                    ("settings",convertOutline(canvas.settingsButton.outline,from:canvas.settingsButton)),
                    ("mode_pill",convertOutline(canvas.modePicker.selectedPillOutline,from:canvas.modePicker)),
                    ("mode_track",convertOutline(trackPath,from:canvas.modePicker))
                ]
                for tileIndex in [2,3] {
                    if let tile = canvas.content.tile(at:tileIndex), tile.visibleArtworkFrame != .zero {
                        let tilePath = TemplateCapsule.path(in:tile.visibleArtworkFrame,cornerReferenceSize:tile.folderCornerReferenceSize)
                        rois.append(("folder_\(tileIndex)",convertOutline(tilePath,from:tile)))
                    }
                }

                print("=== GLASS HANDOFF ORACLE (\(tag)) ===")
                verifyROIs(rois,appearance:appearance,backdropName:backdropName,tag:tag,lumaA:lumaA,lumaB:lumaB,w:wA,h:hA)

                // Also verify a small-only folder page (largeContainer == false) on the same backdrop.
                host.canvas.setGenieSecondaryPlates(false)
                surface.motionLayer.shouldRasterize = false
                canvas.project(smallOnlyItems,scope:nil,title:"",searching:false,selection:nil)
                XCTAssertFalse(canvas.content.pageUsesLargeGlassContainer(page:0))
                panel.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(for:.milliseconds(250))
                CATransaction.flush()

                let cgSmallA = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:cfg)
                try NSBitmapImageRep(cgImage:cgSmallA).representation(using:.png,properties:[:])!
                    .write(to:directory.appendingPathComponent("handoff-\(tag)-small-A-native.png"))
                let (lumaSmallA, wSA, hSA) = bitmapLuma(cgSmallA)

                host.canvas.setGenieSecondaryPlates(true)
                surface.motionLayer.shouldRasterize = true
                _ = GWMApplyLayerMesh(surface.motionLayer,nil)
                panel.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(for:.milliseconds(250))
                CATransaction.flush()

                let cgSmallB = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:cfg)
                try NSBitmapImageRep(cgImage:cgSmallB).representation(using:.png,properties:[:])!
                    .write(to:directory.appendingPathComponent("handoff-\(tag)-small-B-sdr.png"))
                let (lumaSmallB, wSB, hSB) = bitmapLuma(cgSmallB)
                XCTAssertEqual(wSA,wSB); XCTAssertEqual(hSA,hSB)

                let smallTile = try XCTUnwrap(canvas.content.tile(at:2))
                let smallPath = TemplateCapsule.path(in:smallTile.visibleArtworkFrame,cornerReferenceSize:smallTile.folderCornerReferenceSize)
                verifyROIs([("folder_small",convertOutline(smallPath,from:smallTile))],appearance:appearance,backdropName:backdropName,tag:tag,lumaA:lumaSmallA,lumaB:lumaSmallB,w:wSA,h:hSA)

                host.canvas.setGenieSecondaryPlates(false)
                surface.motionLayer.shouldRasterize = false
                surface.detach()
            }
        }

        let json = try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys])
        try json.write(to:directory.appendingPathComponent("metrics.json"))
    }
}
