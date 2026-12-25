import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfAnimationModeTests: XCTestCase {
    private enum WaitFailure: Error { case timeout }

    @MainActor private func waitUntil(_ message: String, timeout: TimeInterval = 1.5,
                                     file: StaticString = #filePath, line: UInt = #line,
                                     _ predicate: () -> Bool) async throws {
        let deadline = CACurrentMediaTime()+timeout
        while !predicate() {
            guard CACurrentMediaTime() < deadline else {
                XCTFail(message,file:file,line:line)
                throw WaitFailure.timeout
            }
            try await Task.sleep(nanoseconds:5_000_000)
        }
    }

    @MainActor private func withPortal(animation: ShelfAnimation,
        _ body: @MainActor (ShelfPortal,NSScreen,NSRect) async throws -> Void) async throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "Motion-mode tests require normal motion; stationary reduction has separate coverage")
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:animation)
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        do {
            try await body(portal,screen,anchor)
            try await portal.stop()
        } catch {
            try? await portal.stop()
            throw error
        }
    }

    @MainActor func testPanelModesShareLandingReturnAndFastPlaybackThroughTheCompositor() async throws {
        var reference: [Bool:[Double]] = [:]
        for animation in [ShelfAnimation.scale,.scaleFast,.softFocus,.softFocusFast] {
            try await withPortal(animation:animation) { portal,screen,anchor in
                let anchor = anchor.insetBy(dx:-30,dy:0)
                let fast = animation == .scaleFast || animation == .softFocusFast
                let style = TaskbarStyle(renderingMode:fast ? .liquidGlass : .normal)
                portal.toggle(at:anchor,on:screen,style:style)
                let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
                for closing in [false,true] {
                    if closing { portal.dismiss(.escape) }
                    try await self.waitUntil("No compositor tracks") { host.isRevealing }
                    let shadow = try XCTUnwrap(host.softShadow.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                    let folder = ShelfFolderMotion(closing:closing,reduced:false,previous:nil)
                    XCTAssertEqual(shadow.duration,folder.duration/(fast ? 1.3 : 1),accuracy:0.00001)
                    let tracks = try XCTUnwrap(shadow.animations as? [CAKeyframeAnimation])
                    let samples = try XCTUnwrap(tracks.first { $0.keyPath == "transform" }?.values as? [NSValue])
                    let grid = try XCTUnwrap(host.canvas.layer?.superlayer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                    let travel = try XCTUnwrap(grid.animations as? [CAKeyframeAnimation])
                    XCTAssertEqual(host.softShadow.convertTime(100,from:nil),100,accuracy:0.001)
                    XCTAssertEqual(shadow.beginTime,grid.beginTime,accuracy:0.001)
                    for key in ["position","transform"] {
                        let values = try XCTUnwrap(travel.first { $0.keyPath == key }?.values as? [NSValue])
                        XCTAssertEqual(values,tracks.first { $0.keyPath == key }?.values as? [NSValue])
                    }
                    let widths = samples.map { $0.caTransform3DValue.m11 }
                    XCTAssertEqual(samples.contains { $0.caTransform3DValue.m24 != 0 },!animation.usesSoftFocus)
                    XCTAssertEqual(samples.first?.caTransform3DValue.m24,0)
                    XCTAssertEqual(samples.last?.caTransform3DValue.m24,0)
                    let shadows = try XCTUnwrap(tracks.first { $0.keyPath == "shadowPath" }?.values as? [CGPath])
                    let seed = closing ? shadows.count-1 : 0
                    let rect = shadows[seed].boundingBoxOfPath
                    XCTAssertEqual(rect.width*widths[seed],anchor.width,accuracy:0.01)
                    XCTAssertEqual(rect.height*widths[seed],anchor.height,accuracy:0.01)
                    let clip = try XCTUnwrap(host.canvas.superview?.superview)
                    let mask = try XCTUnwrap(clip.layer?.mask?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                    let paths = try XCTUnwrap((mask.animations as? [CAKeyframeAnimation])?.first { $0.keyPath == "path" }?.values as? [CGPath])
                    XCTAssertEqual(paths,shadows)
                    if animation.usesScale {
                        let panel = try XCTUnwrap(host.window)
                        let button = host.convert(panel.convertFromScreen(anchor),from:nil)
                        let aperture = try XCTUnwrap(host.layer?.mask as? CAShapeLayer)
                        let cutout = try XCTUnwrap(aperture.path)
                        let rule:CGPathFillRule = aperture.fillRule == .evenOdd ? .evenOdd : .winding
                        XCTAssertFalse(cutout.contains(CGPoint(x:button.midX,y:button.midY),using:rule))
                        XCTAssertTrue(cutout.contains(CGPoint(x:button.midX,y:button.minY-4),using:rule))
                        let parent = host.canvas.usesLiquidGlass ? host : host.canvas.superview
                        let plate = try XCTUnwrap(parent?.subviews.compactMap { $0 as? MaterialSurface }.first?.layer)
                        let group = plate.animation(forKey:"shelf-reveal") as? CAAnimationGroup
                        XCTAssertEqual(plate.opacity,1)
                        XCTAssertFalse(group?.animations?.contains { ($0 as? CAPropertyAnimation)?.keyPath == "opacity" } == true)
                    }
                    if host.canvas.usesLiquidGlass {
                        let exterior = try XCTUnwrap(host.softShadow.mask as? CAShapeLayer)
                        let cutout = try XCTUnwrap(exterior.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                        let cutouts = try XCTUnwrap((cutout.animations?.first as? CAKeyframeAnimation)?.values as? [CGPath])
                        let rule:CGPathFillRule = exterior.fillRule == .evenOdd ? .evenOdd : .winding
                        XCTAssertEqual(cutout.duration,shadow.duration)
                        XCTAssertEqual(cutouts.count,paths.count)
                        for (path,mask) in zip(paths,cutouts) {
                            let rect = path.boundingBoxOfPath
                            XCTAssertFalse(mask.contains(CGPoint(x:rect.midX,y:rect.midY),using:rule))
                            XCTAssertTrue(mask.contains(CGPoint(x:rect.midX,y:rect.minY-2),using:rule))
                        }
                        let plate = try XCTUnwrap(host.subviews.compactMap { $0 as? MaterialSurface }.first)
                        let layer = try XCTUnwrap(plate.layer)
                        let group = try XCTUnwrap(layer.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                        if animation.usesScale {
                            let edge = try XCTUnwrap(layer.mask)
                            let mask = try XCTUnwrap(edge.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                            let outline = try XCTUnwrap(mask.animations?.first as? CAKeyframeAnimation)
                            let contours = try XCTUnwrap(outline.values as? [CGPath])
                            let landed = closing ? contours.first : contours.last
                            let bounds = try XCTUnwrap(landed).boundingBoxOfPath
                            XCTAssertTrue(edge.bounds.contains(bounds))
                            XCTAssertTrue(bounds.contains(layer.bounds.insetBy(dx:-1,dy:-1)))
                            XCTAssertEqual(edge.convertTime(100,from:nil),100,accuracy:0.001)
                        }
                        let glass = try XCTUnwrap((group.animations as? [CAKeyframeAnimation])?.first { $0.keyPath == "transform" }?.values as? [NSValue])
                        let origins = try XCTUnwrap(travel.first { $0.keyPath == "position" }?.values as? [NSValue])
                        XCTAssertEqual(group.duration,grid.duration)
                        XCTAssertEqual(glass.count,paths.count)
                        func project(_ point:CGPoint,_ m:CATransform3D,_ position:CGPoint) -> CGPoint {
                            let w = m.m14*point.x + m.m24*point.y + m.m44
                            return CGPoint(x:position.x+(m.m11*point.x+m.m21*point.y+m.m41)/w,
                                           y:position.y+(m.m12*point.x+m.m22*point.y+m.m42)/w)
                        }
                        for (i,value) in glass.enumerated() {
                            let aperture = paths[i].boundingBoxOfPath
                            for edge in [CGFloat(0),1] {
                                let local = CGPoint(x:(0.5-layer.anchorPoint.x)*layer.bounds.width,
                                                    y:(edge-layer.anchorPoint.y)*layer.bounds.height)
                                let point = CGPoint(x:layer.bounds.width/2,y:aperture.minY+edge*aperture.height)
                                let expected = project(point,samples[i].caTransform3DValue,origins[i].pointValue)
                                let actual = project(local,value.caTransform3DValue,layer.position)
                                XCTAssertEqual(actual.x,expected.x,accuracy:0.01)
                                XCTAssertEqual(actual.y,expected.y,accuracy:0.01)
                            }
                        }
                    }
                    // The aperture height in screen space is shared by both
                    // styles, including the independent perspective transform.
                    let heights = paths.indices.map { i -> Double in
                        let rect = paths[i].boundingBoxOfPath
                        let m = samples[i].caTransform3DValue
                        func y(_ v:Double) -> Double { (v*m.m22+m.m42)/(v*m.m24+m.m44) }
                        return y(rect.maxY)-y(rect.minY)
                    }
                    if animation.usesScale && !closing {
                        // During the vertical rise, the base stays pinned and the
                        // opening grows more in height than in width.
                        let early = try XCTUnwrap(heights.firstIndex { $0 >= anchor.height * 1.5 })
                        let positions = try XCTUnwrap(travel.first { $0.keyPath == "position" }?.values as? [NSValue])
                        func bottom(_ i: Int) -> Double {
                            let v = paths[i].boundingBoxOfPath.maxY
                            let m = samples[i].caTransform3DValue
                            return positions[i].pointValue.y + (v*m.m22+m.m42)/(v*m.m24+m.m44)
                        }
                        XCTAssertEqual(bottom(early),bottom(seed),accuracy:0.5)
                        let width = paths[early].boundingBoxOfPath.width * widths[early]
                        XCTAssertLessThan(width-anchor.width,heights[early]-anchor.height)
                    }
                    if let expected = reference[closing] {
                        XCTAssertEqual(heights.count,expected.count)
                        // Only the initial Scale rise differs from the shared spring.
                        let start = !closing && animation.usesSoftFocus ? Int(ceil(Double(heights.count-1)*0.22/folder.duration)) : 0
                        for (actual,baseline) in zip(heights,expected).dropFirst(start) {
                            XCTAssertEqual(actual,baseline,accuracy:0.01)
                        }
                    } else { reference[closing] = heights }
                    let content = try XCTUnwrap(host.canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                    let filters = try XCTUnwrap(content.animations as? [CAKeyframeAnimation])
                    let blur = filters.first { $0.keyPath == ShelfRevealHost.focusPath }
                    XCTAssertEqual(blur != nil,animation.usesSoftFocus)
                    if animation.usesScale {
                        let opacity = try XCTUnwrap(filters.first { $0.keyPath == "opacity" }?.values as? [NSNumber])
                        let full = try XCTUnwrap(heights.max())
                        let mid = try XCTUnwrap(heights.firstIndex { (0.6...0.7).contains($0 / full) })
                        XCTAssertEqual(opacity[seed].doubleValue,0)
                        if !closing {
                            let rise = try XCTUnwrap(heights.firstIndex { $0 >= anchor.height * 2 })
                            XCTAssertGreaterThan(opacity[rise].doubleValue,0.05)
                        }
                        let fit = try XCTUnwrap(filters.first { $0.keyPath == "transform" }?.values as? [NSValue])
                        let transforms = fit.map { $0.caTransform3DValue }
                        XCTAssertEqual(transforms.count,paths.count)
                        for (i,(m,path)) in zip(transforms,paths).enumerated() {
                            XCTAssertEqual(m.m11,m.m22,accuracy:0.001)
                            XCTAssertEqual(m.m41+host.canvas.bounds.width*m.m11/2,host.canvas.bounds.width/2,accuracy:0.01)
                            XCTAssertEqual(m.m42,path.boundingBoxOfPath.minY,accuracy:0.01)
                            let p = samples[i].caTransform3DValue
                            let topY = path.boundingBoxOfPath.minY
                            let projectedTop = (p.m11*m.m11)/(p.m24*topY+p.m44)
                            XCTAssertLessThanOrEqual(projectedTop,1.001)
                        }
                        let seedArt = widths[seed]*transforms[seed].m11
                        XCTAssertGreaterThan(seedArt,0.70)
                        XCTAssertLessThan(seedArt,1.0)
                        let open = closing ? 0 : paths.count-1
                        XCTAssertEqual(transforms[open].m11,1,accuracy:0.001)
                        XCTAssertEqual(transforms[open].m41,0,accuracy:0.001)
                        XCTAssertEqual(transforms[open].m42,0,accuracy:0.001)
                        XCTAssertGreaterThan(transforms[mid].m11,1.2)
                        XCTAssertEqual(opacity[mid].doubleValue,1)
                    }
                    if let blur {
                        let values = try XCTUnwrap(blur.values as? [NSNumber])
                        XCTAssertEqual(values.count,widths.count)
                        let alpha = try XCTUnwrap(filters.first { $0.keyPath == "opacity" }?.values as? [NSNumber])
                        let peak = try XCTUnwrap(values.map(\.doubleValue).max())
                        XCTAssertTrue(zip(alpha,values).contains { $0.doubleValue > 0 && $1.doubleValue == peak })
                        XCTAssertTrue(zip(alpha,values).contains { $0.doubleValue == 1 && $1.doubleValue > 0 })
                    }
                    try await self.waitUntil("Panel did not settle") { !portal.presentationAnimating }
                    XCTAssertEqual(portal.revealProgress,closing ? 0 : 1)
                    XCTAssertNil(host.layer?.mask)
                }
            }
        }
    }

    @MainActor func testScaleReplayInterruptsWithoutRetimingInteractiveLayers() async throws {
        try await withPortal(animation:.scaleFast) { portal,screen,anchor in
            let style = TaskbarStyle(renderingMode:.liquidGlass)
            portal.prepareGesturePresentation { (anchor,screen) }
            try await self.waitUntil("Missing hidden preparation") { portal.panel != nil }
            let panel = try XCTUnwrap(portal.panel)
            let host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            for round in 0...1 {
                portal.toggle(at:anchor,on:screen,style:style)
                try await self.waitUntil("No motion") { host.isRevealing && portal.revealProgress > 0.1 }
                let scroll = try XCTUnwrap(host.canvas.scroll.layer)
                for layer in [host.layer,host.canvas.layer,scroll,host.canvas.search.layer].compactMap({$0}) {
                    XCTAssertEqual(layer.convertTime(100,from:nil),100,accuracy:0.001)
                }
                if round == 1 {
                    portal.dismiss(.escape)
                    let turning = portal.revealProgress
                    try await self.waitUntil("No reversed motion") { portal.revealProgress < turning && host.isRevealing }
                    portal.toggle(at:anchor,on:screen,style:style)
                }
                try await self.waitUntil("No settlement") { !portal.presentationAnimating }
                XCTAssertNil(scroll.animation(forKey:ShelfScalePlan.gridKey))
                XCTAssertEqual(host.softShadow.beginTime,0)
                XCTAssertTrue(panel.isVisible)
                try self.sendKey(125,"\u{f701}",to:panel)
                XCTAssertTrue(panel.firstResponder === host.canvas.content)
                portal.dismiss(.escape)
                try await self.waitUntil("No close") { !portal.occupied }
            }
        }
    }

    @MainActor func testGlassLandingRetainsTheMovingPlateThroughEarlyInputAndClose() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Native glass requires macOS 26") }
        try await withPortal(animation:.softFocus) { portal,screen,anchor in
            portal.toggle(at:anchor.insetBy(dx:-30,dy:0),on:screen,style:.init(renderingMode:.liquidGlass))
            let panel = try XCTUnwrap(portal.panel)
            let host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            try await self.waitUntil("No opening progress") { portal.revealProgress > 0.1 }
            let clip = try XCTUnwrap(host.canvas.superview?.superview)
            let glass = try XCTUnwrap(host.subviews.compactMap { $0 as? MaterialSurface }.first)
            let full = host.canvas.bounds.size
            XCTAssertEqual(glass.bounds.size,full)
            XCTAssertNotNil(clip.layer?.mask)
            let track = try XCTUnwrap(host.canvas.layer?.animation(forKey:"shelf-reveal"))
            try await self.waitUntil("No landing") { CACurrentMediaTime()-track.beginTime > track.duration*0.75 }
            try self.sendKey(125,"\u{f701}",to:panel)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(glass.superview === host)
            XCTAssertNil(clip.layer?.mask)
            XCTAssertNil(glass.layer?.animation(forKey:"shelf-reveal"))
            XCTAssertTrue(host.canvas.material.isHidden)
            XCTAssertEqual(glass.frame,host.canvas.convert(host.canvas.bounds,to:host))
            portal.dismiss(.escape)
            try await self.waitUntil("Glass did not contract") { (glass.layer?.presentation()?.transform.m11 ?? 1) < 0.5 }
            XCTAssertTrue(glass.superview === host)
            portal.dismiss(.settings)
            XCTAssertNil(glass.superview)
            XCTAssertFalse(host.canvas.material.isHidden)
        }
    }

    @MainActor private func sendKey(_ code:UInt16, _ text:String, to panel:NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
            context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code))
        NSApp.sendEvent(event)
    }

    @MainActor func testEmptyLaunchAcceptsDiscoveryAndInputDuringLanding() async throws {
        try await withPortal(animation:.softFocus) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            let canvas = try XCTUnwrap(portal.canvas)
            try await self.waitUntil("No opening progress") { portal.revealProgress > 0.1 }
            portal.applyCatalogue([ShelfApplication(id:"Calendar",name:"Calendar",
                url:URL(fileURLWithPath:"/System/Applications/Calendar.app"),alternatives:[],revision:"1",keys:[])])
            XCTAssertEqual(canvas.items.count,1)
            let panel = try XCTUnwrap(portal.panel)
            let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal"))
            try await self.waitUntil("No landing") { CACurrentMediaTime()-group.beginTime > group.duration*0.75 }
            XCTAssertTrue(portal.presentationAnimating)
            try self.sendKey(125,"\u{f701}",to:panel)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertTrue(panel.firstResponder === canvas.content)
        }
    }

    @MainActor func testLandingInputTargetsTheDisplayedAppBeforeCatalogueReplacement() async throws {
        for keyboard in [false,true] {
            try await withPortal(animation:.scale) { portal,screen,anchor in
                func app(_ name:String) -> ShelfApplication {
                    ShelfApplication(id:name,name:name,url:URL(fileURLWithPath:"/System/Applications/"+name+".app"),
                                     alternatives:[],revision:"1",keys:[])
                }
                portal.toggle(at:anchor,on:screen,style:.init())
                let canvas = try XCTUnwrap(portal.canvas)
                let panel = try XCTUnwrap(portal.panel)
                try await self.waitUntil("Opening did not start") { portal.revealProgress > 0.1 }
                portal.applyCatalogue([app("Calculator")])
                try self.sendKey(125,"\u{f701}",to:panel)
                let original = try XCTUnwrap(canvas.selected)
                let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal"))
                try await self.waitUntil("No landing") { CACurrentMediaTime()-group.beginTime > group.duration*0.75 }
                portal.applyCatalogue([app("Calendar")],confirmed:true)
                var target: String?
                if keyboard {
                    canvas.activateFocused = { [weak canvas] in target = canvas?.selected }
                    try self.sendKey(36,"\r",to:panel)
                } else {
                    canvas.armInput = { target = $0 }
                    let tile = try XCTUnwrap(canvas.content.tile(at:0))
                    let art = tile.visibleArtworkFrame
                    let point = tile.convert(NSPoint(x:art.midX,y:art.midY),to:nil)
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
                        context:nil,eventNumber:1,clickCount:1,pressure:1))
                    NSApp.sendEvent(event)
                }
                XCTAssertEqual(target,original)
                try await self.waitUntil("Catalogue did not refresh") { canvas.items.first?.name == "Calendar" }
            }
        }
    }

    @MainActor func testColdRevealPreservesRapidTypingThroughSettlement() async throws {
        for animation in [ShelfAnimation.softFocus,.scale] {
            try await withPortal(animation:animation) { portal,screen,anchor in
                let style = TaskbarStyle(renderingMode:animation == .scale ? .liquidGlass : .normal)
                portal.toggle(at:anchor,on:screen,style:style)
                let panel = try XCTUnwrap(portal.panel)
                let canvas = try XCTUnwrap(portal.canvas)
                XCTAssertTrue(panel.isKeyWindow)
                XCTAssertTrue(portal.presentationAnimating)
                try self.sendKey(0,"a",to:panel)
                try self.sendKey(11,"b",to:panel)
                try self.sendKey(8,"c",to:panel)
                try await self.waitUntil("Opening did not settle") { !portal.presentationAnimating }
                XCTAssertEqual(portal.intent.query,"abc")
                XCTAssertEqual(canvas.search.activeEditor?.string,"abc")
            }
        }
    }

    @MainActor func testColdRevealKeepsKeyboardNavigationThroughSettlement() async throws {
        try await withPortal(animation:.softFocus) { portal,screen,anchor in
            portal.applyCatalogue(["Calculator","Calendar"].map {
                ShelfApplication(id:$0,name:$0,url:URL(fileURLWithPath:"/System/Applications/"+$0+".app"),
                                 alternatives:[],revision:"1",keys:[])
            })
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel)
            let canvas = try XCTUnwrap(portal.canvas)
            try self.sendKey(125,"\u{f701}",to:panel)
            XCTAssertTrue(panel.firstResponder === canvas.content)
            let selected = try XCTUnwrap(canvas.selected)
            try self.sendKey(124,"\u{f703}",to:panel)
            XCTAssertNotEqual(canvas.selected,selected)
            try await self.waitUntil("Opening did not settle") { !portal.presentationAnimating }
            XCTAssertTrue(panel.firstResponder === canvas.content)
            XCTAssertTrue(canvas.keyboardFocusVisible)
            XCTAssertNil(canvas.search.activeEditor)
        }
    }

    @MainActor func testHiddenPanelSurvivesFlatRevealsWithoutRestoringTheLastSearch() async throws {
        try await withPortal(animation:.softFocusFast) { portal,screen,anchor in
            try await self.waitUntil("Panel was not prepared after discovery") { portal.panel != nil }
            let panel = try XCTUnwrap(portal.panel)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.isKeyWindow)
            XCTAssertNil(portal.canvas?.search.activeEditor)
            XCTAssertFalse(portal.occupied)
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.panel === panel)
            try await self.waitUntil("Opening did not settle") { !portal.presentationAnimating }
            let canvas = try XCTUnwrap(portal.canvas)
            XCTAssertNotNil(canvas.search.activeEditor)
            canvas.search.text = "Calendar"
            canvas.queryChanged?("Calendar")
            try await self.waitUntil("Search was not projected") { canvas.searching }
            portal.dismiss(.escape)
            try await self.waitUntil("Panel did not close") { !portal.occupied }

            let glass = TaskbarStyle(renderingMode:.liquidGlass)
            portal.configure(.init(),alignment:.center,animation:.scaleFast,style:glass)
            portal.toggle(at:anchor,on:screen,style:glass)
            XCTAssertTrue(portal.panel === panel)
            XCTAssertTrue(canvas.usesLiquidGlass)
            XCTAssertFalse(canvas.searching)
            XCTAssertEqual(canvas.search.text,"")
            try await self.waitUntil("Reopening did not settle") { !portal.presentationAnimating }
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(portal.intent.query.isEmpty)
            XCTAssertEqual(canvas.search.activeEditor?.string,"")
        }
    }

    @MainActor func testBothPanelStylesReverseFromTheMovingPlate() async throws {
        for animation in [ShelfAnimation.scaleFast,.softFocus] {
            try await withPortal(animation:animation) { portal,screen,anchor in
                portal.toggle(at:anchor,on:screen,style:.init())
                let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
                try await self.waitUntil("No opening progress") { portal.revealProgress > 0.1 }
                portal.dismiss(.escape)
                try await self.waitUntil("No closing trajectory") {
                    guard let group = host.softShadow.animation(forKey:"shelf-reveal") as? CAAnimationGroup,
                          let tracks = group.animations as? [CAKeyframeAnimation],
                          let values = tracks.first(where:{ $0.keyPath == "transform" })?.values as? [NSValue],
                          let first = values.first, let last = values.last,
                          last.caTransform3DValue.m11 < first.caTransform3DValue.m11 else { return false }
                    XCTAssertGreaterThan(values[1].caTransform3DValue.m11,first.caTransform3DValue.m11)
                    return true
                }
                try await self.waitUntil("Reversed close did not finish") { !portal.occupied }
            }
        }
    }

    @MainActor func testCancellingBeforeTheFirstTickDoesNotPlayStationaryTracks() async throws {
        for animation in [ShelfAnimation.softFocusFast,.scale] {
            try await withPortal(animation:animation) { portal,screen,anchor in
                portal.toggle(at:anchor,on:screen,style:.init())
                portal.dismiss(.escape)
                try await self.waitUntil("Cancelled opening kept the panel occupied",timeout:0.25) { !portal.occupied }
                XCTAssertFalse(portal.presentationAnimating)
                portal.toggle(at:anchor,on:screen,style:.init())
                try await self.waitUntil("Opening did not settle") { !portal.presentationAnimating }
                portal.dismiss(.escape)
                portal.toggle(at:anchor,on:screen,style:.init())
                try await self.waitUntil("Cancelled close blocked input",timeout:0.25) { !portal.presentationAnimating }
                XCTAssertEqual(portal.revealProgress,1)
                XCTAssertTrue(portal.panel?.isVisible == true)
            }
        }
    }

    @MainActor func testReverseBeforeFirstScaleFrameAndImmediateDismissCannotCompleteStaleIntent() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            let anchor = NSRect(origin:anchor.origin,size:.zero)
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel)
            XCTAssertTrue(panel.collectionBehavior.contains(.moveToActiveSpace))
            portal.dismiss(.escape)
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.panel === panel,"A rapid reversal keeps the current native session")
            try await self.waitUntil("Immediate reversal never began opening") { portal.canvas?.layer?.animation(forKey:"shelf-reveal") != nil }
            try await Task.sleep(nanoseconds:75_000_000)
            XCTAssertGreaterThan(portal.revealProgress,0)
            XCTAssertLessThan(portal.revealProgress,1)
            try await self.waitUntil("Immediate reversal failed to settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
            XCTAssertTrue(portal.intent.wantsVisible)
            XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertEqual(panel.collectionBehavior,[.fullScreenAuxiliary,.ignoresCycle])

            portal.dismiss(.escape)
            portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(portal.occupied)
            XCTAssertFalse(panel.isVisible)
            XCTAssertEqual(panel.alphaValue,0)
            portal.toggle(at:anchor,on:screen,style:.init())
            let next = try XCTUnwrap(portal.panel)
            XCTAssertFalse(next === panel)
            try await self.waitUntil("Reopening after cancelled close did not settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
            try await Task.sleep(nanoseconds:180_000_000)
            XCTAssertTrue(portal.intent.wantsVisible,"An old close callback must not dismiss the new session")
            XCTAssertTrue(next.isVisible)
            XCTAssertEqual(portal.revealProgress,1)
        }
    }

    @MainActor func testLaunchDepartureDoesNotDeferInventoryWhileOpenAndCloseDo() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(portal.presentationDefersInventory)

            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.presentationAnimating)
            XCTAssertTrue(portal.presentationDefersInventory)
            try await self.waitUntil("Opening did not settle") { !portal.presentationAnimating }
            XCTAssertFalse(portal.presentationDefersInventory)

            // Normal close must continue deferring inventory to protect frame pacing.
            portal.dismiss(.escape)
            XCTAssertTrue(portal.presentationAnimating)
            XCTAssertTrue(portal.presentationDefersInventory)
            try await self.waitUntil("Close did not settle") { !portal.occupied }
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(portal.presentationDefersInventory)

            // App launch departure keeps presentationAnimating true for background maintenance
            // while releasing presentationDefersInventory immediately.
            portal.toggle(at:anchor,on:screen,style:.init())
            try await self.waitUntil("Reopen did not settle") { !portal.presentationAnimating }
            portal.dismiss(.appLaunch)
            XCTAssertTrue(portal.launchDepartureActive)
            XCTAssertTrue(portal.presentationAnimating)
            XCTAssertFalse(portal.presentationDefersInventory)
            try await self.waitUntil("Launch departure did not settle") { !portal.occupied }
            XCTAssertFalse(portal.launchDepartureActive)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(portal.presentationDefersInventory)

            // Mid-opening launch departure cancels active reveal tracks and drops inventory deferral immediately.
            portal.toggle(at:anchor,on:screen,style:.init())
            try await self.waitUntil("No opening progress") { portal.revealProgress > 0.1 && portal.presentationDefersInventory }
            portal.dismiss(.appLaunch)
            XCTAssertTrue(portal.launchDepartureActive)
            XCTAssertTrue(portal.presentationAnimating)
            XCTAssertFalse(portal.presentationDefersInventory)
            try await self.waitUntil("Mid-opening launch departure did not settle") { !portal.occupied }
        }
    }

    @MainActor func testSettledFlatRevealWithOffsetOriginHitTestsTopRightModePicker() async throws {
        for (animation,mode) in [(ShelfAnimation.scaleFast,SurfaceRenderingMode.normal),
                                 (.scaleFast,.liquidGlass),
                                 (.softFocusFast,.normal),
                                 (.softFocusFast,.liquidGlass)] {
            try await withPortal(animation:animation) { portal,screen,_ in
                let width = min(680,max(480,floor(screen.visibleFrame.width*0.55)))
                portal.configure(.init(width:width,height:520),alignment:.center,animation:animation)
                let leftAnchor = NSRect(x:screen.visibleFrame.minX+16,y:screen.visibleFrame.minY+6,width:32,height:32)
                portal.toggle(at:leftAnchor,on:screen,style:TaskbarStyle(renderingMode:mode))
                let panel = try XCTUnwrap(portal.panel)
                let host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
                try await self.waitUntil("Offset flat reveal did not settle") { !portal.presentationAnimating }
                XCTAssertTrue(host.keepsFlatSurface)
                let canvasInHost = host.canvas.convert(host.canvas.bounds,to:host)
                XCTAssertGreaterThan(canvasInHost.minX,0,"Test requires anchor.minX < destination.minX so final.origin.x > 0")
                XCTAssertEqual(host.canvas.layer?.position,.zero)
                XCTAssertEqual(host.canvas.superview?.layer?.position,.zero)
                let clip = try XCTUnwrap(host.canvas.superview?.superview)
                XCTAssertEqual(clip.frame,canvasInHost)
                if host.canvas.usesLiquidGlass {
                    let plate = try XCTUnwrap(host.subviews.compactMap { $0 as? MaterialSurface }.first)
                    XCTAssertEqual(plate.frame,canvasInHost)
                } else {
                    XCTAssertEqual(clip.layer?.mask?.position,.zero)
                }
                let picker = host.canvas.modePicker
                XCTAssertFalse(picker.isHidden)
                for localPoint in [NSPoint(x:picker.frame.midX,y:picker.frame.midY),
                                   NSPoint(x:picker.frame.maxX-4,y:picker.frame.midY)] {
                    let point = host.canvas.convert(localPoint,to:host.superview)
                    let hit = host.hitTest(point)
                    XCTAssertTrue(hit === picker || hit?.isDescendant(of:picker) == true,
                                  "Expected modePicker hit for \(animation)/\(mode), got \(String(describing:hit))")
                }
                portal.dismiss(.escape)
                try await self.waitUntil("Offset flat reveal did not close") { !portal.occupied }
            }
        }
    }

    @MainActor func testSettledFlatRevealSettingsDismissReusesWindowWhileSpaceChangedRenews() async throws {
        try await withPortal(animation:.softFocusFast) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel)
            let canvas = try XCTUnwrap(portal.canvas)
            try await self.waitUntil("Flat reveal did not settle") { !portal.presentationAnimating }

            portal.configure(.init(density:.compact),alignment:.center,animation:.softFocusFast)
            XCTAssertFalse(portal.occupied)
            XCTAssertFalse(panel.isVisible)

            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.panel === panel,"Settled flat-reveal settings dismiss must reuse the native window")
            try await self.waitUntil("Reopen after settings dismiss did not settle") { !portal.presentationAnimating }
            XCTAssertEqual(canvas.rootGridColumns,10)

            portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.occupied)
            portal.toggle(at:anchor,on:screen,style:.init())
            let renewed = try XCTUnwrap(portal.panel)
            XCTAssertFalse(renewed === panel,"Space change dismiss must still renew the native window")
            try await self.waitUntil("Reopen after spaceChanged did not settle") { !portal.presentationAnimating }
        }
    }

    @MainActor func testCenteredFrameCentersAndClampsWithinSafeInset() {
        let config = ShelfConfiguration()
        let full = ShelfPortal.centeredFrame(visible: NSRect(x: 0, y: 0, width: 1920, height: 1080), configuration: config)
        XCTAssertEqual(full, NSRect(x: 460, y: 180, width: 1000, height: 720))

        let odd = ShelfPortal.centeredFrame(visible: NSRect(x: 1920, y: 100, width: 1441, height: 901), configuration: config)
        XCTAssertEqual(odd.size, NSSize(width: 1000, height: 720))
        XCTAssertEqual(odd.midX, 1920 + 1441 / 2.0, accuracy: 0.5)
        XCTAssertEqual(odd.midY, 100 + 901 / 2.0, accuracy: 0.5)

        let compact = ShelfPortal.centeredFrame(visible: NSRect(x: 10, y: 20, width: 600, height: 400), configuration: config)
        XCTAssertEqual(compact, NSRect(x: 22, y: 32, width: 576, height: 376))

        let tiny = ShelfPortal.centeredFrame(visible: NSRect(x: 0, y: 0, width: 64, height: 48), configuration: config)
        XCTAssertEqual(tiny, NSRect(x: 8, y: 6, width: 48, height: 36))
    }

    @MainActor func testCenteredPresentationUsesCenteredScaleOpacityAndHandsOffToPinch() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let config = ShelfConfiguration()
        let expectedFrame = ShelfPortal.centeredFrame(visible: screen.visibleFrame, configuration: config)
        let cases: [(ShelfAnimation, SurfaceRenderingMode)] = [
            (.genie, .normal),
            (.scale, .liquidGlass),
            (.softFocusFast, .normal),
        ]
        for (animation, mode) in cases {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let portal = ShelfPortal(
                directory: directory,
                catalogueProvider: ApplicationIndex(directory: directory, roots: []),
                gestureReduceMotion: { false }
            )
            let style = TaskbarStyle(renderingMode: mode)
            portal.configure(config, alignment: .left, animation: animation, style: style, centeredPresentation: true)
            portal.start()
            do {
                portal.toggleFromShortcut(at: .zero, on: screen, style: style)
                let panel = try XCTUnwrap(portal.panel)
                let host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
                XCTAssertEqual(portal.visibleInteractionFrame, expectedFrame)
                XCTAssertEqual(portal.animationDiagnostics["backend"] as? String, "coreAnimation")
                for closing in [false, true] {
                    if closing { portal.dismiss(.escape) }
                    try await self.waitUntil("Centered reveal did not start") { host.isRevealing }
                    XCTAssertFalse(portal.genieAnimating)
                    XCTAssertFalse(host.keepsFlatSurface)
                    XCTAssertFalse(host.canvas.material.isHidden)
                    XCTAssertNil(host.layer?.mask)
                    let clip = try XCTUnwrap(host.canvas.superview?.superview)
                    XCTAssertNil(clip.layer?.mask)
                    XCTAssertNil(host.canvas.layer?.animation(forKey: "shelf-reveal"))
                    let motionLayer = try XCTUnwrap(host.canvas.superview?.layer)
                    for layer in [motionLayer, host.softShadow] {
                        let group = try XCTUnwrap(layer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
                        let tracks = try XCTUnwrap(group.animations as? [CAKeyframeAnimation])
                        let opacity = try XCTUnwrap(tracks.first { $0.keyPath == "opacity" }?.values as? [NSNumber])
                        XCTAssertEqual(opacity.first?.doubleValue ?? -1, closing ? 1 : 0, accuracy: 0.001)
                        XCTAssertEqual(opacity.last?.doubleValue ?? -1, closing ? 0 : 1, accuracy: 0.001)
                        let transforms = try XCTUnwrap(tracks.first { $0.keyPath == "transform" }?.values as? [NSValue])
                        let first = try XCTUnwrap(transforms.first?.caTransform3DValue)
                        let last = try XCTUnwrap(transforms.last?.caTransform3DValue)
                        XCTAssertEqual(first.m11, closing ? 1.0 : 0.92, accuracy: 0.001)
                        XCTAssertEqual(first.m22, closing ? 1.0 : 0.92, accuracy: 0.001)
                        XCTAssertEqual(last.m11, closing ? 0.92 : 1.0, accuracy: 0.001)
                        XCTAssertEqual(last.m22, closing ? 0.92 : 1.0, accuracy: 0.001)
                        XCTAssertEqual(first.m24, 0)
                        XCTAssertEqual(last.m24, 0)
                        let collapsed = closing ? last : first
                        let expectedCollapsed = ShelfGestureOverpull.presentationFrame(
                            NSRect(origin: .zero, size: host.logicalSize),
                            progress: 0
                        )
                        XCTAssertEqual(collapsed.m41, expectedCollapsed.minX, accuracy: 0.01)
                        XCTAssertEqual(collapsed.m42, host.logicalSize.height - expectedCollapsed.maxY, accuracy: 0.01)
                    }
                    try await self.waitUntil("Centered reveal did not settle") { !portal.presentationAnimating }
                    XCTAssertEqual(portal.revealProgress, closing ? 0 : 1)
                }

                // Handoff: open via shortcut, interrupt mid-opening with outward pinch without snapping to full open.
                portal.toggleFromShortcut(at: .zero, on: screen, style: style)
                try await self.waitUntil("Mid-opening progress not reached") { host.isRevealing && portal.revealProgress > 0.05 && portal.revealProgress < 0.95 }
                let handoffProgress = portal.revealProgress
                XCTAssertTrue(portal.trackGesture(.init(token: 1, direction: .outward, ownsGesture: true, amount: 0.25, velocity: 1.5, phase: .tracking), at: .zero, on: screen, style: style))
                let takenOverProgress = try XCTUnwrap(portal.animationDiagnostics["gestureProgress"] as? Double)
                XCTAssertLessThan(takenOverProgress, 1.0)
                XCTAssertGreaterThanOrEqual(takenOverProgress, max(0, handoffProgress - 0.05))
                XCTAssertTrue(portal.trackGesture(.init(token: 1, direction: .outward, ownsGesture: true, amount: 0.6, velocity: 2.5, phase: .ended), at: .zero, on: screen, style: style))
                try await self.waitUntil("Outward pinch close did not settle") { !portal.occupied && !portal.presentationAnimating }

                // Handoff: open via inward pinch at centered frame, close via Escape.
                XCTAssertTrue(portal.trackGesture(.init(token: 2, direction: .inward, ownsGesture: true, amount: 0.6, velocity: 2.5, phase: .tracking), at: .zero, on: screen, style: style))
                XCTAssertTrue(portal.trackGesture(.init(token: 2, direction: .inward, ownsGesture: true, amount: 0.6, velocity: 2.5, phase: .ended), at: .zero, on: screen, style: style))
                try await self.waitUntil("Inward pinch open did not settle") { portal.intent.wantsVisible && !portal.presentationAnimating }
                XCTAssertEqual(portal.visibleInteractionFrame, expectedFrame)
                portal.dismiss(.escape)
                try await self.waitUntil("Centered close after pinch did not settle") { !portal.occupied && !portal.presentationAnimating }
                try await portal.stop()
            } catch {
                try? await portal.stop()
                throw error
            }
        }
    }

    @MainActor func testCenteredPresentationRespectsReduceMotionWithOpacityOnlyFade() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let portal = ShelfPortal(
            directory: directory,
            catalogueProvider: ApplicationIndex(directory: directory, roots: []),
            gestureReduceMotion: { true }
        )
        portal.configure(.init(), alignment: .center, animation: .genie, style: .init(), centeredPresentation: true)
        portal.start()
        do {
            portal.toggleFromShortcut(at: .zero, on: screen, style: .init())
            let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
            for closing in [false, true] {
                if closing { portal.dismiss(.escape) }
                try await self.waitUntil("Reduced centered fade did not start") { host.isRevealing }
                XCTAssertFalse(portal.genieAnimating)
                let motionLayer = try XCTUnwrap(host.canvas.superview?.layer)
                for layer in [motionLayer, host.softShadow] {
                    let group = try XCTUnwrap(layer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
                    let tracks = try XCTUnwrap(group.animations as? [CAKeyframeAnimation])
                    let opacity = try XCTUnwrap(tracks.first { $0.keyPath == "opacity" }?.values as? [NSNumber])
                    XCTAssertEqual(opacity.first?.doubleValue ?? -1, closing ? 1 : 0, accuracy: 0.001)
                    XCTAssertEqual(opacity.last?.doubleValue ?? -1, closing ? 0 : 1, accuracy: 0.001)
                    XCTAssertNil(tracks.first { $0.keyPath == "transform" })
                    XCTAssertTrue(CATransform3DIsIdentity(layer.transform))
                }
                try await self.waitUntil("Reduced centered fade did not settle") { !portal.presentationAnimating }
            }
            try await portal.stop()
        } catch {
            try? await portal.stop()
            throw error
        }
    }

}
