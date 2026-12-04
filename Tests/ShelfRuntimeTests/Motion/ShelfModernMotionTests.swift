import AppKit
import ScreenCaptureKit
import CoreMedia
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfModernMotionTests: XCTestCase {
    @MainActor func fixture() -> (NSPanel,ShelfCanvas) {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas
        canvas.project((0..<80).map { ShelfTileContent(id:"a\($0)",name:"App \($0)",detail:"",folder:false,available:true,artwork:[artwork()]) },scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded(); canvas.content.layoutSubtreeIfNeeded()
        return (panel,canvas)
    }
    func artwork() -> CGImage {
        let c = CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red:0.2,green:0.6,blue:1,alpha:1));c.fill(CGRect(x:8,y:8,width:48,height:48))
        c.setFillColor(CGColor(gray:1,alpha:1));c.fill(CGRect(x:17,y:38,width:10,height:10))
        return c.makeImage()!
    }
    @MainActor func testDragSnapshotKeepsAsymmetricArtworkUpright() async throws {
        _ = NSApplication.shared
        let (panel,canvas) = fixture()
        defer { panel.orderOut(nil); panel.contentView = nil }
        panel.orderFront(nil)
        canvas.layoutSubtreeIfNeeded(); canvas.displayIfNeeded()
        try await Task.sleep(nanoseconds:80_000_000)
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        let source = try XCTUnwrap(tile.content?.artwork.first)
        let snapshot = try XCTUnwrap(tile.snapshotArtwork())
        let detached = ShelfTile(frame:tile.frame)
        detached.content = tile.content
        let detachedSnapshot = try XCTUnwrap(detached.snapshotArtwork())
        func whiteCenter(_ image:CGImage) throws -> CGPoint {
            let c = try XCTUnwrap(CGContext(data:nil,width:128,height:128,bitsPerComponent:8,bytesPerRow:128*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image,in:CGRect(x:0,y:0,width:128,height:128))
            let pixels = c.data!.assumingMemoryBound(to:UInt8.self)
            var xSum=0, ySum=0, count=0
            for y in 0..<128 { for x in 0..<128 {
                let k=(y*128+x)*4
                if pixels[k]>230 && pixels[k+1]>230 && pixels[k+2]>230 && pixels[k+3]>230 { xSum += x; ySum += y; count += 1 }
            } }
            XCTAssertGreaterThan(count,0)
            return CGPoint(x:Double(xSum)/Double(max(1,count)),y:Double(ySum)/Double(max(1,count)))
        }
        let expected = try whiteCenter(source)
        for image in [snapshot,detachedSnapshot] {
            let actual = try whiteCenter(image)
            XCTAssertEqual(actual.x,expected.x,accuracy:3)
            XCTAssertEqual(actual.y,expected.y,accuracy:3,"The asymmetric marker must keep its vertical orientation during lift, with or without a native window")
        }
    }

    @MainActor func testOptInRenderedDragOrientation() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_DRAG_ORIENTATION_VISUAL"] else { throw XCTSkip("Opt-in native drag capture") }
        let directory = URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let (panel,canvas) = fixture()
        defer { canvas.finishLiftImmediately(); panel.orderOut(nil); panel.contentView = nil }
        panel.hasShadow = false; panel.isOpaque = true; panel.backgroundColor = .darkGray
        NSApp.setActivationPolicy(.accessory)
        panel.level = .screenSaver; panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps:true)
        try await Task.sleep(for:.milliseconds(200))
        let context = try XCTUnwrap(CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:0.2,green:0.6,blue:1,alpha:1)); context.fill(CGRect(x:8,y:8,width:48,height:48))
        context.setFillColor(CGColor(red:1,green:0,blue:1,alpha:1)); context.fill(CGRect(x:17,y:38,width:10,height:10))
        let marker = try XCTUnwrap(context.makeImage())
        let messages = try XCTUnwrap(ArtworkQueue.prepare(URL(fileURLWithPath:"/System/Applications/Messages.app"),pixels:128))
        let shareable = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let window = try XCTUnwrap(shareable.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow:window)
        let config = SCStreamConfiguration(); config.width = 2000; config.height = 1440; config.showsCursor = false
        if #available(macOS 15, *) { config.captureDynamicRange = .SDR }
        func capture(_ name:String) async throws -> CGImage {
            let image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            try XCTUnwrap(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])).write(to:directory.appendingPathComponent(name+".png"))
            return image
        }
        func markerCenter(_ image:CGImage,rect:NSRect) throws -> CGPoint {
            let crop = try XCTUnwrap(image.cropping(to:CGRect(x:rect.minX*2,y:rect.minY*2,width:rect.width*2,height:rect.height*2)))
            let pixels = try XCTUnwrap(CGContext(data:nil,width:crop.width,height:crop.height,bitsPerComponent:8,bytesPerRow:crop.width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            pixels.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
            let bytes = pixels.data!.assumingMemoryBound(to:UInt8.self)
            var xs = 0, ys = 0, count = 0
            for y in 0..<crop.height { for x in 0..<crop.width {
                let k = (y*crop.width+x)*4
                if bytes[k]>180 && bytes[k+1]<140 && bytes[k+2]>180 && bytes[k+3]>230 { xs += x; ys += y; count += 1 }
            } }
            XCTAssertGreaterThan(count,10,"Actual rendered marker must be visible")
            return CGPoint(x:Double(xs)/Double(max(1,count)),y:Double(ys)/Double(max(1,count)))
        }
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            canvas.style(.init(renderingMode:mode),appearance:.dark)
            let content = [ShelfTileContent(id:"marker",name:"Orientation",detail:"",folder:false,available:true,artwork:[marker]),
                           ShelfTileContent(id:"messages",name:"Messages",detail:"",folder:false,available:true,artwork:[messages]),
                           ShelfTileContent(id:"folder:f",name:"Folder",detail:"",folder:true,available:true,artwork:[marker,messages],size:.nine,previewIDs:["marker","messages"],category:true)]
            canvas.project(content,scope:nil,title:"",searching:false,selection:nil)
            canvas.layoutSubtreeIfNeeded(); canvas.content.layoutSubtreeIfNeeded(); canvas.displayIfNeeded()
            try await Task.sleep(for:.milliseconds(180))
            let before = try await capture(mode.rawValue+"-before")
            for (index,item) in content.enumerated() {
                let tile = try XCTUnwrap(canvas.content.tile(at:index))
                let art = canvas.convert(tile.artworkFrame,from:tile)
                canvas.startLift(tile:tile,point:NSPoint(x:art.midX,y:art.midY))
                canvas.liftLayer.removeAllAnimations()
                CATransaction.begin(); CATransaction.setDisableActions(true)
                canvas.liftLayer.transform = CATransform3DIdentity; canvas.liftLayer.shadowOpacity = 0
                CATransaction.commit()
                try await Task.sleep(for:.milliseconds(180))
                let lifted = try await capture(mode.rawValue+"-lift-"+item.id.replacingOccurrences(of:":",with:"-"))
                if index != 1 {
                    let a = try markerCenter(before,rect:art), b = try markerCenter(lifted,rect:art)
                    XCTAssertEqual(a.x,b.x,accuracy:2,"Horizontal rendered orientation")
                    XCTAssertEqual(a.y,b.y,accuracy:2,"Vertical rendered orientation and folder preview placement")
                }
                canvas.finishLiftImmediately()
                try await Task.sleep(for:.milliseconds(100))
            }
        }
    }
    @MainActor func testOptInLiftLandingKeepsRenderedArtworkAcrossTheHandoff() async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKBAR_DRAG_ORIENTATION_VISUAL"], CGPreflightScreenCaptureAccess() else { throw XCTSkip("Owned lift frame capture requires opt-in and existing capture permission") }
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
        let directory = URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let (panel,canvas) = fixture()
        defer { canvas.finishLiftImmediately(); panel.orderOut(nil); panel.contentView = nil }
        panel.hasShadow = false; panel.isOpaque = true; panel.backgroundColor = .darkGray
        panel.level = .screenSaver; NSApp.activate(ignoringOtherApps:true); panel.orderFrontRegardless()
        let c = try XCTUnwrap(CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:256,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(red:1,green:0,blue:1,alpha:1)); c.fill(CGRect(x:20,y:20,width:24,height:24))
        var items = canvas.items; items[0].artwork = [try XCTUnwrap(c.makeImage())]; canvas.updateArtwork(items)
        canvas.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(150))
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        let art = canvas.convert(tile.artworkFrame,from:tile)
        // A separate compositor clock forces complete capture frames even when
        // the correctly handed-off icon is pixel-identical before and after.
        let clock = CALayer(); clock.frame = CGRect(x:600,y:500,width:8,height:8); clock.backgroundColor = NSColor.green.cgColor
        canvas.layer!.addSublayer(clock); defer { clock.removeFromSuperlayer() }
        let tick = CABasicAnimation(keyPath:"position.x"); tick.fromValue = 600; tick.toValue = 900; tick.duration = 0.7; tick.autoreverses = true; tick.repeatCount = .infinity
        clock.add(tick,forKey:"fixture-clock")
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let config = SCStreamConfiguration(); config.width = Int(canvas.bounds.width); config.height = Int(canvas.bounds.height)
        config.minimumFrameInterval = CMTime(value:1,timescale:60); config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false; config.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(filter:SCContentFilter(desktopIndependentWindow:window),configuration:config,delegate:nil)
        let probe = ShelfFrameProbe(scanTop:0), queue = DispatchQueue(label:"app.mactaskbar.lift-frame-probe")
        try stream.addStreamOutput(probe,type:.screen,sampleHandlerQueue:queue)
        try await stream.startCapture()
        try await Task.sleep(for:.milliseconds(100))
        canvas.startLift(tile:tile,point:CGPoint(x:art.midX,y:art.midY))
        try await Task.sleep(for:.milliseconds(200))
        let controlStart = CMClockMakeHostTimeFromSystemUnits(mach_absolute_time()).seconds
        CATransaction.begin(); CATransaction.setDisableActions(true); canvas.liftLayer.opacity = 0; CATransaction.commit(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(90))
        let controlEnd = CMClockMakeHostTimeFromSystemUnits(mach_absolute_time()).seconds
        CATransaction.begin(); CATransaction.setDisableActions(true); canvas.liftLayer.opacity = 1; CATransaction.commit(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(130))
        let handoff = CMClockMakeHostTimeFromSystemUnits(mach_absolute_time()).seconds
        canvas.finishLiftImmediately(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(180))
        try await stream.stopCapture()
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        let (samples,images) = probe.result()
        func displayed(_ sample:ShelfFrameProbe.Sample) -> Double? { sample.displayTicks.map { CMClockMakeHostTimeFromSystemUnits($0).seconds } }
        let positive = samples.filter { sample in displayed(sample).map { $0 > controlStart+0.025 && $0 < controlEnd } ?? false }
        let boundary = samples.filter { sample in displayed(sample).map { $0 > handoff-0.06 && $0 < handoff+0.12 } ?? false }
        XCTAssertGreaterThanOrEqual(positive.count,2,"The clock must expose the deliberate missing-artwork control")
        XCTAssertTrue(positive.contains { $0.centroid == nil },"Positive control: this detector must see a real blank icon")
        XCTAssertGreaterThanOrEqual(boundary.count,5,"Observe complete display-timed frames across the actual CA/SwiftUI handoff")
        XCTAssertTrue(boundary.allSatisfy { $0.centroid != nil },"No observed handoff frame may lose the icon")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(samples).write(to:directory.appendingPathComponent("lift-handoff-frames.json"))
        try JSONSerialization.data(withJSONObject:["controlStart":controlStart,"controlEnd":controlEnd,"handoff":handoff,"handoffFrames":boundary.count,"blankControlFrames":positive.count],options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("lift-handoff-window.json"))
        for (index,frame) in images.enumerated() where frame.0 >= handoff-0.03 && frame.0 <= handoff+0.05 {
            try XCTUnwrap(NSBitmapImageRep(cgImage:frame.1).representation(using:.png,properties:[:])).write(to:directory.appendingPathComponent("lift-handoff-\(index).png"))
        }
    }
    @MainActor func testLiftFollowsPointerWithoutLagAndReturnsThroughNativeEnd() async throws {
        let (panel,canvas) = fixture(); defer { panel.orderOut(nil);panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        canvas.dragGrabOffset = NSPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY)
        let start = canvas.convert(canvas.dragGrabOffset!,from:tile)
        canvas.startLift(tile:tile,point:start)
        XCTAssertEqual(tile.alphaValue,0);XCTAssertEqual(canvas.dragLiftID,"a0")
        XCTAssertNotNil(canvas.liftLayer.animation(forKey:"shelf-shadowOpacity"))
        let moved = NSPoint(x:550,y:240)
        canvas.moveLift(to:moved)
        XCTAssertEqual(canvas.liftLayer.position,moved)
        XCTAssertNil(canvas.liftLayer.animation(forKey:"shelf-position"),"Pointer following has no interpolation lag")
        canvas.dragValid = { _,_ in true }
        let source = canvas.nativeDragSource(id:"a0",nonce:UUID())
        canvas.endDrag = {
            var reordered = canvas.items
            reordered.swapAt(0,1)
            canvas.project(reordered,scope:nil,title:"",searching:false,selection:nil)
        }
        source.finished()
        let landedTile = try XCTUnwrap(canvas.content.tile(at:1))
        XCTAssertEqual(landedTile.content?.id,"a0")
        XCTAssertNil(landedTile.layer?.animation(forKey:"shelf-transform"),"The hidden source must not run a second reflow under the lift")
        XCTAssertTrue(CATransform3DIsIdentity(landedTile.layer!.transform))
        let neighbor = try XCTUnwrap(canvas.content.tile(at:0))
        let reflow = try XCTUnwrap(neighbor.layer?.animation(forKey:"shelf-transform"))
        XCTAssertEqual(reflow.duration,ShelfInteractionMotion.reduced ? 0.10 : 0.44,accuracy:0.001)
        XCTAssertNotNil(canvas.liftLayer.animation(forKey:"shelf-position"))
        XCTAssertEqual(canvas.dragLiftID,"a0","Real icon stays concealed until its lifted layer lands")
        try await Task.sleep(nanoseconds:320_000_000)
        XCTAssertNil(canvas.dragLiftID);XCTAssertNil(canvas.liftLayer.superlayer)
        XCTAssertTrue(canvas.content.preparedTiles.allSatisfy{$0.alphaValue == 1})
        XCTAssertNil(landedTile.layer?.animation(forKey:"shelf-caption"),"The actual icon must be fully visible in the same frame the lift disappears")
        XCTAssertEqual(landedTile.visual.motion.opacity(at:CACurrentMediaTime()),1)
        XCTAssertNil(landedTile.layer?.animation(forKey:"shelf-transform"))
    }
    @MainActor func testOneHundredInterruptedPreviewsNeverDuplicateOrDimNeighbors() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let identities = canvas.items.map(\.id)
        for n in 0..<100 {
            let target = 1+n%31
            let rect = try XCTUnwrap(canvas.pageLayout.frame(at:target))
            XCTAssertEqual(canvas.updateSpatialDrop(0,point:NSPoint(x:rect.midX,y:rect.midY)),.move)
            XCTAssertEqual(canvas.items.map(\.id),identities)
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy{$0.alphaValue == 1})
            if n%3 == 0 { canvas.clearDrop() }
        }
        canvas.clearDrop()
        XCTAssertTrue(canvas.content.preparedTiles.allSatisfy{CATransform3DIsIdentity($0.layer!.transform)})
    }
    @MainActor func testFolderCandidateUsesAnimatedPlateAndPreservesCaption() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.content.tile(at:1))
        let point = canvas.content.convert(NSPoint(x:tile.visibleArtworkFrame.midX,y:tile.visibleArtworkFrame.midY),from:tile)
        _ = canvas.updateDrop(source:"a0",point:point,time:1)
        XCTAssertTrue(tile.visual.normalPlateVisible)
        _ = canvas.updateDrop(source:"a0",point:point,time:1.6)
        XCTAssertTrue(tile.visual.normalPlateVisible)
        XCTAssertEqual(tile.content?.name,"App 1")
        _ = canvas.updateDrop(source:"a0",point:NSPoint(x:-100,y:-100),time:1.7)
        XCTAssertFalse(tile.visual.normalPlateVisible)
    }
    @MainActor func testInvalidatedNativeSessionRemovesLiftAndRestoresIcons() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        canvas.startLift(tile:tile,point:NSPoint(x:80,y:120))
        XCTAssertNotNil(tile.layer?.animation(forKey:"shelf-caption"))
        canvas.dragValid = { _,_ in false }
        canvas.nativeDragSource(id:"a0",nonce:UUID()).finished()
        XCTAssertNil(canvas.dragLiftID);XCTAssertNil(canvas.liftLayer.superlayer)
        XCTAssertTrue(canvas.content.preparedTiles.allSatisfy{$0.alphaValue == 1})
        XCTAssertEqual(tile.visual.motion.opacity(at:CACurrentMediaTime()),1)
        XCTAssertNil(tile.layer?.animation(forKey:"shelf-caption"),"Invalidated completion must remove the outgoing fade without an opacity gap")
    }
    @MainActor func testSmallDisplacementNeverBecomesTailInsertion() throws {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let rect = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        var commits = 0
        canvas.commitSpatialDrop = { _,_,_,_ in commits += 1; return true }
        for delta in [NSPoint(x:8,y:0),NSPoint(x:-8,y:0),NSPoint(x:0,y:8),NSPoint(x:0,y:-8)] {
            canvas.clearDrop()
            let point = NSPoint(x:rect.midX+delta.x,y:rect.midY+delta.y)
            _ = canvas.updateDrop(source:"a0",point:point,time:1)
            _ = canvas.updateDrop(source:"a0",point:point,time:1.5)
            XCTAssertFalse(canvas.commitPreparedDrop(source:"a0"))
        }
        XCTAssertEqual(commits,0)
    }
    @MainActor func testRealRootCellsSurviveFolderCloseWithoutRecreation() async throws {
        let (panel,canvas) = fixture();defer { panel.orderOut(nil);panel.contentView = nil }
        canvas.style(.init(),appearance:.dark)
        let rootItems = canvas.items, root = canvas.content, rootScroll = canvas.scroll
        let cell = try XCTUnwrap(root.tile(at:0))
        canvas.project(Array(rootItems.prefix(8)),scope:"folder:f",title:"F",searching:false,selection:nil)
        XCTAssertTrue(rootScroll.superview === canvas.rootBackdrop)
        XCTAssertFalse(canvas.content === root)
        canvas.animateScopeChange(anchor:NSRect(x:40,y:80,width:70,height:70))
        XCTAssertNotNil(canvas.rootBackdrop.layer?.animation(forKey:"shelf-root-retreat"))
        XCTAssertEqual(canvas.folderSurface.alphaValue,NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.8,accuracy:0.001)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertTrue(canvas.rootBackdrop.isHidden); XCTAssertEqual(canvas.rootBackdrop.alphaValue,0)
        XCTAssertFalse(canvas.contentMotionActive)
        canvas.animateFolderClose { canvas.project(rootItems,scope:nil,title:"",searching:false,selection:nil) }
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds:16_000_000)
            XCTAssertTrue(rootScroll.superview === canvas.rootBackdrop)
            XCTAssertTrue(root.tile(at:0) === cell)
        }
        XCTAssertTrue(canvas.content === root);XCTAssertTrue(canvas.scroll === rootScroll)
        XCTAssertFalse(canvas.rootBackdrop.isHidden);XCTAssertEqual(canvas.rootBackdrop.alphaValue,1)
    }
    @MainActor func testSearchInsideFolderDoesNotRevealRetainedRootBehindResults() {
        let (panel,canvas) = fixture();defer { panel.contentView = nil }
        let roots = canvas.items
        canvas.project(Array(roots.prefix(8)),scope:"folder:f",title:"F",searching:false,selection:nil)
        canvas.project(Array(roots.suffix(3)),scope:"folder:f",title:"F",searching:true,selection:nil)
        XCTAssertTrue(canvas.rootBackdrop.isHidden)
        XCTAssertFalse(canvas.scroll.isHidden)
        canvas.project(roots,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertFalse(canvas.rootBackdrop.isHidden)
    }
    @MainActor func testDragArtworkSurvivesScopeReplacementAndEveryLandingFrame() async throws {
        let (panel,canvas) = fixture();defer { panel.orderOut(nil);panel.contentView = nil }
        panel.orderFrontRegardless()
        let roots = canvas.items
        let child = ShelfTileContent(id:"child",name:"Child",detail:"",folder:false,available:true,artwork:[artwork()])
        canvas.project([child],scope:"folder:f",title:"F",searching:false,selection:nil)
        canvas.draggingProjection = true
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        canvas.startLift(tile:tile,point:NSPoint(x:500,y:350))
        let image = canvas.liftLayer.contents as AnyObject?
        canvas.project(roots,scope:nil,title:"",searching:false,selection:nil)
        canvas.moveLift(to:NSPoint(x:700,y:420))
        XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
        XCTAssertTrue(canvas.liftLayer.contents as AnyObject? === image)
        canvas.dragValid = { _,_ in true }
        canvas.endDrag = {
            canvas.draggingProjection = false
            canvas.project([child]+roots,scope:nil,title:"",searching:false,selection:nil)
        }
        canvas.nativeDragSource(id:"child",nonce:UUID()).finished()
        var movingFrames = 0, landedFrames = 0
        var positions: [CGPoint] = []
        for _ in 0..<35 {
            try await Task.sleep(nanoseconds:16_000_000)
            if canvas.dragLiftID != nil {
                movingFrames += 1
                XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
                XCTAssertTrue(canvas.liftOverlay.superview === canvas)
                XCTAssertFalse(canvas.liftOverlay.isHidden)
                XCTAssertEqual(canvas.liftLayer.presentation()?.opacity ?? canvas.liftLayer.opacity,1)
                XCTAssertNotNil(canvas.liftLayer.contents)
                if let presentation = canvas.liftLayer.presentation() { positions.append(presentation.position) }
            } else {
                landedFrames += 1
                let target = try XCTUnwrap(canvas.content.tile(at:0))
                XCTAssertEqual(target.content?.id,"child")
                XCTAssertEqual(target.layer?.presentation()?.opacity ?? Float(target.alphaValue),1)
                XCTAssertEqual(target.visual.motion.opacity(at:CACurrentMediaTime()),1)
                XCTAssertNil(target.layer?.animation(forKey:"shelf-caption"))
            }
        }
        XCTAssertGreaterThan(movingFrames,3);XCTAssertGreaterThan(landedFrames,3)
        XCTAssertGreaterThan(Set(positions.map { Int($0.x) }).count,3,"The released artwork must travel continuously, not disappear and reappear")
    }

}
