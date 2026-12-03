import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfLaunchDepartureTests: XCTestCase {
    @MainActor private func projectedCenter(_ layer: CALayer) -> CGPoint {
        let x = layer.bounds.width*(0.5-layer.anchorPoint.x)
        let y = layer.bounds.height*(0.5-layer.anchorPoint.y)
        let t = layer.transform, w = x*t.m14+y*t.m24+t.m44
        return CGPoint(x:layer.position.x+(x*t.m11+y*t.m21+t.m41)/w,
                       y:layer.position.y+(x*t.m12+y*t.m22+t.m42)/w)
    }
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
            let opticalCenter = projectedCenter(plane.layer!)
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
                    let center = projectedCenter(pose)
                    XCTAssertEqual(center.x,opticalCenter.x,accuracy:0.5)
                    XCTAssertEqual(center.y,opticalCenter.y,accuracy:0.5)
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
    @MainActor func testGlassDepartureKeepsLiveMaterialAndRestoresOnReopen() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        for folder in [false,true] {
            let (panel,host,canvas) = scene(folder:folder)
            defer { host.cancelDeparture(); panel.orderOut(nil) }
            var style = TaskbarStyle(); style.renderingMode = .liquidGlass
            canvas.style(style,appearance:.dark)
            let frame = panel.frame, transform = canvas.layer!.transform
            let anchor = canvas.layer!.anchorPoint, position = canvas.layer!.position
            let shadow = panel.hasShadow
            var completions = 0
            for _ in 0..<2 {
                host.depart(reduced:false) { completions += 1 }
                XCTAssertNil(host.hitTest(NSPoint(x:500,y:300)))
                for view in [canvas,canvas.scroll,canvas.heading] {
                    XCTAssertFalse(view.layerUsesCoreImageFilters)
                    XCTAssertTrue(view.layer?.filters?.isEmpty ?? true)
                }
                XCTAssertNil(canvas.layer?.mask)
                XCTAssertEqual(canvas.layer!.transform.m34,0)
                XCTAssertTrue(CATransform3DIsIdentity(canvas.layer!.transform))
                let replica = try XCTUnwrap(host.glassDeparture?.surface)
                XCTAssertEqual(replica.frame,canvas.frame)
                XCTAssertEqual(replica.foreground.frame,canvas.bounds)
                XCTAssertTrue(replica.material.usesLiquidGlass)
                XCTAssertTrue(canvas.material.usesLiquidGlass)
                XCTAssertEqual(canvas.material.layer?.opacity,0)
                XCTAssertNotNil(canvas.material.layer?.animation(forKey:ShelfLaunchDeparture.animationKey))
                try await Task.sleep(nanoseconds:100_000_000)
                XCTAssertTrue(replica.foreground.layerUsesCoreImageFilters)
                let visiblePose = try XCTUnwrap(replica.foreground.layer?.presentation())
                XCTAssertGreaterThan(visiblePose.transform.m44,1)
                XCTAssertFalse(replica.material.layerUsesCoreImageFilters)
                XCTAssertTrue(replica.material.layer?.filters?.isEmpty ?? true)
                XCTAssertEqual(replica.material.layer!.transform.m34,0)
                XCTAssertEqual(replica.material.layer!.transform.m11,0.94,accuracy:0.001)
                // Force native view-backed geometry synchronization while motion
                // is visible; anchor rewrites must not pull artwork to the origin.
                panel.displayIfNeeded()
                for view in [replica.foreground,replica.material] {
                    let pose = try XCTUnwrap(view.layer?.presentation())
                    let center = projectedCenter(pose)
                    XCTAssertEqual(center.x,500,accuracy:0.5)
                    XCTAssertEqual(center.y,360,accuracy:0.5)
                }
                XCTAssertEqual(panel.frame,frame)
                host.present(canvas.bounds)
                XCTAssertTrue(CATransform3DEqualToTransform(canvas.layer!.transform,transform))
                XCTAssertEqual(canvas.layer!.anchorPoint,anchor)
                XCTAssertEqual(canvas.layer!.position,position)
                XCTAssertEqual(canvas.layer!.opacity,1)
                XCTAssertEqual(panel.hasShadow,shadow)
                XCTAssertNil(host.glassDeparture)
                XCTAssertNil(replica.superview)
            }
            try await Task.sleep(nanoseconds:350_000_000)
            XCTAssertEqual(completions,0,"Cancelled departures cannot dismiss a reopened panel")
            host.depart(reduced:false) { completions += 1 }
            try await Task.sleep(nanoseconds:400_000_000)
            XCTAssertEqual(completions,1)
        }
    }
    @MainActor func testGlassHandoffCancellationPreservesEditorGeometryAndResolvedOverlay() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        let (panel,host,canvas) = scene()
        defer { host.cancelDeparture(); panel.makeFirstResponder(nil); panel.orderOut(nil) }
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.dark)
        panel.makeKeyAndOrderFront(nil)
        canvas.focusSearch()
        let editor = try XCTUnwrap(canvas.search.currentEditor())
        editor.insertText("Application 17"); editor.selectedRange = NSRange(location:12,length:2)
        let searchFrame = canvas.search.frame, settingsFrame = canvas.settingsButton.frame
        var completions = 0
        for appearance in [ShelfAppearance.dark,.light] {
            for opacity in [0.0,0.5,1.0] {
                canvas.style(.init(dark:appearance == .dark,tintOpacity:opacity,renderingMode:.liquidGlass),appearance:appearance)
                host.depart(reduced:false) { completions += 1 }
                let surface = try XCTUnwrap(host.glassDeparture?.surface)
                XCTAssertEqual(surface.material.tintColor.alphaComponent,opacity,accuracy:0.001)
                let rgb = try XCTUnwrap(surface.material.tintColor.usingColorSpace(.sRGB))
                XCTAssertEqual(rgb.redComponent,appearance == .dark ? 0 : 1,accuracy:0.001)
                XCTAssertTrue(canvas.search.currentEditor() === editor)
                XCTAssertEqual(editor.selectedRange,NSRange(location:12,length:2))
                XCTAssertEqual(canvas.search.frame,searchFrame)
                XCTAssertEqual(canvas.settingsButton.frame,settingsFrame)
                try await Task.sleep(nanoseconds:20_000_000)
                host.present(canvas.bounds)
                XCTAssertNil(host.glassDeparture)
                XCTAssertNil(surface.superview)
                XCTAssertFalse(canvas.isHidden)
                XCTAssertFalse(canvas.motionMaterialFallback)
                XCTAssertTrue(canvas.material.usesLiquidGlass)
                XCTAssertTrue(canvas.search.currentEditor() === editor)
            }
        }
        try await Task.sleep(nanoseconds:350_000_000)
        XCTAssertEqual(completions,0,"A cancelled handoff cannot start a late departure")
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
    @MainActor func testGlassLaunchKeepsTheSettledScaleBackdropAndNativeEffectIdentity() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:.softFocusFast)
        portal.start()
        let style = TaskbarStyle(renderingMode:.liquidGlass)
        portal.configure(.init(),alignment:.center,appearance:.dark,animation:.scale,style:style)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(nanoseconds:550_000_000)
        let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost), canvas = try XCTUnwrap(portal.canvas)
        func descendants(_ view:NSView) -> [NSView] { [view]+view.subviews.flatMap(descendants) }
        let backing = try XCTUnwrap(descendants(host).compactMap { $0 as? MaterialSurface }.first {
            $0 !== canvas.material && !$0.isHidden && $0.bounds.width == canvas.bounds.width && $0.usesLiquidGlass
        })
        let parent = backing.superview
        let native = try XCTUnwrap(backing.subviews.first { $0 is NSGlassEffectView })
        let opticalCenter = projectedCenter(backing.layer!)
        let windowFrame = portal.panel!.frame
        XCTAssertTrue(host.keepsFlatSurface)
        portal.dismiss(.appLaunch)
        XCTAssertTrue(host.glassDeparture?.surface.material === backing)
        XCTAssertTrue(backing.superview === parent)
        XCTAssertTrue(backing.subviews.contains { $0 === native })
        XCTAssertTrue(host.keepsFlatSurface)
        XCTAssertEqual(portal.panel!.frame,windowFrame)
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertTrue(backing.subviews.contains { $0 === native })
        XCTAssertTrue(backing.layer?.filters?.isEmpty ?? true)
        let handoff = try XCTUnwrap(host.glassDeparture?.surface)
        for view in [backing,handoff.foreground] {
            let pose = try XCTUnwrap(view.layer?.presentation())
            let center = projectedCenter(pose)
            XCTAssertEqual(center.x,opticalCenter.x,accuracy:0.5)
            XCTAssertEqual(center.y,opticalCenter.y,accuracy:0.5)
        }
        portal.toggle(at:anchor,on:screen,style:style)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertTrue(portal.intent.wantsVisible)
        XCTAssertNil(host.glassDeparture)
        XCTAssertEqual(canvas.layer?.opacity,1)
        try await portal.stop()
    }
    @MainActor func testActivationCannotRestartDepartureAndReopenInvalidatesCompletion() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:.softFocusFast)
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
