import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class PreviewInteractionTests: XCTestCase {
    @MainActor func testImageInsetsStayEqualAcrossPreviewSizesAndMaterials() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Requires a display") }
        let preview = PreviewController()
        defer { preview.hide(animated:false) }
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for height in [120.0,180.0,320.0] {
                for size in [CGSize(width:600,height:900),CGSize(width:1600,height:900)] {
                    let window = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.fixture",
                                               title:"Preview",frame:CGRect(origin:.zero,size:size),spaces:[],
                                               minimized:true,fullScreen:false,appHidden:false,focused:false)
                    preview.hide(animated:false)
                    preview.show(windows:[window],anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),
                                 screen:screen,snapshots:SnapshotService(permission:{false}),parked:[],
                                 style:TaskbarStyle(renderingMode:mode),previewHeight:height,
                                 canCreateWindow:{_ in false},choose:{_ in},perform:{_,_ in})
                    try await Task.sleep(nanoseconds:260_000_000)
                    let panel = try XCTUnwrap(preview.panel), card = try XCTUnwrap(preview.cards.first)
                    let root = try XCTUnwrap(panel.contentView)
                    root.layoutSubtreeIfNeeded()
                    let plate = root.bounds.insetBy(dx:32,dy:32)
                    let image = card.image.convert(card.image.bounds,to:root)
                    XCTAssertEqual(image.minX-plate.minX,16,accuracy:0.001)
                    XCTAssertEqual(plate.maxX-image.maxX,16,accuracy:0.001)
                    XCTAssertEqual(image.minY-plate.minY,16,accuracy:0.001)
                    // Image and minimized/hidden overlays must keep the same native
                    // continuous clipping at every size, without generated masks.
                    for view in [card.image as NSView, card.stateOverlay] {
                        let layer = try XCTUnwrap(view.layer)
                        XCTAssertEqual(layer.cornerRadius,12)
                        XCTAssertEqual(layer.cornerCurve,.continuous)
                        XCTAssertTrue(layer.masksToBounds)
                        XCTAssertNil(layer.mask)
                    }
                    XCTAssertEqual(card.stateOverlay.frame,card.image.frame)
                    XCTAssertEqual(card.stateOverlay.layer?.cornerRadius,card.image.layer?.cornerRadius)
                }
            }
        }
    }
    @MainActor func testPortraitPreviewFitsContentAndHoverControls() {
        _ = NSApplication.shared
        let window = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                                   appName: "Fixture",bundleID: "test.fixture",title: "Portrait window",
                                   frame: CGRect(x: 100,y: 100,width: 600,height: 900),spaces: [],
                                   minimized: false,fullScreen: false,appHidden: false,focused: true)
        let layout = PreviewLayout(windowSizes: [window.frame.size],height: 180,availableWidth: 1440,availableHeight: 800)
        let card = PreviewCard(window: window,parked: false,status: "",style: TaskbarStyle(layout: .floating),
                               size: layout.frames[0].size,imageHeight: layout.imageHeight)
        XCTAssertEqual(card.image.frame.width/card.image.frame.height,window.frame.width/window.frame.height,accuracy: 0.001)
        XCTAssertTrue(card.image.frame.contains(card.actions.frame))
        XCTAssertEqual(card.titleLabel.superview.map { $0.convert($0.bounds,to:card).width },card.image.frame.width)
        let narrowest = PreviewCard(window: window,parked: false,status: "",style: TaskbarStyle(layout: .floating),
                                    size: NSSize(width: PreviewLayout.minimumCardWidth,height: 236),imageHeight: 180)
        XCTAssertTrue(narrowest.image.frame.contains(narrowest.actions.frame),"All four hover controls must fit at the minimum card width")
        if let path = ProcessInfo.processInfo.environment["TASKBAR_PREVIEW_PROOF_DIR"] {
            card.image.image = NSImage(size: window.frame.size,flipped: false) { rect in
                NSColor(srgbRed: 0.67,green: 0.75,blue: 1,alpha: 1).setFill()
                rect.fill()
                ("Portrait window\n\nComplete content" as NSString).draw(at: NSPoint(x: 30,y: 740),
                      withAttributes: [.font:NSFont.systemFont(ofSize: 32),.foregroundColor:NSColor.black])
                return true
            }
            card.badge.isHidden = true
            card.actions.setPresented(true,animated: false)
            let host = NSWindow(contentRect: card.bounds,styleMask: [.borderless],backing: .buffered,defer: false)
            host.contentView = card
            card.layoutSubtreeIfNeeded()
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil,pixelsWide: Int(card.bounds.width*2),
                                      pixelsHigh: Int(card.bounds.height*2),bitsPerSample: 8,samplesPerPixel: 4,
                                      hasAlpha: true,isPlanar: false,colorSpaceName: .deviceRGB,bytesPerRow: 0,bitsPerPixel: 0)!
            rep.size = card.bounds.size
            card.cacheDisplay(in: card.bounds,to: rep)
            try? rep.representation(using: .png,properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent("portrait-preview.png"))
        }
    }
    @MainActor func testHoverActionsLiveInsideThumbnailAndTitleUsesFullCard() {
        _ = NSApplication.shared
        let window = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                                   appName: "Fixture",bundleID: "test.fixture",title: "A very long window title for truncation",
                                   frame: CGRect(x: 100,y: 100,width: 600,height: 400),spaces: [],
                                   minimized: false,fullScreen: false,appHidden: false,focused: true)
        let card = PreviewCard(window: window,parked: false,status: "",
                               style: TaskbarStyle(layout: .floating),size: NSSize(width: 220,height: 180),imageHeight: 130)
        XCTAssertEqual(card.titleLabel.superview.map { $0.convert($0.bounds,to:card) },NSRect(x: 8,y: 146,width: 204,height: 32))
        XCTAssertTrue(card.image.frame.contains(card.actions.frame))
        XCTAssertEqual(card.actions.frame.minX,card.image.frame.minX+12)
        XCTAssertEqual(card.image.frame.maxY-card.actions.frame.maxY,12)
        XCTAssertFalse(card.actions.isPresented)
        XCTAssertEqual(card.actions.layer?.opacity,0)
        XCTAssertNil(card.actions.hitTest(NSPoint(x: 10,y: 10)))
        card.actions.setPresented(true,animated: false)
        XCTAssertTrue(card.actions.isPresented)
        XCTAssertEqual(card.actions.layer?.opacity,1)
        XCTAssertTrue([card.actions.quit,card.actions.close,card.actions.minimize,card.actions.newWindow].allSatisfy(\.symbolsVisible))
        XCTAssertFalse(card.actions.newWindow.isEnabled)
        let disabledGlyph = card.actions.newWindow.subviews.compactMap { $0 as? NSImageView }.first
        XCTAssertNotNil(disabledGlyph)
        XCTAssertEqual(disabledGlyph?.isHidden,false,"Disabled controls must keep their recognizable symbol")
        XCTAssertGreaterThan(disabledGlyph?.alphaValue ?? 0,0)
        card.actions.setPresented(false,animated: false)
        XCTAssertFalse(card.actions.isPresented)
        XCTAssertEqual(card.actions.layer?.opacity,0)
    }
    @MainActor func testWindowStateOverlayFollowsIndividualPreviewWindow() {
        _ = NSApplication.shared
        var window = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                                   appName: "Fixture",bundleID: "test.fixture",title: "Fixture window",
                                   frame: CGRect(x: 100,y: 100,width: 600,height: 400),spaces: [],
                                   minimized: false,fullScreen: false,appHidden: false,focused: true)
        let card = PreviewCard(window: window,parked: false,status: "Preview unavailable",
                               style: TaskbarStyle(layout: .floating),size: NSSize(width: 220,height: 180),imageHeight: 130)
        XCTAssertTrue(card.stateOverlay.isHidden)
        XCTAssertEqual(card.select.accessibilityLabel(),"Activate Fixture window")
        window.minimized = true
        card.updateWindowState(window,parked: false)
        XCTAssertFalse(card.stateOverlay.isHidden)
        XCTAssertEqual(card.stateOverlay.frame,card.image.frame)
        XCTAssertEqual(card.stateLabel.stringValue,"Minimized")
        XCTAssertGreaterThanOrEqual(card.stateLabel.frame.width,card.stateLabel.cell!.cellSize.width,
                                    "Include the text field cell insets so the trailing d is visible")
        if let path = ProcessInfo.processInfo.environment["TASKBAR_PREVIEW_PROOF_DIR"] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil,pixelsWide: Int(card.stateLabel.bounds.width*2),
                                      pixelsHigh: Int(card.stateLabel.bounds.height*2),bitsPerSample: 8,
                                      samplesPerPixel: 4,hasAlpha: true,isPlanar: false,colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0,bitsPerPixel: 0)!
            rep.size = card.stateLabel.bounds.size
            card.stateLabel.cacheDisplay(in: card.stateLabel.bounds,to: rep)
            try? rep.representation(using: .png,properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent("minimized-label.png"))
        }
        XCTAssertEqual(card.select.accessibilityLabel(),"Activate Fixture window, minimized")
        window.minimized = false; window.appHidden = true
        card.updateWindowState(window,parked: false)
        XCTAssertEqual(card.stateLabel.stringValue,"Hidden")
        card.updateWindowState(window,parked: true)
        XCTAssertEqual(card.stateLabel.stringValue,"Parked")
        window.appHidden = false
        card.updateWindowState(window,parked: false)
        XCTAssertTrue(card.stateOverlay.isHidden)
        XCTAssertEqual(card.select.accessibilityLabel(),"Activate Fixture window")
    }
    @MainActor func testGroupedPreviewKeepsWindowStatesSeparateWhenReused() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Requires a display") }
        let base = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                                 appName: "Fixture",bundleID: "test.fixture",title: "Front window",
                                 frame: CGRect(x: 100,y: 100,width: 600,height: 400),spaces: [],
                                 minimized: false,fullScreen: false,appHidden: false,focused: true)
        var minimized = base
        minimized.identity = .init(pid: 42,launched: 1,windowID: 2)
        minimized.title = "Minimized window"
        minimized.focused = false; minimized.minimized = true
        let preview = PreviewController()
        let anchor = NSRect(x: screen.visibleFrame.midX-40,y: screen.visibleFrame.minY+40,
                            width: 80,height: 32)
        func show(_ windows: [TrackedWindow]) {
            preview.show(windows: windows,anchor: anchor,screen: screen,snapshots: SnapshotService(permission: { false }),
                         parked: [],style: TaskbarStyle(),previewHeight: 160,
                         canCreateWindow: { _ in false },choose: { _ in },perform: { _,_ in })
        }
        show([base,minimized])
        defer { preview.hide(animated: false) }
        XCTAssertEqual(preview.cards.count,2)
        XCTAssertTrue(preview.cards[0].stateOverlay.isHidden)
        XCTAssertEqual(preview.cards[1].stateLabel.stringValue,"Minimized")
        XCTAssertFalse(preview.cards[1].stateOverlay.isHidden)
        minimized.minimized = false
        show([base,minimized])
        XCTAssertTrue(preview.cards[1].stateOverlay.isHidden)
    }

    @MainActor func testTransparentPreviewShadowDoesNotInterceptNeighboringControls() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Requires a display") }
        let preview = PreviewController()
        let window = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                                   appName: "Fixture",bundleID: "test.fixture",title: "Fixture",
                                   frame: CGRect(x: 100,y: 100,width: 600,height: 400),spaces: [],
                                   minimized: false,fullScreen: false,appHidden: false,focused: false)
        let anchor = NSRect(x: screen.visibleFrame.midX-40,y: screen.visibleFrame.minY+40,
                            width: 80,height: 32)
        preview.show(windows: [window],anchor: anchor,screen: screen,snapshots: SnapshotService(permission: { false }),
                     parked: [],style: TaskbarStyle(),previewHeight: 160,
                     canCreateWindow: { _ in false },choose: { _ in },perform: { _,_ in })
        defer { preview.hide(animated: false) }
        guard let panel = preview.panel else { return XCTFail("Preview panel was not created") }
        try await Task.sleep(nanoseconds: 300_000_000)
        let plate = panel.frame.insetBy(dx: 32,dy: 32)
        let shadow = NSPoint(x: panel.frame.midX,y: panel.frame.minY+4)
        XCTAssertTrue(panel.frame.contains(shadow))
        XCTAssertFalse(plate.contains(shadow))
        preview.updateMousePassthrough(at: shadow)
        XCTAssertTrue(panel.ignoresMouseEvents,"Transparent shadow padding must pass through to the taskbar")
        preview.updateMousePassthrough(at: NSPoint(x: plate.midX,y: plate.midY))
        XCTAssertFalse(panel.ignoresMouseEvents,"Preview cards must remain clickable")
    }
}
