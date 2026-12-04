import AppKit
import XCTest
import ScreenCaptureKit
import SwiftUI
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
            XCTAssertTrue(CGRect(origin:.zero,size:card.geometry.size).contains(card.geometry.image))
            XCTAssertTrue(card.geometry.image.contains(card.geometry.actions),"Hover actions must fit even in a narrow portrait card")
            XCTAssertTrue(CGRect(origin:.zero,size:card.geometry.size).contains(card.geometry.title))
            XCTAssertFalse(card.geometry.title.intersects(card.geometry.image))
            let narrow = PreviewCard(window:window,status:"",style:TaskbarStyle(),
                                     size:NSSize(width:PreviewLayout.minimumCardWidth,height:236),imageHeight:180)
            XCTAssertTrue(narrow.geometry.image.contains(narrow.geometry.actions),"All four controls fit at minimum width")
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
        XCTAssertTrue(card.geometry.image.contains(card.geometry.actions))
        XCTAssertFalse(card.actionsPresented)
        let actionPoint = CGPoint(x:card.geometry.actions.midX-card.geometry.image.minX,y:card.geometry.actions.midY-card.geometry.image.minY)
        XCTAssertFalse(card.excludesSelection(actionPoint))
        card.setActionsPresented(true)
        XCTAssertTrue(card.excludesSelection(actionPoint))
        XCTAssertFalse(card.newWindowAvailable)
        XCTAssertEqual(card.actionLabel(.newWindow),"New window in Fixture")
        card.setActionsPresented(false)
        XCTAssertFalse(card.excludesSelection(actionPoint))
        card.setActionFocus(.closeWindow,focused:true)
        XCTAssertTrue(card.actionsPresented,"AX/keyboard focus reveals actions without pointer hover")
        card.setActionFocus(.minimizeWindow,focused:true); card.setActionFocus(.closeWindow,focused:false)
        XCTAssertTrue(card.actionsPresented,"Moving focus between actions must keep the group presented")
        card.setActionFocus(.minimizeWindow,focused:false); XCTAssertFalse(card.actionsPresented)
    }
    @MainActor func testLetterboxedThumbnailPixelsStayCentered() throws {
        _ = NSApplication.shared
        let window = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.center",title:"Centered",
                                   frame:CGRect(x:0,y:0,width:480,height:320),spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
        let card = PreviewCard(window:window,status:"",style:.init(),size:CGSize(width:132,height:236),imageHeight:180)
        for size in [CGSize(width:60,height:200),CGSize(width:800,height:200)] {
            card.thumbnail = NSImage(size:size,flipped:false) { rect in NSColor.green.setFill(); rect.fill(); return true }
            let renderer = ImageRenderer(content:PreviewThumbnail(card:card)); renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage:try XCTUnwrap(renderer.cgImage))
            var minX = bitmap.pixelsWide, maxX = -1, minY = bitmap.pixelsHigh, maxY = -1
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    let color = try XCTUnwrap(bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB))
                    if color.greenComponent > 0.8 && color.redComponent < 0.2 && color.blueComponent < 0.2 && color.alphaComponent > 0.9 {
                        minX = min(minX,x); maxX = max(maxX,x); minY = min(minY,y); maxY = max(maxY,y)
                    }
                }
            }
            XCTAssertGreaterThan(maxX,minX); XCTAssertGreaterThan(maxY,minY)
            XCTAssertEqual(Double(minX+maxX)/2,Double(bitmap.pixelsWide-1)/2,accuracy:1)
            XCTAssertEqual(Double(minY+maxY)/2,Double(bitmap.pixelsHigh-1)/2,accuracy:1)
        }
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
        XCTAssertNil(preview.cards[0].stateLabel)
        XCTAssertEqual(preview.cards[1].stateLabel,"Minimized")
        XCTAssertNotNil(preview.cards[1].stateLabel)
        XCTAssertEqual(preview.cards[0].selectionLabel,"Activate Front window")
        XCTAssertEqual(preview.cards[1].selectionLabel,"Activate Minimized window, minimized")
        minimized.minimized = false; minimized.appHidden = true
        show([base,minimized])
        XCTAssertNil(preview.cards[0].stateLabel)
        XCTAssertEqual(preview.cards[1].stateLabel,"Hidden")
        XCTAssertEqual(preview.cards[1].selectionLabel,"Activate Minimized window, hidden")
        minimized.appHidden = false
        show([base,minimized])
        XCTAssertNil(preview.cards[1].stateLabel)
        XCTAssertEqual(preview.cards[1].selectionLabel,"Activate Minimized window")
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

    @MainActor func testHeldSelectionSurvivesStateUpdateAndRetirementCancelsIt() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController()
        var window = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.press",title:"Before",
                                   frame:CGRect(x:0,y:0,width:480,height:320),spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
        preview.show(windows:[window],anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),screen:screen,
                     snapshots:SnapshotService(permission:{false}),style:.init(),previewHeight:160,
                     canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
        defer { preview.hide(animated:false) }
        try await Task.sleep(for:.milliseconds(280))
        let card = try XCTUnwrap(preview.cards.first), input = try XCTUnwrap(card.selectionInput), panel = try XCTUnwrap(input.window)
        var chosen = 0, began = 0, canceled = 0, actions = 0
        card.choose = { chosen += 1 }; card.pressBegan = { began += 1 }; card.pressCancelled = { canceled += 1 }; card.perform = { _ in actions += 1 }
        func event(_ type:NSEvent.EventType,_ point:CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with:type,location:input.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                            windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1))
        }
        let center = CGPoint(x:input.bounds.midX,y:input.bounds.midY), outside = CGPoint(x:input.bounds.midX,y:input.bounds.maxY+20)
        XCTAssertEqual(input.bounds.size,card.geometry.image.size)
        XCTAssertFalse(input.containsSelection(outside),"The title is inside the viewport but outside the selectable image")
        card.setActionsPresented(false)
        input.mouseDown(with:try event(.leftMouseDown,center))
        XCTAssertEqual(began,1); XCTAssertTrue(input.pressing)
        window.title = "Renamed while pressed"; window.minimized = true; card.updateWindowState(window)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(card.selectionInput === input); XCTAssertTrue(input.pressing)
        XCTAssertEqual(card.selectionLabel,"Activate Renamed while pressed, minimized")
        input.mouseDragged(with:try event(.leftMouseDragged,outside)); input.mouseUp(with:try event(.leftMouseUp,outside))
        XCTAssertGreaterThan(canceled,0); XCTAssertEqual(chosen,0)
        input.mouseDown(with:try event(.leftMouseDown,center)); input.mouseUp(with:try event(.leftMouseUp,center))
        XCTAssertEqual(chosen,1)
        input.mouseDown(with:try event(.leftMouseDown,center)); preview.hide()
        XCTAssertFalse(input.pressing); XCTAssertFalse(card.active)
        input.mouseUp(with:try event(.leftMouseUp,center)); card.activate(); card.performAction(.closeWindow)
        XCTAssertEqual(chosen,1); XCTAssertEqual(actions,0,"Retired SwiftUI actions must not activate their former window")
    }

    @MainActor func testRestyleReachesOpeningAndRetiringSceneWithoutReplacingCards() throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Requires actual opening/retiring motion wrappers") }
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController()
        let window = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.style",title:"Style",
                                   frame:CGRect(x:0,y:0,width:480,height:320),spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
        preview.show(windows:[window],anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),screen:screen,
                     snapshots:SnapshotService(permission:{false}),style:.init(),previewHeight:160,
                     canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
        defer { preview.hide(animated:false) }
        let card = try XCTUnwrap(preview.cards.first), light = TaskbarStyle(dark:false,renderingMode:.liquidGlass,followsSystemAppearance:false)
        preview.applyStyle(light); XCTAssertEqual(card.style,light)
        preview.hide()
        let dark = TaskbarStyle(dark:true,renderingMode:.normal,followsSystemAppearance:false)
        preview.applyStyle(dark); XCTAssertEqual(card.style,dark)
    }

    @MainActor func testProgrammaticScrollTargetsSizedRowsAndRetainsInputAdapters() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController()
        let windows = (1...16).map { index in
            let width: CGFloat = index.isMultiple(of:3) ? 220 : index.isMultiple(of:2) ? 640 : 480
            return TrackedWindow(identity:.init(pid:42,launched:1,windowID:UInt32(index)),appName:"Fixture",bundleID:"test.scroll",title:"Window \(index)",
                                 frame:CGRect(x:0,y:0,width:width,height:320),spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
        }
        preview.show(windows:windows,anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),screen:screen,
                     snapshots:SnapshotService(permission:{false}),style:.init(),previewHeight:320,
                     canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
        defer { preview.hide(animated:false) }
        try await Task.sleep(for:.milliseconds(280))
        let first = try XCTUnwrap(preview.cards.first), last = try XCTUnwrap(preview.cards.last), middle = preview.cards[8]
        let inputs = try preview.cards.map { try XCTUnwrap($0.selectionInput) }
        let firstImage = try XCTUnwrap(first.imageScreenRect)
        let origin = CGPoint(x:firstImage.minX-first.frame.minX-first.geometry.image.minX,y:firstImage.minY-first.frame.minY-first.geometry.image.minY)
        for card in preview.cards {
            let image = try XCTUnwrap(card.imageScreenRect)
            XCTAssertEqual(image.minX-card.frame.minX-card.geometry.image.minX,origin.x,accuracy:0.5)
            XCTAssertEqual(image.minY-card.frame.minY-card.geometry.image.minY,origin.y,accuracy:0.5)
        }
        func visible(_ card:PreviewCard) -> Bool {
            guard let rect = card.imageScreenRect else { return false }
            return card.selectionContains(CGPoint(x:rect.midX,y:rect.midY))
        }
        guard !visible(last) else { throw XCTSkip("Requires a clipped multi-row viewport") }
        for card in [last,first,middle,last,first] {
            card.scrollToVisible()
            let deadline = Date().addingTimeInterval(1.5)
            while !visible(card), Date() < deadline { try await Task.sleep(for:.milliseconds(20)) }
            XCTAssertTrue(visible(card),"Scroll target must refer to the actual sized row: \(card.identity.windowID)")
            XCTAssertTrue(zip(preview.cards,inputs).allSatisfy { pair in pair.0.selectionInput === pair.1 })
        }
    }

    @MainActor func testOptInProductionPreviewMaterialStates() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_PREVIEW_RENDER_OUTPUT"] else { throw XCTSkip("Opt-in owned production preview capture") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Requires existing screen capture permission") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController(), folder = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { preview.hide(animated:false) }
        let image = NSImage(size:CGSize(width:480,height:320),flipped:false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); NSColor.systemOrange.setFill(); rect.insetBy(dx:80,dy:40).fill(); return true
        }
        let first = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.capture",title:"A long minimized document title in the production SwiftUI preview",
                                  frame:CGRect(x:0,y:0,width:480,height:320),spaces:[],minimized:true,fullScreen:false,appHidden:false,focused:false)
        var second = first; second.identity = .init(pid:42,launched:1,windowID:2); second.title = "Narrow hidden document"
        second.frame.size = CGSize(width:100,height:800); second.minimized = false; second.appHidden = true
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for dark in [false,true] {
                preview.hide(animated:false)
                preview.show(windows:[first,second],anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),screen:screen,
                             snapshots:SnapshotService(permission:{false}),style:.init(dark:dark,renderingMode:mode,followsSystemAppearance:false),previewHeight:180,
                             canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
                try await Task.sleep(for:.milliseconds(280))
                try XCTUnwrap(preview.cards.first).thumbnail = image
                preview.cards[1].placeholder = "Bring this window to the front once"
                preview.cards[0].setActionsPresented(true)
                try await Task.sleep(for:.milliseconds(160))
                XCTAssertEqual(preview.cards[1].placeholder,"Bring this window to the front once")
                let panel = try XCTUnwrap(preview.panel), content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
                let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid() })
                let config = SCStreamConfiguration(); config.width = Int(panel.frame.width*2); config.height = Int(panel.frame.height*2)
                config.showsCursor = false; config.pixelFormat = kCVPixelFormatType_32BGRA; config.colorSpaceName = CGColorSpace.sRGB
                if #available(macOS 15,*) { config.captureDynamicRange = .SDR }
                let capture = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
                let name = "preview-\(mode.rawValue)-\(dark ? "dark" : "light").png"
                try XCTUnwrap(NSBitmapImageRep(cgImage:capture).representation(using:.png,properties:[:])).write(to:folder.appendingPathComponent(name))
            }
        }
    }
}
