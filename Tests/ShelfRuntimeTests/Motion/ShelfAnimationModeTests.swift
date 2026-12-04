import AppKit
import XCTest
import GenieWarpMesh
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

    @MainActor private func withPortal(animation: ShelfAnimation, usesGenie: Bool = true, style: TaskbarStyle = .init(),
        _ body: @MainActor (ShelfPortal,NSScreen,NSRect) async throws -> Void) async throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "Motion-mode tests require normal motion; stationary reduction has separate coverage")
        let screen = try XCTUnwrap(NSScreen.screens.first { $0.localizedName == "Built-in Retina Display" } ?? NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,usesGenie:usesGenie,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:animation,style:style)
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

    @MainActor func testUnavailableGenieUsesCurrentFlatScale() async throws {
        try await assertUnavailableGenieFallback(style:.init())
    }

    @MainActor func testUnavailableGlassGenieUsesCurrentFlatScale() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        try await assertUnavailableGenieFallback(style:.init(renderingMode:.liquidGlass))
    }

    @MainActor private func assertUnavailableGenieFallback(style: TaskbarStyle) async throws {
        for selected in [ShelfAnimation.genie,.genieFast] {
            try await withPortal(animation:selected,usesGenie:false,style:style) { portal,screen,anchor in
                portal.toggle(at:anchor,on:screen,style:style)
                XCTAssertEqual(portal.animationDiagnostics["selectedAnimation"] as? String,selected.rawValue)
                XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"coreAnimation")
                XCTAssertFalse(portal.genieAnimating)
                let canvas = try XCTUnwrap(portal.canvas)
                let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
                XCTAssertEqual(host.revealStyle,.flatScale)
                try await self.waitUntil("Fallback did not submit Scale motion") { canvas.superview?.layer?.animation(forKey:"shelf-reveal") != nil }
                let group = try XCTUnwrap(canvas.superview?.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
                XCTAssertEqual(group.duration,ShelfReveal.flatDuration,accuracy:0.001)
                let track = try XCTUnwrap(group.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "transform" })
                for value in try XCTUnwrap(track.values) {
                    let pose = try XCTUnwrap(value as? NSValue).caTransform3DValue
                    XCTAssertEqual(pose.m11,pose.m22,accuracy:0.000001)
                    for entry in [pose.m12,pose.m13,pose.m14,pose.m21,pose.m23,pose.m24,pose.m31,pose.m32,pose.m34,pose.m43] {
                        XCTAssertEqual(entry,0,accuracy:0.000001)
                    }
                }
                try await self.waitUntil("Fallback did not settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
                XCTAssertTrue(host.keepsFlatSurface)
                XCTAssertEqual(host.headerOpacity,1)
                portal.dismiss(.escape)
                try await self.waitUntil("Fallback did not close") { !portal.occupied && !portal.presentationAnimating }
            }
        }
    }

    @MainActor func testGenieFastKeepsCoreAnimationAndSpeedsBothDirectionsAndReversal() async throws {
        try XCTSkipUnless(GenieLayerEffect.isAvailable,"Core Animation mesh unavailable on this host")
        for mode in [ShelfAnimation.genie, .genieFast] {
            try await withPortal(animation:mode) { portal,screen,anchor in
                let fullDuration = mode == .genieFast ? 0.5/1.25 : 0.5
                portal.toggle(at:anchor,on:screen,style:.init())
                XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"genieCoreAnimation")
                let surface = try XCTUnwrap(portal.panel?.contentView as? ShelfGenieSurface)
                try await self.waitUntil("Genie mesh did not start") { surface.motionLayer.animation(forKey:"genie-layer-mesh") != nil }
                XCTAssertEqual(try XCTUnwrap(surface.motionLayer.animation(forKey:"genie-layer-mesh")).duration,fullDuration,accuracy:0.001)
                XCTAssertEqual(try XCTUnwrap(surface.backdropMask.animation(forKey:"genie-layer-mesh")).duration,fullDuration,accuracy:0.001)
                try await self.waitUntil("Genie opening did not settle") { !portal.presentationAnimating }
                portal.dismiss(.escape)
                try await self.waitUntil("Genie close did not start") { surface.motionLayer.animation(forKey:"genie-layer-mesh") != nil }
                XCTAssertEqual(try XCTUnwrap(surface.motionLayer.animation(forKey:"genie-layer-mesh")).duration,fullDuration,accuracy:0.001)
                try await self.waitUntil("Genie close did not finish") { !portal.occupied && !portal.presentationAnimating }
                portal.toggle(at:anchor,on:screen,style:.init())
                let reversedSurface = try XCTUnwrap(portal.panel?.contentView as? ShelfGenieSurface)
                try await self.waitUntil("Reversal opening did not start") { reversedSurface.motionLayer.animation(forKey:"genie-layer-mesh") != nil }
                try await Task.sleep(nanoseconds:120_000_000)
                let opened = portal.revealProgress
                XCTAssertGreaterThan(opened,0); XCTAssertLessThan(opened,1)
                portal.dismiss(.escape)
                try await self.waitUntil("Reversed mesh did not start") { reversedSurface.motionLayer.animation(forKey:"genie-layer-mesh") != nil }
                XCTAssertEqual(try XCTUnwrap(reversedSurface.motionLayer.animation(forKey:"genie-layer-mesh")).duration,fullDuration*opened,accuracy:0.02)
                try await self.waitUntil("Reversal did not finish") { !portal.occupied && !portal.presentationAnimating }
                XCTAssertFalse(portal.panel?.isVisible == true)
            }
        }
    }

    @MainActor func testScalePreservesFlatTracksAndNativeControlsThroughIntermediatePoses() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.presentationAnimating,"Preparing the first frame must defer background publication too")
            XCTAssertFalse(portal.genieAnimating)
            XCTAssertEqual(portal.animationDiagnostics["selectedAnimation"] as? String,"scale")
            XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"coreAnimation")
            let canvas = try XCTUnwrap(portal.canvas)
            let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
            if case .flatScale = host.revealStyle {} else {
                XCTFail("Scale must use the original flat path on the optimized compositor")
            }
            try await self.waitUntil("Scale never submitted its compositor animation") { canvas.layer?.animation(forKey:"shelf-reveal") != nil }
            let group = try XCTUnwrap(canvas.superview?.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
            XCTAssertEqual(group.duration,0.38,accuracy:0.001)
            let transform = try XCTUnwrap(group.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "transform" })
            XCTAssertGreaterThan(transform.values?.count ?? 0,2)
            for value in transform.values ?? [] {
                let pose = try XCTUnwrap(value as? NSValue).caTransform3DValue
                XCTAssertEqual(pose.m11,pose.m22,accuracy:0.000001)
                for entry in [pose.m12,pose.m13,pose.m14,pose.m21,pose.m23,pose.m24,pose.m31,pose.m32,pose.m34,pose.m43] {
                    XCTAssertEqual(entry,0,accuracy:0.000001,"Scale must never tilt, shear or introduce depth")
                }
                XCTAssertEqual(pose.m33,1); XCTAssertEqual(pose.m44,1)
            }
            XCTAssertEqual(host.headerOpacity,1,accuracy:0.001)
            XCTAssertFalse(host.windowWarpActive)
            try await Task.sleep(nanoseconds:80_000_000)
            XCTAssertGreaterThan(portal.revealProgress,0)
            XCTAssertLessThan(portal.revealProgress,1)
            let live = try XCTUnwrap(canvas.superview?.layer?.presentation())
            XCTAssertFalse(CATransform3DIsIdentity(live.transform),"A finished model transform alone does not prove visible intermediate motion")
            XCTAssertTrue(portal.presentationAnimating)
            let nativeFrame = try XCTUnwrap(portal.panel).frame
            let background = try XCTUnwrap(canvas.superview?.subviews.first { $0 is MaterialSurface })
            let shadowPath = host.softShadow.shadowPath
            try await self.waitUntil("Scale did not restore its native controls") { portal.revealProgress == 1 && !portal.presentationAnimating }
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.layer).transform))
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.superview?.layer).transform))
            XCTAssertEqual(portal.panel?.frame,nativeFrame,"Opening completion must not resize the backdrop window")
            XCTAssertTrue(background.superview === canvas.superview,"Do not swap out the live material at completion")
            XCTAssertEqual(host.softShadow.shadowPath,shadowPath)
            let control = canvas.settingsButton
            let hit = control.convert(NSPoint(x:control.bounds.midX,y:control.bounds.midY),to:portal.panel?.contentView?.superview)
            XCTAssertTrue(portal.panel?.contentView?.hitTest(hit)?.isDescendant(of:control) == true,"Hit must remain inside the public header control")
            portal.configure(.init(),alignment:.center,appearance:.light,animation:.scale)
            XCTAssertTrue(canvas.material.isHidden,"Appearance updates must not expose a second backdrop")
            XCTAssertEqual(background.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]),.aqua)
            XCTAssertTrue(host.keepsFlatSurface)
            XCTAssertTrue(canvas.material.isHidden,"The live animation plate remains the sole background")
            XCTAssertFalse(canvas.layer?.shouldRasterize ?? true)
            XCTAssertNotNil(canvas.superview?.superview?.layer?.mask)
            XCTAssertEqual(canvas.material.layer?.opacity,0)
        }
    }

    @MainActor func testScaleDelayedFirstFrameKeepsFullVisibleAnimation() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.presentationAnimating)
            // Longer than both the approved Scale and Genie durations. The CA
            // groups and their intent clock must start together after this stall.
            usleep(650_000)
            XCTAssertEqual(portal.revealProgress,0)
            try await self.waitUntil("Delayed Scale failed to begin") { (portal.canvas?.layer?.animation(forKey:"shelf-reveal")) != nil }
            try await Task.sleep(nanoseconds:85_000_000)
            XCTAssertTrue(portal.presentationAnimating)
            XCTAssertGreaterThan(portal.revealProgress,0)
            XCTAssertLessThan(portal.revealProgress,1,"A delayed first callback must not jump straight to the final pose")
            XCTAssertFalse(CATransform3DIsIdentity(try XCTUnwrap(portal.canvas?.superview?.layer?.presentation()).transform))
            try await self.waitUntil("Delayed Scale never settled") { portal.revealProgress == 1 && !portal.presentationAnimating }
            XCTAssertTrue(portal.panel?.isVisible == true)
        }
    }

    @MainActor func testThirtyCompletedScaleSessionsRenewWindowAndRetainPreparedCanvas() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            var previousWindow:NSPanel?, firstCanvas:ShelfCanvas?, firstHost:NSView?
            weak var retiredWindow:NSPanel?
            var identifiers = Set<Int>()
            for cycle in 0..<30 {
                portal.toggle(at:anchor,on:screen,style:.init())
                let panel = try XCTUnwrap(portal.panel), canvas = try XCTUnwrap(portal.canvas)
                if cycle == 0 { firstCanvas = canvas; firstHost = panel.contentView }
                XCTAssertTrue(canvas === firstCanvas)
                XCTAssertTrue(panel.contentView === firstHost)
                if let old = previousWindow {
                    XCTAssertFalse(panel === old)
                    XCTAssertNil(old.contentView)
                    XCTAssertFalse(old.isVisible)
                    retiredWindow = old
                }
                XCTAssertTrue(identifiers.insert(panel.windowNumber).inserted)
                previousWindow = nil
                try await self.waitUntil("Scale cycle \(cycle+1) failed to begin") { canvas.layer?.animation(forKey:"shelf-reveal") != nil }
                try await Task.sleep(nanoseconds:70_000_000)
                XCTAssertNil(retiredWindow,"Completed sessions must not accumulate native windows")
                XCTAssertGreaterThan(portal.revealProgress,0)
                XCTAssertLessThan(portal.revealProgress,1)
                XCTAssertTrue(portal.presentationAnimating)
                try await self.waitUntil("Scale cycle \(cycle+1) failed to settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
                XCTAssertTrue(panel.isVisible)
                XCTAssertTrue(canvas.window === panel)
                let control = canvas.settingsButton
                let point = control.convert(NSPoint(x:control.bounds.midX,y:control.bounds.midY),to:panel.contentView?.superview)
                XCTAssertTrue(panel.contentView?.hitTest(point)?.isDescendant(of:control) == true,"Hit must remain inside the public header control")
                portal.dismiss(.escape)
                try await self.waitUntil("Scale cycle \(cycle+1) failed to close") { !portal.occupied && !portal.presentationAnimating }
                XCTAssertFalse(panel.isVisible)
                XCTAssertFalse(canvas.layer?.shouldRasterize ?? true)
                XCTAssertFalse(canvas.material.isHidden)
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.superview?.layer).transform))
                previousWindow = panel
            }
        }
    }

    @MainActor func testChangingModeWhileVisibleCleansSessionAndReopensUsingChosenMode() async throws {
        try XCTSkipUnless(GenieEffect.isAvailable,"Native warp unavailable on this host")
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            try await self.waitUntil("Scale never started") { portal.canvas?.layer?.animation(forKey:"shelf-reveal") != nil }
            try await Task.sleep(nanoseconds:60_000_000)
            let scaleWindow = try XCTUnwrap(portal.panel), canvas = try XCTUnwrap(portal.canvas)
            portal.configure(.init(),alignment:.center,animation:.genie)
            XCTAssertFalse(portal.occupied)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(scaleWindow.isVisible)
            XCTAssertNil(canvas.layer?.animation(forKey:"shelf-reveal"))
            XCTAssertNil(canvas.superview?.layer?.animation(forKey:"shelf-reveal"))
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.superview?.layer).transform))
            XCTAssertFalse(canvas.material.isHidden)
            XCTAssertFalse(canvas.layer?.shouldRasterize ?? true)
            XCTAssertNil(canvas.superview?.superview?.layer?.mask)
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertFalse(portal.panel === scaleWindow)
            XCTAssertTrue(portal.canvas === canvas)
            XCTAssertTrue(portal.genieAnimating)
            XCTAssertEqual(portal.animationDiagnostics["selectedAnimation"] as? String,"genie")
            try await self.waitUntil("Genie did not settle after mode change") { portal.revealProgress == 1 && !portal.presentationAnimating }
            let genieWindow = try XCTUnwrap(portal.panel)
            portal.configure(.init(),alignment:.center,animation:.scale)
            XCTAssertFalse(portal.occupied)
            XCTAssertFalse(genieWindow.isVisible)
            XCTAssertFalse(portal.genieAnimating)
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertFalse(portal.panel === genieWindow)
            XCTAssertEqual(portal.animationDiagnostics["selectedAnimation"] as? String,"scale")
            try await self.waitUntil("Scale did not settle after mode change") { portal.revealProgress == 1 && !portal.presentationAnimating }
        }
    }

    @MainActor func testReverseBeforeFirstScaleFrameAndImmediateDismissCannotCompleteStaleIntent() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel)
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

            portal.dismiss(.escape)
            portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(portal.occupied)
            XCTAssertFalse(panel.isVisible)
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

    @MainActor func testReopenBeforeFirstClosingPulseKeepsVisibleHeaderAndCurrentWindow() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            try await self.waitUntil("Initial Scale opening did not settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
            let panel = try XCTUnwrap(portal.panel)
            let host = try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            XCTAssertEqual(host.headerOpacity,1,accuracy:0.001)

            portal.dismiss(.escape)
            // No await between these actions: the close is armed, but its first
            // display callback has not run and its visible pose is still open.
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.panel === panel)
            XCTAssertEqual(portal.revealProgress,1)
            XCTAssertTrue(portal.intent.wantsVisible)
            try await self.waitUntil("Reopening the armed close never started") { portal.canvas?.layer?.animation(forKey:"shelf-reveal") != nil }
            let layer = try XCTUnwrap(portal.canvas?.layer)
            let group = try XCTUnwrap(layer.animation(forKey:"shelf-reveal"))
            // Core Animation resolves an immediate beginTime of zero into the
            // layer's absolute clock after submission. Compare with that same
            // clock: a real inherited closing lead would still be in the future.
            let now = layer.convertTime(CACurrentMediaTime(),from:nil)
            XCTAssertLessThanOrEqual(group.beginTime,now+0.003,
                "An opening at the existing full-size pose must not inherit a future closing header lead")
            for _ in 0..<4 {
                XCTAssertEqual(host.headerOpacity,1,accuracy:0.01,"Reversing an unstarted close must keep the visible header")
                try await Task.sleep(nanoseconds:5_000_000)
            }
            try await self.waitUntil("Reopening the armed close did not settle") { !portal.presentationAnimating }
            try await Task.sleep(nanoseconds:120_000_000)
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(portal.intent.wantsVisible)
            XCTAssertEqual(portal.revealProgress,1)
            XCTAssertEqual(host.headerOpacity,1,accuracy:0.001)
            XCTAssertNil(portal.canvas?.settingsButton.layer?.animation(forKey:ShelfRevealHost.headerAnimationKey))
        }
    }
}
