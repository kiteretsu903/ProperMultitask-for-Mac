import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfRevealTests: XCTestCase {
    @MainActor func testPaddedShadowTracksPlateAndPreservesNativeHitCoordinates() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(),appearance:.dark)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:ShelfReveal.shadowInset); host.revealStyle = .expansion
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:1064,height:784),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.hasShadow = false; panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        host.present(canvas.bounds); canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.origin,NSPoint(x:-32,y:-32))
        let settingsPoint = canvas.settingsButton.convert(NSPoint(x:10,y:10),to:nil)
        let canvasPoint = canvas.convert(settingsPoint,from:nil)
        XCTAssertTrue(canvas.settingsButton.frame.contains(canvasPoint))
        let hit = host.hitTest(host.superview?.convert(settingsPoint,from:nil) ?? settingsPoint)
        XCTAssertTrue(hit === canvas.settingsButton || hit?.isDescendant(of:canvas.settingsButton) == true)
        let seed = NSRect(x:400,y:720,width:32,height:23.04)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.6)
        try await Task.sleep(nanoseconds:120_000_000)
        let plate = try XCTUnwrap(host.subviews.first(where:{ $0 is MaterialSurface })?.layer?.presentation())
        let shadow = try XCTUnwrap(host.softShadow.presentation())
        XCTAssertEqual(shadow.position.x,plate.position.x,accuracy:0.5)
        XCTAssertEqual(shadow.position.y,plate.position.y,accuracy:0.5)
        XCTAssertEqual(shadow.affineTransform().a,plate.affineTransform().a,accuracy:0.002)
        XCTAssertEqual(shadow.opacity,plate.opacity,accuracy:0.01)
        let priorPosition = shadow.position
        host.animate(from:seed,to:seed,fromOpacity:0.5,toOpacity:0,duration:0.3,destination:canvas.bounds)
        let group = try XCTUnwrap(host.softShadow.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let position = try XCTUnwrap(group.animations?.first(where:{ ($0 as? CAKeyframeAnimation)?.keyPath == "position" }) as? CAKeyframeAnimation)
        XCTAssertEqual((position.values?.first as? NSValue)?.pointValue.x ?? -1,priorPosition.x,accuracy:1)
        host.present(canvas.bounds)
        XCTAssertNil(host.softShadow.animation(forKey:"shelf-reveal"))
        XCTAssertEqual(host.softShadow.position,.zero)
        XCTAssertEqual(host.softShadow.affineTransform(),.identity)
        host.depart(reduced:false) {}
        XCTAssertEqual(host.softShadow.opacity,0)
        XCTAssertNotNil(host.softShadow.animation(forKey:"shelf-shadow-departure"))
        host.present(canvas.bounds)
        XCTAssertEqual(host.softShadow.opacity,1)
        XCTAssertNil(host.softShadow.animation(forKey:"shelf-shadow-departure"))
    }
    @MainActor func testCompositorOwnsRevealAndBlocksInputUntilSettled() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas); host.revealStyle = .expansion
        let destination = canvas.bounds
        host.animate(from:NSRect(x:200,y:650,width:25,height:18),to:destination,fromOpacity:0,toOpacity:1,duration:0.38)
        let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(group.duration,0.38)
        XCTAssertEqual(group.animations?.count,3)
        XCTAssertEqual(canvas.layer?.affineTransform(),.identity)
        XCTAssertNil(host.hitTest(NSPoint(x:500,y:300)))
        host.present(destination)
        XCTAssertNil(canvas.layer?.animation(forKey:"shelf-reveal"))
        XCTAssertEqual(canvas.layer?.opacity,1)
    }
    @MainActor func testContentStaysNearFullSizeWhilePlateExpandsAndRestoresMaterial() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init()); canvas.layoutSubtreeIfNeeded()
        let host = ShelfRevealHost(canvas:canvas), border = canvas.layer!.borderWidth; host.revealStyle = .expansion
        host.animate(from:NSRect(x:300,y:700,width:30,height:21.6),to:canvas.bounds,
                     fromOpacity:0,toOpacity:1,duration:0.38)
        let content = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let scale = try XCTUnwrap(content.animations?.first(where: { ($0 as? CAKeyframeAnimation)?.keyPath == "transform.scale" }) as? CAKeyframeAnimation)
        XCTAssertEqual((scale.values?.first as? NSNumber)?.doubleValue ?? 0,0.96,accuracy:0.0001)
        XCTAssertEqual((scale.values?.last as? NSNumber)?.doubleValue ?? 0,1,accuracy:0.0001)
        let plate = try XCTUnwrap(host.subviews.first(where:{ $0 is MaterialSurface }) as? MaterialSurface)
        XCTAssertEqual(plate.material,canvas.material.material)
        XCTAssertEqual(plate.tintColor,canvas.material.tintColor)
        XCTAssertNotNil(plate.layer?.animation(forKey:"shelf-reveal"))
        XCTAssertNil(canvas.layer?.mask)
        XCTAssertEqual(plate.layer?.borderWidth,0)
        XCTAssertEqual(border,0)
        XCTAssertEqual(canvas.material.layer?.opacity,0)
        host.present(canvas.bounds)
        XCTAssertEqual(host.subviews.count,1)
        XCTAssertNil(canvas.layer?.mask)
        XCTAssertEqual(canvas.material.layer?.opacity,1)
        XCTAssertEqual(canvas.layer?.borderWidth,border)
    }
    @MainActor func testReducedMotionUsesOnlyStationaryFade() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas); host.revealStyle = .expansion
        host.animate(from:canvas.bounds,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.1,reduced:true)
        XCTAssertEqual(host.subviews.count,1); XCTAssertNil(canvas.layer?.mask)
        let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let scale = try XCTUnwrap(group.animations?.first(where:{ ($0 as? CAKeyframeAnimation)?.keyPath == "transform.scale" }) as? CAKeyframeAnimation)
        XCTAssertTrue(scale.values!.allSatisfy { ($0 as? NSNumber)?.doubleValue == 1 })
        host.present(canvas.bounds)
        XCTAssertFalse(host.isRevealing)
    }
    @MainActor func testReversalStartsFromLivePresentationWithoutShrinkingIconsToButton() async throws {
        _ = NSApplication.shared
        let rect = NSRect(x:200,y:100,width:1000,height:720)
        let panel = NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:rect.size))
        let host = ShelfRevealHost(canvas:canvas); host.revealStyle = .expansion; panel.contentView = host; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let seed = NSRect(x:400,y:680,width:30,height:21.6)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.38)
        try await Task.sleep(nanoseconds:110_000_000)
        let live = try XCTUnwrap(canvas.layer?.presentation())
        let liveScale = try XCTUnwrap(live.value(forKeyPath:"transform.scale") as? NSNumber).doubleValue
        let livePosition = live.position, liveOpacity = live.opacity
        host.animate(from:seed,to:seed,fromOpacity:0.3,toOpacity:0,duration:0.2,destination:canvas.bounds)
        let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let values = Dictionary(uniqueKeysWithValues:group.animations!.compactMap { motion -> (String,Any)? in
            guard let a = motion as? CAKeyframeAnimation, let path = a.keyPath, let first = a.values?.first else { return nil }
            return (path,first)
        })
        XCTAssertEqual((values["transform.scale"] as? NSNumber)?.doubleValue ?? 0,liveScale,accuracy:0.003)
        XCTAssertEqual((values["opacity"] as? NSNumber)?.floatValue ?? 0,liveOpacity,accuracy:0.04)
        XCTAssertEqual((values["position"] as? NSValue)?.pointValue.x ?? 0,livePosition.x,accuracy:1)
        host.present(canvas.bounds)
    }
    @MainActor func testHeaderFadesDuringLastPartOfExpansionAndLeadsCollapse() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
        XCTAssertFalse(try XCTUnwrap(portal.panel).hasShadow)
        XCTAssertEqual(host.shadowInset,32)
        // Phase assertions are relative to submission on the first native frame,
        // not time spent waiting for that frame before animation starts.
        for _ in 0..<100 {
            if portal.canvas?.layer?.animation(forKey:"shelf-reveal") != nil { break }
            try await Task.sleep(nanoseconds:2_000_000)
        }
        XCTAssertNotNil(portal.canvas?.layer?.animation(forKey:"shelf-reveal"))
        try await Task.sleep(nanoseconds:125_000_000)
        XCTAssertEqual(host.headerOpacity,0,accuracy:0.001)
        XCTAssertLessThan(portal.revealProgress,1)
        try await Task.sleep(nanoseconds:105_000_000)
        XCTAssertGreaterThan(host.headerOpacity,0)
        XCTAssertLessThan(host.headerOpacity,1)
        XCTAssertLessThan(portal.revealProgress,1)
        try await Task.sleep(nanoseconds:235_000_000)
        XCTAssertEqual(portal.revealProgress,1)
        XCTAssertEqual(host.headerOpacity,1,accuracy:0.001)
        portal.dismiss(.escape)
        XCTAssertTrue(portal.presentationAnimating)
        for _ in 0..<100 {
            if portal.canvas?.layer?.animation(forKey:"shelf-reveal") != nil { break }
            try await Task.sleep(nanoseconds:2_000_000)
        }
        let closing = try XCTUnwrap(portal.canvas?.layer?.animation(forKey:"shelf-reveal"))
        XCTAssertGreaterThan(closing.beginTime,CACurrentMediaTime())
        XCTAssertLessThanOrEqual(closing.beginTime-CACurrentMediaTime(),0.02)
        try await Task.sleep(nanoseconds:40_000_000)
        XCTAssertLessThan(portal.revealProgress,1)
        XCTAssertLessThan(host.headerOpacity,1)
        try await Task.sleep(nanoseconds:75_000_000)
        XCTAssertEqual(host.headerOpacity,0,accuracy:0.001)
        XCTAssertTrue(portal.panel?.isVisible == true)
        try await Task.sleep(nanoseconds:350_000_000)
        XCTAssertFalse(portal.occupied)
        try await portal.stop()
    }
    @MainActor func testReopenDuringHeaderFadeCannotLeaveSearchHidden() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:260_000_000)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:20_000_000)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:500_000_000)
        let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
        XCTAssertEqual(host.headerOpacity,1,accuracy:0.001)
        XCTAssertTrue(portal.intent.wantsVisible)
        XCTAssertNil(portal.canvas?.settingsButton.layer?.animation(forKey:ShelfRevealHost.headerAnimationKey))
        try await portal.stop()
    }
    @MainActor func testFractionalAnchorsKeepNativeWindowTopAtHandoff() {
        _ = NSApplication.shared
        for screen in NSScreen.screens {
            for offset in [0.0, 0.1, 0.4, 0.6, 0.9] {
                let anchor = NSRect(x: screen.frame.midX + offset, y: screen.frame.minY + offset, width: 24.4, height: 24.4)
                let destination = ShelfPortal.frame(anchor: anchor, visible: screen.visibleFrame)
                let envelope = ShelfReveal.envelope(anchor: anchor, destination: destination)
                let window = NSPanel(contentRect: destination, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                window.setFrame(envelope, display: false)
                let visualTop = window.frame.maxY - (envelope.maxY - destination.maxY)
                window.setFrame(destination, display: false)
                XCTAssertEqual(visualTop, window.frame.maxY, accuracy: 0.001)
            }
        }
    }

    func testExpansionKeepsAspectAndLandsExactlyAcrossMonitorCoordinates() {
        for destination in [NSRect(x: 200,y: 70,width: 1000,height: 720),NSRect(x: -1500,y: -750,width: 1100,height: 650)] {
            let anchor = NSRect(x: destination.minX+30,y: destination.minY-42,width: 32,height: 32)
            let seed = ShelfReveal.frame(progress: 0,anchor: anchor,destination: destination)
            XCTAssertEqual(seed.midX,anchor.midX,accuracy: 0.0001)
            XCTAssertEqual(seed.midY,anchor.midY,accuracy: 0.0001)
            XCTAssertEqual(seed.width,anchor.width,accuracy: 0.0001)
            var prior = 0.0
            for fraction in stride(from: 0.0,through: 1.0,by: 0.01) {
                let p = ShelfReveal.ease(fraction)
                XCTAssertGreaterThanOrEqual(p,prior); XCTAssertLessThanOrEqual(p,1)
                let frame = ShelfReveal.frame(progress: p,anchor: anchor,destination: destination)
                XCTAssertEqual(frame.width/frame.height,destination.width/destination.height,accuracy: 0.0001)
                prior = p
            }
            XCTAssertEqual(ShelfReveal.frame(progress: 1,anchor: anchor,destination: destination),destination)
        }
    }
    @MainActor func testScalingPreservesGridCapacityAndNativeControlGeometry() {
        _ = NSApplication.shared
        let size = NSSize(width: 1000,height: 720)
        let canvas = ShelfCanvas(frame: NSRect(origin: .zero,size: size))
        let host = ShelfRevealHost(canvas: canvas)
        canvas.project((0..<80).map { ShelfTileContent(id: "app:\($0)",name: "App \($0)",detail: "",folder: false,available: true) },scope: nil,title: "",searching: false,selection: nil)
        canvas.layoutSubtreeIfNeeded()
        let capacity = canvas.capacity, tile = canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 4,section: 0))!.frame
        for scale in [0.04,0.2,0.7,1.0,0.5,0.8,1.0] {
            host.setFrameSize(NSSize(width: size.width*scale,height: size.height*scale))
            host.present(NSRect(origin: .zero,size: host.frame.size))
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.bounds.width,size.width,accuracy: 0.001)
            XCTAssertEqual(canvas.bounds.height,size.height,accuracy: 0.001)
            XCTAssertEqual(canvas.capacity,capacity)
            XCTAssertEqual(canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 4,section: 0))!.frame,tile)
            XCTAssertEqual(canvas.frame.size,size)
            XCTAssertEqual(canvas.layer!.affineTransform().a,scale,accuracy: 0.001)
            XCTAssertEqual(canvas.layer!.position,.zero)
        }
    }
    @MainActor func testNativeRevealEndpointHasNoScreenCoordinateJump() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.minX+6,y:screen.visibleFrame.minY+6,width:32,height:32)
        let destination = ShelfPortal.frame(anchor:anchor,visible:screen.visibleFrame)
        portal.toggle(at:anchor,on:screen,style:.init())
        var late: [(Double,Double)] = []
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds:5_000_000)
            let window = try XCTUnwrap(portal.panel), canvas = try XCTUnwrap(portal.canvas), layer = try XCTUnwrap(canvas.superview?.layer)
            let visualBottom = window.frame.maxY-ShelfReveal.shadowInset-layer.position.y-canvas.bounds.height*layer.affineTransform().d
            if portal.revealProgress > 0.999 { late.append((portal.revealProgress,visualBottom)) }
        }
        XCTAssertEqual(late.last?.1 ?? 0,destination.minY,accuracy:0.5)
        XCTAssertLessThan((late.map { $0.1 }.max() ?? 0)-(late.map { $0.1 }.min() ?? 0),1)
        let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
        let canvas = try XCTUnwrap(portal.canvas), button = canvas.settingsButton
        let point = canvas.convert(NSPoint(x:button.frame.midX,y:button.frame.midY),to:host.superview)
        XCTAssertTrue(host.hitTest(point) === button)
        XCTAssertEqual(canvas.frame.origin,.zero)
        try await portal.stop()
    }
    @MainActor func testReversalAndImmediateDismissalInvalidateOldCompletion() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Requires a native display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory: directory,usesGenie:false,catalogueProvider: ApplicationIndex(directory: directory,roots: []))
        defer { try? FileManager.default.removeItem(at: directory) }
        portal.start()
        let anchor = NSRect(x: screen.visibleFrame.midX,y: screen.visibleFrame.minY+6,width: 32,height: 32)
        portal.toggle(at: anchor,on: screen,style: .init())
        try await Task.sleep(nanoseconds: 100_000_000)
        let click = NSEvent.mouseEvent(with: .leftMouseDown,location: portal.panel!.convertPoint(fromScreen: NSPoint(x: anchor.midX,y: anchor.midY)),modifierFlags: [],timestamp: ProcessInfo.processInfo.systemUptime,windowNumber: portal.panel!.windowNumber,context: nil,eventNumber: 1,clickCount: 1,pressure: 1)!
        XCTAssertTrue(portal.handleCoveredOpener(click))
        XCTAssertFalse(portal.intent.wantsVisible)
        let before = portal.panel!.frame, progress = portal.revealProgress
        XCTAssertTrue(portal.handleCoveredOpener(click))
        XCTAssertEqual(portal.panel!.frame,before)
        XCTAssertEqual(portal.revealProgress,progress)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(portal.occupied); XCTAssertTrue(portal.intent.wantsVisible)
        XCTAssertEqual(portal.revealProgress,1)
        XCTAssertEqual(portal.panel!.alphaValue,1)
        portal.dismiss(.escape)
        portal.dismiss(.spaceChanged)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(portal.occupied); XCTAssertFalse(portal.panel!.isVisible)
        XCTAssertEqual(portal.revealProgress,0)
        try await portal.stop()
    }
}


extension ShelfRevealTests {
    @MainActor func testColdCatalogueWaitsUntilRevealCompletesAndFlushesAfterImmediateDismissal() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        for dismissImmediately in [false,true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:dir) }
            let app = ShelfApplication(id:"test.defer",name:"Deferred app",url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),alternatives:[],revision:"test",keys:["deferred"])
            let cache = dir.appendingPathComponent("shelf-catalogue.json")
            try JSONEncoder().encode([app]).write(to:cache)
            // A non-directory scan root leaves the cached catalogue intact.
            let portal = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[cache]))
            portal.start()
            portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32),on:screen,style:.init())
            try await Task.sleep(nanoseconds:80_000_000)
            XCTAssertFalse(portal.canvas!.items.contains { $0.id == app.id })
            if dismissImmediately {
                portal.dismiss(.spaceChanged)
                portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32),on:screen,style:.init())
            }
            try await Task.sleep(nanoseconds:450_000_000)
            XCTAssertTrue(portal.canvas!.items.contains { $0.id == app.id })
            XCTAssertFalse(portal.canvas!.layer!.shouldRasterize)
            try await portal.stop()
        }
    }
}
