import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor private final class PointerPanel: NSPanel {
    var mockedMouse: NSPoint?
    override var mouseLocationOutsideOfEventStream: NSPoint {
        mockedMouse ?? super.mouseLocationOutsideOfEventStream
    }
}

@MainActor final class PointerLightTests: XCTestCase {
    func testPointerLightTracksTilesGapsEditingAndToggle() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let apps = (0..<12).map { ShelfTileContent(id: "app:\($0)", name: "App \($0)", detail: "", folder: false, available: true) }
        canvas.style(.init())
        canvas.project(apps, scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()

        let tile4 = try XCTUnwrap(canvas.content.tile(at: 4))
        let tile5 = try XCTUnwrap(canvas.content.tile(at: 5))
        let center4 = tile4.convert(NSPoint(x: tile4.visibleArtworkFrame.midX, y: tile4.visibleArtworkFrame.midY), to: nil)
        canvas.updatePointerLight(at: center4)
        XCTAssertEqual(canvas.pointerLight.target, "app:4")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        let right4 = tile4.convert(NSPoint(x: tile4.visibleArtworkFrame.maxX, y: tile4.visibleArtworkFrame.midY), to: nil)
        let left5 = tile5.convert(NSPoint(x: tile5.visibleArtworkFrame.minX, y: tile5.visibleArtworkFrame.midY), to: nil)
        let gapPoint = NSPoint(x: (right4.x + left5.x) / 2, y: (right4.y + left5.y) / 2)
        canvas.updatePointerLight(at: gapPoint)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        canvas.setEditingApps(true)
        canvas.updatePointerLight(at: center4)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertFalse(canvas.pointerLight.edgesVisible)
        canvas.setEditingApps(false)

        canvas.style(.init(pointerLight: false))
        canvas.updatePointerLight(at: center4)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertFalse(canvas.pointerLight.edgesVisible)

        // Retained search projection changes must clear or refresh stale light geometry.
        canvas.style(.init(pointerLight: true))
        canvas.project(Array(apps.prefix(6)), scope: nil, title: "", searching: true, selection: nil)
        canvas.layoutSubtreeIfNeeded()
        let searchTile0 = try XCTUnwrap(canvas.content.tile(at: 0))
        let searchCenter0 = searchTile0.convert(NSPoint(x: searchTile0.visibleArtworkFrame.midX, y: searchTile0.visibleArtworkFrame.midY), to: nil)
        canvas.updatePointerLight(at: searchCenter0)
        XCTAssertEqual(canvas.pointerLight.target, "app:0")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        canvas.project([], scope: nil, title: "", searching: true, selection: nil)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertFalse(canvas.pointerLight.edgesVisible)

        let pagedApps = (0..<45).map { ShelfTileContent(id: "app:\($0)", name: "App \($0)", detail: "", folder: false, available: true) }
        canvas.project(pagedApps, scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()
        let pagedTile0 = try XCTUnwrap(canvas.content.tile(at: 0))
        canvas.updatePointerLight(at: pagedTile0.convert(NSPoint(x: pagedTile0.visibleArtworkFrame.midX, y: pagedTile0.visibleArtworkFrame.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "app:0")
        canvas.setOffset(1)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertFalse(canvas.pointerLight.edgesVisible)
    }

    func testTaskButtonGeometryChangeClearsStalePointerLightWhenOffscreen() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 44), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let bg = TaskbarBackground(frame: NSRect(x: 0, y: 0, width: 320, height: 44))
        let button = TaskButton()
        button.frame = NSRect(x: 8, y: 4, width: 160, height: 32)
        button.text = "Long Window Title"
        button.setAccessibilityIdentifier("window-1")
        button.applyStyle(TaskbarStyle())
        bg.controls.addSubview(button)
        panel.contentView = bg
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        button.presentPointerLight(at: NSPoint(x: 120, y: 16), edgeRadius: 48)
        let light = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first?.light)
        XCTAssertEqual(light.target, "window-1")
        XCTAssertTrue(light.edgesVisible)

        button.frame = NSRect(x: 8, y: 4, width: 80, height: 32)
        button.text = "Short"
        button.applyStyle(TaskbarStyle())
        XCTAssertNil(light.target)
        XCTAssertFalse(light.edgesVisible)

        button.presentPointerLight(at: NSPoint(x: 40, y: 16), edgeRadius: 48)
        XCTAssertEqual(light.target, "window-1")
        button.frame = NSRect(x: 160, y: 4, width: 80, height: 32)
        button.applyStyle(TaskbarStyle())
        XCTAssertNil(light.target)
        XCTAssertFalse(light.edgesVisible)

        button.hovered = true
        button.applyStyle(TaskbarStyle())
        XCTAssertEqual(button.controlPresentation?.hovered, true)
        button.highlight(true)
        XCTAssertEqual(button.controlPresentation?.pressed, true)
        button.highlight(false)
        if #available(macOS 26, *) {
            button.applyStyle(TaskbarStyle(renderingMode: .liquidGlass))
            XCTAssertEqual(button.controlPresentation?.hovered, false)
            button.applyStyle(TaskbarStyle(renderingMode: .liquidGlass, pointerLight: false))
            XCTAssertEqual(button.controlPresentation?.hovered, true)
        }
    }

    func testKeyboardListScrollAndRepeatedAnimatedClearBehavior() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let apps = (0..<40).map { ShelfTileContent(id: "app:\($0)", name: "App \($0)", detail: "", folder: false, available: true, presentation: .list) }
        canvas.style(.init())
        canvas.configureBrowse(mode: .list, size: .nine, alphabet: false)
        canvas.project(apps, scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()

        let tile1 = try XCTUnwrap(canvas.content.tile(at: 1))
        let center1 = tile1.convert(NSPoint(x: tile1.listSelectionFrame.midX, y: tile1.listSelectionFrame.midY), to: nil)
        canvas.updatePointerLight(at: center1)
        XCTAssertEqual(canvas.pointerLight.target, "app:1")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        canvas.restoreListScroll(240)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertFalse(canvas.pointerLight.edgesVisible)

        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: canvas.scroll)
        canvas.updatePointerLight(at: center1)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertFalse(canvas.pointerLight.edgesVisible)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: canvas.scroll)

        canvas.restoreListScroll(0)
        canvas.updatePointerLight(at: center1)
        XCTAssertEqual(canvas.pointerLight.target, "app:1")

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            canvas.updatePointerLight(at: center1)
            let light = canvas.pointerLight
            let sublayers = try XCTUnwrap(light.layer?.sublayers)
            canvas.clearPointerLight()
            XCTAssertTrue(sublayers.contains { !$0.isHidden })
            light.clear(animated: true)
            light.clear(animated: true)
            XCTAssertTrue(sublayers.contains { !$0.isHidden })
            canvas.suspendPointerLight()
            XCTAssertNil(light.target)
            XCTAssertFalse(light.edgesVisible)
            XCTAssertTrue(sublayers.allSatisfy { $0.isHidden })
        }
    }

    func testAppearanceSwitchReconcilesActiveOverlayAndBitmap() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let apps = (0..<12).map { ShelfTileContent(id: "app:\($0)", name: "App \($0)", detail: "", folder: false, available: true) }
        canvas.style(.init(), appearance: .light)
        canvas.project(apps, scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()

        let tile4 = try XCTUnwrap(canvas.content.tile(at: 4))
        let center4 = tile4.convert(NSPoint(x: tile4.visibleArtworkFrame.midX, y: tile4.visibleArtworkFrame.midY), to: nil)
        panel.mockedMouse = center4
        panel.orderFront(nil)

        canvas.updatePointerLight(at: panel.mouseLocationOutsideOfEventStream)
        XCTAssertEqual(canvas.pointerLight.target, "app:4")
        XCTAssertEqual(canvas.pointerLight.window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .aqua)

        canvas.style(.init(), appearance: .dark)
        XCTAssertEqual(canvas.pointerLight.target, "app:4")
        XCTAssertEqual(canvas.pointerLight.window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)
    }

    func testBakeInnerRimStaysInsideOutlinesAndTopDown() throws {
        let upper = CGPath(rect: CGRect(x: 10, y: 10, width: 20, height: 10), transform: nil)
        let lower = CGPath(rect: CGRect(x: 10, y: 40, width: 4, height: 4), transform: nil)
        let baked = try XCTUnwrap(PointerLight.bakeInnerRim(outlines: [upper, lower], scale: 2.0, style: .crisp(lineWidth: 1.0, alpha: 0.62)))
        XCTAssertEqual(baked.origin, CGPoint(x: 10, y: 10))
        XCTAssertEqual(baked.size, CGSize(width: 20, height: 34))
        XCTAssertEqual(baked.image.width, 40)
        XCTAssertEqual(baked.image.height, 68)

        let cfData = try XCTUnwrap(baked.image.dataProvider?.data)
        let bytes = CFDataGetBytePtr(cfData)!
        let bytesPerRow = baked.image.bytesPerRow
        func pixel(_ px: Int, _ py: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let offset = py * bytesPerRow + px * 4
            return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
        }

        for py in [0, 1] {
            let p = pixel(30, py)
            XCTAssertGreaterThan(p.r, 0)
            XCTAssertEqual(p.r, p.g)
            XCTAssertEqual(p.g, p.b)
            XCTAssertGreaterThan(p.a, 0)
        }
        XCTAssertEqual(pixel(30, 10).a, 0)
        XCTAssertEqual(pixel(30, 21).a, 0)
        XCTAssertEqual(pixel(30, 66).a, 0)
    }

    func testLargeFolderSplitsSubIconSpotlightFromWideAmbientWash() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let nineFolder = ShelfTileContent(
            id: "folder:nine", name: "Nine", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 3),
            size: .nine, previewIDs: ["app:a", "app:b", "app:c"]
        )
        let wideFolder = ShelfTileContent(
            id: "folder:eighteen", name: "Eighteen", detail: "", folder: true, available: true,
            artwork: [ShelfTileContent.placeholder, ShelfTileContent.placeholder],
            size: .eighteen, previewIDs: ["app:w0", "app:w1"], category: true
        )
        let smallFolder = ShelfTileContent(
            id: "folder:small", name: "Small", detail: "", folder: true, available: true,
            artwork: [ShelfTileContent.placeholder],
            size: .small, previewIDs: ["app:c"]
        )
        canvas.style(.init(), appearance: .dark)
        canvas.project([nineFolder, wideFolder, smallFolder], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()

        let tileNine = try XCTUnwrap(canvas.content.tile(at: 0))
        let tileWide = try XCTUnwrap(canvas.content.tile(at: 1))
        let tileSmall = try XCTUnwrap(canvas.content.tile(at: 2))
        func slotGlowWidth(_ slot: CALayer) -> CGFloat {
            slot.sublayers?.first?.bounds.width ?? 0
        }
        func activeGlow(foreground: Bool, cardWidth: CGFloat) throws -> (slot: CALayer, diameter: CGFloat, centerAlpha: UInt8) {
            let allSlots = try XCTUnwrap(canvas.pointerLight.layer?.sublayers?.dropLast())
            let matching = allSlots.filter {
                !$0.isHidden && $0.opacity > 0 && (foreground ? slotGlowWidth($0) < cardWidth : slotGlowWidth($0) > cardWidth)
            }
            let active = try XCTUnwrap(matching.first)
            let glow = try XCTUnwrap(active.sublayers?.first)
            let rawContents = try XCTUnwrap(glow.contents)
            XCTAssertEqual(CFGetTypeID(rawContents as CFTypeRef), CGImage.typeID)
            let image = rawContents as! CGImage
            let cfData = try XCTUnwrap(image.dataProvider?.data)
            let bytes = CFDataGetBytePtr(cfData)!
            let mid = image.width / 2
            return (active, glow.bounds.width, bytes[mid * image.bytesPerRow + mid * 4 + 3])
        }

        let preview0 = tileNine.previewFrame(0)
        canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: preview0.midX, y: preview0.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine:preview:0")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        let card = tileNine.visibleArtworkFrame
        let onIcon = try activeGlow(foreground: true, cardWidth: card.width)
        XCTAssertLessThan(onIcon.diameter, card.width * 0.6)

        // Dark mode Option 1A: ambient folder backdrop is lit simultaneously over preview0,
        // with preview0 punched out of the ambient mask while keeping the gap illuminated.
        let ambientOnIcon = try activeGlow(foreground: false, cardWidth: card.width)
        XCTAssertGreaterThan(ambientOnIcon.diameter, card.width)
        XCTAssertGreaterThan(ambientOnIcon.centerAlpha, 0)
        XCTAssertLessThan(ambientOnIcon.centerAlpha, onIcon.centerAlpha)
        let ambientMask = try XCTUnwrap((ambientOnIcon.slot.mask as? CAShapeLayer)?.path)
        let initialAmbientFade = ambientOnIcon.slot.animation(forKey: "opacity")
        let overlayWindow = try XCTUnwrap(canvas.pointerLight.window)
        func toAmbientSlot(_ tilePoint: NSPoint, in tile: ShelfTile) -> CGPoint {
            let panelPt = tile.convert(tilePoint, to: nil)
            let screenPt = panel.convertPoint(toScreen: panelPt)
            let overlayPt = canvas.pointerLight.convert(overlayWindow.convertPoint(fromScreen: screenPt), from: nil)
            return CGPoint(x: overlayPt.x - ambientOnIcon.slot.frame.minX, y: overlayPt.y - ambientOnIcon.slot.frame.minY)
        }
        XCTAssertFalse(ambientMask.contains(toAmbientSlot(NSPoint(x: preview0.midX, y: preview0.midY), in: tileNine)))

        let preview1 = tileNine.previewFrame(1)
        let gapMidpoint = NSPoint(x: (preview0.maxX + preview1.minX) / 2, y: preview0.midY)
        XCTAssertTrue(ambientMask.contains(toAmbientSlot(gapMidpoint, in: tileNine)))
        canvas.updatePointerLight(at: tileNine.convert(gapMidpoint, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        let onGap = try activeGlow(foreground: false, cardWidth: card.width)
        XCTAssertTrue(onGap.slot === ambientOnIcon.slot)
        XCTAssertTrue(onGap.slot.animation(forKey: "opacity") === initialAmbientFade)
        XCTAssertEqual(onGap.slot.opacity, 1)

        // Traversing preview0 -> gap -> preview1 -> gap -> preview2 keeps the exact same
        // ambient backdrop continuously active and never evicts fading foreground slots.
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let preview2 = tileNine.previewFrame(2)
            canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: preview1.midX, y: preview1.midY), to: nil))
            XCTAssertEqual(canvas.pointerLight.target, "folder:nine:preview:1")
            let p1Slot = try activeGlow(foreground: true, cardWidth: card.width).slot
            let p1Frame = p1Slot.frame

            canvas.updatePointerLight(at: tileNine.convert(gapMidpoint, to: nil))
            XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
            canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: preview2.midX, y: preview2.midY), to: nil))
            XCTAssertEqual(canvas.pointerLight.target, "folder:nine:preview:2")

            XCTAssertTrue(onGap.slot === ambientOnIcon.slot)
            XCTAssertTrue(onGap.slot.animation(forKey: "opacity") === initialAmbientFade)
            XCTAssertEqual(onGap.slot.opacity, 1)
            XCTAssertFalse(p1Slot.isHidden)
            XCTAssertEqual(p1Slot.opacity, 0)
            XCTAssertEqual(p1Slot.frame, p1Frame)
        }

        let entranceSlot = tileNine.previewFrame(8)
        canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: entranceSlot.midX, y: entranceSlot.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        let onEmpty = try activeGlow(foreground: false, cardWidth: card.width)
        XCTAssertTrue(onEmpty.slot === ambientOnIcon.slot)
        XCTAssertEqual(onEmpty.diameter, onGap.diameter, accuracy: 0.01)
        XCTAssertEqual(onEmpty.centerAlpha, onGap.centerAlpha)

        // Light mode restores a single unified folder spotlight with no ambient backdrop layer.
        func visibleAmbientSlots() -> [CALayer] {
            (canvas.pointerLight.layer?.sublayers?.dropLast() ?? []).filter {
                !$0.isHidden && slotGlowWidth($0) > card.width
            }
        }
        let folderHoverPanel = tileNine.convert(NSPoint(x: preview0.midX, y: preview0.midY), to: nil)
        panel.mockedMouse = folderHoverPanel
        panel.orderFront(nil)
        canvas.updatePointerLight(at: panel.mouseLocationOutsideOfEventStream)
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine:preview:0")

        canvas.style(.init(), appearance: .light)
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        XCTAssertTrue(visibleAmbientSlots().isEmpty)
        let onLight = try activeGlow(foreground: true, cardWidth: card.width)
        XCTAssertLessThan(onLight.diameter, card.width * 0.6)

        canvas.style(.init(), appearance: .dark)
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine:preview:0")
        XCTAssertFalse(visibleAmbientSlots().isEmpty)

        canvas.style(.init(), appearance: .light)
        canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: preview0.midX, y: preview0.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        XCTAssertTrue(visibleAmbientSlots().isEmpty)
        canvas.updatePointerLight(at: tileNine.convert(gapMidpoint, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        XCTAssertTrue(visibleAmbientSlots().isEmpty)
        canvas.style(.init(), appearance: .dark)

        let wideCard = tileWide.visibleArtworkFrame
        let widePreview0 = tileWide.previewFrame(0)
        let widePreview1 = tileWide.previewFrame(1)
        canvas.updatePointerLight(at: tileWide.convert(NSPoint(x: widePreview0.midX, y: widePreview0.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:eighteen:preview:0")
        let onWideIcon = try activeGlow(foreground: true, cardWidth: wideCard.width)
        XCTAssertLessThan(onWideIcon.diameter, wideCard.width * 0.4)

        let wideGap = NSPoint(x: (widePreview0.maxX + widePreview1.minX) / 2, y: widePreview0.midY)
        canvas.updatePointerLight(at: tileWide.convert(wideGap, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:eighteen")
        let onWideGap = try activeGlow(foreground: false, cardWidth: wideCard.width)
        XCTAssertGreaterThan(onWideGap.diameter, wideCard.width)
        XCTAssertGreaterThan(onWideGap.diameter, onGap.diameter)
        XCTAssertLessThan(onWideGap.centerAlpha, onWideIcon.centerAlpha)

        canvas.updatePointerLight(at: tileSmall.convert(NSPoint(x: tileSmall.visibleArtworkFrame.midX, y: tileSmall.visibleArtworkFrame.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:small")

        // Catalogue growth from 9 to 10 items in a category turns direct preview slot 8
        // into an entrance; a stationary pointer over slot 8 must reconcile to the folder wash.
        let growthPanel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        growthPanel.isReleasedWhenClosed = false
        let growthCanvas = ShelfCanvas(frame: canvas.frame)
        growthPanel.contentView = growthCanvas
        defer {
            growthPanel.contentView = nil
            growthPanel.orderOut(nil)
        }

        let nineIds = (0..<9).map { "app:n\($0)" }
        let tenIds = (0..<10).map { "app:n\($0)" }
        let growableBefore = ShelfTileContent(
            id: "folder:grow", name: "Grow", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 9),
            size: .nine, previewIDs: nineIds, category: true
        )
        let growableAfter = ShelfTileContent(
            id: "folder:grow", name: "Grow", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 10),
            size: .nine, previewIDs: tenIds, miniatureCount: 2, category: true
        )
        growthCanvas.style(.init(), appearance: .dark)
        growthCanvas.configureBrowse(mode: .categories, size: .nine, alphabet: false)
        growthCanvas.project([growableBefore], scope: nil, title: "", searching: false, selection: nil)
        growthCanvas.layoutSubtreeIfNeeded()
        let tileGrow = try XCTUnwrap(growthCanvas.content.tile(at: 0))
        let slot8 = tileGrow.previewFrame(8)
        let slot8InPanel = tileGrow.convert(NSPoint(x: slot8.midX, y: slot8.midY), to: nil)
        growthPanel.mockedMouse = slot8InPanel
        growthPanel.orderFront(nil)
        growthCanvas.updatePointerLight(at: slot8InPanel)
        XCTAssertEqual(growthCanvas.pointerLight.target, "folder:grow:preview:8")
        let growCardWidth = tileGrow.visibleArtworkFrame.width
        func activeGrowthSlot(foreground: Bool) throws -> CALayer {
            let slots = try XCTUnwrap(growthCanvas.pointerLight.layer?.sublayers?.dropLast())
            return try XCTUnwrap(slots.first {
                !$0.isHidden && $0.opacity > 0 && (foreground ? slotGlowWidth($0) < growCardWidth : slotGlowWidth($0) > growCardWidth)
            })
        }
        let removedPreviewSlot = try activeGrowthSlot(foreground: true)
        let removedGlowWidth = slotGlowWidth(removedPreviewSlot)

        growthCanvas.project([growableAfter], scope: nil, title: "", searching: false, selection: nil)
        growthCanvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(growthCanvas.pointerLight.target, "folder:grow")
        XCTAssertTrue(removedPreviewSlot.isHidden)
        let remainingAmbient = (growthCanvas.pointerLight.layer?.sublayers?.dropLast() ?? []).filter {
            !$0.isHidden && slotGlowWidth($0) > removedGlowWidth
        }
        XCTAssertFalse(remainingAmbient.isEmpty)

        // Switching category density from .four to .nine with <=4 apps suspends lighting during
        // the SwiftUI preview animation, then reconciles to the smaller preview geometry at settlement.
        let fourIds = (0..<4).map { "app:d\($0)" }
        let densityFour = ShelfTileContent(
            id: "folder:dense", name: "Dense", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 4),
            size: .four, previewIDs: fourIds, category: true
        )
        let densityNine = ShelfTileContent(
            id: "folder:dense", name: "Dense", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 4),
            size: .nine, previewIDs: fourIds, category: true
        )
        growthCanvas.configureBrowse(mode: .categories, size: .four, alphabet: false)
        growthCanvas.project([densityFour], scope: nil, title: "", searching: false, selection: nil)
        growthCanvas.layoutSubtreeIfNeeded()
        let denseTile = try XCTUnwrap(growthCanvas.content.tile(at: 0))
        let fourPreview0 = denseTile.previewFrame(0)
        let sharedPreviewPoint = denseTile.convert(NSPoint(x: fourPreview0.minX + 4, y: fourPreview0.minY + 4), to: nil)
        growthPanel.mockedMouse = sharedPreviewPoint
        growthCanvas.updatePointerLight(at: sharedPreviewPoint)
        XCTAssertEqual(growthCanvas.pointerLight.target, "folder:dense:preview:0")
        let fourActive = try activeGrowthSlot(foreground: true)
        let fourGlowWidth = slotGlowWidth(fourActive)

        growthCanvas.configureBrowse(mode: .categories, size: .nine, alphabet: false)
        growthCanvas.project([densityNine], scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)
        growthCanvas.layoutSubtreeIfNeeded()
        XCTAssertNil(growthCanvas.pointerLight.target)
        XCTAssertFalse(growthCanvas.pointerLight.edgesVisible)

        let settleWait = (ShelfInteractionMotion.reduced ? ShelfCategoryDensityMorph.reducedDuration : ShelfCategoryDensityMorph.previewDuration) + 0.08
        RunLoop.main.run(until: Date().addingTimeInterval(settleWait))
        let nineTile = try XCTUnwrap(growthCanvas.content.tile(at: 0))
        XCTAssertTrue(nineTile.previewFrame(0).contains(nineTile.convert(sharedPreviewPoint, from: nil)))
        XCTAssertEqual(growthCanvas.pointerLight.target, "folder:dense:preview:0")
        let nineActive = try activeGrowthSlot(foreground: true)
        let nineGlowWidth = slotGlowWidth(nineActive)
        XCTAssertLessThan(nineGlowWidth, fourGlowWidth)

        // Entry from the density picker (lighting initially off) plus an in-place catalogue change
        // mid-animation keeps lighting suspended until settlement, then lights the entered preview.
        growthCanvas.suspendPointerLight()
        growthPanel.mockedMouse = .zero
        growthCanvas.configureBrowse(mode: .categories, size: .four, alphabet: false)
        growthCanvas.project([densityFour], scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)
        growthCanvas.layoutSubtreeIfNeeded()
        growthPanel.mockedMouse = sharedPreviewPoint
        growthCanvas.updatePointerLight(at: sharedPreviewPoint)
        XCTAssertNil(growthCanvas.pointerLight.target)

        let extraCategory = ShelfTileContent(
            id: "folder:extra", name: "Extra", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 2),
            size: .four, previewIDs: ["app:e0", "app:e1"], category: true
        )
        growthCanvas.project([densityFour, extraCategory], scope: nil, title: "", searching: false, selection: nil)
        growthCanvas.updatePointerLight(at: sharedPreviewPoint)
        XCTAssertNil(growthCanvas.pointerLight.target)

        RunLoop.main.run(until: Date().addingTimeInterval(settleWait))
        XCTAssertEqual(growthCanvas.pointerLight.target, "folder:dense:preview:0")

        // Opening a context menu mid-density animation keeps lighting suppressed even after settlement.
        growthCanvas.configureBrowse(mode: .categories, size: .nine, alphabet: false)
        growthCanvas.project([densityNine, extraCategory], scope: nil, title: "", searching: false, selection: nil, animateCategoryDensity: true)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(settleWait))
        XCTAssertNil(growthCanvas.pointerLight.target)
        XCTAssertFalse(growthCanvas.pointerLight.edgesVisible)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)
        XCTAssertEqual(growthCanvas.pointerLight.target, "folder:dense:preview:0")
    }

    func testNotificationBadgeOccludesUnderlyingIconRimAndLightsBadgeCoherently() throws {
        let iconRect = CGRect(x: 10, y: 10, width: 64, height: 64)
        let badgeRect = NotificationBadgeStyle.shelfGridBadgeFrame(for: "1", tileSize: CGSize(width: 84, height: 84), artworkFrame: iconRect)
        let iconPath = TemplateCapsule.path(in: iconRect)
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeRect.height / 2, cornerHeight: badgeRect.height / 2, transform: nil)
        let baked = try XCTUnwrap(PointerLight.bakeInnerRim(
            outlines: [iconPath],
            overlayOutlines: [badgePath],
            scale: 2.0,
            style: .crisp(lineWidth: 1.0, alpha: 0.42)
        ))

        let rep = NSBitmapImageRep(cgImage: baked.image)
        func pixelAlpha(at point: CGPoint) -> Int {
            let x = Int(((point.x - baked.origin.x) * 2.0).rounded())
            let y = Int(((point.y - baked.origin.y) * 2.0).rounded())
            return rep.colorAt(x: x, y: y).map { Int(($0.alphaComponent * 255).rounded()) } ?? -1
        }

        // Underlying top icon rim inside the badge interior must be cleared.
        XCTAssertEqual(pixelAlpha(at: CGPoint(x: badgeRect.midX - 2, y: iconRect.minY + 0.5)), 0)
        // Outer top-right badge inner rim must be illuminated.
        XCTAssertGreaterThan(pixelAlpha(at: CGPoint(x: badgeRect.midX, y: badgeRect.minY + 0.5)), 20)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light hover check skipped when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        panel.orderFront(nil)
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let item = ShelfTileContent(id: "app:badged", name: "Calendar", detail: "", folder: false, available: true, notificationBadge: "1")
        canvas.style(.init())
        canvas.project([item], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()

        let tile = try XCTUnwrap(canvas.content.tile(at: 0))
        let frame = NotificationBadgeStyle.shelfGridBadgeFrame(for: "1", tileSize: tile.bounds.size, artworkFrame: tile.visibleArtworkFrame)
        let cornerPoint = tile.convert(NSPoint(x: frame.maxX - 2, y: frame.minY + 2), to: nil)
        canvas.updatePointerLight(at: cornerPoint)
        XCTAssertEqual(canvas.pointerLight.target, "app:badged")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        let badgedFolder = ShelfTileContent(
            id: "folder:badged", name: "Social", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 3),
            size: .nine,
            previewIDs: ["app:p0", "app:p1", "app:p2"],
            category: true,
            notificationBadge: "99+"
        )
        canvas.configureBrowse(mode: .categories, size: .nine, alphabet: false)
        canvas.project([badgedFolder], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()
        let folderTile = try XCTUnwrap(canvas.content.tile(at: 0))
        let folderBadge = NotificationBadgeStyle.shelfGridBadgeFrame(
            for: "99+", tileSize: folderTile.bounds.size, artworkFrame: folderTile.visibleArtworkFrame
        )
        let preview2 = folderTile.previewFrame(2)
        let overlap = folderBadge.intersection(preview2)
        XCTAssertFalse(overlap.isNull)
        XCTAssertFalse(overlap.isEmpty)

        let overlapLocal = NSPoint(x: overlap.midX, y: overlap.midY)
        canvas.updatePointerLight(at: folderTile.convert(overlapLocal, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:badged")
        XCTAssertEqual(folderTile.target(at: overlapLocal), "folder:badged")

        // Lower-left corner of the badge bounding box lies outside the rounded badge capsule
        // and inside preview2, so both hover light and click activation target preview2.
        let badgeCapsule = NotificationBadgeStyle.shelfGridBadgePath(
            for: "99+", tileSize: folderTile.bounds.size, artworkFrame: folderTile.visibleArtworkFrame
        ).path
        let badgeRectCorner = NSPoint(x: folderBadge.minX + 1, y: folderBadge.maxY - 1)
        XCTAssertTrue(preview2.contains(badgeRectCorner))
        XCTAssertFalse(badgeCapsule.contains(badgeRectCorner))
        canvas.updatePointerLight(at: folderTile.convert(badgeRectCorner, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:badged:preview:2")
        XCTAssertEqual(folderTile.target(at: badgeRectCorner), "app:p2")

        let uncovered = NSPoint(x: preview2.minX + 4, y: preview2.maxY - 4)
        XCTAssertFalse(folderBadge.contains(uncovered))
        canvas.updatePointerLight(at: folderTile.convert(uncovered, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:badged:preview:2")
        XCTAssertEqual(folderTile.target(at: uncovered), "app:p2")

        let slots = try XCTUnwrap(canvas.pointerLight.layer?.sublayers?.dropLast())
        let badgedCardWidth = folderTile.visibleArtworkFrame.width
        func activeBadgedForegroundSlot() throws -> CALayer {
            try XCTUnwrap(slots.first {
                !$0.isHidden && $0.opacity > 0 && ($0.sublayers?.first?.bounds.width ?? 0) < badgedCardWidth
            })
        }
        let active = try activeBadgedForegroundSlot()
        let maskPath = try XCTUnwrap((active.mask as? CAShapeLayer)?.path)
        let overlapInPanel = folderTile.convert(NSPoint(x: overlap.midX, y: overlap.midY), to: nil)
        let overlapInScreen = panel.convertPoint(toScreen: overlapInPanel)
        let overlayWindow = try XCTUnwrap(canvas.pointerLight.window)
        let overlapInOverlay = canvas.pointerLight.convert(overlayWindow.convertPoint(fromScreen: overlapInScreen), from: nil)
        let overlapInSlot = CGPoint(x: overlapInOverlay.x - active.frame.minX, y: overlapInOverlay.y - active.frame.minY)
        XCTAssertFalse(maskPath.contains(overlapInSlot))

        // Transitioning from an unbadged folder while hovering preview2 immediately reclips
        // the fading preview2 spotlight so it never bleeds over the newly appeared badge.
        let unbadgedFolder = ShelfTileContent(
            id: "folder:badged", name: "Social", detail: "", folder: true, available: true,
            artwork: Array(repeating: ShelfTileContent.placeholder, count: 3),
            size: .nine,
            previewIDs: ["app:p0", "app:p1", "app:p2"],
            category: true
        )
        canvas.project([unbadgedFolder], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()
        panel.mockedMouse = overlapInPanel
        canvas.updatePointerLight(at: overlapInPanel)
        XCTAssertEqual(canvas.pointerLight.target, "folder:badged:preview:2")
        let fadingPreviewSlot = try activeBadgedForegroundSlot()

        canvas.project([badgedFolder], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.pointerLight.target, "folder:badged")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let reclippedPath = try XCTUnwrap((fadingPreviewSlot.mask as? CAShapeLayer)?.path)
            let overlapInFading = CGPoint(x: overlapInOverlay.x - fadingPreviewSlot.frame.minX, y: overlapInOverlay.y - fadingPreviewSlot.frame.minY)
            XCTAssertFalse(reclippedPath.contains(overlapInFading))

            // If a preview is fading out after moving into the header and a badge then appears,
            // reconciliation clears the stale fading spotlight immediately.
            canvas.project([unbadgedFolder], scope: nil, title: "", searching: false, selection: nil)
            canvas.layoutSubtreeIfNeeded()
            canvas.updatePointerLight(at: overlapInPanel)
            XCTAssertEqual(canvas.pointerLight.target, "folder:badged:preview:2")
            canvas.clearPointerLight()
            XCTAssertFalse(slots.allSatisfy { $0.isHidden })

            canvas.project([badgedFolder], scope: nil, title: "", searching: false, selection: nil)
            XCTAssertTrue(slots.allSatisfy { $0.isHidden })
        }
    }

    func testDarkSoftBevelProducesMonotonicInteriorGradientAndSwitchesMode() throws {
        let primary = CGPath(rect: CGRect(x: 10, y: 10, width: 40, height: 40), transform: nil)
        let sentinel = CGPath(rect: CGRect(x: 10, y: 60, width: 4, height: 4), transform: nil)
        let baked = try XCTUnwrap(PointerLight.bakeInnerRim(
            outlines: [primary, sentinel],
            scale: 2.0,
            style: .darkSoftBevel
        ))
        let bakedData = try XCTUnwrap(baked.image.dataProvider?.data)
        let bakedBytes = CFDataGetBytePtr(bakedData)!
        XCTAssertEqual(bakedBytes[85 * baked.image.bytesPerRow + 40 * 4 + 3], 0)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let light = PointerLightView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        panel.contentView = light
        panel.appearance = NSAppearance(named: .aqua)
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let pill = CGPath(roundedRect: CGRect(x: 10, y: 10, width: 140, height: 32), cornerWidth: 16, cornerHeight: 16, transform: nil)
        light.present(pointer: CGPoint(x: 80, y: 26), surface: .init(id: "pill", outline: pill), edges: .stroke(pill), edgeRadius: 64)

        let edgeContainer = try XCTUnwrap(light.layer?.sublayers?.last)
        let edgeStroke = try XCTUnwrap(edgeContainer.sublayers?.first as? CAShapeLayer)
        let edgeImage = try XCTUnwrap(edgeContainer.sublayers?.dropFirst().first)

        XCTAssertFalse(edgeStroke.isHidden)
        XCTAssertTrue(edgeImage.isHidden)

        panel.appearance = NSAppearance(named: .darkAqua)
        XCTAssertTrue(edgeStroke.isHidden)
        XCTAssertFalse(edgeImage.isHidden)

        let rawContents = try XCTUnwrap(edgeImage.contents)
        XCTAssertEqual(CFGetTypeID(rawContents as CFTypeRef), CGImage.typeID)
        let displayed = rawContents as! CGImage
        let scale = max(1, panel.backingScaleFactor)
        let cfData = try XCTUnwrap(displayed.dataProvider?.data)
        let bytes = CFDataGetBytePtr(cfData)!
        let bytesPerRow = displayed.bytesPerRow
        let midX = Int((70 * scale).rounded())
        func alphaAt(depthPt: CGFloat) -> UInt8 {
            let py = Int((depthPt * scale).rounded(.down))
            return bytes[py * bytesPerRow + midX * 4 + 3]
        }

        let aOuter = alphaAt(depthPt: 0.25)
        let aMid1 = alphaAt(depthPt: 1.25)
        let aMid2 = alphaAt(depthPt: 2.25)
        let aInner = alphaAt(depthPt: 3.25)
        XCTAssertGreaterThan(aOuter, aMid1)
        XCTAssertGreaterThan(aMid1, aMid2)
        XCTAssertGreaterThan(aMid2, aInner)
        XCTAssertGreaterThan(aInner, 0)
        XCTAssertEqual(alphaAt(depthPt: 5.25), 0)

        panel.appearance = NSAppearance(named: .aqua)
        XCTAssertFalse(edgeStroke.isHidden)
        XCTAssertTrue(edgeImage.isHidden)
    }

    func testFadeInterruptionPreservesLiveOpacityAndIgnoresStaleCompletion() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            throw XCTSkip("Fade continuity requires Reduce Motion disabled")
        }
        _ = NSApplication.shared
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        let light = PointerLightView(frame: NSRect(x: 0, y: 0, width: 220, height: 140))
        panel.contentView = light
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.orderFront(nil)
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let cardOutline = TemplateCapsule.path(in: CGRect(x: 20, y: 20, width: 180, height: 100))
        let ambient = PointerLightView.SurfaceTarget(id: "ambient:card", outline: cardOutline, radius: 160)
        panel.displayIfNeeded()
        light.present(pointer: CGPoint(x: 100, y: 70), surface: nil, ambient: ambient, edges: nil, edgeRadius: 0)
        let slots = try XCTUnwrap(light.layer?.sublayers?.dropLast())
        let activeAmbient = try XCTUnwrap(slots.first { !$0.isHidden && $0.opacity > 0 })
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))

        guard let midOpacity = activeAmbient.presentation()?.opacity else {
            throw XCTSkip("Core Animation presentation layer is unavailable in this environment")
        }
        XCTAssertGreaterThan(midOpacity, 0.02)
        XCTAssertLessThan(midOpacity, 0.98)

        light.clear(animated: true)
        let fadeOutAnim = try XCTUnwrap(activeAmbient.animation(forKey: "opacity") as? CABasicAnimation)
        let fadeOutFrom = try XCTUnwrap((fadeOutAnim.fromValue as? NSNumber)?.floatValue)
        XCTAssertEqual(fadeOutFrom, midOpacity, accuracy: 0.15)
        XCTAssertLessThan(fadeOutFrom, 0.98)

        light.present(pointer: CGPoint(x: 110, y: 75), surface: nil, ambient: ambient, edges: nil, edgeRadius: 0)
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.38))
        XCTAssertFalse(activeAmbient.isHidden)
        XCTAssertEqual(activeAmbient.opacity, 1)
    }

    func testExpandedFolderPointerLightSurvivesOpeningTailAndSettles() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = PointerPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let folderApps = (0..<4).map {
            ShelfTileContent(
                id: "app:\($0)", name: "App \($0)", detail: "", folder: false, available: true,
                artwork: [ShelfTileContent.placeholder]
            )
        }
        var folder = ShelfTileContent(
            id: "folder:tools", name: "Tools", detail: "", folder: true, available: true,
            size: .four
        )
        folder.projectPreview(members: folderApps.map(\.id), limits: canvas.folderLimits)
        folder.artwork = Array(repeating: ShelfTileContent.placeholder, count: folder.previewIDs.count)

        canvas.style(.init(), appearance: .dark)
        canvas.project([folder], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()
        panel.orderFront(nil)

        let rootTile = try XCTUnwrap(canvas.content.tile(at: 0))
        let rootPreview0 = rootTile.previewFrame(0)
        let rootPreview0Center = rootTile.convert(NSPoint(x: rootPreview0.midX, y: rootPreview0.midY), to: nil)

        _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(folderApps, scope: folder.id, title: folder.name, searching: false, selection: nil)
        canvas.animateScopeChange()

        let tile0Center: NSPoint
        if !ShelfInteractionMotion.reduced {
            RunLoop.main.run(until: Date().addingTimeInterval(ShelfSpring.openingInteractionDelay + 0.06))
            XCTAssertTrue(canvas.contentMotionActive)
            XCTAssertFalse(canvas.bodyInputBlocked)
            let tile0 = try XCTUnwrap(canvas.content.tile(at: 0))
            tile0Center = tile0.convert(NSPoint(x: tile0.visibleArtworkFrame.midX, y: tile0.visibleArtworkFrame.midY), to: nil)
            panel.mockedMouse = tile0Center
            canvas.updatePointerLight(at: tile0Center)
            XCTAssertNil(canvas.pointerLight.target)
            XCTAssertFalse(canvas.pointerLight.edgesVisible)

            let remaining = max(0.05, ShelfSpring.duration(closing: false) - ShelfSpring.openingInteractionDelay) + 0.06
            RunLoop.main.run(until: Date().addingTimeInterval(remaining))
        } else {
            let tile0 = try XCTUnwrap(canvas.content.tile(at: 0))
            tile0Center = tile0.convert(NSPoint(x: tile0.visibleArtworkFrame.midX, y: tile0.visibleArtworkFrame.midY), to: nil)
            panel.mockedMouse = tile0Center
            canvas.updatePointerLight(at: tile0Center)
            XCTAssertNil(canvas.pointerLight.target)
            XCTAssertFalse(canvas.pointerLight.edgesVisible)
            RunLoop.main.run(until: Date().addingTimeInterval(0.18))
        }

        XCTAssertFalse(canvas.contentMotionActive)
        XCTAssertEqual(canvas.pointerLight.target, "app:0")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        canvas.updatePointerLight(at: tile0Center)
        XCTAssertEqual(canvas.pointerLight.target, "app:0")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        let tile0 = try XCTUnwrap(canvas.content.tile(at: 0))
        let tile1 = try XCTUnwrap(canvas.content.tile(at: 1))
        let tile1Center = tile1.convert(NSPoint(x: tile1.visibleArtworkFrame.midX, y: tile1.visibleArtworkFrame.midY), to: nil)
        panel.mockedMouse = tile1Center
        canvas.updatePointerLight(at: tile1Center)
        XCTAssertEqual(canvas.pointerLight.target, "app:1")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        let right0 = tile0.convert(NSPoint(x: tile0.visibleArtworkFrame.maxX, y: tile0.visibleArtworkFrame.midY), to: nil)
        let left1 = tile1.convert(NSPoint(x: tile1.visibleArtworkFrame.minX, y: tile1.visibleArtworkFrame.midY), to: nil)
        let gapPoint = NSPoint(x: (right0.x + left1.x) / 2, y: (right0.y + left1.y) / 2)
        panel.mockedMouse = gapPoint
        canvas.updatePointerLight(at: gapPoint)
        XCTAssertNil(canvas.pointerLight.target)
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        canvas.animateFolderClose(badgeText: nil) {
            canvas.project([folder], scope: nil, title: "", searching: false, selection: nil)
        }
        panel.mockedMouse = rootPreview0Center
        let closeWait = (ShelfInteractionMotion.reduced ? 0.10 : ShelfSpring.duration(closing: true)) + 0.08
        RunLoop.main.run(until: Date().addingTimeInterval(closeWait))
        XCTAssertFalse(canvas.contentMotionActive)
        XCTAssertEqual(canvas.pointerLight.target, "folder:tools:preview:0")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)
    }
}
