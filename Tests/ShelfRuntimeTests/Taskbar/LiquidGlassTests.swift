import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class LiquidGlassTests: XCTestCase {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    func testFolderGlassTransformReversalAndMaterialSwitchRestoreRoot() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.nine)
        let apps = (0..<12).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        canvas.style(.init(renderingMode:.liquidGlass))
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        let root = canvas.content
        let tile = try XCTUnwrap(root.tile(at:0))
        @discardableResult func open() throws -> NSRect {
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            let frame = canvas.folderSurface.frame
            canvas.animateScopeChange()
            return frame
        }
        func close() {
            canvas.animateFolderClose(badgeText: nil) { canvas.project([folder],scope:nil,title:"",searching:false,selection:nil) }
        }
        canvas.escape = { close() }
        // Includes the stationary Reduce Motion route when the system enables it.
        for interruption in ["open", "settled", "appearance", "style"] {
            let restingSurfaceFrame = try open()
            XCTAssertTrue(canvas.contentMotionActive)
            XCTAssertEqual(restingSurfaceFrame,canvas.folderFrame)
            XCTAssertEqual(canvas.folderSurface.frame,canvas.folderFrame)
            XCTAssertFalse(canvas.folderSurface.masksOutlineExternally)
            XCTAssertNil(canvas.folderSurface.layer?.mask)
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.folderSurface.layer).transform))
            XCTAssertFalse(canvas.rootBackdrop.layer?.shouldRasterize ?? true)
            XCTAssertNotNil(canvas.rootBackdrop.layer?.animation(forKey:"shelf-root-retreat"))
            XCTAssertTrue(tile.morphArtworkHidden || ShelfInteractionMotion.reduced,"Calibrated Glass must conceal source artwork inside one continuous moving card")
            if !ShelfInteractionMotion.reduced {
                XCTAssertTrue(canvas.folderSurface.isHidden)
                let morph = try XCTUnwrap(canvas.folderMorph)
                XCTAssertTrue(morph.overlay.superview === canvas)
                XCTAssertTrue(morph.glassPlate.superlayer === morph.overlay.layer)
                XCTAssertNotNil(morph.glassPlate.contents)
                XCTAssertTrue(morph.glassPlate.animation(forKey:"shelf-folder-bounds") is CAKeyframeAnimation)
                XCTAssertTrue(morph.glassPlate.animation(forKey:"shelf-folder-position") is CAKeyframeAnimation)
                let clip = try XCTUnwrap(canvas.folderForegroundClip.layer?.mask?.animation(forKey:"shelf-folder-path") as? CAKeyframeAnimation)
                let paths = try XCTUnwrap(clip.values as? [CGPath])
                XCTAssertEqual(paths.first,tile.folderContour.path(in:morph.anchor))
                XCTAssertNotNil(morph.sourcePreviewLayer.contents,"The concealed source preview must dissolve inside the single calibrated Glass card")
            }
            if interruption == "open" {
                let escape = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53))
                try await Task.sleep(for:.milliseconds(60))
                let morph = try XCTUnwrap(canvas.folderMorph)
                let progress = morph.displayedProgress()
                XCTAssertGreaterThan(progress,0)
                XCTAssertTrue(canvas.key(escape))
                if !ShelfInteractionMotion.reduced {
                    XCTAssertTrue(canvas.closingFolder)
                    let closeMorph = try XCTUnwrap(canvas.folderMorph)
                    let boundsAnim = try XCTUnwrap(closeMorph.glassPlate.animation(forKey:"shelf-folder-bounds") as? CAKeyframeAnimation)
                    let firstSize = try XCTUnwrap((boundsAnim.values?.first as? NSValue)?.rectValue.size)
                    let expectedSize = closeMorph.outline(progress).size
                    XCTAssertEqual(firstSize.width,expectedSize.width+2*closeMorph.glassPlatePad,accuracy:2.0)
                    XCTAssertEqual(firstSize.height,expectedSize.height+2*closeMorph.glassPlatePad,accuracy:2.0)
                }
            } else {
                try await Task.sleep(for:.milliseconds(440))
                XCTAssertFalse(canvas.contentMotionActive)
                XCTAssertFalse(canvas.bodyInputBlocked)
                XCTAssertFalse(canvas.folderSurface.isHidden)
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.folderSurface.layer).transform))
                XCTAssertEqual(canvas.folderSurface.frame,canvas.folderFrame)
                if interruption == "settled" {
                    let outsidePoint = NSPoint(x:max(1,canvas.folderFrame.minX/2),y:canvas.folderFrame.midY)
                    XCTAssertTrue(canvas.hitTest(outsidePoint) === canvas,"Outside clicks must dismiss through canvas")
                }
                if interruption == "appearance" {
                    canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
                    XCTAssertFalse(canvas.contentMotionActive)
                    XCTAssertNil(canvas.folderMorph?.overlay.superview)
                }
                if interruption == "style" {
                    // Switch both ways during another opening, without its stale completion.
                    close(); try await Task.sleep(for:.milliseconds(380)); try open()
                    canvas.style(.init(renderingMode:.normal))
                    XCTAssertFalse(canvas.contentMotionActive)
                    XCTAssertFalse(canvas.folderSurface.usesLiquidGlass)
                    XCTAssertFalse(canvas.rootBackdrop.layer?.shouldRasterize ?? true)
                    XCTAssertNil(canvas.folderMorph?.overlay.superview)
                    let normalOpacity = try XCTUnwrap(canvas.folderSurface.layer).opacity
                    close()
                    XCTAssertEqual(try XCTUnwrap(canvas.folderSurface.layer).opacity,normalOpacity,"Old Glass cleanup cannot overwrite the Normal resting alpha")
                    try await Task.sleep(for:.milliseconds(380)); try open()
                    canvas.style(.init(renderingMode:.liquidGlass))
                    XCTAssertFalse(canvas.contentMotionActive)
                    XCTAssertTrue(canvas.folderSurface.usesLiquidGlass)
                    XCTAssertNil(canvas.folderMorph?.overlay.superview)
                }
                close()
                if interruption == "settled", !ShelfInteractionMotion.reduced {
                    XCTAssertTrue(tile.morphArtworkHidden)
                    XCTAssertTrue(canvas.folderSurface.isHidden)
                    XCTAssertNotNil(canvas.folderMorph?.glassPlate.animation(forKey:"shelf-folder-bounds"))
                }
            }
            try await Task.sleep(for:.milliseconds(380))
            XCTAssertFalse(canvas.contentMotionActive)
            XCTAssertNil(canvas.folderMorph)
            XCTAssertFalse(canvas.rootBackdrop.layer?.shouldRasterize ?? true)
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.folderSurface.layer).transform))
            XCTAssertFalse(tile.morphArtworkHidden)
            XCTAssertFalse(canvas.rootBackdrop.isHidden)
        }
    }

    func testFolderDragOmitsOpticsImmediatelyAndRestoresWithoutFade() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(renderingMode:.liquidGlass))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:100,height:120))
        tile.configure(.init(id:"folder:test",name:"Tools",detail:"",folder:true,available:true),canvas:canvas)
        let motion = tile.visual.motion
        func plate(_ time:Double) -> CGPath? {
            ShelfOpticalGeometry.plate(state:tile.visual.state,motion:motion,origin:.zero,viewport:nil,time:time)
        }
        let badge = ShelfRemovalBadgeState.Value(visible:true,glass:true,frame:CGRect(x:0,y:0,width:24,height:24))
        func removal(_ time:Double) -> ShelfBadgePaths? {
            ShelfOpticalGeometry.badge(value:badge,motion:motion,origin:.zero,viewport:nil,time:time)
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
        let beforeMove = carrier.frame.origin
        canvas.moveLift(to:NSPoint(x:340,y:260))
        XCTAssertEqual(carrier.frame.origin.x-beforeMove.x,120,accuracy:0.5)
        XCTAssertEqual(carrier.frame.origin.y-beforeMove.y,80,accuracy:0.5)
        // AppKit layout and display passes must never reset origin to (0, 0).
        canvas.needsLayout = true
        carrier.needsDisplay = true
        window.layoutIfNeeded()
        window.displayIfNeeded()
        XCTAssertEqual(carrier.frame.origin.x-beforeMove.x,120,accuracy:0.5)
        XCTAssertEqual(carrier.frame.origin.y-beforeMove.y,80,accuracy:0.5)
        let carrierLayer = try XCTUnwrap(carrier.layer)
        XCTAssertTrue(CATransform3DIsIdentity(carrierLayer.transform))
        canvas.finishLiftImmediately()
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertNil(carrier.superview)

        // Settling a projected Liquid Glass folder back onto its grid cell preserves resting shadow continuity and tears down synchronously.
        let projectedFolder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.nine)
        canvas.project([projectedFolder],scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        let glassTile = try XCTUnwrap(canvas.content.tile(at:0))
        canvas.dragValid = { id, _ in id == projectedFolder.id }
        let glassSource = canvas.nativeDragSource(id:projectedFolder.id,nonce:UUID())
        canvas.dragGrabOffset = NSPoint(x:glassTile.artworkFrame.midX,y:glassTile.artworkFrame.midY)
        canvas.startLift(tile:glassTile,point:NSPoint(x:220,y:180))
        let settleCarrier = try XCTUnwrap(canvas.glassLiftView)
        canvas.moveLift(to:NSPoint(x:320,y:240))
        glassSource.finished()
        XCTAssertTrue(canvas.glassLiftView === settleCarrier)
        XCTAssertTrue(settleCarrier.restingShadowState.value.visible)
        XCTAssertTrue(settleCarrier.restingShadowState.value.tileLarge)
        XCTAssertFalse(settleCarrier.restingShadowHost.isHidden)
        XCTAssertEqual(settleCarrier.restingShadowHost.alphaValue,1,accuracy:0.001)
        if !ShelfInteractionMotion.reduced {
            XCTAssertNotNil(settleCarrier.restingShadowHost.layer?.animation(forKey:"shelf-opacity"))
        }
        for _ in 0..<50 where canvas.glassLiftView != nil {
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertNil(settleCarrier.superview)
        XCTAssertNil(canvas.dragLiftID)
        XCTAssertEqual(glassTile.visual.motion.opacity(at:CACurrentMediaTime()),1)
        XCTAssertNotNil(ShelfOpticalGeometry.plate(state:glassTile.visual.state,motion:glassTile.visual.motion,origin:.zero,viewport:nil,time:CACurrentMediaTime()))

        // Regular apps and Normal-mode folders stay on the bitmap liftLayer path, with Normal folder settle preserving resting shadow.
        let appTile = ShelfTile(frame:NSRect(x:120,y:0,width:100,height:120))
        appTile.configure(.init(id:"app:test",name:"App",detail:"",folder:false,available:true),canvas:canvas)
        canvas.content.addSubview(appTile)
        canvas.startLift(tile:appTile,point:NSPoint(x:200,y:160))
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
        canvas.finishLiftImmediately()

        canvas.style(.init(renderingMode:.normal))
        canvas.project([projectedFolder],scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        let normalTile = try XCTUnwrap(canvas.content.tile(at:0))
        let normalSource = canvas.nativeDragSource(id:projectedFolder.id,nonce:UUID())
        canvas.dragGrabOffset = NSPoint(x:normalTile.artworkFrame.midX,y:normalTile.artworkFrame.midY)
        canvas.startLift(tile:normalTile,point:NSPoint(x:200,y:160))
        XCTAssertNil(canvas.glassLiftView)
        XCTAssertTrue(canvas.liftLayer.superlayer === canvas.liftOverlay.layer)
        normalSource.finished()
        XCTAssertTrue(canvas.liftRestingShadowLayer.superlayer === canvas.liftLayer)
        XCTAssertGreaterThan(canvas.liftRestingShadowLayer.opacity,0)
        if !ShelfInteractionMotion.reduced {
            XCTAssertNotNil(canvas.liftRestingShadowLayer.animation(forKey:"shelf-opacity"))
        }
        for _ in 0..<50 where canvas.liftLayer.superlayer != nil {
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertNil(canvas.liftLayer.superlayer)
        XCTAssertNil(canvas.liftRestingShadowLayer.superlayer)
        XCTAssertNil(canvas.dragLiftID)
        XCTAssertEqual(normalTile.visual.motion.opacity(at:CACurrentMediaTime()),1)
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
        XCTAssertTrue(canvas.settingsButton.subviews.first?.isHidden == true,"Header action shadow host must stay hidden in Normal mode")
        try await portal.stop()
    }

    func testGenieCalibratedControlsFollowAnimationModeAndPressTransform() async throws {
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
        let canvas = try XCTUnwrap(portal.canvas)
        let panel = try XCTUnwrap(portal.panel)
        try await Task.sleep(nanoseconds:550_000_000)

        XCTAssertTrue(canvas.calibratedGlassControls)
        XCTAssertFalse(canvas.material.calibratedGlass)
        XCTAssertTrue(canvas.search.calibratedGlass)
        XCTAssertTrue(canvas.modePicker.calibratedGlass)

        let appTile = ShelfTileContent(id:"app:0",name:"Alpha",detail:"",folder:false,available:true)
        canvas.removalKind = { _ in .ordinary }
        canvas.project([appTile],scope:nil,title:"",searching:false,selection:appTile.id)
        canvas.setEditingApps(true)
        canvas.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        XCTAssertTrue(tile.removeButton.calibratedGlass)

        // Switching to Soft Focus Fast restores native live .glassEffect on interior controls.
        portal.configure(.init(),alignment:.center,animation:.softFocusFast,style:.init(renderingMode:.liquidGlass))
        canvas.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        XCTAssertFalse(canvas.calibratedGlassControls)
        XCTAssertFalse(canvas.search.calibratedGlass)
        XCTAssertFalse(canvas.modePicker.calibratedGlass)
        XCTAssertFalse(canvas.settingsButton.calibratedGlass)
        XCTAssertFalse(canvas.letterIndex.markerSurface.calibratedGlass)
        XCTAssertFalse(tile.removeButton.calibratedGlass)

        // Switching back to Genie Fast restores calibrated controls cleanly.
        portal.configure(.init(),alignment:.center,animation:.genieFast,style:.init(renderingMode:.liquidGlass))
        XCTAssertTrue(canvas.calibratedGlassControls)
        XCTAssertTrue(canvas.search.calibratedGlass)
        XCTAssertTrue(tile.removeButton.calibratedGlass)

        // Pointer feedback and I-beam cursor remain suppressed throughout active Genie playback.
        canvas.setGenieMotionActive(true)
        XCTAssertTrue(canvas.search.motionSuppressed)
        XCTAssertTrue(canvas.modePicker.motionSuppressed)
        XCTAssertTrue(canvas.settingsButton.motionSuppressed)
        XCTAssertEqual(canvas.search.desiredCursor(at:CGPoint(x:10,y:10)),NSCursor.arrow)
        canvas.setGenieMotionActive(false)
        XCTAssertFalse(canvas.search.motionSuppressed)
        XCTAssertFalse(canvas.modePicker.motionSuppressed)
        XCTAssertFalse(canvas.settingsButton.motionSuppressed)

        portal.configure(.init(),alignment:.center,animation:.genie,style:.init())
        XCTAssertTrue(canvas.settingsButton.subviews.first?.isHidden == true,"Header action shadow host must stay hidden in Normal mode")
        try await portal.stop()
    }
}
