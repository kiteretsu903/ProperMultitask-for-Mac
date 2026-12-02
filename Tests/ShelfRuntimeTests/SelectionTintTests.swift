import AppKit
import SwiftUI
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class SelectionTintTests: XCTestCase {
    func testDefaultsPersistenceAndSettingsBindings() {
        let suite = "app.mactaskbar.selection-test."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(settings.selectionTintMode,.system)
        XCTAssertEqual(settings.selectionStrength,0.20)
        XCTAssertFalse(settings.edgeToEdgeAppIcons)
        XCTAssertNil(settings.defaults.persistentDomain(forName:suite))
        let model = SettingsPanelModel(settings:settings)
        var changes = 0; settings.changed = { changes += 1 }
        model.selectionStrength.wrappedValue = 63
        model.selectionColor.wrappedValue = Color(nsColor:NSColor(srgbRed:1,green:0.2,blue:0.4,alpha:1))
        model.binding(\MacTaskbar.Settings.selectionTintMode).wrappedValue = .custom
        let reopened = Settings(suite:suite)
        XCTAssertEqual(reopened.selectionStrength,0.63)
        XCTAssertEqual(reopened.style.selectionCustomColor,"FF3366")
        XCTAssertEqual(changes,3)
        let revision = model.revision
        model.binding(\MacTaskbar.Settings.selectionTintMode).wrappedValue = .system
        XCTAssertNil(settings.style.selectionCustomColor)
        XCTAssertEqual(settings.selectionCustomColor,"FF3366")
        XCTAssertGreaterThan(model.revision,revision)
        settings.selectionStrength = .nan; XCTAssertEqual(settings.selectionStrength,0.20)
        settings.selectionStrength = 3; XCTAssertEqual(settings.selectionStrength,1)
        settings.selectionStrength = -1; XCTAssertEqual(settings.selectionStrength,0)
        settings.selectionCustomColor = "invalid"; XCTAssertEqual(settings.selectionCustomColor,"FF3366")
        settings.defaults.set("invalid",forKey:"selectionCustomColor")
        XCTAssertNotNil(SelectionTint.color(hex:settings.selectionCustomColor))
    }

    func testDisablePreservesSavedStrengthAndColorAcrossRestart() throws {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.selection-modes."+UUID().uuidString
        let s = Settings(suite:suite)
        defer { s.defaults.removePersistentDomain(forName:suite) }
        // Migrate the old color choice without overwriting an explicit strength.
        s.defaults.set(false,forKey:"selectionUsesSystemColor")
        s.defaults.set(0.24,forKey:"selectionStrength")
        s.selectionCustomColor = "FF3366"
        XCTAssertEqual(s.selectionTintMode,.custom)
        XCTAssertEqual(s.selectionStrength,0.24)
        let button = TaskButton(); button.text = "Selected"; button.selected = true
        button.frame = NSRect(x:0,y:0,width:180,height:32)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            s.renderingMode = mode
            s.selectionTintMode = .disabled; button.applyStyle(s.style)
            let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
            let material = try XCTUnwrap(surface.subviews.compactMap { $0 as? MaterialSurface }.first)
            XCTAssertFalse(surface.selectionTintVisible); XCTAssertNil(material.nativeTint)
            let reopened = Settings(suite:suite)
            XCTAssertEqual(reopened.selectionTintMode,.disabled)
            XCTAssertEqual(reopened.selectionStrength,0.24)
            XCTAssertEqual(reopened.selectionCustomColor,"FF3366")
            s.selectionTintMode = .custom; button.applyStyle(s.style)
            XCTAssertTrue(surface.selectionTintVisible)
            XCTAssertEqual(material.nativeTint?.alphaComponent,0.24)
        }
    }

    func testReusedNativeSurfacesClearSelectionAndPreserveArtwork() throws {
        _ = NSApplication.shared
        let button = TaskButton(); button.frame = NSRect(x:0,y:0,width:190,height:25.6)
        button.text = "Selected window"; button.icon = NSWorkspace.shared.icon(forFile:"/System/Applications/Notes.app")
        button.applyStyle(TaskbarStyle())
        let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
        for layout in TaskbarLayout.allCases {
            for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
                var style = TaskbarStyle(layout:layout,dark:false,renderingMode:mode)
                for filled in [false,true,false] {
                    style.edgeToEdgeAppIcons = filled
                    style.selectionCustomColor = "FF3366"; style.selectionStrength = 0.63
                    button.selected = true; button.windowInactive = false; button.applyStyle(style)
                    let material = try XCTUnwrap(surface.subviews.compactMap { $0 as? MaterialSurface }.first)
                    XCTAssertTrue(surface.selectionTintVisible)
                    XCTAssertEqual(material.nativeTint?.alphaComponent,0.63)
                    XCTAssertEqual(material.tintColor.alphaComponent,0.63*0.28,accuracy:0.001)
                    XCTAssertEqual(surface.iconView.frame.height,surface.bounds.height*(filled ? 1 : 0.8),accuracy:0.001)
                    XCTAssertNil(surface.iconView.layer?.mask)
                    XCTAssertEqual(surface.label.textColor,.labelColor)
                    XCTAssertNil(surface.iconView.contentTintColor)
                    button.setSelectionFeedback(false)
                    XCTAssertFalse(surface.selectionTintVisible); XCTAssertNil(material.nativeTint)
                    XCTAssertEqual(material.tintColor.alphaComponent,0)
                    button.setSelectionFeedback(true)
                    style.selectionStrength = 0; button.applyStyle(style)
                    XCTAssertFalse(surface.selectionTintVisible); XCTAssertNil(material.nativeTint)
                    style.selectionStrength = 0.4; button.windowInactive = true; button.applyStyle(style)
                    XCTAssertFalse(surface.selectionTintVisible); XCTAssertNil(material.nativeTint)
                }
            }
        }
    }

    func testPaddedCapsulesKeepAcceptedConcentricContourAfterFillToggle() throws {
        _ = NSApplication.shared
        let button = TaskButton(); button.frame = NSRect(x:0,y:0,width:180,height:32)
        button.text = "Padded icon"; button.icon = NSWorkspace.shared.icon(forFile:"/System/Applications/Notes.app")
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            var style = TaskbarStyle(layout:.floating,renderingMode:mode)
            for fill in [false,true,false] {
                style.edgeToEdgeAppIcons = fill; button.applyStyle(style)
                let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
                let material = try XCTUnwrap(surface.subviews.compactMap { $0 as? MaterialSurface }.first)
                let mask = try XCTUnwrap(material.overlay.layer?.mask as? CAShapeLayer)
                if fill {
                    XCTAssertEqual(mask.path,TaskbarCapsuleContour.path(in:surface.bounds,reference:surface.bounds.height,leadingInset:0.5/(style.usesLiquidGlass ? 1 : style.size.scale)))
                    XCTAssertEqual(mask.lineWidth,1)
                } else {
                    let shape = ConcentricCapsule.geometry(in:surface.bounds,artworkFraction:ConcentricCapsule.paddedArtworkFraction)
                    XCTAssertEqual(mask.path,shape.path)
                    XCTAssertEqual(mask.lineWidth,shape.padding*2,accuracy:0.000001)
                    XCTAssertEqual(mask.lineJoin,.round)
                }
            }
        }
    }

    func testLeadingMaterialInsetKeepsTrailingCurveAndOriginalSize() {
        let rect = CGRect(x:0,y:0,width:164,height:32)
        let original = TaskbarCapsuleContour.path(in:rect,reference:32,leadingInset:0)
        let tucked = TaskbarCapsuleContour.path(in:rect,reference:32,leadingInset:0.625)
        XCTAssertEqual(tucked.boundingBoxOfPath.minX,0.625,accuracy:0.001)
        XCTAssertEqual(tucked.boundingBoxOfPath.maxX,original.boundingBoxOfPath.maxX,accuracy:0.001)
        for x in stride(from:32.0,through:164,by:0.5) {
            for y in stride(from:0.0,through:32,by:0.5) {
                XCTAssertEqual(tucked.contains(CGPoint(x:x,y:y)),original.contains(CGPoint(x:x,y:y)))
            }
        }
    }

    func testNativeSelectionVisuals() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_SELECTION_VISUAL"] else { throw XCTSkip("Opt-in native selection screenshots") }
        let app = NSApplication.shared, policy = NSApplication.shared.activationPolicy()
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:420),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title = "Selection tint validation"
        defer { window.orderOut(nil); app.setActivationPolicy(policy) }
        let directory = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for dark in [false,true] {
                window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
                let root = NSView(frame:NSRect(x:0,y:0,width:700,height:420)); window.contentView = root
                for (row,filled) in [false,true].enumerated() {
                    let label = NSTextField(labelWithString:filled ? "Icons fill capsule height" : "Default icon size")
                    label.frame = NSRect(x:28,y:CGFloat(340-row*155),width:600,height:24); root.addSubview(label)
                    for column in 0..<3 {
                        var style = TaskbarStyle(layout:.floating,dark:dark,edgeToEdgeAppIcons:filled,renderingMode:mode,followsSystemAppearance:false)
                        if column == 2 { style.selectionCustomColor = "C43DA0"; style.selectionStrength = 0.6 }
                        let button = TaskButton(); button.text = ["Selected · 20%","Other window","Custom · 60%"][column]
                        button.icon = NSWorkspace.shared.icon(forFile:"/System/Applications/Notes.app")
                        button.selected = column != 1
                        button.frame = NSRect(x:28+CGFloat(column)*218,y:CGFloat(285-row*155),width:200,height:32)
                        root.addSubview(button); button.applyStyle(style)
                    }
                }
                window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps:true)
                root.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(nanoseconds:350_000_000)
                let id = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(window.windowNumber))
                let snapshot = await SnapshotService().capture(id,fresh:true)
                let image = try XCTUnwrap(snapshot)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation)))
                try bitmap.representation(using:.png,properties:[:])?.write(to:directory.appendingPathComponent("\(mode.rawValue)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
