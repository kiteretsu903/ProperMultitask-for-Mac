import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfRevealTests: XCTestCase {
    @MainActor func testReducedMotionUsesOnlyStationaryFade() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas); host.revealStyle = .flatScale
        host.animate(from:canvas.bounds,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.1,reduced:true)
        XCTAssertEqual(host.subviews.count,1); XCTAssertNil(canvas.layer?.mask)
        let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let scale = try XCTUnwrap(group.animations?.first(where:{ ($0 as? CAKeyframeAnimation)?.keyPath == "transform.scale" }) as? CAKeyframeAnimation)
        XCTAssertTrue(scale.values!.allSatisfy { ($0 as? NSNumber)?.doubleValue == 1 })
        host.present(canvas.bounds)
        XCTAssertFalse(host.isRevealing)
    }
    @MainActor func testScaleReopenCannotLeaveSearchHidden() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:.scale)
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
        portal.configure(.init(),alignment:.center,animation:.scale)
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
        portal.configure(.init(),alignment:.center,animation:.scale)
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
            portal.configure(.init(),alignment:.center,animation:.scale)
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
