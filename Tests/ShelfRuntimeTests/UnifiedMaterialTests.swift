import AppKit
import XCTest
@testable import MacTaskbar

final class UnifiedMaterialTests: XCTestCase {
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

    @MainActor func testDefaultAndLegacyTintMigration() {
        let suite = "app.mactaskbar.overlay-test."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(settings.backgroundOpacity,0)
        settings.defaults.set(0.85,forKey: "backgroundOpacity")
        settings.defaults.set(true,forKey: "frosted")
        XCTAssertEqual(settings.backgroundOpacity,0,"A dormant tint must not suddenly appear")
        settings.defaults.set(false,forKey: "frosted")
        XCTAssertEqual(settings.backgroundOpacity,0.85,"Preserve a visible legacy overlay")
        settings.backgroundOpacity = 0.37
        XCTAssertEqual(Settings(suite: suite).backgroundOpacity,0.37)
        settings.defaults.set(true,forKey: "frosted")
        XCTAssertEqual(settings.backgroundOpacity,0.37,"Old effect keys no longer control the chosen overlay")
        settings.backgroundOpacity = -1; XCTAssertEqual(settings.backgroundOpacity,0)
        settings.backgroundOpacity = 2; XCTAssertEqual(settings.backgroundOpacity,1)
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
                    let material = try XCTUnwrap(surface.subviews.compactMap { $0 as? MaterialSurface }.first)
                    XCTAssertEqual(material.material,.hudWindow)
                    XCTAssertEqual(material.alphaValue,1)
                    XCTAssertEqual(surface.iconView.alphaValue,1)
                    XCTAssertEqual(material.tintColor.alphaComponent,opacity,accuracy: 0.001)
                    let tint = try XCTUnwrap(material.tintColor.usingColorSpace(.deviceRGB))
                    XCTAssertEqual(tint.redComponent,dark ? 0 : 1,accuracy: 0.001)
                    XCTAssertEqual(style.barMaterial,layout == .floating ? nil : .hudWindow)
                    XCTAssertNotNil(material.maskImage)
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
    @MainActor func testOverlayIsIndependentOfVibrancyAndClampsExtendedColors() throws {
        _ = NSApplication.shared
        let surface = MaterialSurface(frame:NSRect(x:0,y:0,width:164,height:32))
        let native = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        XCTAssertTrue(surface.overlay.superview === surface)
        XCTAssertFalse(surface.overlay.isDescendant(of:native))
        XCTAssertFalse(surface.overlay.allowsVibrancy)
        XCTAssertEqual(native.blendingMode,.behindWindow)
        let space = try XCTUnwrap(CGColorSpace(name:CGColorSpace.extendedLinearSRGB))
        let color = try XCTUnwrap(CGColor(colorSpace:space,components:[2,-0.1,0.4,1]))
        surface.tintColor = try XCTUnwrap(NSColor(cgColor:color))
        let result = try XCTUnwrap(surface.tintColor.usingColorSpace(.sRGB))
        for c in [result.redComponent,result.greenComponent,result.blueComponent,result.alphaComponent] {
            XCTAssertTrue(c.isFinite && (0...1).contains(c))
        }
        XCTAssertEqual(surface.overlay.layer?.contentsFormat,.RGBA8Uint)
        XCTAssertNil(surface.overlay.layer?.compositingFilter)
        XCTAssertTrue(surface.overlay.layer?.filters?.isEmpty ?? true)
        XCTAssertTrue(surface.overlay.layer?.animationKeys()?.isEmpty ?? true)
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
            surface.setShape(radius:0,concentricArtworkFraction:ConcentricCapsule.paddedArtworkFraction)
            XCTAssertEqual(surface.overlay.frame,surface.bounds)
            XCTAssertEqual(surface.maskImage?.size,surface.bounds.size)
            let mask = try XCTUnwrap(surface.overlay.layer?.mask as? CAShapeLayer)
            XCTAssertEqual(mask.path,ConcentricCapsule.geometry(in:surface.bounds,artworkFraction:ConcentricCapsule.paddedArtworkFraction).path)
        }
    }

}
