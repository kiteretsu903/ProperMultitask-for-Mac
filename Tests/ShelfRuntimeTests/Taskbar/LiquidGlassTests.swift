import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class LiquidGlassTests: XCTestCase {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    func testTahoeButtonGlassFollowsAppearanceAndClearsSelectionTint() throws {
        guard #available(macOS 26, *), TaskbarGlassAppearance.makeTahoeButtonGlass != nil else {
            throw XCTSkip("Requires Tahoe button glass")
        }
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:160,height:44),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let button = TaskButton()
        button.frame = NSRect(x:0,y:0,width:140,height:32)
        button.text = "Window"
        panel.contentView?.addSubview(button)
        defer { panel.orderOut(nil) }
        func material() throws -> NSGlassEffectView {
            panel.layoutIfNeeded()
            return try XCTUnwrap(descendants(button).compactMap { $0 as? NSGlassEffectView }.first)
        }
        var style = TaskbarStyle(layout:.floating,renderingMode:.liquidGlass,followsSystemAppearance:false)
        panel.appearance = NSAppearance(named:.aqua)
        button.applyStyle(style)
        XCTAssertEqual(try material().effectiveAppearance.name,.darkAqua)
        XCTAssertNil(try material().tintColor)
        button.setWindowStateFeedback(selected:true)
        XCTAssertNotNil(try material().tintColor)
        button.setWindowStateFeedback(selected:false)
        XCTAssertNil(try material().tintColor)
        style.followsSystemAppearance = true
        button.applyStyle(style)
        XCTAssertEqual(try material().effectiveAppearance.name,.aqua)
        panel.appearance = NSAppearance(named:.darkAqua)
        XCTAssertEqual(try material().effectiveAppearance.name,.darkAqua)
    }

    func testFolderFlightsReverseAndRestoreAcrossMaterialChanges() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let apps = (0..<33).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.nine,category:true)
        folder.projectPreview(members:apps.map(\.id),limits:canvas.folderLimits)
        folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
        let visible = [0,1,2,8,9,10,16,17]
        XCTAssertEqual(Array(folder.previewIDs.prefix(folder.directPreviewCount)),visible.map { apps[$0].id })
        XCTAssertEqual(Set(folder.previewIDs).count,folder.previewIDs.count)
        canvas.style(.init(renderingMode:.liquidGlass))
        canvas.configureBrowse(mode:.categories,size:.nine)
        func root() { canvas.project([folder],scope:nil,title:"",searching:false,selection:nil) }
        root()
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        window.layoutIfNeeded()
        canvas.displayIfNeeded()
        let plate = tile.visual.state.folderPlate(liquidGlass:true).layer
        let slot = try XCTUnwrap(plate.superlayer)
        XCTAssertNotNil(plate.contents)
        func open() throws {
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            canvas.animateScopeChange()
        }
        try open()
        XCTAssertTrue(canvas.folderPlate === plate)
        XCTAssertFalse(plate.superlayer === slot)
        let host = try XCTUnwrap(plate.superlayer)
        func restingOutline() -> CGPath? {
            ShelfOpticalGeometry.plate(state:tile.visual.state,motion:tile.visual.motion,origin:.zero,viewport:nil,time:0)
        }
        func checkStacking() throws {
            let glassIndex = try XCTUnwrap(canvas.subviews.firstIndex { $0.layer === plate.superlayer })
            let gridIndex = try XCTUnwrap(canvas.subviews.firstIndex(of:canvas.rootBackdrop))
            XCTAssertGreaterThan(glassIndex,gridIndex)
            XCTAssertEqual(slot.sublayers?.contains { $0.contents != nil } == true,ShelfInteractionMotion.reduced)
            guard !ShelfInteractionMotion.reduced else { return }
            XCTAssertNil(restingOutline())
            let overlay = try XCTUnwrap(canvas.folderMorph?.overlay)
            XCTAssertLessThan(glassIndex,try XCTUnwrap(canvas.subviews.firstIndex(of:overlay)))
            let shadows = (host.sublayers ?? []).prefix { $0 !== plate }.filter { $0.contents != nil }
            let slice = try XCTUnwrap(tile.visual.state.folderPlate(liquidGlass:true).slice)
            XCTAssertEqual(shadows.count,[slice.shadow,ShelfIconGeometry.shadowImage].compactMap { $0 }.count)
            for shadow in shadows {
                func samples(_ layer:CALayer,_ key:String) throws -> [NSValue] {
                    let track = try XCTUnwrap(layer.animation(forKey:"shelf-folder-"+key) as? CAKeyframeAnimation)
                    return try XCTUnwrap(track.values as? [NSValue])
                }
                let shadowPositions = try samples(shadow,"position")
                let platePositions = try samples(plate,"position")
                XCTAssertEqual(shadowPositions.count,platePositions.count)
                for (a,b) in zip(shadowPositions,platePositions) {
                    XCTAssertEqual(a.pointValue.x,b.pointValue.x,accuracy:1e-9)
                    XCTAssertEqual(a.pointValue.y,b.pointValue.y,accuracy:1e-9)
                }
                let outset = shadow.bounds.width - plate.bounds.width
                for (a,b) in zip(try samples(shadow,"bounds"),try samples(plate,"bounds")) {
                    XCTAssertEqual(a.rectValue.width-b.rectValue.width,outset,accuracy:0.01)
                    XCTAssertEqual(a.rectValue.height-b.rectValue.height,outset,accuracy:0.01)
                }
            }
        }
        try checkStacking()
        let morph = try XCTUnwrap(canvas.folderMorph)
        let fixed = canvas.scroll.frame
        if !ShelfInteractionMotion.reduced {
            let layers = try XCTUnwrap(morph.overlay.layer?.sublayers)
            XCTAssertGreaterThan(canvas.pageLayout.geometry.columns,folder.size.previewColumns)
            let page = canvas.pageLayout.geometry.indices(on:0)
            XCTAssertEqual(layers.count,page.count)
            let adjacent = [18,19,26,27]
            XCTAssertEqual(Array(folder.previewIDs.suffix(4)),adjacent.map { apps[$0].id })
            func opacity(_ layer:CALayer?) throws -> [NSNumber] {
                let track = try XCTUnwrap(layer?.animation(forKey:"shelf-folder-opacity") as? CAKeyframeAnimation)
                return try XCTUnwrap(track.values as? [NSNumber])
            }
            func centers(_ index:Int) throws -> [CGPoint] {
                let track = try XCTUnwrap(layers[index].animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)
                return try XCTUnwrap(track.values as? [NSValue]).map(\.pointValue)
            }
            for (slot,index) in adjacent.enumerated() {
                let rect = tile.entrancePreviewFrame(slot)
                XCTAssertEqual(tile.target(at:CGPoint(x:rect.midX,y:rect.midY)),folder.id)
                XCTAssertTrue(canvas.convert(rect,from:tile).contains(try XCTUnwrap(centers(index).first)))
                XCTAssertNil(layers[index].animation(forKey:"shelf-folder-opacity"))
            }
            for index in page where !visible.contains(index) && !adjacent.contains(index) {
                let values = try opacity(layers[index]).map(\.doubleValue)
                XCTAssertEqual(values.first,0)
                XCTAssertEqual(values.last,1)
                XCTAssertTrue(zip(values,values.dropFirst()).allSatisfy { $0 <= $1 })
            }
            XCTAssertTrue(canvas.content.preparedTiles.isEmpty)
            try await Task.sleep(for:.milliseconds(115))
            let decoded = try XCTUnwrap(NSImage(named:NSImage.applicationIconName)?.cgImage(forProposedRect:nil,context:nil,hints:nil))
            canvas.applyArtwork([0:[decoded],3:[decoded],8:[decoded],18:[decoded]])
            XCTAssertTrue(tile.content?.artwork[8] === decoded)
            XCTAssertTrue(layers[0].contents as AnyObject === decoded)
            XCTAssertTrue(layers[8].contents as AnyObject === decoded)
            XCTAssertTrue(layers[3].contents as AnyObject === decoded)
            XCTAssertTrue(layers[18].contents as AnyObject === decoded)
            for (slot,index) in visible.enumerated() {
                let member = try XCTUnwrap(canvas.content.tile(at:index))
                XCTAssertTrue(member.inFolderFlight)
                let rect = tile.previewFrame(slot)
                XCTAssertEqual(tile.target(at:NSPoint(x:rect.midX,y:rect.midY)),member.content?.id)
                XCTAssertNil(layers[index].animation(forKey:"shelf-folder-opacity"))
                let track = try XCTUnwrap(layers[index].animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)
                let points = try XCTUnwrap(track.values as? [NSValue]).map(\.pointValue)
                XCTAssertTrue(canvas.convert(rect,from:tile).contains(try XCTUnwrap(points.first)))
                XCTAssertTrue(canvas.convert(member.artworkFrame,from:member).contains(try XCTUnwrap(points.last)))
            }
            XCTAssertTrue(try XCTUnwrap(canvas.content.tile(at:3)).inFolderFlight)
        }
        canvas.escape = { [unowned canvas] in canvas.animateFolderClose(badgeText:nil,completion:root) }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"",isARepeat:false,keyCode:53))
        XCTAssertTrue(canvas.key(escape))
        canvas.escape = nil
        XCTAssertTrue(canvas.closingFolder)
        try checkStacking()
        XCTAssertTrue(canvas.folderPlate === plate)
        XCTAssertEqual(canvas.scroll.frame,fixed)
        if !ShelfInteractionMotion.reduced {
            let layer = try XCTUnwrap(morph.overlay.layer?.sublayers?.first)
            let transforms = try XCTUnwrap((layer.animation(forKey:"shelf-folder-transform") as? CAKeyframeAnimation)?.values as? [NSValue])
            let sizes = transforms.map { $0.caTransform3DValue.m11 }
            XCTAssertGreaterThan(sizes[1],sizes[0],"Reversal carries opening velocity")
            XCTAssertLessThan(try XCTUnwrap(sizes.last),sizes[0])
        }
        canvas.finishClosingFolder()
        XCTAssertTrue(plate.superlayer === slot)
        XCTAssertNotNil(restingOutline())
        XCTAssertFalse(host.sublayers?.contains { $0.contents != nil } == true)
        XCTAssertFalse(tile.inFolderFlight)
        XCTAssertFalse(canvas.rootBackdrop.isHidden)
        try open()
        let closingContent = canvas.content
        canvas.animateFolderClose(badgeText:nil,completion:root)
        if !ShelfInteractionMotion.reduced {
            XCTAssertTrue(closingContent.preparedTiles.isEmpty,"An immediate reversal must not force the page to mount")
            let closeLayer = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers?.first)
            let closePositions = try XCTUnwrap((closeLayer.animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)?.values as? [NSValue]).map(\.pointValue)
            XCTAssertNotEqual(try XCTUnwrap(closePositions.dropFirst().first),try XCTUnwrap(closePositions.first),"Closing flight must start moving immediately")
            try await Task.sleep(for:.milliseconds(30))
            XCTAssertTrue(closingContent.preparedTiles.isEmpty,"Cancelled deferred mount must not fire mid-close")
        }
        canvas.finishClosingFolder()
        if !ShelfInteractionMotion.reduced {
            XCTAssertTrue(closingContent.preparedTiles.isEmpty,"Finishing a close must not mount outgoing folder pages")
            func checkLanding() throws {
                let carrier = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers?.first)
                let track = try XCTUnwrap(carrier.animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)
                let points = try XCTUnwrap(track.values as? [NSValue]).map(\.pointValue)
                let steps = zip(points,points.dropFirst()).map { hypot($1.x-$0.x,$1.y-$0.y) }
                let tail = steps.suffix(steps.count/2)
                XCTAssertTrue(zip(tail,tail.dropFirst()).allSatisfy { $0 >= $1 },"Icons must not accelerate again before landing")
            }
            try open()
            try checkLanding()
            try await Task.sleep(for:.milliseconds(600))
            XCTAssertTrue(canvas.contentMotionActive)
            let pressed = try XCTUnwrap(canvas.content.tile(at:3))
            let point = pressed.convert(NSPoint(x:pressed.artworkFrame.midX,y:pressed.artworkFrame.midY),to:nil)
            func mouse(_ type:NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,
                    windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1))
            }
            pressed.mouseDown(with:try mouse(.leftMouseDown))
            XCTAssertFalse(pressed.inFolderFlight)
            XCTAssertTrue(pressed.visual.face?.pressed == true)
            pressed.mouseUp(with:try mouse(.leftMouseUp))
            let right = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:window.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:124))
            XCTAssertTrue(canvas.key(right))
            let focused = try XCTUnwrap(canvas.content.tile(at:4))
            XCTAssertFalse(focused.inFolderFlight)
            XCTAssertTrue(focused.visual.face?.focus == true)
            XCTAssertTrue(try XCTUnwrap(canvas.content.tile(at:5)).inFolderFlight)
            XCTAssertTrue(canvas.contentMotionActive)
            canvas.animateFolderClose(badgeText:nil,completion:root)
            try checkLanding()
            try await Task.sleep(for:.milliseconds(600))
            XCTAssertTrue(canvas.closingFolder)
            var scrolledRoot = false
            canvas.wheelInput = { [unowned canvas] _ in scrolledRoot = !canvas.folderPresented; return true }
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:0,wheel2:10,wheel3:0))
            XCTAssertTrue(canvas.routeWheel(try XCTUnwrap(NSEvent(cgEvent:cg))))
            XCTAssertTrue(scrolledRoot)
            XCTAssertFalse(canvas.contentMotionActive)
        }
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            try open()
            canvas.style(.init(renderingMode:mode))
            XCTAssertFalse(canvas.bodyInputBlocked)
            XCTAssertNil(canvas.folderMorph?.overlay.superview)
            XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { !$0.inFolderFlight })
            // A partial swipe must keep clipped icons inside the scroll view.
            canvas.setOffset(mode == .liquidGlass ? 0.4 : Double(canvas.pages-1))
            canvas.animateFolderClose(badgeText:nil,completion:root)
            if !ShelfInteractionMotion.reduced {
                let group = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers?.first)
                XCTAssertEqual(group.sublayers?.count,folder.previewIDs.count)
                XCTAssertNotNil(group.animation(forKey:"shelf-folder-opacity"))
                XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { !$0.inFolderFlight })
            }
            canvas.finishClosingFolder()
            XCTAssertNil(canvas.folderMorph)
        }
    }

    func testOpaqueFolderUsesPanelAppearanceEvenOutsideDrawing() throws {
        _ = NSApplication.shared
        let panel = try XCTUnwrap(NSAppearance(named:.darkAqua))
        let desktop = try XCTUnwrap(NSAppearance(named:.aqua))
        let plate = ShelfFolderPlate(liquidGlass:false)
        let shape = try XCTUnwrap(plate.layer as? CAShapeLayer)
        let slot = CALayer(), host = CALayer()
        var expected: CGColor?
        panel.performAsCurrentDrawingAppearance { expected = NSColor.controlBackgroundColor.cgColor }
        desktop.performAsCurrentDrawingAppearance {
            plate.configure(contour:ConcentricCapsule(iconSide:60,padding:0),size:CGSize(width:60,height:60),
                            largeShadow:false,dark:true,opaque:true,scale:2,appearance:panel)
            plate.mount(in:slot,frame:CGRect(x:0,y:0,width:60,height:60))
            plate.expand(in:host,frame:CGRect(x:0,y:0,width:600,height:400))
            XCTAssertEqual(shape.fillColor,expected)
            plate.restore()
            XCTAssertEqual(shape.fillColor,expected)
        }
    }

    func testPlainFolderCarriesItsUnifiedPlateBackToThePreview() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let apps = (0..<24).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) }
        for dark in [true,false] {
            let size:ShelfFolderSize = dark ? .eighteen : .small
            canvas.style(.init(renderingMode:.normal),appearance:dark ? .dark : .light)
            canvas.configureBrowse(mode:dark ? .categories : .custom,size:size)
            var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:size,category:dark)
            folder.projectPreview(members:apps.map(\.id),limits:canvas.folderLimits)
            folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
            func root() { canvas.project([folder],scope:nil,title:"",searching:false,selection:nil) }
            root()
            window.layoutIfNeeded(); canvas.displayIfNeeded()
            let tile = try XCTUnwrap(canvas.content.tile(at:0))
            let plate = try XCTUnwrap(tile.visual.state.folderPlate(liquidGlass:false).layer as? CAShapeLayer)
            let slot = try XCTUnwrap(plate.superlayer)
            let expected = ShelfFolderPlateStyle(dark:dark)
            var expectedFill: CGColor!
            canvas.effectiveAppearance.performAsCurrentDrawingAppearance { expectedFill = expected.fill.cgColor }
            let fill = try XCTUnwrap(plate.fillColor), stroke = try XCTUnwrap(plate.strokeColor)
            let path = try XCTUnwrap(plate.path)
            XCTAssertEqual(fill,expectedFill)
            XCTAssertEqual(stroke,expected.stroke.cgColor)
            XCTAssertEqual(plate.lineWidth,ShelfFolderPlateStyle.lineWidth)
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            canvas.animateScopeChange()
            XCTAssertTrue(canvas.folderPlate === plate)
            XCTAssertFalse(plate.superlayer === slot)
            XCTAssertEqual(plate.fillColor,fill)
            XCTAssertEqual(plate.strokeColor,stroke)
            XCTAssertEqual(plate.lineWidth,ShelfFolderPlateStyle.lineWidth)
            func samples<T>(_ key:String,as type:T.Type) throws -> [T] {
                let track = try XCTUnwrap(plate.animation(forKey:"shelf-folder-"+key) as? CAKeyframeAnimation)
                return try XCTUnwrap(track.values as? [T])
            }
            if !ShelfInteractionMotion.reduced {
                XCTAssertNil(plate.animation(forKey:"shelf-folder-opacity"))
                XCTAssertNil(plate.animation(forKey:"shelf-folder-fillColor"))
                XCTAssertNil(plate.animation(forKey:"shelf-folder-strokeColor"))
                XCTAssertNil(plate.animation(forKey:"shelf-folder-lineWidth"))
                if ShelfIconGeometry.shadowImage != nil {
                    let host = try XCTUnwrap(plate.superlayer)
                    let shadows = (host.sublayers ?? []).prefix { $0 !== plate }.filter { $0.contents != nil }
                    XCTAssertEqual(shadows.count,1)
                    let shadow = try XCTUnwrap(shadows.first)
                    let opacities = try XCTUnwrap((shadow.animation(forKey:"shelf-folder-opacity") as? CAKeyframeAnimation)?.values as? [Double])
                    XCTAssertEqual(try XCTUnwrap(opacities.first),Double(ShelfIconGeometry.shadowOpacity(liquidGlass:false,large:size != .small)),accuracy:0.01)
                    XCTAssertEqual(try XCTUnwrap(opacities.last),0,accuracy:0.01)
                }
                let paths = try samples("path",as:CGPath.self)
                let first = try XCTUnwrap(paths.first).boundingBoxOfPath
                XCTAssertEqual(first.width,path.boundingBoxOfPath.width,accuracy:0.01)
                XCTAssertEqual(first.height,path.boundingBoxOfPath.height,accuracy:0.01)
                XCTAssertEqual(paths.last,plate.path)
                try await Task.sleep(for:.milliseconds(110))
            }
            canvas.animateFolderClose(badgeText:nil,completion:root)
            XCTAssertTrue(canvas.folderPlate === plate)
            if !ShelfInteractionMotion.reduced {
                XCTAssertNil(plate.animation(forKey:"shelf-folder-fillColor"))
                XCTAssertNil(plate.animation(forKey:"shelf-folder-strokeColor"))
                XCTAssertNil(plate.animation(forKey:"shelf-folder-lineWidth"))
                let paths = try samples("path",as:CGPath.self)
                let first = try XCTUnwrap(paths.first).boundingBoxOfPath
                let expanded = try XCTUnwrap(plate.path).boundingBoxOfPath
                let closed = path.boundingBoxOfPath
                XCTAssertGreaterThan(first.width,closed.width)
                XCTAssertLessThan(first.width,expanded.width)
                let last = try XCTUnwrap(paths.last).boundingBoxOfPath
                XCTAssertEqual(last.width,closed.width,accuracy:0.01)
                XCTAssertEqual(last.height,closed.height,accuracy:0.01)
            }
            canvas.finishClosingFolder()
            XCTAssertTrue(plate.superlayer === slot)
            XCTAssertEqual(plate.fillColor,fill)
            XCTAssertEqual(plate.strokeColor,stroke)
            XCTAssertEqual(plate.lineWidth,ShelfFolderPlateStyle.lineWidth)
            XCTAssertEqual(plate.path,path)
            XCTAssertNil(plate.animationKeys())
        }
    }

    func testWideFolderKeepsRowsAndTitleOutsideGlass() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let apps = (0..<11).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        let folder = ShelfTileContent(id:"folder:dev",name:"Productivity",detail:"",folder:true,available:true,
            artwork:apps.flatMap(\.artwork),size:.eighteen,previewIDs:apps.map(\.id),category:true)
        canvas.style(.init(renderingMode:.liquidGlass))
        canvas.configureBrowse(mode:.categories,size:.eighteen)
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        let tile = try XCTUnwrap(canvas.content.tile(at:0))
        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
        canvas.animateScopeChange()
        XCTAssertLessThan(canvas.heading.frame.maxY,canvas.folderFrame.minY)
        XCTAssertTrue(canvas.bounds.contains(canvas.heading.frame))
        XCTAssertEqual(canvas.pageLayout.geometry.columns,folder.size.previewColumns)
        guard !ShelfInteractionMotion.reduced else { return }
        let icons = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers)
        XCTAssertEqual(icons.count,apps.count)
        try await Task.sleep(for:.milliseconds(180))
        for (i,icon) in icons.enumerated() {
            XCTAssertNil(icon.animation(forKey:"shelf-folder-opacity"))
            let track = try XCTUnwrap(icon.animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)
            let points = try XCTUnwrap(track.values as? [NSValue]).map(\.pointValue)
            let member = try XCTUnwrap(canvas.content.tile(at:i))
            XCTAssertTrue(member.inFolderFlight)
            XCTAssertTrue(canvas.convert(tile.previewFrame(i),from:tile).contains(try XCTUnwrap(points.first)))
            XCTAssertTrue(canvas.convert(member.artworkFrame,from:member).contains(try XCTUnwrap(points.last)))
        }
    }

    func testWideFolderCaptionAndBadgeStayWithTheirIcon() throws {
        _ = NSApplication.shared
        guard !ShelfInteractionMotion.reduced else { return }
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1440,height:1000))
        canvas.configureBrowse(mode:.categories,size:.eighteen)
        var apps = (0..<33).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        apps[5].notificationBadge = "2"
        var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.eighteen,category:true)
        folder.projectPreview(members:apps.map(\.id),limits:canvas.folderLimits)
        folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
        func checkAlignment() throws {
            let labels = try XCTUnwrap(canvas.content.folderLabels)
            let scroll = try XCTUnwrap(canvas.scroll.layer)
            let zoom = try XCTUnwrap(scroll.animation(forKey:"shelf-folder-transform") as? CAKeyframeAnimation)
            let transforms = try XCTUnwrap(zoom.values as? [NSValue])
            let icon = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers?[5])
            let travel = try XCTUnwrap(icon.animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)
            let points = try XCTUnwrap(travel.values as? [NSValue]).map(\.pointValue)
            let anchor = canvas.scroll.frame.minX+scroll.anchorPoint.x*scroll.bounds.width
            let errors = points.indices.map { i in
                let t = zoom.beginTime+zoom.duration*Double(i)/Double(points.count-1)
                let local = labels.position(icon.position,for:apps[5].id,factor:labels.factor(at:t))
                let transform = transforms[i].caTransform3DValue
                let x = anchor+(local.x-anchor)*transform.m11+transform.m41
                return abs(x-points[i].x)
            }
            XCTAssertLessThan(try XCTUnwrap(errors.max()),1)
        }
        canvas.animateScopeChange()
        try checkAlignment()
        canvas.cancelContentMotion()
        XCTAssertNil(canvas.content.folderLabels)
        canvas.animateFolderClose(badgeText:nil,completion:{})
        try checkAlignment()
        canvas.finishClosingFolder()
    }

    func testFolderIconsMoveTogetherOnStraightPathsAndLeadTheirLabels() throws {
        _ = NSApplication.shared
        guard !ShelfInteractionMotion.reduced else { return }
        let apps = (0..<33).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        for size in [ShelfFolderSize.four,.nine,.eighteen] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
            var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:size)
            folder.projectPreview(members:apps.map(\.id),limits:canvas.folderLimits)
            folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
            canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            func checkReveal() throws {
                func samples(_ layer:CALayer?) throws -> [Double] {
                    let track = try XCTUnwrap(layer?.animation(forKey:"shelf-folder-opacity") as? CAKeyframeAnimation)
                    return try XCTUnwrap(track.values as? [NSNumber]).map(\.doubleValue)
                }
                let layers = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers)
                let labels = try samples(canvas.scroll.layer)
                let page = canvas.pageLayout.geometry.indices(on:0)
                func track(_ index:Int,_ key:String) throws -> [NSValue] {
                    let animation = try XCTUnwrap(layers[index].animation(forKey:"shelf-folder-"+key) as? CAKeyframeAnimation)
                    return try XCTUnwrap(animation.values as? [NSValue])
                }
                let paths = try page.map { try track($0,"position").map(\.pointValue) }
                // A common progress must reconstruct every center on the line
                // between its endpoints, even for the four entrance icons.
                let reference = paths[0]
                let start = try XCTUnwrap(reference.first), end = try XCTUnwrap(reference.last)
                let length = hypot(end.x-start.x,end.y-start.y)
                XCTAssertGreaterThan(length,0)
                let progress = reference.map { hypot($0.x-start.x,$0.y-start.y)/length }
                XCTAssertTrue(zip(progress,progress.dropFirst()).allSatisfy { $0 <= $1 })
                for path in paths {
                    let a = try XCTUnwrap(path.first), b = try XCTUnwrap(path.last)
                    let deviation = zip(path,progress).map { point,t in
                        hypot(point.x-a.x-(b.x-a.x)*t,point.y-a.y-(b.y-a.y)*t)
                    }
                    XCTAssertLessThan(try XCTUnwrap(deviation.max()),0.01)
                }
                let corner = (size.previewRows-1)*canvas.pageLayout.geometry.columns+size.previewColumns-1
                let small = try track(corner,"transform")
                XCTAssertEqual(small,try track(corner+2,"transform"))
                let regular = try track(0,"transform")
                let middle = try XCTUnwrap(progress.indices.min { abs(progress[$0]-0.5) < abs(progress[$1]-0.5) })
                XCTAssertEqual(small[middle].caTransform3DValue.m11,regular[middle].caTransform3DValue.m11,accuracy:0.1)
                for index in [canvas.pageLayout.geometry.columns-1,try XCTUnwrap(page.last)] {
                    let icon = try samples(layers[index])
                    XCTAssertTrue(zip(icon,labels).allSatisfy { $0 > 0 || $1 == 0 })
                    XCTAssertTrue(zip(icon,labels).contains { $0 > 0 && $1 == 0 })
                    XCTAssertEqual(icon.max(),1)
                }
            }
            canvas.animateScopeChange()
            try checkReveal()
            canvas.cancelContentMotion()
            canvas.animateFolderClose(badgeText:nil,completion:{})
            try checkReveal()
            canvas.finishClosingFolder()
        }
    }

    func testFolderCropMatchesCompactCardsAndShortFirstPages() throws {
        _ = NSApplication.shared
        for (size,count,height,expected) in [(ShelfFolderSize.small,3,720,3),(.small,4,720,4),(.eighteen,17,500,12)] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:CGFloat(height)))
            let apps = (0..<count).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
            var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:size,category:size != .small)
            folder.projectPreview(members:apps.map(\.id),limits:canvas.folderLimits)
            folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
            canvas.configureBrowse(mode:folder.category ? .categories : .custom,size:size)
            canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
            let tile = try XCTUnwrap(canvas.content.tile(at:0))
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            canvas.animateScopeChange()
            if size == .small {
                XCTAssertEqual(canvas.pageLayout.geometry.columns,2)
                XCTAssertEqual(tile.previewFrame(0).minX,tile.previewFrame(2).minX)
            } else {
                XCTAssertEqual(canvas.pageLayout.geometry.rows,2)
                XCTAssertEqual(folder.directPreviewCount,expected)
                XCTAssertEqual(folder.miniatureCount,4)
            }
            if !ShelfInteractionMotion.reduced {
                let layers = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers)
                XCTAssertEqual(layers.filter { $0.animation(forKey:"shelf-folder-opacity") == nil }.count,expected)
            }
        }
    }

    func testEntranceIconsStaySeparatedOnWideHomeGrid() throws {
        _ = NSApplication.shared
        guard !ShelfInteractionMotion.reduced else { return }
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1440,height:720))
        let apps = (0..<33).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.four)
        folder.projectPreview(members:apps.map(\.id),limits:canvas.folderLimits)
        folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
        func checkSpacing() throws {
            let layers = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers)
            func samples(_ index:Int,_ key:String) throws -> [NSValue] {
                let track = try XCTUnwrap(layers[index].animation(forKey:"shelf-folder-"+key) as? CAKeyframeAnimation)
                return try XCTUnwrap(track.values as? [NSValue])
            }
            let first = try samples(9,"position"), right = try samples(10,"position"), below = try samples(17,"position")
            let scale = try samples(9,"transform")
            let body = ShelfIconGeometry.body(in:layers[9].bounds).width
            let gaps = first.indices.map { i in
                let p = first[i].pointValue
                return min(right[i].pointValue.x-p.x,below[i].pointValue.y-p.y)-scale[i].caTransform3DValue.m11*body
            }
            XCTAssertGreaterThan(try XCTUnwrap(gaps.min()),0)
        }
        canvas.animateScopeChange()
        try checkSpacing()
        canvas.cancelContentMotion()
        canvas.animateFolderClose(badgeText:nil,completion:{})
        try checkSpacing()
        canvas.finishClosingFolder()
    }

    func testWideCategoryFillsTrailingColumnAndKeepsEntrance() throws {
        _ = NSApplication.shared
        for (width,columns) in [(1000,9),(700,8)] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:CGFloat(width),height:720))
            let ids = (0..<45).map { "app:\($0)" }
            var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.twentySeven,category:true)
            folder.projectPreview(members:ids,limits:canvas.folderLimits)
            XCTAssertEqual(folder.folderColumns(count:ids.count,limits:canvas.folderLimits),columns)
            XCTAssertEqual(Array(folder.previewIDs.prefix(folder.directPreviewCount)),Array(ids.prefix(columns*3-1)))
            XCTAssertEqual(Set(folder.previewIDs).count,folder.previewIDs.count)
            let geometry = ShelfTileGeometry(content:folder,bounds:CGRect(x:0,y:0,width:580,height:180))
            let corner = geometry.previewFrame(folder.size.previewCapacity-1)
            for row in 1...2 {
                XCTAssertEqual(geometry.previewFrame(row*columns-1).midX,corner.midX)
            }
            let last = geometry.entrancePreviewFrame(3)
            XCTAssertEqual(last.maxX,corner.maxX,accuracy:0.001)
            XCTAssertEqual(last.maxY,corner.maxY,accuracy:0.001)
        }
    }

    func testOverflowFolderUsesAvailableColumns() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.configuration.density = .compact
        let apps = (0..<120).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) }
        let folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.four)
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.columns,8)
        XCTAssertFalse(canvas.pageIndicators.frame.isEmpty)
        XCTAssertTrue(canvas.folderFrame.contains(canvas.pageIndicators.frame))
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
        XCTAssertEqual(canvas.liftLayer.shadowOpacity,0)
        if ShelfIconGeometry.shadowImage != nil {
            XCTAssertTrue(canvas.liftRestingShadowLayer.superlayer === canvas.liftLayer)
            XCTAssertGreaterThan(canvas.liftRestingShadowLayer.opacity,0)
            if !ShelfInteractionMotion.reduced {
                XCTAssertNotNil(canvas.liftRestingShadowLayer.animation(forKey:"shelf-opacity"))
            }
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
        for _ in 0..<100 where portal.presentationAnimating { try await Task.sleep(for:.milliseconds(15)) }
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init(renderingMode:.liquidGlass))
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        for _ in 0..<100 where portal.presentationAnimating { try await Task.sleep(for:.milliseconds(15)) }
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(canvas.material.usesLiquidGlass)
        portal.configure(.init(),alignment:.center,animation:.softFocus,style:.init())
        XCTAssertTrue(canvas.settingsButton.subviews.first?.isHidden == true,"Header action shadow host must stay hidden in Normal mode")
        let reopened = try XCTUnwrap(portal.panel)
        XCTAssertTrue(reopened.isVisible)
        portal.dismiss(.escape)
        let host = try XCTUnwrap(reopened.contentView as? ShelfRevealHost)
        XCTAssertTrue(host.canvas === canvas)
        XCTAssertEqual(host.frame.origin,.zero)
        for _ in 0..<100 where portal.presentationAnimating { try await Task.sleep(for:.milliseconds(15)) }
        XCTAssertFalse(reopened.isVisible)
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
        XCTAssertEqual(canvas.search.controlStyle,.calibratedGlass)
        XCTAssertEqual(canvas.modePicker.controlStyle,.calibratedGlass)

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
        XCTAssertEqual(canvas.search.controlStyle,.glass)
        XCTAssertEqual(canvas.modePicker.controlStyle,.glass)
        XCTAssertEqual(canvas.settingsButton.controlStyle,.glass)
        XCTAssertFalse(canvas.letterIndex.markerSurface.calibratedGlass)
        XCTAssertFalse(tile.removeButton.calibratedGlass)

        // Switching back to Genie Fast restores calibrated controls cleanly.
        portal.configure(.init(),alignment:.center,animation:.genieFast,style:.init(renderingMode:.liquidGlass))
        XCTAssertTrue(canvas.calibratedGlassControls)
        XCTAssertEqual(canvas.search.controlStyle,.calibratedGlass)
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

    func testOverflowFolderColumnsKeepPreviewGridPopulatedAndAligned() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let limits = canvas.folderLimits
        for count in 5...10 {
            let ids = (0..<count).map { "app:\($0)" }
            var categoryFour = ShelfTileContent(id:"category:Test",name:"Test",detail:"",folder:true,available:true,size:.four,category:true)
            categoryFour.projectPreview(members:ids,limits:limits)
            let columns = categoryFour.folderColumns(count:count,limits:limits)
            XCTAssertEqual(columns,min(limits.columns,count-2))
            XCTAssertEqual(categoryFour.directPreviewCount,3)
            XCTAssertEqual(Array(categoryFour.previewIDs.prefix(3)),[0,1,columns].map { ids[$0] })
            XCTAssertEqual(categoryFour.miniatureCount,min(4,count-3))
            XCTAssertEqual(categoryFour.previewIDs[3],ids[columns+1])
            XCTAssertEqual(Set(categoryFour.previewIDs).count,categoryFour.previewIDs.count)
        }
        for (count,expectedColumns) in [(4,2),(6,4)] {
            let ids = (0..<count).map { "app:\($0)" }
            var homeFour = ShelfTileContent(id:"folder:test",name:"Test",detail:"",folder:true,available:true,size:.four,category:false)
            homeFour.projectPreview(members:ids,limits:limits)
            XCTAssertEqual(homeFour.folderColumns(count:count,limits:limits),expectedColumns)
            XCTAssertEqual(homeFour.directPreviewCount,3)
            XCTAssertEqual(homeFour.miniatureCount,count-3)
            XCTAssertEqual(Set(homeFour.previewIDs).count,count)
        }
        for count in 10...19 {
            let ids = (0..<count).map { "app:\($0)" }
            var categoryNine = ShelfTileContent(id:"category:Nine",name:"Nine",detail:"",folder:true,available:true,size:.nine,category:true)
            categoryNine.projectPreview(members:ids,limits:limits)
            let columns = categoryNine.folderColumns(count:count,limits:limits)
            XCTAssertEqual(categoryNine.directPreviewCount,8)
            XCTAssertEqual(categoryNine.miniatureCount,min(4,count-8))
            XCTAssertEqual(categoryNine.previewIDs[8],ids[2*columns+2])
        }
        for count in 10...12 {
            let ids = (0..<count).map { "app:\($0)" }
            var smallFolder = ShelfTileContent(id:"folder:small",name:"Small",detail:"",folder:true,available:true,size:.small,category:false)
            smallFolder.projectPreview(members:ids,limits:limits)
            XCTAssertEqual(smallFolder.previewIDs.count,9)
        }

        let apps = (0..<6).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        var category = ShelfTileContent(id:"category:Six",name:"Graphics & Design",detail:"",folder:true,available:true,size:.four,category:true)
        category.projectPreview(members:apps.map(\.id),limits:limits)
        category.artwork = Array(repeating:ShelfTileContent.placeholder,count:category.previewIDs.count)
        canvas.configureBrowse(mode:.categories,size:.four)
        canvas.project([category],scope:nil,title:"",searching:false,selection:nil)
        _ = try XCTUnwrap(canvas.folderAnchor(category.id))
        canvas.project(apps,scope:category.id,title:category.name,searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.columns,4)
        XCTAssertEqual(canvas.pageLayout.geometry.rows,2)
        canvas.animateScopeChange()
        if !ShelfInteractionMotion.reduced {
            let layers = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers)
            XCTAssertEqual(layers.count,7)
            let previewGrid = try XCTUnwrap(layers.last)
            XCTAssertEqual(previewGrid.sublayers?.count,2)
            XCTAssertNotNil(previewGrid.animation(forKey:"shelf-folder-opacity"))
            for index in [0,1,4,5] {
                XCTAssertNil(layers[index].animation(forKey:"shelf-folder-opacity"))
            }
            for index in [2,3] {
                XCTAssertNotNil(layers[index].animation(forKey:"shelf-folder-opacity"))
            }
            func positions(_ index:Int) throws -> [CGPoint] {
                let track = try XCTUnwrap(layers[index].animation(forKey:"shelf-folder-position") as? CAKeyframeAnimation)
                return try XCTUnwrap(track.values as? [NSValue]).map(\.pointValue)
            }
            let p0 = try positions(0), p1 = try positions(1), p4 = try positions(4), p5 = try positions(5)
            for i in p0.indices {
                XCTAssertGreaterThan(p1[i].x,p0[i].x)
                XCTAssertGreaterThan(p4[i].y,p0[i].y)
                XCTAssertGreaterThan(p5[i].x,p4[i].x)
                XCTAssertGreaterThan(p5[i].y,p1[i].y)
            }
        }
        canvas.cancelContentMotion()
    }

    func testClosingFolderRefreshesRetainedPreviewAfterInFolderMembershipChange() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let limits = canvas.folderLimits
        let apps = (0..<11).map {
            ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder])
        }
        var folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,size:.small,category:false)
        folder.projectPreview(members:apps.map(\.id),limits:limits)
        folder.artwork = Array(repeating:ShelfTileContent.placeholder,count:folder.previewIDs.count)
        canvas.configureBrowse(mode:.custom,size:.small)
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.columns,4)
        XCTAssertEqual(canvas.folderMorph?.sourceTile.content?.previewIDs,[0,1,2,4,5,6,8,9,10].map { "app:\($0)" })

        canvas.project(Array(apps.prefix(10)),scope:folder.id,title:folder.name,searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.columns,3)
        canvas.animateFolderClose(badgeText:nil,completion:{})
        XCTAssertEqual(canvas.folderMorph?.sourceTile.content?.previewIDs,(0..<9).map { "app:\($0)" })
        if !ShelfInteractionMotion.reduced {
            let layers = try XCTUnwrap(canvas.folderMorph?.overlay.layer?.sublayers)
            XCTAssertEqual(layers.count,10)
            for index in 0..<9 {
                XCTAssertNil(layers[index].animation(forKey:"shelf-folder-opacity"))
            }
            XCTAssertNotNil(layers[9].animation(forKey:"shelf-folder-opacity"))
        }
        canvas.finishClosingFolder()
    }

    func testClosingFolderRebindsScopeAfterCrossFolderSwitch() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let context = try XCTUnwrap(CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,
                                              space:CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemBlue.cgColor); context.fill(CGRect(x:0,y:0,width:4,height:4))
        let blue = try XCTUnwrap(context.makeImage())
        context.setFillColor(NSColor.systemRed.cgColor); context.fill(CGRect(x:0,y:0,width:4,height:4))
        let red = try XCTUnwrap(context.makeImage())

        let limits = canvas.folderLimits
        let appsA = (0..<5).map {
            ShelfTileContent(id:"a:\($0)",name:"A \($0)",detail:"",folder:false,available:true,artwork:[$0 == 0 ? blue : red])
        }
        let appsB = (0..<6).map {
            ShelfTileContent(id:"b:\($0)",name:"B \($0)",detail:"",folder:false,available:true,artwork:[blue])
        }
        var folderA = ShelfTileContent(id:"folder:a",name:"Alpha",detail:"",folder:true,available:true,size:.small,category:false)
        folderA.projectPreview(members:appsA.map(\.id),limits:limits)
        folderA.artwork = folderA.previewIDs.map { id in appsA.first(where:{ $0.id == id })?.artwork.first ?? ShelfTileContent.placeholder }
        var folderB = ShelfTileContent(id:"folder:b",name:"Beta",detail:"",folder:true,available:true,size:.four,category:false)
        folderB.projectPreview(members:appsB.map(\.id),limits:limits)
        folderB.artwork = Array(repeating:blue,count:folderB.previewIDs.count)
        let originalBPreview = folderB.previewIDs

        canvas.configureBrowse(mode:.custom,size:.small)
        canvas.project([folderA,folderB],scope:nil,title:"",searching:false,selection:nil)
        window.layoutIfNeeded()
        canvas.displayIfNeeded()

        _ = try XCTUnwrap(canvas.folderAnchor(folderB.id))
        canvas.project(appsB,scope:folderB.id,title:folderB.name,searching:false,selection:nil)
        let reorderedA = [appsA[1],appsA[0],appsA[2],appsA[3],appsA[4]]
        canvas.project(reorderedA,scope:folderA.id,title:folderA.name,searching:false,selection:nil)
        XCTAssertEqual(canvas.folderMorph?.sourceTile.content?.id,folderA.id)

        canvas.animateFolderClose(badgeText:nil,completion:{})
        XCTAssertEqual(canvas.folderMorph?.sourceTile.content?.previewIDs,["a:1","a:0","a:2","a:3","a:4"])
        let updatedA = try XCTUnwrap(canvas.folderMorph?.sourceTile.content)
        canvas.finishClosingFolder()

        canvas.project([updatedA,folderB],scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.content.tile(at:1)?.content?.previewIDs,originalBPreview)
    }
}
