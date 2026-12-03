import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar
@testable import GenieWarpMesh

@MainActor final class ShelfGlassGenieTests: XCTestCase {
    func testSettlingKeepsTheMainNativeGlassInstance() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = ShelfGenieSurface(frame:CGRect(x:0,y:0,width:1000,height:800))
        let panel = ShelfPanel(contentRect:surface.frame,styleMask:[.borderless],backing:.buffered,defer:false)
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
        XCTAssertTrue(canvas.modePicker.nativeTabs.isHidden)
        XCTAssertTrue(canvas.modePicker.buttons.allSatisfy { !$0.isHidden })
        surface.presentNativeMaterials({ path in
            var scale = CGAffineTransform(scaleX:0.5,y:0.5)
            return path.copy(using:&scale)!
        },visible:true)
        surface.settled()
        XCTAssertTrue(surface.nativeBackdrop === before)
        XCTAssertFalse(canvas.modePicker.nativeTabs.isHidden)
        let frame = before.frame
        XCTAssertEqual(frame.minX,82,accuracy:0.001); XCTAssertEqual(frame.minY,168,accuracy:0.001)
        XCTAssertEqual(frame.width,800,accuracy:0.001); XCTAssertEqual(frame.height,540,accuracy:0.001)
        XCTAssertFalse(canvas.material.backdropVisible,"Do not switch back to a different native material at the endpoint")
        surface.detach()
        XCTAssertTrue(host.softShadow.superlayer === host.layer)
        XCTAssertTrue(canvas.material.backdropVisible)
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
                let actual = panel.convertToScreen(backing.convert(backing.bounds,to:nil))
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
            }
            try await Task.sleep(for:.milliseconds(800))
            XCTAssertFalse(portal.occupied)
        }
        try await portal.stop()
    }

    func testPresentationReversalPreservesSearchBookmark() {
        var intent = ShelfIntent(); intent.start(); intent.toggle(display:1)
        intent.folder = "folder"; intent.page = 2; intent.focus = "app"
        intent.search("Maps"); intent.dismiss(immediate:false)
        intent.toggle(display:1,preservingContent:true)
        XCTAssertEqual(intent.query,"Maps")
        intent.search("")
        XCTAssertEqual(intent.folder,"folder"); XCTAssertEqual(intent.page,2); XCTAssertEqual(intent.focus,"app")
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

    func testGlassPortalRestoresNativeControlsAtRestAndAfterInterruption() async throws {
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
            XCTAssertTrue(canvas.settingsButton.isBordered)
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
            XCTAssertFalse(try XCTUnwrap(portal.canvas).settingsButton.isBordered)
            try await Task.sleep(for:.milliseconds(650))
            XCTAssertTrue(try XCTUnwrap(portal.canvas).settingsButton.isBordered)
            portal.dismiss(.settings)
        }
        portal.configure(.init(),alignment:.center,animation:.genie,style:style)
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(for:.milliseconds(80))
        let canvas = try XCTUnwrap(portal.canvas)
        canvas.focusSearch()
        let editor = try XCTUnwrap(canvas.search.currentEditor())
        editor.insertText("Maps")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertFalse(portal.genieAnimating)
        XCTAssertTrue(canvas.searching); XCTAssertEqual(canvas.search.stringValue,"Maps")
        XCTAssertTrue(canvas.search.currentEditor() === editor)
        editor.insertText(" Test")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(canvas.search.stringValue,"Maps Test")
        XCTAssertTrue(canvas.search.currentEditor() === editor)
        XCTAssertTrue(canvas.settingsButton.isBordered)
        XCTAssertFalse(canvas.material.backdropVisible)
        portal.dismiss(.escape)
        try await Task.sleep(for:.milliseconds(80))
        let searchedPose = portal.revealProgress
        portal.toggle(at:anchor,on:screen,style:style)
        XCTAssertEqual(portal.revealProgress,searchedPose,accuracy:0.000001)
        XCTAssertEqual(portal.intent.query,"Maps Test")
        XCTAssertEqual(canvas.search.stringValue,portal.intent.query)
        try await Task.sleep(for:.milliseconds(650))
        portal.dismiss(.settings)
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(for:.milliseconds(80))
        portal.configure(.init(),alignment:.center,animation:.softFocusFast,style:.init())
        XCTAssertFalse(try XCTUnwrap(portal.canvas).settingsButton.isBordered)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(650))
        XCTAssertFalse(try XCTUnwrap(portal.canvas).settingsButton.isBordered)
        XCTAssertTrue(portal.panel?.contentView is ShelfRevealHost)
        try await portal.stop()
    }
}
