import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class PointerLightTests: XCTestCase {
    func testPointerLightTracksTilesGapsEditingAndToggle() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = NSPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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

        let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
        button.hovered = true
        button.applyStyle(TaskbarStyle(pointerLight: true))
        XCTAssertEqual(surface.presentation?.hovered, false)
        button.highlight(true)
        XCTAssertEqual(surface.presentation?.pressed, true)
        button.highlight(false)
        button.applyStyle(TaskbarStyle(pointerLight: false))
        XCTAssertEqual(surface.presentation?.hovered, true)
    }

    func testKeyboardListScrollAndRepeatedAnimatedClearBehavior() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = NSPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        let panel = NSPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        let mouse = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: mouse.x - center4.x, y: mouse.y - center4.y))
        panel.orderFront(nil)

        canvas.updatePointerLight(at: panel.mouseLocationOutsideOfEventStream)
        guard canvas.pointerLight.target == "app:4" else {
            throw XCTSkip("Pointer outside virtual screen test frame")
        }
        XCTAssertEqual(canvas.pointerLight.window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .aqua)

        canvas.style(.init(), appearance: .dark)
        XCTAssertEqual(canvas.pointerLight.target, "app:4")
        XCTAssertEqual(canvas.pointerLight.window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)
    }

    func testBakeInnerRimStaysInsideOutlinesAndTopDown() throws {
        let upper = CGPath(rect: CGRect(x: 10, y: 10, width: 20, height: 10), transform: nil)
        let lower = CGPath(rect: CGRect(x: 10, y: 40, width: 4, height: 4), transform: nil)
        let baked = try XCTUnwrap(PointerLight.bakeInnerRim(outlines: [upper, lower], lineWidth: 1.0, scale: 2.0, alpha: 0.62))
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

    func testLargeFolderSpotlightStaysLocalizedComparedToCardSize() throws {
        let light = PointerLightView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        func activeGlowDiameter() throws -> CGFloat {
            let slots = try XCTUnwrap(light.layer?.sublayers?.prefix(2))
            let active = try XCTUnwrap(slots.first { !$0.isHidden && $0.opacity > 0 })
            return try XCTUnwrap(active.sublayers?.first?.bounds.width)
        }

        let icon = CGPath(roundedRect: CGRect(x: 20, y: 20, width: 70, height: 70), cornerWidth: 16, cornerHeight: 16, transform: nil)
        light.present(pointer: CGPoint(x: 55, y: 55), surface: ("icon", icon, nil), edges: nil, edgeRadius: 100)
        let iconDiameter = try activeGlowDiameter()

        let squareFolder = CGPath(roundedRect: CGRect(x: 20, y: 20, width: 180, height: 180), cornerWidth: 24, cornerHeight: 24, transform: nil)
        light.present(pointer: CGPoint(x: 110, y: 110), surface: ("folder-9", squareFolder, nil), edges: nil, edgeRadius: 120)
        let squareDiameter = try activeGlowDiameter()

        let wideFolder = CGPath(roundedRect: CGRect(x: 20, y: 20, width: 400, height: 180), cornerWidth: 24, cornerHeight: 24, transform: nil)
        light.present(pointer: CGPoint(x: 220, y: 110), surface: ("folder-18", wideFolder, nil), edges: nil, edgeRadius: 120)
        let wideDiameter = try activeGlowDiameter()

        XCTAssertGreaterThan(iconDiameter, 70)
        XCTAssertLessThan(iconDiameter, squareDiameter)
        XCTAssertLessThan(squareDiameter, 180)
        XCTAssertEqual(wideDiameter, squareDiameter, accuracy: 0.01)
    }

    func testLargeFolderUsesConstantSubIconSizedSpotlightAcrossIconsAndGaps() throws {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            throw XCTSkip("Pointer light is disabled when Reduce Transparency is active")
        }
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
        let panel = NSPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
        defer {
            panel.contentView = nil
            panel.orderOut(nil)
        }

        let nineFolder = ShelfTileContent(
            id: "folder:nine", name: "Nine", detail: "", folder: true, available: true,
            artwork: [ShelfTileContent.placeholder, ShelfTileContent.placeholder],
            size: .nine, previewIDs: ["app:a", "app:b"]
        )
        let smallFolder = ShelfTileContent(
            id: "folder:small", name: "Small", detail: "", folder: true, available: true,
            artwork: [ShelfTileContent.placeholder],
            size: .small, previewIDs: ["app:c"]
        )
        canvas.style(.init())
        canvas.project([nineFolder, smallFolder], scope: nil, title: "", searching: false, selection: nil)
        canvas.layoutSubtreeIfNeeded()

        let tileNine = try XCTUnwrap(canvas.content.tile(at: 0))
        let tileSmall = try XCTUnwrap(canvas.content.tile(at: 1))
        func activeGlowDiameter() throws -> CGFloat {
            let slots = try XCTUnwrap(canvas.pointerLight.layer?.sublayers?.prefix(2))
            let active = try XCTUnwrap(slots.first { !$0.isHidden && $0.opacity > 0 })
            return try XCTUnwrap(active.sublayers?.first?.bounds.width)
        }

        let preview0 = tileNine.previewFrame(0)
        canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: preview0.midX, y: preview0.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        XCTAssertTrue(canvas.pointerLight.edgesVisible)

        let diameterOnIcon = try activeGlowDiameter()
        XCTAssertLessThan(diameterOnIcon, tileNine.visibleArtworkFrame.width * 0.6)
        XCTAssertEqual(diameterOnIcon, 2 * 0.95 * min(preview0.width, preview0.height), accuracy: 0.5)

        let preview1 = tileNine.previewFrame(1)
        let gapMidpoint = NSPoint(x: (preview0.maxX + preview1.minX) / 2, y: preview0.midY)
        canvas.updatePointerLight(at: tileNine.convert(gapMidpoint, to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        XCTAssertEqual(try activeGlowDiameter(), diameterOnIcon, accuracy: 0.01)

        let entranceSlot = tileNine.previewFrame(8)
        canvas.updatePointerLight(at: tileNine.convert(NSPoint(x: entranceSlot.midX, y: entranceSlot.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:nine")
        XCTAssertEqual(try activeGlowDiameter(), diameterOnIcon, accuracy: 0.01)

        canvas.updatePointerLight(at: tileSmall.convert(NSPoint(x: tileSmall.visibleArtworkFrame.midX, y: tileSmall.visibleArtworkFrame.midY), to: nil))
        XCTAssertEqual(canvas.pointerLight.target, "folder:small")
    }

    func testNotificationBadgeOccludesUnderlyingIconRimAndLightsBadgeCoherently() throws {
        let iconRect = CGRect(x: 10, y: 10, width: 64, height: 64)
        let badgeRect = NotificationBadgeStyle.shelfGridBadgeFrame(for: "1", tileSize: CGSize(width: 84, height: 84), artworkFrame: iconRect)
        let iconPath = TemplateCapsule.path(in: iconRect)
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeRect.height / 2, cornerHeight: badgeRect.height / 2, transform: nil)
        let baked = try XCTUnwrap(PointerLight.bakeInnerRim(
            outlines: [iconPath],
            overlayOutlines: [badgePath],
            lineWidth: 1.0,
            scale: 2.0,
            alpha: 0.42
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
        let panel = NSPanel(contentRect: canvas.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = canvas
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
    }
}
