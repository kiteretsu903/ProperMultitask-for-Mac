import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class TaskButtonTrackingTests: XCTestCase {
    @MainActor private func withButton(_ body: (NSPanel,TaskButton) throws -> Void) rethrows {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 40,y: 40,width: 160,height: 80),
                            styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        let button = TaskButton(); button.frame = NSRect(x: 0,y: 0,width: 100,height: 40)
        button.reorderItem = LayoutItem(app: "test.fixture",windows: ["1"])
        panel.contentView?.addSubview(button)
        defer {
            button.clicked = nil; button.reorderStarted = nil; button.reorderEnded = nil
            panel.orderOut(nil)
        }
        try body(panel,button)
    }

    @MainActor private func event(_ type: NSEvent.EventType, panel: NSPanel, x: CGFloat = 20,
                                 y: CGFloat = 20,
                                 modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type,location: NSPoint(x: x,y: y),modifierFlags: modifiers,
            timestamp: 0,windowNumber: panel.windowNumber,context: nil,eventNumber: 1,
            clickCount: 1,pressure: type == .leftMouseUp ? 0 : 1)!
    }

    @MainActor private func press(_ button: TaskButton, panel: NSPanel) {
        // Bound a regression to the old synchronous tracking loop. It consumes
        // this release immediately; the event-driven path leaves it queued.
        let release = event(.leftMouseUp,panel: panel)
        NSApp.postEvent(release,atStart: true)
        button.mouseDown(with: event(.leftMouseDown,panel: panel))
        _ = NSApp.nextEvent(matching: .leftMouseUp,until: .distantPast,inMode: .eventTracking,dequeue: true)
    }

    @MainActor func testFivePointDragConsumesClickAndBalancesInterruptedReorder() {
        withButton { panel,button in
            var activations = 0, starts = 0, ends = 0
            button.clicked = { activations += 1 }
            let item = button.reorderItem
            button.reorderStarted = {
                starts += 1
                XCTAssertEqual(button.draggedItem,item)
                // The native source can be removed by a synchronous callback.
                // Interrupt before creating an actual desktop drag session.
                button.removeFromSuperview()
            }
            button.reorderEnded = { ends += 1 }
            press(button,panel: panel)
            button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 22,y: 22))
            XCTAssertEqual(starts,0)
            button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 23,y: 24,modifiers: .option))
            XCTAssertEqual(starts,1); XCTAssertEqual(ends,1)
            XCTAssertNil(button.draggedItem); XCTAssertFalse(button.isHighlighted)
            panel.contentView?.addSubview(button)
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 30))
            XCTAssertEqual(activations,0); XCTAssertEqual(starts,1); XCTAssertEqual(ends,1)
        }
    }

    @MainActor func testVistaReorderDropExcludesTransparentHeadroom() {
        let style = TaskbarStyle(vistaMark:.petals)
        let bar = TaskbarBackground(frame:NSRect(x:0,y:0,width:400,height:style.panelHeight))
        bar.configure(style)
        XCTAssertTrue(bar.containsReorderDrop(NSPoint(x:200,y:style.metrics.barHeight-1)))
        XCTAssertFalse(bar.containsReorderDrop(NSPoint(x:200,y:style.metrics.barHeight+1)))
    }

    @MainActor func testReorderPreviewMovesNeighborsAndRestoresOriginalSlots() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let panel = BarPanel(display:display)
        defer { panel.stopPresentation() }
        let bar = panel.background
        bar.configure(TaskbarStyle())
        let buttons = ["A","B","B","C"].enumerated().map { index,app in
            let button = TaskButton()
            button.frame = NSRect(x:index*90,y:2,width:index == 2 ? 60 : 80,height:32)
            button.setAccessibilityIdentifier("item-\(index)")
            button.reorderItem = LayoutItem(app:app,windows:["\(index)"])
            bar.controls.addSubview(button)
            button.applyStyle(TaskbarStyle())
            return button
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.contentView?.displayIfNeeded()
        CATransaction.flush()
        let frames = buttons.map(\.frame)
        panel.buttons = buttons
        let source = buttons[1]
        XCTAssertTrue(source.prepareReorderPreviews(app:"B"))
        let originalLayers = Set(bar.controls.layer!.sublayers!)
        source.previewReorder(at:0,boundary:0,group:true)
        XCTAssertGreaterThan(try XCTUnwrap(buttons[0].layer).transform.m41,0)
        XCTAssertEqual(buttons[1].layer?.opacity,0)
        XCTAssertEqual(buttons[2].layer?.opacity,0)
        source.previewReorder(at:160,boundary:240,group:false)
        XCTAssertEqual(buttons[0].layer?.transform.m41,0)
        XCTAssertLessThan(try XCTUnwrap(buttons[2].layer).transform.m41,0)
        XCTAssertEqual(buttons[2].layer?.opacity,1)
        XCTAssertEqual(buttons.map(\.frame),frames)
        buttons[0].removeFromSuperview()
        panel.buttons.removeFirst()
        for button in panel.buttons { button.frame.origin.x -= 90 }
        XCTAssertTrue(source.prepareReorderPreviews(app:"B"))
        source.previewReorder(at:160,boundary:260,group:false)
        let preview = try XCTUnwrap(bar.controls.layer?.sublayers?.first { !originalLayers.contains($0) })
        XCTAssertEqual(preview.frame.minX,160)
        let origins = bar.endReorderPreview()
        XCTAssertEqual(origins["item-1"]?.origin,NSPoint(x:160,y:2))
        XCTAssertTrue(buttons.allSatisfy { $0.layer?.opacity == 1 && $0.layer?.transform.m41 == 0 })
    }

    @MainActor func testTargetTokensChangeCancelsPendingPress() {
        withButton { panel,button in
            var activations = 0
            button.clicked = { activations += 1 }
            button.targetTokens = ["1:1:10", "1:1:11"]
            press(button,panel: panel)
            XCTAssertTrue(button.isHighlighted)
            button.targetTokens = ["1:1:10"]
            XCTAssertFalse(button.isHighlighted)
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            XCTAssertEqual(activations,0)
        }
    }

    @MainActor func testRenderPanelPinnedExpansionDividerPlacementAndHitTesting() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.pinned-divider-test." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [display.uuid: ActiveSpace(id: 1, kind: .desktop)] })
        defer {
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: 1]
        controller.settings.allSpaces = false
        controller.settings.autoHideTaskbar = false
        controller.settings.groupItemsByApp = true
        controller.settings.mergeMode = .never
        controller.settings.pinnedTaskbarApps = ["test.pinned.running", "test.pinned.remote"]
        controller.windows = [
            TrackedWindow(identity: .init(pid: 101, launched: 1, windowID: 1), appName: "Pinned", bundleID: "test.pinned.running",
                          title: "One", frame: display.geometry.frame.insetBy(dx: 100, dy: 100), spaces: [1],
                          minimized: false, appHidden: false, focused: true),
            TrackedWindow(identity: .init(pid: 101, launched: 1, windowID: 2), appName: "Pinned", bundleID: "test.pinned.running",
                          title: "Two", frame: display.geometry.frame.insetBy(dx: 120, dy: 120), spaces: [1],
                          minimized: false, appHidden: false, focused: false),
            TrackedWindow(identity: .init(pid: 102, launched: 1, windowID: 3), appName: "Remote", bundleID: "test.pinned.remote",
                          title: "Other Space", frame: display.geometry.frame.insetBy(dx: 140, dy: 140), spaces: [2],
                          minimized: false, appHidden: false, focused: false),
            TrackedWindow(identity: .init(pid: 103, launched: 1, windowID: 4), appName: "Unpinned", bundleID: "test.unpinned",
                          title: "Local", frame: display.geometry.frame.insetBy(dx: 140, dy: 140), spaces: [1],
                          minimized: false, appHidden: false, focused: false),
        ]

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel

        for floating in [false, true] {
            controller.settings.floatingCapsules = floating
            controller.settings.capsuleGap = 0
            controller.renderPanel(panel, on: display, space: 1, preparing: true)

            let pinnedButtons = panel.buttons.filter { $0.pinnedBundleID != nil }
            let unpinnedButtons = panel.buttons.filter { $0.pinnedBundleID == nil }
            XCTAssertEqual(pinnedButtons.count, 3)
            XCTAssertEqual(pinnedButtons.filter { $0.pinnedBundleID == "test.pinned.running" }.count, 2)
            let remoteStub = try XCTUnwrap(pinnedButtons.first { $0.pinnedBundleID == "test.pinned.remote" })
            XCTAssertEqual(remoteStub.count, 1)
            XCTAssertTrue(try XCTUnwrap(remoteStub.controlPresentation).showsRunningIndicator)
            XCTAssertEqual(remoteStub.targetTokens, ["102:1.0:3"])
            XCTAssertEqual(unpinnedButtons.count, 1)

            XCTAssertFalse(panel.pinnedDivider.isHidden)
            XCTAssertNil(panel.pinnedDivider.hitTest(NSPoint(x: 1, y: 1)))
            let lastPinned = try XCTUnwrap(pinnedButtons.last)
            let firstUnpinned = try XCTUnwrap(unpinnedButtons.first)
            let leftGap = panel.pinnedDivider.frame.minX - lastPinned.frame.maxX
            let rightGap = firstUnpinned.frame.minX - panel.pinnedDivider.frame.maxX
            XCTAssertGreaterThan(leftGap, 0)
            XCTAssertEqual(leftGap, rightGap, accuracy: 1.0)
            XCTAssertEqual(panel.reorderOrigins()["__pinned-divider"], panel.pinnedDivider.frame)
            XCTAssertEqual(panel.layoutPositions()["__pinned-divider"]?.target, panel.pinnedDivider.frame)
        }

        let remote = try XCTUnwrap(panel.buttons.first { $0.pinnedBundleID == "test.pinned.remote" })
        let runningGeometry = try XCTUnwrap(remote.controlPresentation).geometry
        controller.settings.taskbarAppDisplayOverrides = ["test.pinned.running": .iconOnly]
        controller.windows.removeAll { $0.bundleID == "test.pinned.remote" }
        controller.settings.pinnedTaskbarApps.append("com.apple.finder")
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        let windowless = try XCTUnwrap(panel.buttons.first { $0.pinnedBundleID == "com.apple.finder" })
        XCTAssertEqual(try XCTUnwrap(windowless.controlPresentation).showsRunningIndicator,
                       !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty)
        let closed = try XCTUnwrap(panel.buttons.first { $0.pinnedBundleID == "test.pinned.remote" })
        XCTAssertFalse(try XCTUnwrap(closed.controlPresentation).showsRunningIndicator)
        XCTAssertEqual(closed.controlPresentation?.geometry, runningGeometry)
        let local = try XCTUnwrap(panel.buttons.first { $0.pinnedBundleID == "test.pinned.running" })
        XCTAssertTrue(try XCTUnwrap(local.controlPresentation).showsRunningIndicator)

        let standard = controller.settings.style
        let pins = panel.buttons.compactMap(\.pinnedBundleID)
        controller.settings.vistaAero = true
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(controller.settings.style,standard)
        XCTAssertEqual(panel.buttons.compactMap(\.pinnedBundleID),pins)
        if #available(macOS 26, *) {
            XCTAssertTrue(try XCTUnwrap(panel.shelfButton.controlPresentation).isOrb)
            XCTAssertEqual(panel.shelfButton.style.vistaEdition, .modern)
            XCTAssertEqual(VistaEdition.allCases.first, panel.shelfButton.style.vistaEdition)
            let launcher = controller.screenRect(panel.shelfButton)
            let tip = NSPoint(x:launcher.midX,y:launcher.maxY-1)
            XCTAssertFalse(panel.passesThrough(at:tip))
            let halo = NSPoint(x:launcher.midX,y:launcher.maxY+1)
            XCTAssertTrue(panel.frame.contains(halo))
            XCTAssertTrue(panel.passesThrough(at:halo))
            XCTAssertTrue(panel.passesThrough(at:NSPoint(x:launcher.minX+1,y:tip.y)))
            XCTAssertTrue(panel.passesThrough(at:NSPoint(x:panel.frame.midX,y:tip.y)))
            controller.settings.chooseVistaEdition(.origin)
            controller.renderPanel(panel, on: display, space: 1, preparing: true)
            XCTAssertEqual(try XCTUnwrap(panel.shelfButton.controlPresentation).style.vistaEdition, .origin)
            XCTAssertEqual(try XCTUnwrap(panel.buttons.first?.controlPresentation).style.vistaEdition, .origin)
            XCTAssertEqual(controller.screenRect(panel.shelfButton), launcher)
        } else {
            XCTAssertEqual(panel.shelfButton.style, standard)
            XCTAssertFalse(try XCTUnwrap(panel.shelfButton.controlPresentation).isOrb)
        }
        controller.settings.vistaAero = false
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.shelfButton.style,standard)
        XCTAssertFalse(try XCTUnwrap(panel.shelfButton.controlPresentation).isOrb)

        // Removing all unpinned windows hides the divider and removes it from tracked layout frames.
        controller.windows.removeAll { $0.bundleID == "test.unpinned" }
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertTrue(panel.pinnedDivider.isHidden)
        XCTAssertNil(panel.reorderOrigins()["__pinned-divider"])
        XCTAssertNil(panel.layoutPositions()["__pinned-divider"])
    }

    @MainActor func testVistaReflectionTracksPointerAndClearsOnReuse() throws {
        try withButton { _, button in
            button.text = "Window"
            var previousLight: VistaLightView?
            for edition in VistaEdition.allCases {
                let style = TaskbarStyle(vistaEdition: edition, vistaMark: .petals)
                button.applyStyle(style)
                let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
                let vistaLight = try XCTUnwrap(surface.vistaLight)
                if let previousLight { XCTAssertTrue(vistaLight !== previousLight) }
                previousLight = vistaLight
                let lights = try XCTUnwrap(vistaLight.layer?.sublayers).compactMap { $0 as? CAGradientLayer }
                XCTAssertFalse(lights.isEmpty)
                XCTAssertTrue(lights.allSatisfy { $0.opacity == 0 })
                let original = button.frame
                button.presentPointerLight(at:NSPoint(x:20,y:10),edgeRadius:48)
                XCTAssertTrue(lights.allSatisfy { $0.opacity > 0 })
                let left = lights.map(\.position.x)
                button.presentPointerLight(at:NSPoint(x:80,y:10),edgeRadius:48)
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    XCTAssertTrue(zip(left,lights).allSatisfy { $0 < $1.position.x })
                }
                XCTAssertEqual(button.frame,original)
                button.highlight(true)
                XCTAssertTrue(lights.allSatisfy { $0.opacity == 0 })
                button.highlight(false)
                button.clearPointerLight(animated:false)
                XCTAssertTrue(lights.allSatisfy { $0.opacity == 0 && $0.animationKeys()?.isEmpty != false })
                let presentation = try XCTUnwrap(button.controlPresentation)
                let artwork = try XCTUnwrap(TaskbarDragArtwork.render([(button.frame, presentation)], grabbed: presentation.identifier, scale: 2))
                XCTAssertGreaterThan(artwork.single.size.width, 0)
                XCTAssertGreaterThan(artwork.single.size.height, 0)
            }
            let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
            button.applyStyle(TaskbarStyle())
            XCTAssertNil(surface.vistaLight)
        }
    }

    @MainActor func testSpacingPersistsPerLayoutAcrossRenderingModes() {
        let suite = UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        let floating = settings.barStyle.metrics
        XCTAssertTrue(settings.floatingCapsules)
        settings.outerMargin = 2
        settings.capsuleGap = 11
        settings.chooseStandardLayout(.continuous)
        XCTAssertGreaterThan(settings.barStyle.metrics.controlY,floating.controlY)
        XCTAssertEqual(settings.barStyle.metrics.spacing,floating.spacing)
        settings.outerMargin = 8
        settings.capsuleGap = 0

        let restored = Settings(suite:suite)
        restored.renderingMode = .liquidGlass
        XCTAssertEqual(restored.barStyle.metrics.controlY,8)
        XCTAssertEqual(restored.barStyle.metrics.spacing,0)
        restored.chooseStandardLayout(.floating)
        XCTAssertEqual(restored.barStyle.metrics.controlY,2)
        XCTAssertEqual(restored.barStyle.metrics.spacing,11)
    }

    @MainActor func testVistaCustomMarkRoundTripAndRemoval() throws {
        let suite = UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        let source = NSImage(size:NSSize(width:48,height:32),flipped:false) { bounds in
            NSColor.systemBlue.setFill()
            bounds.fill()
            return true
        }
        settings.chooseVistaEdition(.origin)
        XCTAssertTrue(settings.importVistaImage(source))
        let restored = Settings(suite:suite)
        guard #available(macOS 26, *) else {
            XCTAssertFalse(restored.vistaAero)
            XCTAssertEqual(restored.barStyle, restored.style)
            XCTAssertEqual(restored.barAlignment, restored.alignment)
            return
        }
        XCTAssertEqual(restored.barStyle.vistaEdition,.origin)
        restored.chooseVistaEdition(.modern)
        XCTAssertEqual(restored.barStyle.vistaEdition,.modern)
        XCTAssertEqual(restored.barStyle.vistaMark,.custom)
        XCTAssertNotNil(restored.barStyle.vistaImage)
        restored.removeVistaImage()
        let removed = Settings(suite:suite)
        XCTAssertNil(removed.vistaImage)
        XCTAssertNotEqual(removed.barStyle.vistaMark,.custom)
    }

    @MainActor func testIconCapsulesShareCenteredArtworkAndEdgeContourAcrossStyles() throws {
        let button = TaskButton()
        let image = NSImage(size:NSSize(width:128,height:128),flipped:false) { _ in
            NSColor.black.withAlphaComponent(0.15).setFill()
            NSRect(x:5,y:8,width:108,height:112).fill()
            NSColor.systemBlue.withAlphaComponent(0.4).setFill()
            NSRect(x:10,y:24,width:88,height:88).fill()
            NSColor.white.setFill()
            NSRect(x:48,y:54,width:12,height:16).fill()
            return true
        }
        let prepared = try XCTUnwrap(TaskbarIconCache.prepare(image))
        XCTAssertEqual(prepared.size,NSSize(width:88,height:88))
        button.icon = prepared
        button.reorderItem = LayoutItem(app:"test.app",windows:[])
        button.roundedSquare = true
        for layout in TaskbarLayout.allCases {
            for mode in [SurfaceRenderingMode.normal, .liquidGlass] {
                var style = TaskbarStyle(layout:layout,renderingMode:mode)
                let h = style.metrics.controlHeight
                button.text = ""
                button.compactContent = true
                button.frame = CGRect(x:0,y:0,width:TaskButton.compactCapsuleWidth(style:style)*style.size.scale,height:h)
                button.applyStyle(style)
                let presentation = try XCTUnwrap(button.controlPresentation)
                let normal = presentation.geometry
                XCTAssertEqual(normal.icon.midX,h/2,accuracy:0.001)
                XCTAssertEqual(normal.icon.midY,h/2,accuracy:0.001)
                XCTAssertLessThan(normal.icon.width,h)
                style.edgeToEdgeAppIcons = true
                button.applyStyle(style)
                let filled = try XCTUnwrap(button.controlPresentation)
                XCTAssertEqual(filled.geometry.icon,button.bounds)
                func render(_ value: TaskbarControlPresentation) throws -> NSBitmapImageRep {
                    let drag = try XCTUnwrap(TaskbarDragArtwork.render([(button.bounds,value)],grabbed:value.identifier,scale:2))
                    return try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(drag.single.tiffRepresentation)))
                }
                let single = try render(filled)
                button.text = "Example"
                button.compactContent = false
                button.frame.size.width = 4*h
                button.applyStyle(style)
                let titled = try render(XCTUnwrap(button.controlPresentation))
                for pixels in [single,titled] {
                    for x in [2,single.pixelsWide/4] {
                        let color = try XCTUnwrap(pixels.colorAt(x:x,y:2))
                        XCTAssertEqual(color.alphaComponent,0.49,accuracy:0.03)
                    }
                }
                // Both edges must be backed before the icon's trailing corners begin.
                // A fractional control height can leave a transparent raster row.
                let rows = (0..<titled.pixelsHigh).filter { y in
                    (titled.colorAt(x:titled.pixelsWide/2,y:y)?.alphaComponent ?? 0) > 0.9
                }
                for y in [try XCTUnwrap(rows.first),try XCTUnwrap(rows.last)] {
                    for x in (single.pixelsWide/2+1)...(single.pixelsWide+2) {
                        XCTAssertGreaterThan(try XCTUnwrap(titled.colorAt(x:x,y:y)).alphaComponent,0.9)
                    }
                }
            }
        }
    }

    @MainActor func testNotificationKeepsRunningMarkUnderPinnedIcon() throws {
        let button = TaskButton()
        button.reorderItem = LayoutItem(app:"test.app",windows:[])
        button.showsRunningIndicator = true
        func mark(width: CGFloat, badge: String?) throws -> [Int] {
            button.frame = NSRect(x:0,y:0,width:width,height:32)
            button.notificationBadge = badge
            button.applyStyle(TaskbarStyle())
            let value = try XCTUnwrap(button.controlPresentation)
            let drag = try XCTUnwrap(TaskbarDragArtwork.render([(button.bounds,value)],grabbed:value.identifier,scale:2))
            let pixels = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(drag.single.tiffRepresentation)))
            return (0..<pixels.pixelsWide).filter { x in
                guard let color = pixels.colorAt(x:x,y:pixels.pixelsHigh-2)?.usingColorSpace(.sRGB) else { return false }
                return color.alphaComponent > 0.9 && color.redComponent > 0.8
            }
        }
        let plain = try mark(width:32,badge:nil)
        XCTAssertFalse(plain.isEmpty)
        XCTAssertEqual(try mark(width:80,badge:"12"),plain)
    }

    @MainActor func testEdgeIndicatorFollowsTaskbarAppearanceOnTheSameIcon() throws {
        let button = TaskButton()
        button.reorderItem = LayoutItem(app:"test.app",windows:[])
        button.showsRunningIndicator = true
        button.frame = NSRect(x:0,y:0,width:32,height:32)
        var style = TaskbarStyle()
        style.edgeToEdgeAppIcons = true
        button.icon = NSImage(size:NSSize(width:32,height:32),flipped:false) { rect in
            NSColor.gray.setFill()
            rect.fill()
            return true
        }
        for dark in [false,true] {
            style.dark = dark
            button.applyStyle(style)
            let value = try XCTUnwrap(button.controlPresentation)
            let drag = try XCTUnwrap(TaskbarDragArtwork.render([(button.bounds,value)],grabbed:value.identifier,scale:2))
            let pixels = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(drag.single.tiffRepresentation)))
            let mark = try XCTUnwrap(pixels.colorAt(x:32,y:62)?.usingColorSpace(.sRGB))
            let base = try XCTUnwrap(pixels.colorAt(x:10,y:62)?.usingColorSpace(.sRGB))
            XCTAssertEqual(mark.redComponent > base.redComponent,dark)
            XCTAssertGreaterThan(abs(mark.redComponent-base.redComponent),0.15)
            XCTAssertLessThan(abs(mark.redComponent-base.redComponent),0.4)
        }
    }

    @MainActor func testSmallNotificationBadgeCentersVisibleDigits() throws {
        func measure(_ text: String, size: TaskbarSize) throws -> (badge: CGRect, ink: CGRect, centroidX: CGFloat) {
            let button = TaskButton()
            var style = TaskbarStyle()
            style.size = size
            button.frame = NSRect(x:0,y:0,width:120,height:style.metrics.controlHeight)
            button.notificationBadge = text
            button.applyStyle(style)
            let value = try XCTUnwrap(button.controlPresentation)
            let drag = try XCTUnwrap(TaskbarDragArtwork.render([(button.bounds,value)],grabbed:value.identifier,scale:2))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(drag.single.tiffRepresentation)))
            let badge = value.geometry.notificationBadge.applying(CGAffineTransform(scaleX:2,y:2))
            var ink = CGRect.null
            var weight: CGFloat = 0, momentX: CGFloat = 0
            for y in Int(badge.minY+2)..<Int(badge.maxY-2) {
                for x in Int(badge.minX+2)..<Int(badge.maxX-2) {
                    if let color = bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB), color.greenComponent > 0.65 {
                        weight += color.greenComponent
                        momentX += (CGFloat(x)+0.5)*color.greenComponent
                        ink = ink.union(CGRect(x:x,y:y,width:1,height:1))
                    }
                }
            }
            return (badge, ink, momentX/weight)
        }

        // Multi-digit badges remain balanced by horizontal ink centroid.
        for text in ["11","28"] {
            let m = try measure(text, size: .xs)
            XCTAssertEqual(m.centroidX, m.badge.midX, accuracy: 0.65, text)
            XCTAssertEqual(m.ink.midY, m.badge.midY, accuracy: 1, text)
        }

        // Symmetric single digits center without 0.5px frame-rounding bias, even on odd-pixel .m (14.5pt = 29px).
        for size in [TaskbarSize.xs, .m] {
            for text in ["0","8"] {
                let m = try measure(text, size: size)
                XCTAssertEqual(m.centroidX, m.badge.midX, accuracy: 0.25, "\(size) \(text)")
                XCTAssertEqual(m.ink.midX, m.badge.midX, accuracy: 0.5, "\(size) \(text)")
                XCTAssertEqual(m.ink.midY, m.badge.midY, accuracy: 0.5, "\(size) \(text)")
            }
        }

        // Single "1" keeps SF Pro's gentler optical sidebearing rather than over-shifting to 100% ink centroid.
        let one = try measure("1", size: .m)
        XCTAssertLessThan(one.ink.midX, one.badge.midX)
        XCTAssertGreaterThan(one.centroidX, one.badge.midX + 0.2)
        XCTAssertEqual(one.ink.midY, one.badge.midY, accuracy: 0.5)

        // Top-heavy "7" receives a subtle downward vertical nudge while staying centered horizontally.
        let seven = try measure("7", size: .m)
        XCTAssertEqual(seven.ink.midX, seven.badge.midX, accuracy: 0.6)
        XCTAssertGreaterThan(seven.ink.midY, seven.badge.midY)
        XCTAssertEqual(seven.ink.midY, seven.badge.midY, accuracy: 1)
    }

    @MainActor func testNotificationBadgeAppearsOnlyOnLeftmostWindowPerApp() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.badge-dedup-test." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [display.uuid: ActiveSpace(id: 1, kind: .desktop)] })
        defer {
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: 1]
        controller.settings.allSpaces = false
        controller.settings.autoHideTaskbar = false
        controller.settings.groupItemsByApp = true
        controller.settings.mergeMode = .never
        controller.settings.taskbarNotificationBadges = true
        controller.badgeReader.badges = ["test.mail": "6841"]
        controller.windows = [
            TrackedWindow(identity: .init(pid: 201, launched: 1, windowID: 1), appName: "Mail", bundleID: "test.mail",
                          title: "Inbox", frame: display.geometry.frame.insetBy(dx: 100, dy: 100), spaces: [1],
                          minimized: false, appHidden: false, focused: true),
            TrackedWindow(identity: .init(pid: 201, launched: 1, windowID: 2), appName: "Mail", bundleID: "test.mail",
                          title: "Inbox", frame: display.geometry.frame.insetBy(dx: 120, dy: 120), spaces: [1],
                          minimized: false, appHidden: false, focused: false),
            TrackedWindow(identity: .init(pid: 201, launched: 1, windowID: 3), appName: "Mail", bundleID: "test.mail",
                          title: "Inbox", frame: display.geometry.frame.insetBy(dx: 140, dy: 140), spaces: [1],
                          minimized: false, appHidden: false, focused: false),
        ]

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel

        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.count, 3)
        XCTAssertEqual(panel.buttons[0].notificationBadge, "6841")
        XCTAssertNil(panel.buttons[1].notificationBadge)
        XCTAssertNil(panel.buttons[2].notificationBadge)
        XCTAssertEqual(panel.buttons[0].frame.width, panel.buttons[1].frame.width, accuracy: 0.5)
        XCTAssertEqual(panel.buttons[1].frame.width, panel.buttons[2].frame.width, accuracy: 0.5)

        // Closing the first window promotes the badge onto the new leftmost button.
        controller.windows.removeFirst()
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.count, 2)
        XCTAssertEqual(panel.buttons[0].notificationBadge, "6841")
        XCTAssertNil(panel.buttons[1].notificationBadge)
        XCTAssertEqual(panel.buttons[0].frame.width, panel.buttons[1].frame.width, accuracy: 0.5)

        // Merging retains the badge on the single grouped button.
        controller.settings.mergeMode = .always
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.count, 1)
        XCTAssertEqual(panel.buttons[0].count, 2)
        XCTAssertEqual(panel.buttons[0].notificationBadge, "6841")
    }

    @MainActor func testElasticCompressionIconCollapseAndAppsLabelPreservation() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.elastic-layout-test." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [display.uuid: ActiveSpace(id: 1, kind: .desktop)] })
        defer {
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: 1]
        controller.settings.allSpaces = false
        controller.settings.autoHideTaskbar = false
        controller.settings.groupItemsByApp = true
        controller.settings.showAppsLabel = true
        controller.settings.runningAppsEnabled = false
        controller.settings.stickiesEnabled = false
        controller.settings.floatingCapsules = false
        controller.settings.barSize = .s
        controller.settings.capsuleGap = 3
        controller.settings.buttonWidth = 200

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel
        let style = controller.settings.barStyle
        let metrics = style.metrics
        let scale = style.size.scale
        let gap = metrics.spacing / scale
        let leading = metrics.leadingInset + style.launcherWidth(showLabel: true) + metrics.spacing
        let available = max(0, display.screen.frame.width - metrics.trailingInset - leading) / scale
        let fullCapacity = Int(floor((available + gap) / (200 + gap)))
        let floorCapacity = Int(floor((available + gap) / (LayoutEngine.minimumLabeledWidth + gap)))
        guard fullCapacity >= 1, floorCapacity > fullCapacity else {
            throw XCTSkip("Display width \(display.screen.frame.width) too narrow for elastic layout test")
        }

        func makeWindows(_ count: Int) -> [TrackedWindow] {
            (0..<count).map { index in
                TrackedWindow(
                    identity: .init(pid: Int32(300 + index), launched: 1, windowID: UInt32(index + 1)),
                    appName: "App \(index)",
                    bundleID: "test.elastic.\(index)",
                    title: "Document \(index)",
                    frame: display.geometry.frame.insetBy(dx: 80, dy: 80),
                    spaces: [1],
                    minimized: false,
                    appHidden: false,
                    focused: index == 0
                )
            }
        }

        // Stage 2: Uniform elastic compression between buttonWidth and minimumLabeledWidth without overflow.
        for compressedCount in [fullCapacity + 1, floorCapacity] {
            controller.settings.mergeMode = .whenFull
            controller.windows = makeWindows(compressedCount)
            controller.renderPanel(panel, on: display, space: 1, preparing: true)
            XCTAssertEqual(panel.buttons.count, compressedCount)
            XCTAssertTrue(panel.buttons.allSatisfy { $0.accessibilityIdentifier() != "overflow" })
            let compressedWidth = try XCTUnwrap(panel.buttons.first).frame.width
            XCTAssertLessThan(compressedWidth, 200 * scale)
            XCTAssertGreaterThanOrEqual(compressedWidth, LayoutEngine.minimumLabeledWidth * scale - 0.5)
            for button in panel.buttons {
                XCTAssertFalse(button.compactContent)
                XCTAssertFalse(button.text.isEmpty)
                XCTAssertEqual(button.frame.width, compressedWidth, accuracy: 0.5)
            }
        }

        // Stage 3: Below 76pt floor, When Full and Always collapse uniformly to icon-only while preserving Apps label.
        let collapsedCount = floorCapacity + 1
        controller.windows = makeWindows(collapsedCount)
        let compactWidth = TaskButton.compactCapsuleWidth(style: style) * scale
        for mode in [AppMergeMode.whenFull, .always] {
            controller.settings.mergeMode = mode
            controller.renderPanel(panel, on: display, space: 1, preparing: true)
            XCTAssertEqual(panel.buttons.count, collapsedCount)
            XCTAssertTrue(panel.buttons.allSatisfy { $0.accessibilityIdentifier() != "overflow" })
            for button in panel.buttons {
                XCTAssertTrue(button.compactContent)
                XCTAssertTrue(button.text.isEmpty)
                XCTAssertTrue(button.icon === TaskbarIconCache.fallbackApplicationIcon)
                XCTAssertEqual(button.frame.width, compactWidth, accuracy: 0.5)
            }
            XCTAssertEqual(panel.shelfButton.text, L10n.tr("Apps"))
            XCTAssertFalse(panel.shelfButton.roundedSquare)
        }

        // Never holds labeled capsules at min(buttonWidth, 76) and overflows instead of collapsing to icon-only.
        controller.settings.mergeMode = .never
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.last?.accessibilityIdentifier(), "overflow")
        let visibleWindows = panel.buttons.dropLast()
        XCTAssertFalse(visibleWindows.isEmpty)
        for button in visibleWindows {
            XCTAssertFalse(button.compactContent)
            XCTAssertFalse(button.text.isEmpty)
            XCTAssertEqual(button.frame.width, LayoutEngine.minimumLabeledWidth * scale, accuracy: 0.5)
        }
        XCTAssertEqual(panel.shelfButton.text, L10n.tr("Apps"))
    }

    func testTaskbarIconCachePreservesIdentityForIdenticalPixelsAndReplacesOnChange() throws {
        func bitmap(color: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 64, height: 64), flipped: false) { bounds in
                color.setFill()
                bounds.insetBy(dx: 8, dy: 8).fill()
                return true
            }
        }
        let cache = TaskbarIconCache()
        let preparedApp = TaskbarAppIdentity(pid: 902, launched: 1)
        let firstPrepared = try XCTUnwrap(cache.image(for: preparedApp, now: 100, preparedFrom: { bitmap(color: .systemGreen) }))
        let refreshedPrepared = try XCTUnwrap(cache.image(for: preparedApp, now: 170, preparedFrom: { bitmap(color: .systemGreen) }))
        XCTAssertTrue(firstPrepared === refreshedPrepared, "Identical source must preserve prepared NSImage instance")
        let fallbackPrepared = try XCTUnwrap(cache.image(for: preparedApp, now: 240, preparedFrom: { nil }))
        XCTAssertTrue(fallbackPrepared === firstPrepared, "Transient nil lookup must preserve previous NSImage instance")
        let changedPrepared = try XCTUnwrap(cache.image(for: preparedApp, now: 310, preparedFrom: { bitmap(color: .systemOrange) }))
        XCTAssertFalse(changedPrepared === firstPrepared, "Changed source must replace prepared NSImage instance")
    }

    @MainActor func testMidBarInsertionRevealsImmediatelyBehindMovingNeighborsAndRestoresZPosition() async throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.mid-bar-reveal-test." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [display.uuid: ActiveSpace(id: 1, kind: .desktop)] })
        defer {
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: 1]
        controller.settings.allSpaces = false
        controller.settings.autoHideTaskbar = false
        controller.settings.alignment = .left
        controller.settings.groupItemsByApp = true
        controller.settings.mergeMode = .never
        controller.settings.buttonWidth = 140
        let a1 = TrackedWindow(identity: .init(pid: 401, launched: 1, windowID: 1), appName: "Alpha", bundleID: "test.alpha",
                               title: "A1", frame: display.geometry.frame.insetBy(dx: 80, dy: 80), spaces: [1],
                               minimized: false, appHidden: false, focused: true)
        let a2 = TrackedWindow(identity: .init(pid: 401, launched: 1, windowID: 2), appName: "Alpha", bundleID: "test.alpha",
                               title: "A2", frame: display.geometry.frame.insetBy(dx: 90, dy: 90), spaces: [1],
                               minimized: false, appHidden: false, focused: false)
        let a3 = TrackedWindow(identity: .init(pid: 401, launched: 1, windowID: 5), appName: "Alpha", bundleID: "test.alpha",
                               title: "A3", frame: display.geometry.frame.insetBy(dx: 95, dy: 95), spaces: [1],
                               minimized: false, appHidden: false, focused: false)
        let b1 = TrackedWindow(identity: .init(pid: 402, launched: 1, windowID: 3), appName: "Beta", bundleID: "test.beta",
                               title: "B1", frame: display.geometry.frame.insetBy(dx: 100, dy: 100), spaces: [1],
                               minimized: false, appHidden: false, focused: false)
        let c1 = TrackedWindow(identity: .init(pid: 403, launched: 1, windowID: 4), appName: "Gamma", bundleID: "test.gamma",
                               title: "C1", frame: display.geometry.frame.insetBy(dx: 110, dy: 110), spaces: [1],
                               minimized: false, appHidden: false, focused: false)
        controller.windows = [a1, b1]

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        let beforeMidInsert = panel.layoutPositions()

        // Insert A2 between stationary A1 and sliding B1 on a left-aligned bar.
        controller.windows = [a1, a2, b1]
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        panel.animateLayoutTransition(from: beforeMidInsert)

        let buttonA1 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-1" })
        let buttonA2 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-2" })
        let buttonB1 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-3" })

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(panel.isSettlingLayout)
            XCTAssertNil(buttonA1.layer?.animation(forKey: "reorder-settle"))
            XCTAssertNil(buttonA1.layer?.animation(forKey: "layout-reveal"))
            XCTAssertEqual(buttonA1.layer?.zPosition, 0)
            XCTAssertNotNil(buttonB1.layer?.animation(forKey: "reorder-settle"))
            XCTAssertEqual(buttonB1.layer?.zPosition, 1)
            let reveal = try XCTUnwrap(buttonA2.layer?.animation(forKey: "layout-reveal") as? CABasicAnimation)
            XCTAssertEqual(reveal.keyPath, "opacity")
            XCTAssertEqual((reveal.fromValue as? NSNumber)?.floatValue, 0)
            XCTAssertEqual((reveal.toValue as? NSNumber)?.floatValue, 1)
            XCTAssertLessThanOrEqual(reveal.duration, 0.14)
            XCTAssertEqual(buttonA2.layer?.zPosition, 0)

            // Right-clicking a button while the layout is settling must be ignored.
            var contextOpened = 0
            buttonB1.context = { contextOpened += 1; return AppMenu() }
            let rightClick = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: buttonB1.convert(NSPoint(x: 10, y: 10), to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1
            ))
            buttonB1.rightMouseDown(with: rightClick)
            XCTAssertEqual(contextOpened, 0)

            // Natural completion must restore elevated zPosition on moving persistent views.
            let deadline = CACurrentMediaTime() + 1.0
            while panel.isSettlingLayout && CACurrentMediaTime() < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertFalse(panel.isSettlingLayout)
            XCTAssertEqual(buttonB1.layer?.zPosition, 0)
            XCTAssertEqual(buttonA2.layer?.zPosition, 0)

            // Center-aligned mid-bar insertion moves both persistent neighbors and the revealing capsule:
            // moving persistent views stay elevated while the revealing capsule stays at zPosition = 0.
            controller.settings.alignment = .center
            controller.renderPanel(panel, on: display, space: 1, preparing: true)
            let beforeCenterInsert = panel.layoutPositions()
            controller.windows = [a1, a2, a3, b1]
            controller.renderPanel(panel, on: display, space: 1, preparing: true)
            panel.animateLayoutTransition(from: beforeCenterInsert)

            let centeredA1 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-1" })
            let centeredA3 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-5" })
            let centeredB1 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-3" })
            XCTAssertEqual(centeredA1.layer?.zPosition, 1)
            XCTAssertEqual(centeredB1.layer?.zPosition, 1)
            XCTAssertEqual(centeredA3.layer?.zPosition, 0)
            XCTAssertNotNil(centeredA3.layer?.animation(forKey: "layout-reveal") as? CABasicAnimation)

            // Superseding mid-flight with a left-aligned removal and cancelling must never leak zPosition.
            let beforeSupersede = panel.layoutPositions()
            controller.settings.alignment = .left
            controller.windows = [a1, a2, b1]
            controller.renderPanel(panel, on: display, space: 1, preparing: true)
            panel.animateLayoutTransition(from: beforeSupersede)
            panel.stopPresentation()
            XCTAssertFalse(panel.isSettlingLayout)
            for view in [panel.shelfButton, panel.stickiesButton, panel.pinnedDivider] + panel.buttons {
                XCTAssertEqual(view.layer?.zPosition, 0)
            }
        }

        // Appending C1 at the trailing edge does not overlap any sliding neighbor and needs no reveal.
        panel.stopPresentation()
        controller.settings.alignment = .left
        controller.windows = [a1, a2, b1]
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertFalse(panel.isSettlingLayout)
        XCTAssertNil(buttonA2.layer?.animation(forKey: "layout-reveal"))
        let beforeAppend = panel.layoutPositions()
        controller.windows = [a1, a2, b1, c1]
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        panel.animateLayoutTransition(from: beforeAppend)
        let buttonC1 = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-4" })
        XCTAssertNil(buttonC1.layer?.animation(forKey: "layout-reveal"))
        XCTAssertEqual(buttonC1.layer?.zPosition, 0)
    }

    @MainActor func testVistaRunningIndicatorGlowPreservesVerticalOverflow() throws {
        _ = NSApplication.shared
        let style = TaskbarStyle(vistaMark: .petals)
        let h = style.metrics.controlHeight
        let container = NSView(frame: NSRect(x: 0, y: 0, width: h + 24, height: h + 24))
        container.wantsLayer = true
        let button = TaskButton()
        button.reorderItem = LayoutItem(app: "test.vista", windows: [])
        button.compactContent = true
        button.frame = NSRect(x: 12, y: 12, width: h, height: h)
        container.addSubview(button)
        let window = NSPanel(contentRect: container.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = container
        defer { window.orderOut(nil) }

        func belowBottomBlue(running: Bool) throws -> CGFloat {
            button.showsRunningIndicator = running
            button.applyStyle(style)
            window.layoutIfNeeded()
            container.displayIfNeeded()
            let rep = try XCTUnwrap(container.bitmapImageRepForCachingDisplay(in: container.bounds))
            container.cacheDisplay(in: container.bounds, to: rep)
            // Non-flipped container: button spans y = 12..12+h; below its bottom edge is y < 12.
            // In NSBitmapImageRep top-left coordinates, below button bottom is y > container.bounds.height - 12.
            let scale = CGFloat(rep.pixelsHigh) / container.bounds.height
            let belowBottomRow = Int((container.bounds.height - 12) * scale) + 1
            let centerX = Int((12 + h / 2) * scale)
            let sample = try XCTUnwrap(rep.colorAt(x: centerX, y: belowBottomRow)?.usingColorSpace(.sRGB))
            return sample.blueComponent * sample.alphaComponent
        }

        let withoutIndicator = try belowBottomBlue(running: false)
        let withIndicator = try belowBottomBlue(running: true)
        XCTAssertGreaterThan(withIndicator - withoutIndicator, 0.05,
                             "Vista running indicator cyan bottom glow must not be vertically clipped")
    }

    @MainActor func testPinnedStubReusesButtonAcrossStubToWindowTransition() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.pinned-reuse-test." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [display.uuid: ActiveSpace(id: 1, kind: .desktop)] })
        defer {
            controller.stopInventoryRefresh()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: 1]
        controller.settings.allSpaces = false
        controller.settings.autoHideTaskbar = false
        controller.settings.alignment = .left
        controller.settings.groupItemsByApp = true
        controller.settings.mergeMode = .never
        controller.settings.pinnedTaskbarApps = ["test.pinned.launch", "test.pinned.merged"]

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel

        // Render both pinned apps as stubs before any windows open.
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        XCTAssertEqual(panel.buttons.count, 2)
        let launchStub = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "pinned-test.pinned.launch" })
        let mergedStub = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "pinned-test.pinned.merged" })

        // First window opens for an unmerged pinned app: reuse stub in place.
        let launchedWindow = TrackedWindow(
            identity: .init(pid: 501, launched: 1, windowID: 10),
            appName: "LaunchApp",
            bundleID: "test.pinned.launch",
            title: "First Document",
            frame: display.geometry.frame.insetBy(dx: 100, dy: 100),
            spaces: [1],
            minimized: false,
            appHidden: false,
            focused: true
        )
        controller.windows = [launchedWindow]
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        let windowButton = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-10" })
        XCTAssertTrue(windowButton === launchStub, "Stub button must be reused in place when pinned app opens its first window")
        XCTAssertEqual(windowButton.text, "First Document")
        XCTAssertTrue(windowButton.selected)
        XCTAssertEqual(windowButton.pinnedBundleID, "test.pinned.launch")
        XCTAssertEqual(windowButton.targetTokens, [launchedWindow.token])
        XCTAssertNil(windowButton.layer?.animation(forKey: "layout-reveal"))

        // First window opens for a merged pinned app: reuse stub as group button.
        controller.settings.mergeMode = .always
        let mergedWindow = TrackedWindow(
            identity: .init(pid: 502, launched: 1, windowID: 11),
            appName: "MergedApp",
            bundleID: "test.pinned.merged",
            title: "Workspace",
            frame: display.geometry.frame.insetBy(dx: 120, dy: 120),
            spaces: [1],
            minimized: false,
            appHidden: false,
            focused: false
        )
        controller.windows = [launchedWindow, mergedWindow]
        controller.renderPanel(panel, on: display, space: 1, preparing: true)
        let groupButton = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "group-test.pinned.merged" })
        XCTAssertTrue(groupButton === mergedStub, "Stub button must be reused in place when pinned app opens into a merged group")
        XCTAssertEqual(groupButton.count, 1)
        XCTAssertEqual(groupButton.pinnedBundleID, "test.pinned.merged")
    }

    @MainActor func testPinnedStubReuseCancelsAndHidesStaleOtherDesktopPreview() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires an active display") }
        let activeSpace = display.spaceValue(in: PrivateWindowAPI.shared.activeSpaceStates())
        guard let activeSpace, activeSpace.kind == .desktop else { throw XCTSkip("Requires an active desktop Space") }
        let currentSpace = activeSpace.id
        let otherSpace: UInt64 = currentSpace == 1 ? 2 : 1
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.pinned-preview-reuse-test." + UUID().uuidString
        let snapshots = SnapshotService(permission: { false })
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite,
                                           readActiveSpaces: { [display.uuid: activeSpace] },
                                           snapshotService: snapshots)
        defer {
            controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
            controller.preview.hide(animated: false)
            controller.stopInventoryRefresh()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.activeSpaces = [display.uuid: currentSpace]
        controller.settings.allSpaces = false
        controller.settings.autoHideTaskbar = false
        controller.settings.alignment = .left
        controller.settings.groupItemsByApp = true
        controller.settings.mergeMode = .never
        controller.settings.pinnedTaskbarApps = ["test.pinned.remote"]

        let remoteWindow = TrackedWindow(
            identity: .init(pid: 601, launched: 1, windowID: 20),
            appName: "RemoteApp",
            bundleID: "test.pinned.remote",
            title: "Desktop 2 Doc",
            frame: display.geometry.frame.insetBy(dx: 100, dy: 100),
            spaces: [otherSpace],
            minimized: false,
            appHidden: false,
            focused: false
        )
        controller.windows = [remoteWindow]

        let panel = controller.makePanel(display: display)
        controller.panels[display.geometry.id] = panel
        controller.renderPanel(panel, on: display, space: currentSpace, preparing: true)
        panel.orderFrontRegardless()
        XCTAssertTrue(panel.isVisible)

        let stub = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "pinned-test.pinned.remote" })
        controller.showPreview([remoteWindow], button: stub, display: display)
        controller.previewDismissTimer?.invalidate(); controller.previewDismissTimer = nil
        XCTAssertNotNil(controller.preview.panel, "Stub preview should present for other-desktop member")

        // When a local window opens on the current Space and reuses the pinned stub, the stale other-desktop preview must close.
        let localWindow = TrackedWindow(
            identity: .init(pid: 601, launched: 1, windowID: 21),
            appName: "RemoteApp",
            bundleID: "test.pinned.remote",
            title: "Desktop 1 Doc",
            frame: display.geometry.frame.insetBy(dx: 120, dy: 120),
            spaces: [currentSpace],
            minimized: false,
            appHidden: false,
            focused: true
        )
        controller.windows = [remoteWindow, localWindow]
        controller.renderPanel(panel, on: display, space: currentSpace, preparing: true)

        let reusedButton = try XCTUnwrap(panel.buttons.first { $0.accessibilityIdentifier() == "window-21" })
        XCTAssertTrue(reusedButton === stub)
        XCTAssertNil(controller.preview.panel, "Reusing a pinned stub must cancel and hide its stale other-desktop preview")
    }

    @MainActor func testMinimumLabeledWidthCapsuleGeometryStaysValidAcrossSizesAndBadges() throws {
        let cases: [(label: String, text: String, count: Int, notif: String?)] = [
            ("title", "Mail", 1, nil),
            ("count-single", "Mail", 2, nil),
            ("count-double", "Mail", 12, nil),
            ("notif-single", "Mail", 1, "1"),
            ("notif-wide", "Mail", 1, "6841"),
            ("both-single", "Mail", 2, "1"),
            ("both-wide", "Mail", 12, "99+"),
        ]
        for size in TaskbarSize.allCases {
            for edgeToEdge in [false, true] {
                var style = TaskbarStyle()
                style.size = size
                style.edgeToEdgeAppIcons = edgeToEdge
                let scale = style.size.scale
                let capsuleSize = CGSize(width: LayoutEngine.minimumLabeledWidth * scale, height: style.metrics.controlHeight)
                let bounds = CGRect(origin: .zero, size: capsuleSize)

                for item in cases {
                    let context = "\(size.title) edge=\(edgeToEdge) \(item.label)"
                    let g = TaskbarControlGeometry(
                        size: capsuleSize,
                        style: style,
                        text: item.text,
                        count: item.count,
                        notificationBadge: item.notif,
                        compact: false,
                        launcher: false,
                        appIcon: true,
                        roundedSquare: false,
                        displayScale: 2
                    )
                    XCTAssertGreaterThan(g.icon.width, 0, context)
                    XCTAssertGreaterThan(g.icon.height, 0, context)
                    XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(g.icon), context)
                    XCTAssertGreaterThanOrEqual(g.title.width, 0, context)
                    XCTAssertGreaterThanOrEqual(g.title.height, 0, context)
                    if g.title.width > 0 {
                        XCTAssertGreaterThanOrEqual(g.title.minX, g.icon.maxX - 0.01, context)
                        XCTAssertLessThanOrEqual(g.title.maxX, capsuleSize.width + 0.01, context)
                    }
                    if !g.badge.isEmpty {
                        XCTAssertGreaterThan(g.badge.width, 0, context)
                        XCTAssertGreaterThan(g.badge.height, 0, context)
                        XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(g.badge), context)
                        XCTAssertGreaterThanOrEqual(g.badge.minX, g.icon.maxX - 0.01, context)
                        XCTAssertFalse(g.badge.intersects(g.icon), context)
                        if g.title.width > 0 {
                            XCTAssertLessThanOrEqual(g.title.maxX, g.badge.minX + 0.01, context)
                        }
                    }
                    if !g.notificationBadge.isEmpty {
                        XCTAssertGreaterThan(g.notificationBadge.width, 0, context)
                        XCTAssertGreaterThan(g.notificationBadge.height, 0, context)
                        XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(g.notificationBadge), context)
                        XCTAssertGreaterThanOrEqual(g.notificationBadge.minX, g.icon.maxX - 0.01, context)
                        XCTAssertFalse(g.notificationBadge.intersects(g.icon), context)
                        if !g.badge.isEmpty {
                            XCTAssertLessThanOrEqual(g.badge.maxX, g.notificationBadge.minX + 0.01, context)
                        }
                        if g.title.width > 0 {
                            XCTAssertLessThanOrEqual(g.title.maxX, g.notificationBadge.minX + 0.01, context)
                        }
                    }
                    if item.label == "title" {
                        XCTAssertGreaterThan(g.title.width, 0, context)
                    }
                    if item.label == "count-single" || item.label == "both-single" {
                        XCTAssertFalse(g.badge.isEmpty, context)
                    }
                    if item.label == "notif-single" || item.label == "notif-wide" {
                        XCTAssertFalse(g.notificationBadge.isEmpty, context)
                    }
                }
            }
        }

        // Clamping a tight notification badge rounds down to half-points so a reserved count badge is never evicted.
        var xlStyle = TaskbarStyle()
        xlStyle.size = .xl
        let xlBoth = TaskbarControlGeometry(
            size: CGSize(width: Settings.buttonWidthRange.lowerBound * xlStyle.size.scale, height: xlStyle.metrics.controlHeight),
            style: xlStyle,
            text: "Mail",
            count: 2,
            notificationBadge: "1",
            compact: false,
            launcher: false,
            appIcon: true,
            roundedSquare: false,
            displayScale: 2
        )
        XCTAssertFalse(xlBoth.notificationBadge.isEmpty)
        XCTAssertFalse(xlBoth.badge.isEmpty)
        XCTAssertLessThanOrEqual(xlBoth.badge.maxX, xlBoth.notificationBadge.minX)

        // Rendered narrow capsules with a badge must not bleed title ink into the badge rect.
        for size in [TaskbarSize.xs, .s, .xl] {
            for (count, notif) in [(2, nil as String?), (1, "1" as String?)] {
                var style = TaskbarStyle()
                style.size = size
                style.dark = true
                style.edgeToEdgeAppIcons = true
                let button = TaskButton()
                button.reorderItem = LayoutItem(app: "test.narrow", windows: ["w1"])
                button.text = "Safari"
                button.count = count
                button.notificationBadge = notif
                button.frame = NSRect(x: 0, y: 0, width: LayoutEngine.minimumLabeledWidth * style.size.scale, height: style.metrics.controlHeight)
                button.applyStyle(style)
                let value = try XCTUnwrap(button.controlPresentation)
                let drag = try XCTUnwrap(TaskbarDragArtwork.render([(button.bounds, value)], grabbed: value.identifier, scale: 2))
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(drag.single.tiffRepresentation)))
                let badgeMinX = !value.geometry.badge.isEmpty ? value.geometry.badge.minX : value.geometry.notificationBadge.minX
                let gapStart = Int(ceil((value.geometry.title.maxX + 1) * 2))
                let gapEnd = Int(floor((badgeMinX - 1) * 2))
                if gapStart < gapEnd {
                    var brightPixelsInGap = 0
                    for y in 4..<(bitmap.pixelsHigh - 4) {
                        for x in gapStart..<gapEnd {
                            if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.45 {
                                brightPixelsInGap += 1
                            }
                        }
                    }
                    XCTAssertEqual(brightPixelsInGap, 0, "Title ink bled into title-badge gap at \(size.title)")
                }
            }
        }
    }

}
