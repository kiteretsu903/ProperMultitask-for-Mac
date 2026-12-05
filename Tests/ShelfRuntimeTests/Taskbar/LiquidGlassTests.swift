import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class LiquidGlassTests: XCTestCase {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    func testFolderDragOmitsOpticsImmediatelyAndRestoresWithoutFade() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(renderingMode:.liquidGlass))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:100,height:120))
        tile.configure(.init(id:"folder:test",name:"Tools",detail:"",folder:true,available:true),canvas:canvas)
        let motion = tile.visual.motion
        func plate(_ time:Double) -> CGPath? {
            ShelfOpticalGeometry.plate(state:tile.visual.state,motion:motion,warp:nil,origin:.zero,viewport:nil,time:time)
        }
        let badge = ShelfRemovalBadgeState.Value(visible:true,glass:true,frame:CGRect(x:0,y:0,width:24,height:24))
        func removal(_ time:Double) -> ShelfBadgePaths? {
            ShelfOpticalGeometry.badge(value:badge,motion:motion,warp:nil,origin:.zero,viewport:nil,time:time)
        }
        let time = CACurrentMediaTime()
        let resting = try XCTUnwrap(plate(time)).boundingBoxOfPath
        XCTAssertNotNil(removal(time))
        tile.setDragConcealed(true)
        XCTAssertGreaterThan(motion.opacity(at:time),0.99,"The first lift frame still has outgoing foreground opacity")
        XCTAssertNil(plate(time),"Glass must disappear as soon as concealment starts")
        XCTAssertNil(removal(time))
        tile.setDragConcealed(false,animated:false)
        XCTAssertEqual(motion.opacity(at:time),1)
        XCTAssertEqual(try XCTUnwrap(plate(time)).boundingBoxOfPath,resting)
        XCTAssertNotNil(removal(time))

        // A visible merge target and its reflow keep their transformed plate.
        tile.folderTarget = true
        tile.visual.feedback(tile:tile,animated:false)
        motion.setOffset(CGSize(width:20,height:10),animated:true,at:time)
        let moving = try XCTUnwrap(plate(time+0.1)).boundingBoxOfPath
        if !ShelfInteractionMotion.reduced { XCTAssertGreaterThan(moving.width,resting.width) }
        XCTAssertGreaterThan(moving.midX,resting.midX)
        tile.visual.setArtworkHidden(true)
        XCTAssertNil(plate(time+0.1),"Folder morph owns the hidden artwork")
        tile.visual.setArtworkHidden(false)
        XCTAssertNotNil(plate(time+0.1))

        // Lifting a Liquid Glass folder mounts a live glass lift carrier in liftOverlay.
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = canvas
        canvas.content.addSubview(tile)
        canvas.dragGrabOffset = NSPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY)
        canvas.startLift(tile:tile,point:NSPoint(x:220,y:180))
        let carrier = try XCTUnwrap(canvas.glassLiftView)
        XCTAssertTrue(carrier.superview === canvas.liftOverlay)
        XCTAssertNil(canvas.liftLayer.superlayer,"Glass folder lift must not mount the flat bitmap liftLayer")
        XCTAssertEqual(carrier.cardSize.width,tile.artworkFrame.width,accuracy:0.5)
        XCTAssertEqual(carrier.cardSize.height,tile.artworkFrame.height,accuracy:0.5)
        let expectedLiftScale: CGFloat = ShelfInteractionMotion.reduced ? 1 : 1.05
        let beforeMove = carrier.frame.origin
        canvas.moveLift(to:NSPoint(x:340,y:260))
        XCTAssertEqual(carrier.frame.origin.x-beforeMove.x,120,accuracy:0.5)
        XCTAssertEqual(carrier.frame.origin.y-beforeMove.y,80,accuracy:0.5)
        // AppKit layout and display passes must never reset origin to (0, 0) or scale back to 1.0.
        canvas.needsLayout = true
        carrier.needsDisplay = true
        window.layoutIfNeeded()
        window.displayIfNeeded()
        XCTAssertEqual(carrier.frame.origin.x-beforeMove.x,120,accuracy:0.5)
        XCTAssertEqual(carrier.frame.origin.y-beforeMove.y,80,accuracy:0.5)
        let carrierLayer = try XCTUnwrap(carrier.layer)
        XCTAssertTrue(CATransform3DIsIdentity(carrierLayer.transform))
        XCTAssertEqual(carrierLayer.sublayerTransform.m11,expectedLiftScale,accuracy:0.001)
        XCTAssertEqual(carrierLayer.sublayerTransform.m22,expectedLiftScale,accuracy:0.001)
        canvas.finishLiftImmediately()
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertNil(carrier.superview)

        // Regular apps and Normal-mode folders stay on the bitmap liftLayer path.
        let appTile = ShelfTile(frame:NSRect(x:120,y:0,width:100,height:120))
        appTile.configure(.init(id:"app:test",name:"App",detail:"",folder:false,available:true),canvas:canvas)
        canvas.content.addSubview(appTile)
        canvas.startLift(tile:appTile,point:NSPoint(x:200,y:160))
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
        canvas.finishLiftImmediately()

        canvas.style(.init(renderingMode:.normal))
        tile.configure(.init(id:"folder:test",name:"Tools",detail:"",folder:true,available:true),canvas:canvas)
        canvas.startLift(tile:tile,point:NSPoint(x:200,y:160))
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
        canvas.finishLiftImmediately()
    }

    func testHeaderControlsShareHeightAndOnlyGlassShowsOuterShadows() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        var modes: [SurfaceRenderingMode] = [.normal]
        if #available(macOS 26.0, *) { modes += [.liquidGlass,.normal] }
        for mode in modes {
            canvas.style(.init(renderingMode:mode))
            canvas.needsLayout = true
            canvas.layoutSubtreeIfNeeded()
            let actions = [canvas.settingsButton,canvas.categoryManagerButton,canvas.densityPicker,canvas.letterButton]
            let controls: [NSView] = actions + [canvas.search,canvas.modePicker]
            for control in controls {
                XCTAssertEqual(control.frame.height,36,"\(mode): \(type(of:control))")
                XCTAssertEqual(control.frame.minY,canvas.search.frame.minY)
            }
            for circle in [canvas.settingsButton,canvas.categoryManagerButton,canvas.densityPicker] {
                XCTAssertEqual(circle.frame.width,36)
            }
            XCTAssertEqual(canvas.letterButton.frame.width,54)
            let shadows = actions.map(\.retainedGlassShadowHost) + [
                try XCTUnwrap(canvas.search.optics.retainedGlassShadowHost),
                canvas.modePicker.retainedGlassShadowHost
            ]
            for shadow in shadows {
                XCTAssertEqual(shadow.isHidden,mode == .normal,"\(mode) header shadow visibility")
            }
        }
    }

    func testPortalSwitchDuringGenieAndHiddenReuseUpdatesAllRetainedMaterial() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        defer { try? FileManager.default.removeItem(at:dir) }
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init(renderingMode:.liquidGlass))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"genieCoreAnimation")
        let canvas = try XCTUnwrap(portal.canvas), panel = try XCTUnwrap(portal.panel)
        try await Task.sleep(nanoseconds:120_000_000)
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init())
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(portal.panel === panel)
        let surfaces = descendants(try XCTUnwrap(panel.contentView)).compactMap { $0 as? MaterialSurface }
        XCTAssertFalse(surfaces.isEmpty); XCTAssertTrue(surfaces.allSatisfy { !$0.usesLiquidGlass })
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(panel.isVisible); XCTAssertFalse(portal.presentationAnimating)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:550_000_000)
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init(renderingMode:.liquidGlass))
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(canvas.material.usesLiquidGlass)
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init())
        try await portal.stop()
    }
}
