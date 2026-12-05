import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class LiquidGlassTests: XCTestCase {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    func testTaskbarGlassUsesDisplayCoordinatesAcrossSizesAndModeChanges() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let button = TaskButton()
        button.text = "Window"; button.count = 12
        for size in TaskbarSize.allCases {
            button.frame = NSRect(x:0,y:0,width:164*size.scale,height:32*size.scale)
            for mode in [SurfaceRenderingMode.normal,.liquidGlass,.normal,.liquidGlass] {
                button.applyStyle(.init(layout:.floating,size:size,renderingMode:mode))
                let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
                let value = try XCTUnwrap(surface.presentation)
                XCTAssertEqual(surface.frame,button.bounds)
                XCTAssertEqual(value.geometry.size,button.bounds.size)
                XCTAssertEqual(value.geometry.titleFont,12*size.textCompensation*size.scale,accuracy:0.001)
                XCTAssertEqual(value.geometry.badge.width,TaskbarControlGeometry.countWidth(12,fontScale:size.textCompensation)*size.scale,accuracy:0.001)
                XCTAssertLessThanOrEqual(value.geometry.title.maxX,value.geometry.badge.minX)
                XCTAssertLessThanOrEqual(value.geometry.badge.maxX,surface.bounds.maxX)

            }
        }
    }

    func testOptInUsesFreshPreferenceAndPreservesNormalAppearance() {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.glass-settings."+UUID().uuidString
        let s = Settings(suite:suite)
        defer { s.defaults.removePersistentDomain(forName:suite) }
        s.theme = "white"; s.shelfAppearance = .dark; s.backgroundOpacity = 0.37
        s.shelfAnimation = .genieFast
        XCTAssertEqual(s.renderingMode,.normal)
        let model = SettingsPanelModel(settings:s)
        model.refresh(); let revision = model.revision
        model.binding(\Settings.liquidGlassEnabled).wrappedValue = true
        XCTAssertEqual(Settings(suite:suite).renderingMode,.liquidGlass)
        XCTAssertGreaterThan(model.revision,revision)
        XCTAssertEqual(s.style.tintColor.alphaComponent,0.37,accuracy:0.001)
        XCTAssertEqual(s.style.appearance?.name,.aqua)
        XCTAssertEqual(s.shelfAnimation,.softFocusFast)
        model.binding(\Settings.theme).wrappedValue = "black"
        XCTAssertEqual(s.style.appearance?.name,.darkAqua); XCTAssertTrue(s.style.dark)
        model.binding(\Settings.theme).wrappedValue = "white"
        XCTAssertEqual(s.style.appearance?.name,.aqua); XCTAssertFalse(s.style.dark)
        XCTAssertEqual(s.style.tintColor.alphaComponent,0.37,accuracy:0.001)
        model.binding(\Settings.theme).wrappedValue = "system"
        XCTAssertNil(s.style.appearance)
        XCTAssertNil(s.defaults.object(forKey:"glassAppearance"))
        model.binding(\Settings.theme).wrappedValue = "white"
        model.binding(\Settings.liquidGlassEnabled).wrappedValue = false
        XCTAssertEqual(s.style.tintOpacity,0.37)
        XCTAssertEqual(s.theme,"white"); XCTAssertEqual(s.shelfAppearance,.dark)
        XCTAssertEqual(s.shelfAnimation,.genieFast)
        XCTAssertEqual(s.style.tintColor.alphaComponent,0.37,accuracy:0.001)
        s.defaults.set("unknown",forKey:"surfaceRenderingMode")
        XCTAssertEqual(s.renderingMode,.normal)
    }

    func testAppearanceSelectionsAreSharedAcrossModesAndKeepPanelIndependent() {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.shared-appearance."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:settings)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        for (theme,panelMode) in [("white",ShelfAppearance.dark),("black",.light),("system",.system)] {
            model.binding(\Settings.theme).wrappedValue = theme
            model.binding(\Settings.shelfAppearance).wrappedValue = panelMode
            for glass in [false,true,false,true] {
                model.binding(\Settings.liquidGlassEnabled).wrappedValue = glass
                XCTAssertEqual(settings.theme,theme)
                XCTAssertEqual(settings.shelfAppearance,panelMode)
                canvas.style(settings.style,appearance:settings.shelfAppearance)
                let expected:NSAppearance.Name? = panelMode == .system ? nil : (panelMode == .dark ? .darkAqua : .aqua)
                XCTAssertEqual(canvas.appearance?.name,expected)
                if glass && theme == "system" { XCTAssertNil(settings.style.appearance) }
                else { XCTAssertEqual(settings.style.appearance?.name,settings.dark ? .darkAqua : .aqua) }
            }
        }
        model.binding(\Settings.theme).wrappedValue = "black"
        model.binding(\Settings.shelfAppearance).wrappedValue = .light
        model.binding(\Settings.liquidGlassEnabled).wrappedValue = false
        XCTAssertEqual(settings.theme,"black"); XCTAssertEqual(settings.shelfAppearance,.light)
        XCTAssertNil(settings.defaults.object(forKey:"glassAppearance"))
    }

    func testFolderMaterialSwitchPreservesPageHostsContourAndHitTarget() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        for size in ShelfFolderSize.allCases {
            canvas.style(.init())
            canvas.project([.init(id:"folder",name:"Folder",detail:"",folder:true,available:true,artwork:[ShelfTileContent.placeholder],size:size)],scope:nil,title:"",searching:false,selection:nil)
            canvas.content.prepareForDisplay()
            let tile = try XCTUnwrap(canvas.content.tile(at:0))
            let original = tile.visual.plateOutline, hosts = canvas.content.hostingViewIdentities
            XCTAssertFalse(hosts.isEmpty)
            canvas.style(.init(renderingMode:.liquidGlass)); canvas.content.prepareForDisplay()
            XCTAssertTrue(tile.visual.face?.glass == true)
            XCTAssertFalse(tile.visual.normalPlateVisible)
            XCTAssertEqual(canvas.content.hostingViewIdentities,hosts)
            XCTAssertEqual(tile.target(at:CGPoint(x:2,y:2)),"folder")
            canvas.style(.init()); canvas.content.prepareForDisplay()
            XCTAssertEqual(tile.visual.plateOutline,original)
            XCTAssertEqual(canvas.content.hostingViewIdentities,hosts)
            XCTAssertTrue(tile.visual.normalPlateVisible)
            canvas.style(.init(renderingMode:.liquidGlass))
            XCTAssertTrue(tile.visual.face?.glass == true)
            if size == .nine { XCTAssertEqual(tile.visual.previews.count,2) }
        }
    }

    func testMaterialSwitchKeepsContentHitVisibilityAndGeometry() throws {
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:164,height:32))
        let search = NSSearchField(frame:NSRect(x:10,y:4,width:140,height:24));surface.addContent(search)
        let parent = try XCTUnwrap(search.superview)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass,.normal] {
            surface.renderingMode = mode
            for width:CGFloat in [164,260,180] {
                surface.frame.size.width = width;surface.setShape(radius:18)
                XCTAssertTrue(search.superview === parent)
                XCTAssertTrue(surface.hitTest(NSPoint(x:60,y:16)) === search)
                XCTAssertTrue(surface.genieOpticalOutline.contains(NSPoint(x:width/2,y:16)))
                surface.setBackdropVisible(false);XCTAssertFalse(surface.backdropVisible)
                surface.setBackdropVisible(true);XCTAssertTrue(surface.backdropVisible)
                surface.tintColor = NSColor.white.withAlphaComponent(0.37)
                XCTAssertEqual(search.alphaValue,1)
            }
        }
    }

    func testGlassHeaderUsesCircularControlsAndPersistentModeOpticsAndRestoresNormalGeometry() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.project([],scope:nil,title:"",searching:false,selection:nil)
        let original = canvas.settingsButton.frame
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let search = canvas.search
        for button in [canvas.settingsButton,canvas.densityPicker] {
            XCTAssertTrue(button.usesLiquidGlass)
            XCTAssertEqual(button.faceFrame,button.bounds)
            XCTAssertEqual(button.frame.width,button.frame.height)
        }
        XCTAssertEqual(canvas.settingsButton.frame.height,search.frame.height)
        XCTAssertEqual(canvas.settingsButton.frame.midY,search.frame.midY)
        XCTAssertEqual(canvas.settingsButton.frame.minX-search.frame.maxX,10)
        XCTAssertEqual(search.renderingMode.resolved,.liquidGlass)
        XCTAssertEqual(canvas.folderSurface.tintColor.alphaComponent,0)
        let picker = canvas.modePicker
        let opticalHost = picker.selectionOptics
        let nativeHost = picker.retainedNativeTabsView
        if #available(macOS 27.0,*) {
            XCTAssertTrue(picker.usesNativeGlassTabs)
            XCTAssertNotNil(nativeHost)
            XCTAssertTrue(nativeHost?.superview === picker)
            XCTAssertEqual(nativeHost?.frame,picker.bounds)
        } else {
            XCTAssertTrue(opticalHost.superview === picker)
        }
        XCTAssertEqual(picker.frame.height,search.frame.height)
        var chosen: ShelfBrowseMode?
        picker.changed = { chosen = $0 }
        picker.choose(.categories)
        XCTAssertNil(chosen,"Collection updates must wait until tracking has returned")
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(chosen,.categories)
        if #available(macOS 27.0,*), let segmented = nativeHost as? NSSegmentedControl {
            XCTAssertEqual(segmented.selectedSegment,0)
        }
        picker.select(.list)
        XCTAssertEqual(picker.mode,.list)
        if #available(macOS 27.0,*), let segmented = nativeHost as? NSSegmentedControl {
            XCTAssertEqual(segmented.selectedSegment,2)
        }
        canvas.style(.init(),appearance:.dark)
        XCTAssertTrue(picker.selectionOptics === opticalHost)
        XCTAssertTrue(opticalHost.superview === picker)
        XCTAssertFalse(opticalHost.isHidden)
        if #available(macOS 27.0,*) {
            XCTAssertTrue(picker.retainedNativeTabsView === nativeHost)
            XCTAssertTrue(nativeHost?.isHidden == true)
        }
        XCTAssertFalse(canvas.settingsButton.usesLiquidGlass)
        XCTAssertEqual(canvas.settingsButton.frame,original)
    }

    func testGlassRemainsLiveDuringMeshPreparationAndRestoresNormalCaching() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas)
        let mesh = ShelfGenieSurface()
        let rect = NSRect(x:0,y:0,width:1000,height:720)
        canvas.style(.init(renderingMode:.liquidGlass))
        mesh.prepare(host:host,source:rect,viewport:rect,scale:2)
        XCTAssertNotNil(mesh.nativeBackdrop,"Main Glass plate must stay live outside motionLayer during Genie")
        XCTAssertFalse(mesh.nativeBackdrop?.layer?.shouldRasterize == true)
        XCTAssertTrue(mesh.motionLayer.shouldRasterize,"Idle foreground SDR plane rasterizes under A2-ii Tiered Glass")
        XCTAssertEqual(mesh.backdrop.appearance?.name,.darkAqua)
        mesh.settled()
        XCTAssertFalse(mesh.motionLayer.shouldRasterize,"Settlement disables foreground rasterization")
        mesh.detach()
        canvas.style(.init(),appearance:.dark)
        mesh.prepare(host:host,source:rect,viewport:rect,scale:2)
        XCTAssertTrue(mesh.motionLayer.shouldRasterize)
        canvas.style(.init(renderingMode:.liquidGlass))
        mesh.refreshBackdrop()
        XCTAssertFalse(mesh.motionLayer.shouldRasterize)
        mesh.detach()
    }

    func testGlassScaleKeepsNativeHeaderLiveThroughOpeningAndModeChanges() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas); host.revealStyle = .flatScale
        let seed = NSRect(x:480,y:690,width:32,height:32)
        canvas.style(.init(renderingMode:.liquidGlass))
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.38)
        XCTAssertFalse(descendants(host).contains { $0.layer?.mask === host.outlineMask },"Glass must keep the same unclipped rim during motion and at rest")
        XCTAssertFalse(canvas.layer?.shouldRasterize == true)
        XCTAssertTrue(descendants(host).compactMap { $0 as? MaterialSurface }.allSatisfy(\.usesLiquidGlass))
        canvas.style(.init())
        canvas.style(.init(renderingMode:.liquidGlass))
        XCTAssertFalse(canvas.layer?.shouldRasterize == true)
        XCTAssertFalse(descendants(host).contains { $0.layer?.mask === host.outlineMask })
        XCTAssertTrue(host.settleFlatReveal())
        XCTAssertFalse(descendants(host).contains { $0.layer?.mask === host.outlineMask },"The settled glass rim must not be clipped by the animation mask")
        canvas.style(.init())
        XCTAssertTrue(descendants(host).contains { $0.layer?.mask === host.outlineMask },"Normal restores its existing contour mask")
        host.present(canvas.bounds)
    }

    func testTaskbarLayoutsSwitchWithoutChangingContentOrActionTarget() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        for layout in TaskbarLayout.allCases {
            let button = TaskButton(); button.frame = NSRect(x:0,y:0,width:164,height:32)
            let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:180,height:40),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.contentView?.addSubview(button)
            defer { panel.orderOut(nil) }
            button.text = "Example"; button.count = 3; button.selected = true
            var calls = 0; button.clicked = { calls += 1 }
            for mode in [SurfaceRenderingMode.normal,.liquidGlass,.normal] {
                button.applyStyle(.init(layout:layout,renderingMode:mode))
                let value = try XCTUnwrap(button.controlPresentation)
                XCTAssertEqual(value.style.renderingMode,mode)
                XCTAssertEqual(button.frame.size,NSSize(width:164,height:32))
                XCTAssertEqual(button.text,"Example"); XCTAssertEqual(button.count,3)
                button.activate()
            }
            XCTAssertEqual(calls,3)
        }
    }

    func testShelfModeSwitchPreservesSearchEditorAndRestoresExplicitTheme() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect:NSRect(x:100,y:100,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:panel.frame.size)); panel.contentView = canvas
        defer { panel.makeFirstResponder(nil); panel.contentView = nil }
        canvas.layoutSubtreeIfNeeded(); canvas.focusSearch()
        let editor = try XCTUnwrap(canvas.search.activeEditor)
        editor.insertText("Example")
        for mode in [SurfaceRenderingMode.liquidGlass,.normal,.liquidGlass,.normal] {
            canvas.style(.init(renderingMode:mode),appearance:.light)
            XCTAssertTrue(canvas.search.activeEditor === editor)
            XCTAssertEqual(canvas.search.text,"Example")
            XCTAssertEqual(canvas.material.usesLiquidGlass,mode == .liquidGlass)
            XCTAssertEqual(canvas.folderSurface.usesLiquidGlass,mode == .liquidGlass)
            XCTAssertEqual(canvas.settingsButton.usesLiquidGlass,mode == .liquidGlass)
            XCTAssertEqual(canvas.appearance?.name,.aqua)
        }
    }

    func testSearchExpansionAndReversalKeepEditorAndHeaderGeometryTogetherInBothModes() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        guard !ShelfInteractionMotion.reduced else { throw XCTSkip("Requires enabled system animations") }
        let panel = ShelfPanel(contentRect:NSRect(x:100,y:100,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:panel.frame.size)); panel.contentView = canvas
        panel.makeKeyAndOrderFront(nil)
        defer { panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil }
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            canvas.style(.init(renderingMode:mode))
            canvas.project([],scope:nil,title:"",searching:false,selection:nil)
            try await Task.sleep(nanoseconds:230_000_000)
            canvas.focusSearch()
            let editor = try XCTUnwrap(canvas.search.activeEditor)
            editor.insertText("Example 17"); editor.selectedRange = NSRange(location:8,length:2)
            let surface = try XCTUnwrap(canvas.search)
            let narrow = surface.frame.width
            canvas.project([],scope:nil,title:"",searching:true,selection:nil)
            XCTAssertTrue(canvas.searchHeaderAnimating)
            XCTAssertEqual(surface.frame.width,narrow,"Do not jump native children to the final width before the first pulse")
            try await Task.sleep(nanoseconds:65_000_000)
            let intermediate = surface.frame.width
            XCTAssertGreaterThan(intermediate,narrow)
            XCTAssertTrue(canvas.searchHeaderAnimating)
            XCTAssertEqual(canvas.search.frame.width,intermediate,accuracy:0.001)
            XCTAssertEqual(canvas.settingsButton.frame.minX-surface.frame.maxX,10,accuracy:0.001)
            XCTAssertTrue(canvas.search.activeEditor === editor)
            XCTAssertEqual(editor.selectedRange,NSRange(location:8,length:2))
            canvas.project([],scope:nil,title:"",searching:false,selection:nil)
            XCTAssertEqual(surface.frame.width,intermediate,"Reversing must start at the displayed geometry")
            XCTAssertTrue(canvas.modePicker.isHidden,"Do not restore tabs beneath the still-wide search field")
            try await Task.sleep(nanoseconds:230_000_000)
            XCTAssertFalse(canvas.searchHeaderAnimating)
            XCTAssertFalse(canvas.modePicker.isHidden)
            XCTAssertEqual(surface.frame.width,narrow,accuracy:0.001)
            XCTAssertEqual(canvas.search.text,"Example 17")
            XCTAssertTrue(canvas.search.activeEditor === editor)
            editor.selectAll(nil); editor.insertText("")
        }
    }

    func testSettledPortalModeSwitchKeepsSearchWhenEffectiveAnimationChanges() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        defer { try? FileManager.default.removeItem(at:dir) }
        portal.start()
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init())
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(nanoseconds:650_000_000)
        let canvas = try XCTUnwrap(portal.canvas), panel = try XCTUnwrap(portal.panel)
        canvas.focusSearch()
        let editor = try XCTUnwrap(canvas.search.activeEditor)
        editor.insertText("Example")
        for mode in [SurfaceRenderingMode.liquidGlass,.normal,.liquidGlass] {
            portal.configure(.init(),alignment:.center,animation:mode == .liquidGlass ? .scale : .genie,style:.init(renderingMode:mode))
            XCTAssertTrue(panel.isVisible); XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(portal.canvas === canvas)
            XCTAssertTrue(canvas.search.activeEditor === editor)
            XCTAssertEqual(canvas.search.text,"Example")
        }
        try await portal.stop()
    }

    func testVisiblePreviewRestylesInPlaceAndKeepsThumbnails() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController()
        let item = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.glass",title:"Example",frame:NSRect(x:100,y:100,width:480,height:320),spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
        let image = NSImage(size:item.frame.size)
        let snapshots = SnapshotService(captureImage:{ _ in image },permission:{ true })
        defer { preview.hide(animated:false) }
        preview.show(windows:[item],anchor:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+40,width:164,height:32),screen:screen,snapshots:snapshots,style:.init(),previewHeight:180,canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
        try await Task.sleep(nanoseconds:300_000_000)
        let panel = try XCTUnwrap(preview.panel), card = try XCTUnwrap(preview.cards.first)
        let frame = panel.frame
        for mode in [SurfaceRenderingMode.liquidGlass,.normal] {
            preview.applyStyle(.init(renderingMode:mode))
            XCTAssertTrue(preview.panel === panel); XCTAssertTrue(preview.cards.first === card)
            XCTAssertEqual(panel.frame,frame); XCTAssertTrue(card.thumbnail === image)
            XCTAssertTrue(panel.contentView is PreviewChrome)
            XCTAssertEqual(card.style.renderingMode,mode)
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
