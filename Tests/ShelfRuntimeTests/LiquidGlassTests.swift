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
                let material = try XCTUnwrap(descendants(surface).compactMap { $0 as? MaterialSurface }.first)
                XCTAssertEqual(surface.frame,button.bounds)
                if mode == .liquidGlass {
                    XCTAssertEqual(surface.bounds.size,button.bounds.size)
                    let glass = try XCTUnwrap(descendants(material).compactMap { $0 as? NSGlassEffectView }.first)
                    XCTAssertEqual(glass.convert(glass.bounds,to:button).size,glass.bounds.size,
                                   "Native rim must be generated in displayed points")
                    XCTAssertEqual(surface.label.font?.pointSize,12*size.textCompensation)
                    XCTAssertEqual(surface.label.bounds.width*size.scale,surface.label.frame.width,accuracy:0.001)
                }
                let badge = try XCTUnwrap(descendants(surface).compactMap { $0 as? WindowCountView }.first)
                XCTAssertEqual(badge.fontScale,size.textCompensation)
                XCTAssertEqual(badge.bounds.width,WindowCountView.width(for:12,fontScale:size.textCompensation),accuracy:0.001)
                XCTAssertTrue(surface.label.frame.maxX <= surface.bounds.maxX)
                XCTAssertTrue(descendants(surface).compactMap { $0 as? WindowCountView }.allSatisfy {
                    $0.frame.minX >= 0 && $0.frame.maxX <= surface.bounds.maxX
                })
            }
        }
    }

    func testOptInUsesFreshPreferenceAndPreservesNormalAppearance() {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.glass-settings."+UUID().uuidString
        let s = Settings(suite:suite)
        defer { s.defaults.removePersistentDomain(forName:suite) }
        s.defaults.set(true,forKey:"liquidGlass")
        s.theme = "white"; s.shelfAppearance = .dark; s.backgroundOpacity = 0.37
        s.shelfAnimation = .genieFast
        XCTAssertEqual(s.renderingMode,.normal,"Historical tint keys must not change the rendering mode")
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

    func testFolderContoursShareTheIconTemplateAndCornerScaleBetweenModes() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        for size in ShelfFolderSize.allCases {
            let tile = ShelfTile(frame:NSRect(x:0,y:0,width:220,height:220));canvas.addSubview(tile)
            tile.configure(.init(id:"folder",name:"Folder",detail:"",folder:true,available:true,artwork:[ShelfTileContent.placeholder],size:size),canvas:canvas)
            let reference = tile.appArtworkFrame.width*ShelfIconGeometry.bodyFraction*(size == .small ? 1 : 1.1)
            let original = TemplateCapsule.path(in:tile.visibleArtworkFrame,cornerReferenceSize:reference)
            XCTAssertEqual(tile.visual.plate.path,original)
            canvas.style(.init(renderingMode:.liquidGlass))
            let material = try XCTUnwrap(tile.folderMaterial)
            XCTAssertEqual(material.frame,tile.visibleArtworkFrame)
            XCTAssertEqual(material.outline,TemplateCapsule.path(in:material.bounds,cornerReferenceSize:reference))
            canvas.style(.init())
            XCTAssertEqual(tile.visual.plate.path,original)
            XCTAssertNil(tile.folderMaterial)
            tile.removeFromSuperview()
        }
    }

    func testRepeatedBackendSwitchRemovesNativeGlassAndPreservesVisibilityGeometryAndHitTarget() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:320,height:36))
        surface.interactive = true
        let search = NSSearchField(frame:NSRect(x:10,y:4,width:300,height:28))
        surface.addSubview(search); surface.setShape(radius:18)
        let native = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        for _ in 0..<30 {
            surface.renderingMode = .liquidGlass
            let glass = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSGlassEffectView }.first)
            XCTAssertEqual(glass.style,.regular,"Use Apple's default, allowing system density/accessibility changes")
            XCTAssertNil(glass.tintColor)
            XCTAssertEqual(glass.cornerRadius,18); XCTAssertTrue(native.isHidden)
            XCTAssertTrue(surface.overlay.isHidden)
            XCTAssertEqual(surface.subviews.compactMap { $0 as? NSGlassEffectView }.count,1)
            surface.setBackdropVisible(false); XCTAssertTrue(glass.isHidden)
            surface.frame.size.width = 260; surface.setShape(radius:18)
            XCTAssertEqual(glass.frame,surface.bounds)
            surface.setBackdropVisible(true); XCTAssertFalse(glass.isHidden)
            XCTAssertTrue(surface.hitTest(NSPoint(x:60,y:16)) === search)
            surface.renderingMode = .normal
            XCTAssertFalse(native.isHidden); XCTAssertFalse(surface.overlay.isHidden)
            XCTAssertFalse(surface.usesLiquidGlass)
            XCTAssertTrue(descendants(surface).compactMap { $0 as? NSGlassEffectView }.isEmpty)
        }
    }

    func testGlassOverlayStaysBelowForegroundAndRestoresNormalPlacement() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:164,height:32))
        let label = NSTextField(labelWithString:"Foreground"); surface.addContent(label)
        surface.setShape(radius:12)
        for _ in 0..<3 {
            surface.renderingMode = .liquidGlass
            let glass = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSGlassEffectView }.first)
            for alpha in [0.0,0.37,1.0,0.0] {
                surface.tintColor = NSColor.black.withAlphaComponent(alpha)
                XCTAssertEqual(surface.overlay.isHidden,alpha == 0)
                let content = try XCTUnwrap(glass.contentView)
                XCTAssertTrue(surface.overlay.superview === content)
                XCTAssertLessThan(try XCTUnwrap(content.subviews.firstIndex(of:surface.overlay)),try XCTUnwrap(content.subviews.firstIndex(of:label)))
                XCTAssertEqual(label.alphaValue,1)
                XCTAssertEqual(surface.overlay.layer?.backgroundColor?.alpha,CGFloat(alpha))
                XCTAssertNil(glass.tintColor,"The slider controls the color overlay independently of native glass tint")
            }
            surface.tintColor = NSColor.white.withAlphaComponent(0.42)
            surface.renderingMode = .normal
            XCTAssertTrue(surface.overlay.superview === surface)
            XCTAssertFalse(surface.overlay.isHidden)
            XCTAssertEqual(surface.tintColor.alphaComponent,0.42,accuracy:0.001)
        }
    }

    func testGlassHeaderUsesCircularControlsAndNativeTabsAndRestoresNormalGeometry() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.project([],scope:nil,title:"",searching:false,selection:nil)
        let original = canvas.settingsButton.frame
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let search = try XCTUnwrap(canvas.searchSurface as? MaterialSurface)
        for button in [canvas.settingsButton,canvas.densityPicker] {
            XCTAssertEqual(button.borderShape,.circle)
            XCTAssertEqual(button.bezelStyle,.glass)
            XCTAssertNil(button.bezelColor)
            XCTAssertEqual(button.frame.width,button.frame.height)
        }
        XCTAssertEqual(canvas.settingsButton.frame.height,search.frame.height)
        XCTAssertEqual(canvas.settingsButton.frame.midY,search.frame.midY)
        XCTAssertEqual(canvas.settingsButton.frame.minX-search.frame.maxX,10)
        XCTAssertEqual(search.tintColor.alphaComponent,0)
        XCTAssertEqual(canvas.folderSurface.tintColor.alphaComponent,0)
        let picker = canvas.modePicker
        XCTAssertFalse(picker.nativeTabs.isHidden)
        XCTAssertTrue(picker.plate.isHidden)
        XCTAssertTrue(picker.buttons.allSatisfy(\.isHidden))
        XCTAssertEqual(picker.nativeTabs.borderShape,.capsule)
        XCTAssertEqual(picker.nativeTabs.fittingSize.height,search.frame.height,"Native visible height must match the other header controls")
        if #available(macOS 27.0, *) { XCTAssertEqual(picker.nativeTabs.role,.tabs) }
        var chosen: ShelfBrowseMode?
        picker.changed = { chosen = $0 }
        picker.nativeTabs.selectedSegment = 1
        picker.nativeTabs.sendAction(picker.nativeTabs.action,to:picker.nativeTabs.target)
        XCTAssertNil(chosen,"Collection updates must wait until native tracking has returned")
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(chosen,.categories)
        picker.select(.list)
        XCTAssertEqual(picker.nativeTabs.selectedSegment,2)
        canvas.style(.init(),appearance:.dark)
        XCTAssertTrue(picker.nativeTabs.isHidden)
        XCTAssertFalse(picker.plate.isHidden)
        XCTAssertEqual(canvas.settingsButton.borderShape,.automatic)
        XCTAssertEqual(canvas.settingsButton.frame,original)
    }

    func testFolderGlassReusesArtworkAndIsRemovedWhenModeChanges() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(renderingMode:.liquidGlass))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:220,height:220))
        canvas.addSubview(tile)
        tile.configure(.init(id:"folder",name:"Folder",detail:"",folder:true,available:true,artwork:[ShelfTileContent.placeholder],size:.nine),canvas:canvas)
        let root = tile.visual.root
        let surface = try XCTUnwrap(tile.folderMaterial)
        XCTAssertTrue(surface.usesLiquidGlass)
        XCTAssertEqual(surface.frame,tile.visibleArtworkFrame)
        XCTAssertEqual(tile.visual.plate.opacity,0)
        XCTAssertEqual(surface.outline,TemplateCapsule.path(in:surface.bounds,cornerReferenceSize:tile.folderCornerReferenceSize))
        XCTAssertEqual(tile.visual.plate.path,TemplateCapsule.path(in:tile.visibleArtworkFrame,cornerReferenceSize:tile.folderCornerReferenceSize),"Both materials must use the same Apple icon-template Bezier contour")
        XCTAssertTrue(tile.hitTest(NSPoint(x:110,y:110)) === tile)
        canvas.style(.init())
        XCTAssertNil(tile.folderMaterial)
        XCTAssertTrue(tile.visual.root === root)
        XCTAssertEqual(tile.visual.plate.opacity,1)
        canvas.style(.init(renderingMode:.liquidGlass))
        XCTAssertTrue(tile.folderMaterial?.usesLiquidGlass == true)
        XCTAssertEqual(tile.visual.icons.count,2,"One app plus the existing folder entrance")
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
        XCTAssertFalse(mesh.motionLayer.shouldRasterize,"Glass must not become an opaque cached backing during opening")
        XCTAssertEqual(mesh.backdrop.appearance?.name,.darkAqua)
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
            button.text = "Example"; button.count = 3; button.selected = true
            var calls = 0; button.clicked = { calls += 1 }
            for mode in [SurfaceRenderingMode.normal,.liquidGlass,.normal] {
                button.applyStyle(.init(layout:layout,renderingMode:mode))
                let material = try XCTUnwrap(descendants(button).compactMap { $0 as? MaterialSurface }.first)
                XCTAssertEqual(material.usesLiquidGlass,mode == .liquidGlass)
                XCTAssertEqual(button.frame.size,NSSize(width:164,height:32))
                XCTAssertEqual(button.text,"Example"); XCTAssertEqual(button.count,3)
                button.performClick(nil)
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
        let editor = try XCTUnwrap(canvas.search.currentEditor())
        editor.insertText("Example")
        for mode in [SurfaceRenderingMode.liquidGlass,.normal,.liquidGlass,.normal] {
            canvas.style(.init(renderingMode:mode),appearance:.light)
            XCTAssertTrue(canvas.search.currentEditor() === editor)
            XCTAssertEqual(canvas.search.stringValue,"Example")
            XCTAssertEqual(canvas.material.usesLiquidGlass,mode == .liquidGlass)
            XCTAssertEqual(canvas.folderSurface.usesLiquidGlass,mode == .liquidGlass)
            XCTAssertEqual(canvas.settingsButton.isBordered,mode == .liquidGlass)
            XCTAssertEqual(canvas.appearance?.name,.aqua)
        }
        XCTAssertTrue(descendants(canvas).compactMap { $0 as? NSGlassEffectView }.isEmpty)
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
            let editor = try XCTUnwrap(canvas.search.currentEditor())
            editor.insertText("Example 17"); editor.selectedRange = NSRange(location:8,length:2)
            let surface = try XCTUnwrap(canvas.searchSurface)
            let narrow = surface.frame.width
            canvas.project([],scope:nil,title:"",searching:true,selection:nil)
            XCTAssertTrue(canvas.searchHeaderAnimating)
            XCTAssertEqual(surface.frame.width,narrow,"Do not jump native children to the final width before the first pulse")
            try await Task.sleep(nanoseconds:65_000_000)
            let intermediate = surface.frame.width
            XCTAssertGreaterThan(intermediate,narrow)
            XCTAssertTrue(canvas.searchHeaderAnimating)
            XCTAssertEqual(canvas.search.frame.width,intermediate-20,accuracy:0.001)
            XCTAssertEqual(canvas.settingsButton.frame.minX-surface.frame.maxX,10,accuracy:0.001)
            XCTAssertTrue(canvas.search.currentEditor() === editor)
            XCTAssertEqual(editor.selectedRange,NSRange(location:8,length:2))
            canvas.project([],scope:nil,title:"",searching:false,selection:nil)
            XCTAssertEqual(surface.frame.width,intermediate,"Reversing must start at the displayed geometry")
            XCTAssertTrue(canvas.modePicker.isHidden,"Do not restore tabs beneath the still-wide search field")
            try await Task.sleep(nanoseconds:230_000_000)
            XCTAssertFalse(canvas.searchHeaderAnimating)
            XCTAssertFalse(canvas.modePicker.isHidden)
            XCTAssertEqual(surface.frame.width,narrow,accuracy:0.001)
            XCTAssertEqual(canvas.search.stringValue,"Example 17")
            XCTAssertTrue(canvas.search.currentEditor() === editor)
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
        let editor = try XCTUnwrap(canvas.search.currentEditor())
        editor.insertText("Example")
        for mode in [SurfaceRenderingMode.liquidGlass,.normal,.liquidGlass] {
            portal.configure(.init(),alignment:.center,animation:mode == .liquidGlass ? .scale : .genie,style:.init(renderingMode:mode))
            XCTAssertTrue(panel.isVisible); XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(portal.canvas === canvas)
            XCTAssertTrue(canvas.search.currentEditor() === editor)
            XCTAssertEqual(canvas.search.stringValue,"Example")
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
            XCTAssertEqual(panel.frame,frame); XCTAssertTrue(card.image.image === image)
            let surfaces = descendants(try XCTUnwrap(panel.contentView)).compactMap { $0 as? MaterialSurface }
            XCTAssertEqual(surfaces.count,3)
            XCTAssertTrue(surfaces.allSatisfy { $0.usesLiquidGlass == (mode == .liquidGlass) })
        }
    }

    func testPortalSwitchDuringGenieAndHiddenReuseUpdatesAllRetainedMaterial() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        defer { try? FileManager.default.removeItem(at:dir) }
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"coreAnimation","Glass must retain its live Scale reveal without a mesh or window warp")
        let canvas = try XCTUnwrap(portal.canvas), panel = try XCTUnwrap(portal.panel)
        try await Task.sleep(nanoseconds:120_000_000)
        portal.configure(.init(),alignment:.center,style:.init())
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(portal.panel === panel)
        let surfaces = descendants(try XCTUnwrap(panel.contentView)).compactMap { $0 as? MaterialSurface }
        XCTAssertFalse(surfaces.isEmpty); XCTAssertTrue(surfaces.allSatisfy { !$0.usesLiquidGlass })
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(panel.isVisible); XCTAssertFalse(portal.presentationAnimating)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:550_000_000)
        portal.configure(.init(),alignment:.center,style:.init(renderingMode:.liquidGlass))
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(canvas.material.usesLiquidGlass)
        portal.configure(.init(),alignment:.center,style:.init())
        XCTAssertTrue(descendants(try XCTUnwrap(portal.panel?.contentView)).compactMap { $0 as? NSGlassEffectView }.isEmpty)
        try await portal.stop()
    }
}
