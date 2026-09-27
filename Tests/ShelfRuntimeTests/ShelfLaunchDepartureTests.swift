import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfLaunchDepartureTests: XCTestCase {
    @MainActor private func scene(folder: Bool = false) -> (NSPanel,ShelfRevealHost,ShelfCanvas) {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas)
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:1000,height:720),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.contentView = host
        canvas.project((0..<40).map { ShelfTileContent(id:"a\($0)",name:"Application \($0)",detail:"",folder:false,available:true) },scope:folder ? "folder:test" : nil,title:folder ? "Tools" : "",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded(); host.present(canvas.bounds)
        panel.orderFrontRegardless(); panel.displayIfNeeded()
        return (panel,host,canvas)
    }
    @MainActor func testDepthAndDefocusAdvanceOnCompositorWithoutMovingWindowOrRelayout() async throws {
        for folder in [false,true] {
            let (panel,host,canvas) = scene(folder:folder)
            defer { host.cancelDeparture(); panel.orderOut(nil) }
            let windowFrame = panel.frame, gridFrame = canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:0,section:0))!.frame
            let scrollTransform = canvas.scroll.layer!.transform, scrollPosition = canvas.scroll.layer!.position
            let originalShadow = panel.hasShadow
            let plane = canvas
            var completed = false
            host.depart(reduced:false) { completed = true }
            XCTAssertNil(host.hitTest(NSPoint(x:500,y:300)))
            XCTAssertNotNil(canvas.scroll.layer?.animation(forKey:ShelfLaunchDeparture.animationKey))
            XCTAssertEqual(canvas.scroll.layer?.value(forKeyPath:ShelfLaunchDeparture.blurPath) as? Double,26)
            XCTAssertTrue(canvas.scroll.layerUsesCoreImageFilters)
            var depths: [CGFloat] = [], alphas: [Float] = [], blurs: [Double] = []
            for _ in 0..<12 {
                try await Task.sleep(nanoseconds:16_000_000)
                if let pose = plane.layer?.presentation() {
                    depths.append(pose.transform.m44); alphas.append(canvas.layer?.presentation()?.opacity ?? 1)
                    XCTAssertEqual(pose.position.x,500,accuracy:0.5)
                    XCTAssertEqual(pose.position.y,360,accuracy:0.5)
                }
                if let blur = canvas.scroll.layer?.presentation()?.value(forKeyPath:ShelfLaunchDeparture.blurPath) as? Double { blurs.append(blur) }
                XCTAssertEqual(panel.frame,windowFrame)
                XCTAssertGreaterThan(canvas.layer!.transform.m44,1,"The plate must recede with its content")
                XCTAssertTrue(CATransform3DIsIdentity(canvas.material.layer!.transform))
                XCTAssertFalse(panel.hasShadow)
                XCTAssertEqual(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:0,section:0))!.frame,gridFrame)
            }
            XCTAssertFalse(completed)
            XCTAssertEqual(canvas.material.layer?.opacity,1,"Material stays present inside the dissolving parent")
            let feather = try XCTUnwrap(canvas.layer?.mask as? CAGradientLayer)
            XCTAssertGreaterThan(feather.presentation()?.locations?[1].doubleValue ?? 0,0)
            XCTAssertEqual(canvas.layer?.value(forKeyPath:ShelfLaunchDeparture.blurPath) as? Double,28)
            XCTAssertEqual(canvas.layer?.borderColor?.alpha,0)
            XCTAssertGreaterThan(depths.last ?? 0,depths.first ?? 1)
            XCTAssertLessThan(alphas.last ?? 1,alphas.first ?? 0)
            XCTAssertGreaterThan(blurs.last ?? 0,blurs.first ?? 0)
            try await Task.sleep(nanoseconds:250_000_000)
            XCTAssertTrue(completed)
            // Reopening must restore real layers and remove every filter and transform.
            host.present(canvas.bounds)
            XCTAssertNil(host.departure)
            XCTAssertTrue(CATransform3DEqualToTransform(canvas.scroll.layer!.transform,scrollTransform))
            XCTAssertEqual(canvas.scroll.layer!.position,scrollPosition)
            XCTAssertTrue(canvas.scroll.layer?.filters?.isEmpty ?? true)
            XCTAssertFalse(canvas.scroll.layerUsesCoreImageFilters)
            XCTAssertNil(canvas.layer?.mask)
            XCTAssertTrue(canvas.layer?.filters?.isEmpty ?? true)
            XCTAssertFalse(canvas.layerUsesCoreImageFilters)
            XCTAssertEqual(canvas.layer?.opacity,1)
            XCTAssertEqual(panel.hasShadow,originalShadow)
            XCTAssertTrue(CATransform3DIsIdentity(canvas.layer!.transform))
        }
    }
    @MainActor func testReducedMotionOnlyFadesAndCancellationCannotCompleteOldExit() async throws {
        let (panel,host,canvas) = scene(); defer { host.cancelDeparture(); panel.orderOut(nil) }
        var completions = 0
        host.depart(reduced:true) { completions += 1 }
        let animation = try XCTUnwrap(canvas.layer?.animation(forKey:ShelfLaunchDeparture.animationKey) as? CAAnimationGroup)
        XCTAssertEqual(animation.duration,0.10)
        XCTAssertEqual(animation.animations?.count,1)
        XCTAssertTrue(CATransform3DIsIdentity(canvas.layer!.transform))
        XCTAssertTrue(canvas.scroll.layer?.filters?.isEmpty ?? true)
        host.present(canvas.bounds)
        try await Task.sleep(nanoseconds:150_000_000)
        XCTAssertEqual(completions,0)
        XCTAssertEqual(canvas.layer?.opacity,1)
    }
    @MainActor func testActivationCannotRestartDepartureAndReopenInvalidatesCompletion() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:450_000_000)
        portal.dismiss(.appLaunch)
        let epoch = portal.intent.presentationEpoch
        portal.dismiss(.outsideInteraction); portal.dismiss(.escape)
        XCTAssertEqual(portal.intent.presentationEpoch,epoch)
        XCTAssertTrue(portal.launchDepartureActive)
        try await Task.sleep(nanoseconds:70_000_000)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:500_000_000)
        XCTAssertTrue(portal.intent.wantsVisible)
        XCTAssertTrue(portal.panel!.isVisible)
        XCTAssertFalse(portal.launchDepartureActive)
        XCTAssertEqual(portal.canvas?.layer?.opacity,1)
        portal.dismiss(.appLaunch)
        portal.dismiss(.spaceChanged)
        XCTAssertFalse(portal.launchDepartureActive)
        XCTAssertFalse(portal.panel!.isVisible)
        try await portal.stop()
    }
}
