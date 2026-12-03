import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class PreviewInteractionTests: XCTestCase {
    @MainActor func testPreviewCardLayoutKeepsImageAndActionsUsableAtExtremes() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController()
        defer { preview.hide(animated:false) }
        let cases: [(CGFloat,CGSize,SurfaceRenderingMode)] = [
            (120,CGSize(width:600,height:900),.normal),
            (320,CGSize(width:1600,height:900),.liquidGlass)
        ]
        for (height,size,mode) in cases {
            let window = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.fixture",
                                       title:"Preview",frame:CGRect(origin:.zero,size:size),spaces:[],
                                       minimized:true,fullScreen:false,appHidden:false,focused:false)
            preview.hide(animated:false)
            preview.show(windows:[window],anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),
                         screen:screen,snapshots:SnapshotService(permission:{false}),
                         style:TaskbarStyle(renderingMode:mode),previewHeight:height,
                         canCreateWindow:{_ in false},choose:{_ in},perform:{_,_ in})
            let card = try XCTUnwrap(preview.cards.first)
            XCTAssertTrue(card.bounds.contains(card.image.frame))
            XCTAssertTrue(card.image.frame.contains(card.actions.frame),"Hover actions must fit even in a narrow portrait card")
            XCTAssertEqual(card.stateOverlay.frame,card.image.frame)
            let titleView = try XCTUnwrap(card.titleLabel.superview)
            let title = titleView.convert(titleView.bounds,to:card)
            XCTAssertTrue(card.bounds.contains(title)); XCTAssertFalse(title.intersects(card.image.frame))
            let narrow = PreviewCard(window:window,status:"",style:TaskbarStyle(),
                                     size:NSSize(width:PreviewLayout.minimumCardWidth,height:236),imageHeight:180)
            XCTAssertTrue(narrow.image.frame.contains(narrow.actions.frame),"All four controls fit at minimum width")
        }
    }
    @MainActor func testHoverActionsLiveInsideThumbnailAndTitleUsesFullCard() {
        _ = NSApplication.shared
        let window = TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                                   appName: "Fixture",bundleID: "test.fixture",title: "A very long window title for truncation",
                                   frame: CGRect(x: 100,y: 100,width: 600,height: 400),spaces: [],
                                   minimized: false,fullScreen: false,appHidden: false,focused: true)
        let card = PreviewCard(window: window,status: "",
                               style: TaskbarStyle(layout: .floating),size: NSSize(width: 220,height: 180),imageHeight: 130)
        XCTAssertTrue(card.image.frame.contains(card.actions.frame))
        XCTAssertFalse(card.actions.isPresented)
        XCTAssertNil(card.actions.hitTest(NSPoint(x: 10,y: 10)))
        card.actions.setPresented(true,animated: false)
        XCTAssertTrue(card.actions.isPresented)
        XCTAssertTrue([card.actions.quit,card.actions.close,card.actions.minimize,card.actions.newWindow].allSatisfy(\.symbolsVisible))
        XCTAssertFalse(card.actions.newWindow.isEnabled)
        let disabledGlyph = card.actions.newWindow.subviews.compactMap { $0 as? NSImageView }.first
        XCTAssertNotNil(disabledGlyph)
        XCTAssertEqual(disabledGlyph?.isHidden,false,"Disabled controls must keep their recognizable symbol")
        XCTAssertGreaterThan(disabledGlyph?.alphaValue ?? 0,0)
        card.actions.setPresented(false,animated: false)
        XCTAssertFalse(card.actions.isPresented)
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
                         style: TaskbarStyle(),previewHeight: 160,
                         canCreateWindow: { _ in false },choose: { _ in },perform: { _,_ in })
        }
        show([base,minimized])
        defer { preview.hide(animated: false) }
        XCTAssertEqual(preview.cards.count,2)
        XCTAssertTrue(preview.cards[0].stateOverlay.isHidden)
        XCTAssertEqual(preview.cards[1].stateLabel.stringValue,"Minimized")
        XCTAssertFalse(preview.cards[1].stateOverlay.isHidden)
        let label = preview.cards[1].stateLabel
        XCTAssertGreaterThanOrEqual(label.frame.width,try XCTUnwrap(label.cell).cellSize.width,
                                    "The minimized label must not truncate")
        XCTAssertEqual(preview.cards[0].select.accessibilityLabel(),"Activate Front window")
        XCTAssertEqual(preview.cards[1].select.accessibilityLabel(),"Activate Minimized window, minimized")
        minimized.minimized = false; minimized.appHidden = true
        show([base,minimized])
        XCTAssertTrue(preview.cards[0].stateOverlay.isHidden)
        XCTAssertEqual(preview.cards[1].stateLabel.stringValue,"Hidden")
        XCTAssertEqual(preview.cards[1].select.accessibilityLabel(),"Activate Minimized window, hidden")
        minimized.appHidden = false
        show([base,minimized])
        XCTAssertTrue(preview.cards[1].stateOverlay.isHidden)
        XCTAssertEqual(preview.cards[1].select.accessibilityLabel(),"Activate Minimized window")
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
                     style: TaskbarStyle(),previewHeight: 160,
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
