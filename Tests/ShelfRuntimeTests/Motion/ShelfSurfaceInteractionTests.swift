import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfSurfaceInteractionTests: XCTestCase {
    @MainActor func testGlassBodyAndHeaderGlyphHoleRemainInTheWindowServerInputRegion() async throws {
        guard #available(macOS 26.0,*) else { throw XCTSkip("Native Glass requires macOS26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        let style = TaskbarStyle(renderingMode:.liquidGlass)
        portal.configure(.init(),alignment:.center,appearance:.dark,animation:.genie,style:style)
        portal.start()
        portal.toggle(at:CGRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:style)
        try await Task.sleep(for:.milliseconds(650))
        let canvas = try XCTUnwrap(portal.canvas), panel = try XCTUnwrap(portal.panel)
        canvas.setEditingApps(true); panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(60))
        canvas.setEditingApps(false); panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(60))
        let settings = canvas.settingsButton
        let glyphPoint = panel.convertPoint(toScreen:settings.convert(CGPoint(x:settings.bounds.midX,y:settings.bounds.midY),to:nil))
        let blankPoint = panel.convertPoint(toScreen:canvas.convert(CGPoint(x:100,y:canvas.bounds.height-80),to:nil))
        XCTAssertEqual(NSWindow.windowNumber(at:glyphPoint,belowWindowWithWindowNumber:0),panel.windowNumber,
                       "A transparent glyph hole must not send physical input to another app")
        XCTAssertEqual(NSWindow.windowNumber(at:blankPoint,belowWindowWithWindowNumber:0),panel.windowNumber,
                       "The live Glass body must receive blank-space input")
        try await portal.stop()
    }
    @MainActor func testFolderMorphHidesOriginalShellAndMatchesPreviewIconsThroughReverseAndRestore() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        canvas.style(.init(renderingMode:.normal),appearance:.dark)
        let folder = ShelfTileContent(id:"folder:f",name:"Folder",detail:"",folder:true,available:true,
            artwork:[ShelfTileContent.placeholder,ShelfTileContent.placeholder],previewIDs:["app:0","app:1"])
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        let sourceTile = try XCTUnwrap(canvas.content.preparedTiles.first)
        let anchor = try XCTUnwrap(canvas.folderAnchor("folder:f"))
        let morph = try XCTUnwrap(canvas.folderMorph)
        XCTAssertEqual(morph.seeds.count,2)
        let apps = (0..<2).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        canvas.project(apps,scope:"folder:f",title:"Folder",searching:false,selection:nil)
        let expandedAlpha = canvas.folderSurface.alphaValue
        canvas.animateScopeChange(anchor:anchor)
        XCTAssertEqual(sourceTile.alphaValue,1,"The source name remains part of the retreating root")
        XCTAssertTrue(sourceTile.morphArtworkHidden,"Only the transitioning shell may draw")
        XCTAssertEqual(morph.flights.count,2)
        XCTAssertEqual(canvas.folderSurface.alphaValue,0)
        XCTAssertEqual(morph.sourcePlate.opacity,1)
        XCTAssertEqual(morph.sourceShadow.opacity,ShelfIconGeometry.shadowOpacity(liquidGlass:canvas.rendersLiquidGlass,large:sourceTile.content?.size != .small))
        XCTAssertEqual(morph.sourcePlate.fillColor,sourceTile.visual.plateFillColor)
        XCTAssertEqual(morph.sourcePlate.strokeColor,sourceTile.visual.plateStrokeColor)
        XCTAssertEqual(morph.sourcePlate.path,sourceTile.folderOutline(in:anchor),"The terminal outline must match the original template, not an approximate rounded rectangle")
        func assertFrame(_ actual: NSRect, _ expected: NSRect) {
            XCTAssertEqual(actual.minX,expected.minX,accuracy:0.000001)
            XCTAssertEqual(actual.minY,expected.minY,accuracy:0.000001)
            XCTAssertEqual(actual.width,expected.width,accuracy:0.000001)
            XCTAssertEqual(actual.height,expected.height,accuracy:0.000001)
        }
        assertFrame(morph.sourceShadow.frame,canvas.convert(sourceTile.visibleArtworkFrame.insetBy(dx:-sourceTile.folderCornerReferenceSize*ShelfIconGeometry.outsetFraction,dy:-sourceTile.folderCornerReferenceSize*ShelfIconGeometry.outsetFraction),from:sourceTile))
        for flight in morph.flights { assertFrame(flight.layer.frame,flight.source); XCTAssertEqual(flight.layer.opacity,1) }
        let deadline = Date().addingTimeInterval(0.10)
        while Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        let displayed = morph.flights.map { $0.layer.frame }
        let materialAlpha = canvas.folderSurface.alphaValue
        let previewAlpha = morph.sourcePlate.opacity
        let shadowAlpha = morph.sourceShadow.opacity
        XCTAssertGreaterThan(materialAlpha,0)
        XCTAssertLessThan(materialAlpha,expandedAlpha)
        XCTAssertNotEqual(displayed,morph.flights.map { $0.source })
        canvas.animateFolderClose {}
        XCTAssertEqual(canvas.folderSurface.alphaValue,materialAlpha,accuracy:0.000001)
        XCTAssertEqual(morph.sourcePlate.opacity,previewAlpha)
        XCTAssertEqual(morph.sourceShadow.opacity,shadowAlpha)
        for (flight,previous) in zip(morph.flights,displayed) { assertFrame(flight.layer.frame,previous) }
        canvas.cancelContentMotion()
        XCTAssertEqual(canvas.folderSurface.alphaValue,expandedAlpha)
        XCTAssertNil(morph.sourcePlate.superlayer)
        XCTAssertNil(morph.sourceShadow.superlayer)
        XCTAssertNil(morph.overlay.superview)
        XCTAssertEqual(sourceTile.alphaValue,1)
        XCTAssertTrue(sourceTile.morphArtworkHidden,"Retained root cannot expose a duplicate shell")
        canvas.project([.init(id:"app:99",name:"Later page",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder])],scope:"folder:f",title:"Folder",searching:false,selection:nil)
        morph.begin(in:canvas)
        XCTAssertEqual(morph.flights.filter { $0.sourceOnly }.count,2)
        let expanded = canvas.folderSurface.frame
        morph.update(outline:expanded,expanded:expanded)
        XCTAssertEqual(canvas.folderSurface.alphaValue,expandedAlpha)
        XCTAssertEqual(morph.sourcePlate.opacity,0)
        XCTAssertEqual(morph.sourceShadow.opacity,0)
        for flight in morph.flights where flight.sourceOnly { XCTAssertEqual(flight.layer.opacity,0) }
        morph.update(outline:anchor,expanded:expanded)
        XCTAssertEqual(canvas.folderSurface.alphaValue,0)
        XCTAssertEqual(morph.sourcePlate.opacity,1)
        XCTAssertEqual(morph.sourceShadow.opacity,ShelfIconGeometry.shadowOpacity(liquidGlass:canvas.rendersLiquidGlass,large:sourceTile.content?.size != .small))
        for flight in morph.flights where flight.sourceOnly { assertFrame(flight.layer.frame,flight.source); XCTAssertEqual(flight.layer.opacity,1) }
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(sourceTile.alphaValue,1)
        XCTAssertNil(canvas.folderMorph)
    }
    @MainActor func testListSharesPersistentSwiftUISelectionAndRemovesItInNormalMode() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        canvas.browseMode = .list
        canvas.project((0..<20).map { .init(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,presentation:.list) },scope:nil,title:"",searching:false,selection:"app:0")
        canvas.keyboardFocusVisible = true; canvas.listSelection.update(animated:false)
        let surface = canvas.listSelection.surface
        XCTAssertTrue(surface.superview === canvas.content)
        let opticalHost = try XCTUnwrap(surface.subviews.first)
        let old = surface.faceFrame
        let first = try XCTUnwrap(canvas.content.preparedTiles.compactMap { $0 as? ShelfTile }.first { $0.content?.id == "app:0" })
        XCTAssertEqual(old,canvas.content.convert(first.listSelectionFrame,from:first))
        XCTAssertLessThan(old.width,first.bounds.width/2)
        canvas.select("app:3")
        try await Task.sleep(nanoseconds:260_000_000)
        XCTAssertNotEqual(surface.faceFrame,old)
        XCTAssertTrue(surface.subviews.contains { $0 === opticalHost },"Selection moves the same persistent SwiftUI optical host")
        let borrowed = canvas.listSelection.beginOpticalPlayback()
        XCTAssertTrue(borrowed.first === surface)
        let destination = NSView(frame:canvas.bounds)
        destination.addSubview(surface); surface.appearance = NSAppearance(named:.darkAqua)
        canvas.listSelection.endOpticalPlayback()
        XCTAssertTrue(surface.superview === canvas.content)
        XCTAssertNil(surface.appearance)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        XCTAssertEqual(surface.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua,"Restored selection follows later live canvas theme changes")
        canvas.setEditingApps(true)
        XCTAssertEqual(surface.layer?.opacity,0)
        canvas.style(.init(renderingMode:.normal))
        XCTAssertNil(surface.superview)
    }
    @MainActor func testEditingBlankCellsAndPassiveBackingExitWithoutLaunching() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas)
        let panel = ShelfPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = host; host.present(canvas.frame); panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        canvas.removalKind = { _ in .ordinary }
        canvas.project([.init(id:"app:0",name:"App",detail:"",folder:false,available:true)],scope:nil,title:"",searching:false,selection:nil)
        let tile = try XCTUnwrap(canvas.content.preparedTiles.first)
        canvas.setEditingApps(true)
        let body = tile.visibleArtworkFrame
        XCTAssertFalse(canvas.exitEditingOnBlankClick(at:tile.convert(NSPoint(x:body.midX,y:body.midY),to:nil)))
        XCTAssertTrue(canvas.editingApps)
        XCTAssertFalse(canvas.exitEditingOnBlankClick(at:tile.removeButton.convert(NSPoint(x:12,y:12),to:nil)))
        XCTAssertTrue(canvas.exitEditingOnBlankClick(at:tile.convert(NSPoint(x:1,y:1),to:nil)))
        XCTAssertFalse(canvas.editingApps)
        canvas.setEditingApps(true)
        XCTAssertTrue(canvas.exitEditingOnBlankClick(at:canvas.convert(NSPoint(x:10,y:10),to:nil)))
        XCTAssertFalse(canvas.editingApps)
    }
    @MainActor func testFolderChangesActualAspectRatioKeepsNativePlateAndReversesContinuously() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        let items = (0..<10).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) }
        canvas.project(items,scope:"folder:f",title:"Folder",searching:false,selection:nil)
        let opticalHosts = canvas.folderSurface.subviews.map(ObjectIdentifier.init)
        XCTAssertFalse(opticalHosts.isEmpty)
        let final = canvas.folderSurface.frame, source = NSRect(x:120,y:140,width:76,height:76)
        canvas.animateScopeChange(anchor:source)
        XCTAssertEqual(canvas.folderSurface.frame,source)
        XCTAssertNil(canvas.folderSurface.layer?.animation(forKey:"shelf-folder-transform"))
        let foreground = try XCTUnwrap(canvas.scroll.layer)
        let expandedScroll = canvas.scroll.frame
        let originalPosition = foreground.position
        func assertForegroundFits(_ rect: NSRect, file: StaticString = #filePath, line: UInt = #line) {
            let transform = foreground.transform
            let inverted = canvas.scroll.isFlipped != canvas.isFlipped
            let pivot = CGPoint(x:expandedScroll.minX+foreground.anchorPoint.x*expandedScroll.width,
                                y:expandedScroll.minY+(inverted ? 1-foreground.anchorPoint.y : foreground.anchorPoint.y)*expandedScroll.height)
            let displayed = NSRect(x:pivot.x+(expandedScroll.minX-pivot.x)*transform.m11+transform.m41,
                                   y:pivot.y+(expandedScroll.minY-pivot.y)*transform.m22+transform.m42*(inverted ? -1 : 1),
                                   width:expandedScroll.width*transform.m11,height:expandedScroll.height*transform.m22)
            XCTAssertTrue(rect.insetBy(dx:-0.5,dy:-0.5).contains(displayed),"Foreground \(displayed) escaped live outline \(rect)",file:file,line:line)
            XCTAssertEqual(foreground.transform.m11,foreground.transform.m22,file:file,line:line)
            XCTAssertEqual(foreground.position,originalPosition,file:file,line:line)
        }
        assertForegroundFits(source)
        let deadline = Date().addingTimeInterval(0.1)
        while Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        let midway = canvas.folderSurface.frame
        XCTAssertGreaterThan(midway.width/midway.height,1)
        XCTAssertLessThan(midway.width,final.width)
        assertForegroundFits(midway)
        let displayedTransform = foreground.transform
        canvas.animateFolderClose {}
        XCTAssertEqual(canvas.folderSurface.frame,midway,"Reverse from displayed native geometry")
        XCTAssertEqual(foreground.transform.m41,displayedTransform.m41,accuracy:0.001)
        XCTAssertEqual(foreground.transform.m42,displayedTransform.m42,accuracy:0.001)
        XCTAssertEqual(canvas.folderSurface.subviews.map(ObjectIdentifier.init),opticalHosts)
        canvas.cancelContentMotion()
        XCTAssertEqual(canvas.folderSurface.frame,final)
        XCTAssertFalse(canvas.folderSurfaceMotion.active)
        XCTAssertTrue(CATransform3DIsIdentity(foreground.transform))
        XCTAssertEqual(canvas.scroll.frame,expandedScroll)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(canvas.folderSurface.frame,final,"Cancelled pulses cannot move a reused plate")
    }
}
