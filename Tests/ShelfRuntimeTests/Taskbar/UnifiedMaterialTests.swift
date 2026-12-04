import AppKit
import XCTest
@testable import MacTaskbar

final class UnifiedMaterialTests: XCTestCase {
    @MainActor func testSuspendingGenieOpticsKeepsForegroundTintPixels() async throws {
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:164,height:64))
        let panel = NSPanel(contentRect:NSRect(x:240,y:240,width:164,height:64),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false; panel.backgroundColor = .clear; panel.isOpaque = false
        panel.contentView = surface; panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        surface.tintColor = NSColor(srgbRed:1,green:0,blue:0,alpha:1); surface.setShape(radius:14)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            surface.renderingMode = mode
            var baseline:NSColor?
            for suspend in [false,true] {
                surface.setBackdropVisible(!suspend)
                let restore = suspend ? surface.suspendGenieOptics() : {}
                surface.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(for:.milliseconds(30))
                let rep = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in:surface.bounds))
                surface.cacheDisplay(in:surface.bounds,to:rep)
                let color = try XCTUnwrap(rep.colorAt(x:rep.pixelsWide/2,y:rep.pixelsHigh/2)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(color.redComponent-color.greenComponent,0.5,"Positive control must contain the red foreground tint")
                XCTAssertGreaterThan(color.alphaComponent,0.9)
                if let baseline {
                    XCTAssertEqual(color.redComponent,baseline.redComponent,accuracy:0.02)
                    XCTAssertEqual(color.greenComponent,baseline.greenComponent,accuracy:0.02)
                    XCTAssertEqual(color.blueComponent,baseline.blueComponent,accuracy:0.02)
                } else { baseline = color }
                restore()
            }
            surface.setBackdropVisible(true)
        }
    }
    @MainActor private final class AttachmentProbe: NSView {
        var attachments = 0
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview(); attachments += 1
        }
    }

    @MainActor func testRepeatedForegroundAttachmentKeepsNativeTreeAndOrder() throws {
        _ = NSApplication.shared
        let surface = MaterialSurface(frame: NSRect(x: 0,y: 0,width: 164,height: 32))
        let first = AttachmentProbe(), second = AttachmentProbe()
        surface.addContent(first); surface.addContent(second)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass,.normal] {
            surface.renderingMode = mode
            let content = try XCTUnwrap(first.superview)
            let order = content.subviews.map(ObjectIdentifier.init)
            let firstAttachments = first.attachments, secondAttachments = second.attachments
            for _ in 0..<25 {
                surface.addContent(first)
                XCTAssertEqual(content.subviews.map(ObjectIdentifier.init),order,
                               "Reapplying content must not temporarily raise it above its siblings")
                surface.addContent(second)
            }
            XCTAssertTrue(first.superview === content); XCTAssertTrue(second.superview === content)
            XCTAssertEqual(first.attachments,firstAttachments)
            XCTAssertEqual(second.attachments,secondAttachments)
        }
    }

    @MainActor func testOverlayOpacityDefaultsAndPersistence() {
        let suite = "app.mactaskbar.overlay-test."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(settings.backgroundOpacity,0)
        settings.backgroundOpacity = 0.42
        XCTAssertEqual(Settings(suite:suite).backgroundOpacity,0.42)
        settings.backgroundOpacity = 2; XCTAssertEqual(settings.backgroundOpacity,1)
        settings.backgroundOpacity = -1; XCTAssertEqual(settings.backgroundOpacity,0)
    }

    @MainActor func testOverlayChangesTintWithoutFadingNativeBlurOrIcons() throws {
        _ = NSApplication.shared
        for dark in [false,true] {
            for layout in TaskbarLayout.allCases {
                let button = TaskButton(); button.frame = NSRect(x: 0,y: 0,width: 164,height: 32)
                button.text = "Example"
                for opacity in [0.0,0.35,1.0,0.0] {
                    let style = TaskbarStyle(layout: layout,dark: dark,tintOpacity: opacity)
                    button.applyStyle(style)
                    let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
                    let value = try XCTUnwrap(surface.presentation)
                    XCTAssertFalse(value.inactive)
                    XCTAssertEqual(value.style.tintOpacity,opacity,accuracy:0.001)
                    let tint = try XCTUnwrap(value.style.controlTint.usingColorSpace(.deviceRGB))
                    XCTAssertEqual(tint.redComponent,dark ? 0 : 1,accuracy:0.001)

                }
            }
        }
    }

    @MainActor func testSettingsOnlyOffersOverlayAndAppliesSliderAction() throws {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.overlay-ui-test."+UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,shelfProof: true)
        let settings = SettingsWindow(controller: controller)
        defer { settings.window.orderOut(nil); controller.settings.defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0]+descendants($0) } }
        let views = descendants(try XCTUnwrap(settings.window.contentView))
        XCTAssertFalse(views.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Effect" })
        XCTAssertFalse(views.compactMap { $0 as? NSSegmentedControl }.contains { control in
            (0..<control.segmentCount).contains { ["Frosted","Standard blur"].contains(control.label(forSegment: $0) ?? "") }
        })
        settings.model.overlay.wrappedValue = 42
        settings.updateStatus()
        XCTAssertEqual(controller.settings.backgroundOpacity,0.42)
        XCTAssertEqual(settings.model.overlay.wrappedValue,42)
        settings.model.overlay.wrappedValue = 0
        XCTAssertEqual(controller.settings.backgroundOpacity,0)
    }
    @MainActor func testMaterialTintClampsExtendedColors() throws {
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:164,height:32))
        let space = try XCTUnwrap(CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
        let color = try XCTUnwrap(CGColor(colorSpace:space,components:[2,-0.1,0.4,1]))
        surface.tintColor = try XCTUnwrap(NSColor(cgColor:color))
        let result = try XCTUnwrap(surface.tintColor.usingColorSpace(.sRGB))
        for c in [result.redComponent,result.greenComponent,result.blueComponent,result.alphaComponent] {
            XCTAssertTrue(c.isFinite && (0...1).contains(c))
        }
    }

    @MainActor func testMaterialResizePreservesShapeAndSearchHitTarget() throws {
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:164,height:32))
        let search = NSSearchField(frame:NSRect(x:10,y:4,width:140,height:24))
        surface.addSubview(search)
        surface.setShape(radius:16)
        XCTAssertTrue(surface.hitTest(NSPoint(x:60,y:16)) === search)
        for width: CGFloat in [320,140,220] {
            surface.frame.size.width = width
            surface.setShape(radius:16)
            XCTAssertTrue(surface.hitTest(NSPoint(x:60,y:16)) === search)
            XCTAssertTrue(surface.genieOpticalOutline.contains(NSPoint(x:width/2,y:16)))
            XCTAssertFalse(surface.genieOpticalOutline.contains(NSPoint(x:width+1,y:16)))
        }
    }

}
