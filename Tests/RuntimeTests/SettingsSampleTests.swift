import AppKit
import GenieWarpMesh
import SwiftUI
import XCTest
@testable import ProperMultitask
import TaskbarCore

@MainActor final class SettingsSampleTests: XCTestCase {
    private func waitUntil(_ message: String, timeout: TimeInterval = 2.0, _ predicate: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !predicate() && CACurrentMediaTime() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate(), message)
    }

    private func firstView<T: NSView>(of type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { self.firstView(of: type, in: $0) }.first
    }

    private func makeWindow<V: View>(for rootView: V) -> (NSWindow, NSHostingView<V>) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: rootView)
        let size = CGSize(width: 520, height: max(298, host.fittingSize.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -2000, y: -2000), size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    func testAppPanelUsesFullGridWithoutExpandingSettingsRow() throws {
        func panel(_ configuration: ShelfConfiguration) -> PanelSample {
            PanelSample(configuration: configuration, appearance: .system, motion: .scale, style: TaskbarStyle())
        }
        let host = NSHostingView(rootView: panel(ShelfConfiguration()))
        let height = host.fittingSize.height
        let large = ShelfConfiguration(density: .compact, width: 1440, height: 1000)
        host.rootView = panel(large)
        XCTAssertEqual(host.fittingSize.height, height, accuracy: 0.5)
        host.frame.size = CGSize(width: 500, height: height)
        host.layoutSubtreeIfNeeded()
        let sample = try XCTUnwrap(firstView(of: ShelfCanvas.self, in: host))
        XCTAssertFalse(sample.items.isEmpty, "The first layout must include the app icons")
        XCTAssertEqual(sample.bounds.size, CGSize(width: large.width, height: large.height))
        XCTAssertLessThan(sample.convert(sample.bounds, to: host).height, height)
    }

    func testAppPanelPreviewGeometryMatchesLiveAnchorSideGapAlignmentAndFallback() {
        let config = ShelfConfiguration()
        let style = TaskbarStyle()
        let visible = NSRect(x: 0, y: 0, width: 1728, height: 1080)

        // Centered taskbar: Apps button sits at the leading edge of the centered button group,
        // so widening the group shifts opener left while destination stays centered with an 8pt gap.
        let narrowAnchor = PanelPreviewAnchor(button: NSRect(x: 680, y: 6, width: 82, height: 32), visible: visible)
        let wideAnchor = PanelPreviewAnchor(button: NSRect(x: 340, y: 6, width: 82, height: 32), visible: visible)
        let narrow = PanelPreviewGeometry.resolve(configuration: config, style: style, alignment: .center, showAppsLabel: true, liveAnchor: narrowAnchor)
        let wide = PanelPreviewGeometry.resolve(configuration: config, style: style, alignment: .center, showAppsLabel: true, liveAnchor: wideAnchor)
        XCTAssertEqual(narrow.destination, ShelfPortal.frame(anchor: narrowAnchor.button, visible: visible, configuration: config, alignment: .center))
        XCTAssertEqual(wide.destination, ShelfPortal.frame(anchor: wideAnchor.button, visible: visible, configuration: config, alignment: .center))
        XCTAssertEqual(narrow.destination.minY - narrow.opener.maxY, 8, accuracy: 0.5)
        XCTAssertLessThan(wide.opener.minX - wide.destination.minX, narrow.opener.minX - narrow.destination.minX)

        // Left alignment pins destination leading edge to anchor (clamped to safe margin) with an 8pt gap.
        let leftAnchor = PanelPreviewAnchor(button: NSRect(x: 6, y: 6, width: 82, height: 32), visible: visible)
        let left = PanelPreviewGeometry.resolve(configuration: config, style: style, alignment: .left, showAppsLabel: true, liveAnchor: leftAnchor)
        XCTAssertEqual(left.destination, ShelfPortal.frame(anchor: leftAnchor.button, visible: visible, configuration: config, alignment: .left))
        XCTAssertEqual(left.destination.minY - left.opener.maxY, 8, accuracy: 0.5)

        // Top-edge anchor opens below with an 8pt gap and top Genie direction.
        let topAnchor = PanelPreviewAnchor(button: NSRect(x: 520, y: 1042, width: 82, height: 32), visible: visible)
        let top = PanelPreviewGeometry.resolve(configuration: config, style: style, alignment: .center, showAppsLabel: true, liveAnchor: topAnchor)
        XCTAssertEqual(top.opener.minY - top.destination.maxY, 8, accuracy: 0.5)
        XCTAssertEqual(ShelfPortal.genieDirection(anchor: top.opener, panel: top.destination), .top)

        // Absent taskbar fallback respects label hidden, Vista orb, alignment, and 8pt gap.
        let withLabel = PanelPreviewGeometry.resolve(configuration: config, style: style, alignment: .left, showAppsLabel: true, liveAnchor: nil)
        let noLabel = PanelPreviewGeometry.resolve(configuration: config, style: style, alignment: .left, showAppsLabel: false, liveAnchor: nil)
        var vistaStyle = style
        vistaStyle.vistaMark = .rainbow
        let vista = PanelPreviewGeometry.resolve(configuration: config, style: vistaStyle, alignment: .left, showAppsLabel: true, liveAnchor: nil)
        XCTAssertLessThan(noLabel.opener.width, withLabel.opener.width)
        XCTAssertEqual(vista.opener.minY, 0, accuracy: 0.5)
        XCTAssertEqual(vista.opener.width, vistaStyle.launcherWidth(showLabel: false), accuracy: 0.5)
        XCTAssertEqual(withLabel.destination.minY - withLabel.opener.maxY, 8, accuracy: 0.5)
        XCTAssertEqual(vista.destination.minY - vista.opener.maxY, 8, accuracy: 0.5)
    }

    func testAppPanelAnimationPreviewPlaysNativeOpeningForAllVariantsAndCancelsCleanly() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Host has Reduce Motion enabled")
        let normalStyle = TaskbarStyle()
        let offCenterLiveAnchor = PanelPreviewAnchor(
            button: NSRect(x: 260, y: 6, width: 82, height: 32),
            visible: NSRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        func sample(_ motion: ShelfAnimation) -> PanelSample {
            PanelSample(configuration: ShelfConfiguration(), appearance: .dark, motion: motion,
                        style: normalStyle, alignment: .center, showAppsLabel: true, liveAnchor: offCenterLiveAnchor)
        }
        let (window, hosting) = makeWindow(for: sample(.scale))
        defer { window.orderOut(nil) }

        let preview = try XCTUnwrap(firstView(of: PanelRevealPreviewView.self, in: hosting))
        let revealHost = try XCTUnwrap(firstView(of: ShelfRevealHost.self, in: hosting))
        let restingCanvasOrigin = revealHost.canvas.convert(NSPoint.zero, to: preview)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(revealHost.isRevealing, "Initial preview mount should not auto-play an opening animation")

        func setMotion(_ motion: ShelfAnimation) {
            hosting.rootView = sample(motion)
            hosting.layoutSubtreeIfNeeded()
        }

        // Soft Focus (Dark) uses production ShelfRevealHost + CIFilter blur track and spring duration.
        setMotion(.softFocus)
        try await waitUntil("Soft Focus opening start") {
            revealHost.canvas.layer?.animation(forKey: "shelf-reveal") != nil
        }
        let softGroup = try XCTUnwrap(revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        let softTracks = try XCTUnwrap(softGroup.animations as? [CAKeyframeAnimation])
        XCTAssertTrue(softTracks.contains { $0.keyPath == ShelfRevealHost.focusPath })
        XCTAssertEqual(softGroup.duration, ShelfSpring.duration(closing: false), accuracy: 0.02)

        // Soft Focus Fast cancels the in-flight Soft Focus and uses real playbackRate timing.
        setMotion(.softFocusFast)
        try await waitUntil("Soft Focus Fast opening start") {
            guard let group = revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup else { return false }
            return group.duration < softGroup.duration - 0.1
        }
        let softFastGroup = try XCTUnwrap(revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(softFastGroup.duration, ShelfSpring.duration(closing: false) / ShelfAnimation.softFocusFast.playbackRate, accuracy: 0.02)

        // Scale and Scale Fast use production ShelfRevealHost spatial scale (no soft-focus blur track).
        setMotion(.scale)
        try await waitUntil("Scale opening start") {
            guard let group = revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup,
                  let tracks = group.animations as? [CAKeyframeAnimation] else { return false }
            return !tracks.contains { $0.keyPath == ShelfRevealHost.focusPath }
        }
        let scaleGroup = try XCTUnwrap(revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(scaleGroup.duration, ShelfSpring.duration(closing: false), accuracy: 0.02)

        setMotion(.scaleFast)
        try await waitUntil("Scale Fast opening start") {
            guard let group = revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup else { return false }
            return group.duration < scaleGroup.duration - 0.1
        }
        let scaleFastGroup = try XCTUnwrap(revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        XCTAssertEqual(scaleFastGroup.duration, ShelfSpring.duration(closing: false) / ShelfAnimation.scaleFast.playbackRate, accuracy: 0.02)

        // Genie and Genie Fast use production GenieLayerEffect + ShelfGenieSurface when available.
        if GenieLayerEffect.isAvailable {
            setMotion(.genie)
            try await waitUntil("Genie opening start") {
                self.firstView(of: ShelfGenieSurface.self, in: hosting) != nil && revealHost.windowWarpActive
            }
            setMotion(.genieFast)
            try await waitUntil("Genie Fast opening start") {
                self.firstView(of: ShelfGenieSurface.self, in: hosting) != nil && revealHost.windowWarpActive
            }
            try await waitUntil("Genie Fast settle", timeout: 2.0) {
                !revealHost.windowWarpActive
            }
        }

        // Switching back from Genie to Soft Focus unwraps ShelfGenieSurface and settles without jumping.
        setMotion(.softFocus)
        try await waitUntil("Soft Focus after Genie start") {
            self.firstView(of: ShelfGenieSurface.self, in: hosting) == nil && revealHost.isRevealing
        }
        try await waitUntil("Soft Focus settle", timeout: 2.0) {
            !revealHost.isRevealing
        }
        let settledCanvasOrigin = revealHost.canvas.convert(NSPoint.zero, to: preview)
        XCTAssertEqual(settledCanvasOrigin.x, restingCanvasOrigin.x, accuracy: 0.5)
        XCTAssertEqual(settledCanvasOrigin.y, restingCanvasOrigin.y, accuracy: 0.5)
        XCTAssertEqual(revealHost.canvas.layer?.opacity ?? 0, 1, accuracy: 0.001)
        XCTAssertNil(revealHost.canvas.layer?.filters?.first { ($0 as? CIFilter)?.name == "shelfRevealFocus" })
    }

    func testAppPanelAnimationPreviewRespectsReduceMotionAndCleansUpOnDetach() async throws {
        let normalStyle = TaskbarStyle()
        func sample(_ motion: ShelfAnimation, reduceMotion: Bool) -> PanelRevealSample {
            PanelRevealSample(configuration: ShelfConfiguration(), appearance: .dark,
                              style: normalStyle, motion: motion, reduceMotion: reduceMotion)
        }
        let (window, hosting) = makeWindow(for: sample(.softFocus, reduceMotion: true))
        defer { window.orderOut(nil) }

        let revealHost = try XCTUnwrap(firstView(of: ShelfRevealHost.self, in: hosting))
        hosting.rootView = sample(.genie, reduceMotion: true)
        hosting.layoutSubtreeIfNeeded()

        try await waitUntil("Reduced motion fade start") {
            revealHost.canvas.layer?.animation(forKey: "shelf-reveal") != nil
        }
        XCTAssertNil(firstView(of: ShelfGenieSurface.self, in: hosting))
        XCTAssertFalse(revealHost.windowWarpActive)
        let group = try XCTUnwrap(revealHost.canvas.layer?.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        let tracks = try XCTUnwrap(group.animations as? [CAKeyframeAnimation])
        XCTAssertEqual(group.duration, 0.10, accuracy: 0.01)
        XCTAssertTrue(tracks.contains { $0.keyPath == "opacity" })
        XCTAssertFalse(tracks.contains { $0.keyPath == ShelfRevealHost.focusPath })
        try await waitUntil("Reduced motion fade settle") { !revealHost.isRevealing }

        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // Detaching mid-animation cancels immediately and leaves no active reveal or blur filter.
        hosting.rootView = sample(.softFocus, reduceMotion: false)
        hosting.layoutSubtreeIfNeeded()
        try await waitUntil("Soft Focus start before detach") { revealHost.isRevealing }
        window.contentView = nil
        XCTAssertFalse(revealHost.isRevealing)
        XCTAssertFalse(revealHost.windowWarpActive)
        XCTAssertNil(revealHost.canvas.layer?.filters?.first { ($0 as? CIFilter)?.name == "shelfRevealFocus" })
    }

    func testAppPanelAnimationTypeAndSpeedPreserveGlassSplitAndCenteredSampleSpeed() async throws {
        // Animation type and speed preserve each other and keep separate Glass vs non-Glass preferences.
        let suite = "app.propermultitask.anim-speed." + UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }

        settings.renderingMode = .normal
        XCTAssertEqual(settings.shelfAnimationType, .softFocus)
        XCTAssertEqual(settings.shelfAnimationSpeed, .normal)
        settings.shelfAnimationSpeed = .fast
        XCTAssertEqual(settings.shelfAnimation, .softFocusFast)
        settings.shelfAnimationType = .genie
        XCTAssertEqual(settings.shelfAnimation, .genieFast)
        XCTAssertEqual(settings.shelfAnimationSpeed, .fast)

        if SurfaceRenderingMode.supportsLiquidGlass {
            settings.renderingMode = .liquidGlass
            XCTAssertEqual(settings.shelfAnimationType, .softFocus)
            XCTAssertEqual(settings.shelfAnimationSpeed, .normal)
            settings.shelfAnimationType = .scale
            settings.shelfAnimationSpeed = .fast
            XCTAssertEqual(settings.shelfAnimation, .scaleFast)
            settings.renderingMode = .normal
            XCTAssertEqual(settings.shelfAnimation, .genieFast)
        }

        // Centered sample (Taskbar off) replays on speed change using centered zoom/fade and respects reduced motion.
        let normalStyle = TaskbarStyle()
        func centeredSample(_ motion: ShelfAnimation, reduceMotion: Bool) -> PanelRevealSample {
            PanelRevealSample(configuration: ShelfConfiguration(), appearance: .dark,
                              style: normalStyle, motion: motion, centeredPresentation: true,
                              reduceMotion: reduceMotion)
        }
        let (window, hosting) = makeWindow(for: centeredSample(.genie, reduceMotion: false))
        defer { window.orderOut(nil) }
        let revealHost = try XCTUnwrap(firstView(of: ShelfRevealHost.self, in: hosting))
        let motionLayer = try XCTUnwrap(revealHost.canvas.superview?.layer)

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hosting.rootView = centeredSample(.genieFast, reduceMotion: false)
            hosting.layoutSubtreeIfNeeded()
            try await waitUntil("Centered fast sample start") {
                motionLayer.animation(forKey: "shelf-reveal") != nil
            }
            XCTAssertNil(firstView(of: ShelfGenieSurface.self, in: hosting))
            let fastGroup = try XCTUnwrap(motionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
            let fastTracks = try XCTUnwrap(fastGroup.animations as? [CAKeyframeAnimation])
            XCTAssertTrue(fastTracks.contains { $0.keyPath == "opacity" })
            XCTAssertTrue(fastTracks.contains { $0.keyPath == "transform" })
            XCTAssertEqual(fastGroup.duration, ShelfCenteredRevealMotion.openDuration / 1.3, accuracy: 0.01)

            hosting.rootView = centeredSample(.genie, reduceMotion: false)
            hosting.layoutSubtreeIfNeeded()
            try await waitUntil("Centered normal sample start") {
                guard let group = motionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup else { return false }
                return group.duration > fastGroup.duration + 0.02
            }
            let normalGroup = try XCTUnwrap(motionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
            XCTAssertEqual(normalGroup.duration, ShelfCenteredRevealMotion.openDuration, accuracy: 0.01)
            try await waitUntil("Centered normal sample settle") { !revealHost.isRevealing }
        }

        hosting.rootView = centeredSample(.scaleFast, reduceMotion: true)
        hosting.layoutSubtreeIfNeeded()
        try await waitUntil("Centered reduced sample start") {
            motionLayer.animation(forKey: "shelf-reveal") != nil
        }
        let reducedGroup = try XCTUnwrap(motionLayer.animation(forKey: "shelf-reveal") as? CAAnimationGroup)
        let reducedTracks = try XCTUnwrap(reducedGroup.animations as? [CAKeyframeAnimation])
        XCTAssertEqual(reducedGroup.duration, ShelfCenteredRevealMotion.reducedDuration, accuracy: 0.01)
        XCTAssertTrue(reducedTracks.contains { $0.keyPath == "opacity" })
        XCTAssertFalse(reducedTracks.contains { $0.keyPath == "transform" })
        try await waitUntil("Centered reduced sample settle") { !revealHost.isRevealing }
    }
}
