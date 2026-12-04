import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class TaskbarRenderingTests: XCTestCase {
    @MainActor private final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.swiftui-taskbar."+UUID().uuidString
        let controller: TaskbarController
        let display: DisplayState
        let space: UInt64
        let panel: BarPanel
        init() throws {
            _ = NSApplication.shared
            display = try XCTUnwrap(DisplayState.read().first)
            let active = try XCTUnwrap(display.spaceValue(in:PrivateWindowAPI().activeSpaceStates()))
            XCTAssertEqual(active.kind,.desktop,"Run the owned Taskbar fixture on a desktop")
            space = active.id
            controller = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true,
                                            snapshotService:SnapshotService(permission:{false}))
            controller.displays = [display]; controller.activeSpaces = [display.uuid:space]
            controller.desktopPanelCache.desktops[display.geometry.id] = [space]
            controller.settings.alignment = .left; controller.settings.mergeMode = .never
            controller.settings.groupItemsByApp = true
            let windowFrame = display.geometry.frame.insetBy(dx:100,dy:100)
            var windows: [TrackedWindow] = []
            for index: Int in 1...4 {
                let identity = WindowIdentity(pid:42,launched:1,windowID:UInt32(index))
                let app: String = index < 3 ? "One" : "Two"
                let bundle: String = index < 3 ? "test.one" : "test.two"
                let window = TrackedWindow(identity:identity,appName:app,bundleID:bundle,title:"Document \(index)",
                                           frame:windowFrame,spaces:[space],minimized:false,fullScreen:false,
                                           appHidden:false,focused:index == 1)
                windows.append(window)
            }
            controller.windows = windows
            controller.windowOrder.reconcile(windows.map { LayoutItem(app:$0.bundleID,windows:[$0.token]) })
            panel = controller.makePanel(display:display); controller.panels[display.geometry.id] = panel
            controller.render()
            panel.orderFrontRegardless()
            panel.displayIfNeeded()
        }
        func stop() {
            controller.preview.hide(animated:false)
            controller.widthUpdate?.cancel(); controller.fullscreenFollowup?.cancel()
            controller.stopInventoryRefresh(); panel.stopPresentation(); panel.orderOut(nil)
            controller.desktopPanelCache.removeAll(); controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        func event(_ type: NSEvent.EventType, at task: TaskButton) throws -> NSEvent {
            let point = task.convert(CGPoint(x:task.bounds.midX,y:task.bounds.midY),to:nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                                   windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1))
        }
    }

    func testRefreshRetainsRenderedIdentityAndHeldPressThenRemovalCancelsIt() throws {
        let f = try Fixture(); defer { f.stop() }
        f.controller.settings.mergeMode = .always; f.controller.render()
        let first = try XCTUnwrap(f.panel.buttons.first), renderer = try XCTUnwrap(first.controlRenderer)
        first.mouseDown(with:try f.event(.leftMouseDown,at:first)); XCTAssertTrue(first.isHighlighted)
        f.controller.windows[0].appName = "Renamed during held press"
        f.controller.windows[1].appName = "Renamed during held press"; f.controller.render()
        XCTAssertTrue(f.panel.buttons.contains { $0 === first })
        XCTAssertTrue(first.controlRenderer === renderer)
        XCTAssertEqual(renderer.presentation?.text,"Renamed during held press")
        XCTAssertTrue(first.isHighlighted)
        first.mouseUp(with:try f.event(.leftMouseUp,at:first))
        XCTAssertEqual(f.controller.preview.cards.count,2); XCTAssertFalse(first.isHighlighted)
        f.controller.preview.hide(animated:false)
        first.mouseDown(with:try f.event(.leftMouseDown,at:first))
        f.controller.windows.removeFirst(2); f.controller.render()
        first.mouseUp(with:try f.event(.leftMouseUp,at:first))
        XCTAssertTrue(f.controller.preview.cards.isEmpty)
        XCTAssertFalse(f.panel.buttons.contains { $0 === first })
        XCTAssertFalse(f.panel.canBecomeKey)
    }
    func testGroupedPreviewDoesNotMutateThenCommitPersistsGlobalOrder() async throws {
        let f = try Fixture(); defer { f.stop() }
        let source = try XCTUnwrap(f.panel.buttons.first), item = try XCTUnwrap(source.reorderItem)
        var hidden = f.controller.windows[0]
        hidden.identity = .init(pid:42,launched:1,windowID:99); hidden.spaces = [f.space+100000]
        f.controller.windows.append(hidden)
        f.controller.windowOrder.reconcile(f.controller.windows.map { LayoutItem(app:$0.bundleID,windows:[$0.token]) })
        f.controller.render(); let before = f.controller.windowOrder
        source.reorderStarted?(); defer { source.reorderEnded?() }
        let x = try XCTUnwrap(f.panel.buttons.last).frame.maxX
        var grouped = false
        XCTAssertNotNil(f.controller.reorder(item,on:f.panel,at:x,commit:false,updateDragPreview:{ grouped = $0; return nil }))
        XCTAssertTrue(grouped); XCTAssertEqual(f.controller.windowOrder,before)
        XCTAssertFalse(FileManager.default.fileExists(atPath:f.controller.orderURL.path))
        XCTAssertNotNil(f.controller.reorder(item,on:f.panel,at:x,commit:true,updateDragPreview:{ _ in .zero }))
        XCTAssertEqual(f.controller.windowOrder.apps,Array(before.apps.reversed()))
        XCTAssertEqual(f.controller.windowOrder.windows[item.app],before.windows[item.app])
        await f.controller.flushPendingStateWrites()
        let saved = try JSONDecoder().decode(TaskbarOrder.self,from:Data(contentsOf:f.controller.orderURL))
        XCTAssertEqual(saved,f.controller.windowOrder)
    }
    func testLargeWidthChangesAndFeedbackRetainControlAndForegroundGeometry() throws {
        let f = try Fixture(); defer { f.stop() }
        let button = try XCTUnwrap(f.panel.buttons.first), renderer = try XCTUnwrap(button.controlRenderer)
        for width: CGFloat in [100,300,160,240] {
            button.frame.size.width = width; button.applyStyle(button.style,animatedWidth:true)
            let value = try XCTUnwrap(button.controlPresentation)
            XCTAssertEqual(value.geometry.size.width,width)
            XCTAssertEqual(value.geometry.icon.height,button.frame.height*0.8,accuracy:0.001)
            XCTAssertTrue(CATransform3DIsIdentity(button.layer?.transform ?? CATransform3DIdentity))
            let icon = value.geometry.icon
            button.setSelectionFeedback(!button.selected)
            XCTAssertTrue(button.controlRenderer === renderer)
            XCTAssertEqual(button.controlPresentation?.geometry.icon,icon)
        }
    }
    func testFloatingContourHasNoInteriorCutouts() {
        for width: CGFloat in [32,100,160,300] {
            let size = CGSize(width:width,height:32)
            let geometry = TaskbarControlGeometry(size:size,style:.init(layout:.floating),text:"",count:0,compact:false,launcher:false,roundedSquare:false)
            let path = TaskbarControlShape(geometry:geometry).path(in:CGRect(origin:.zero,size:size))
            for y in stride(from:1.0,to:size.height,by:0.5) {
                XCTAssertTrue(path.contains(CGPoint(x:width/2,y:y)),"Interior cutout at width \(width), y \(y)")
            }
        }
    }
    func testNonSquareEdgeArtworkKeepsBothLongAxisEdges() throws {
        _ = NSApplication.shared
        let source = NSImage(size:NSSize(width:80,height:80),flipped:false) { rect in
            for (index,color) in [NSColor.red,.green,.blue,.yellow].enumerated() {
                color.setFill(); NSRect(x:CGFloat(index)*rect.width/4,y:rect.height/4,width:rect.width/4,height:rect.height/2).fill()
            }
            return true
        }
        let button = TaskButton(); button.frame = NSRect(x:0,y:0,width:160,height:32)
        button.icon = source; button.text = "Edge"; button.setAccessibilityIdentifier("edge-artwork")
        button.applyStyle(.init(edgeToEdgeAppIcons:true))
        let value = try XCTUnwrap(button.controlPresentation)
        let cropped = try XCTUnwrap(value.icon)
        XCTAssertGreaterThan(cropped.size.width,cropped.size.height*1.8,"The fixture must actually exercise non-square prepared artwork")
        let artwork = try XCTUnwrap(TaskbarDragArtwork.render([(button.frame,value)],grabbed:"edge-artwork",scale:2))
        let bitmap = NSBitmapImageRep(cgImage:try XCTUnwrap(artwork.single.cgImage(forProposedRect:nil,context:nil,hints:nil)))
        let scale = CGFloat(bitmap.pixelsWide)/artwork.single.size.width
        let left = try XCTUnwrap(bitmap.colorAt(x:Int(2*scale),y:Int(16*scale))?.usingColorSpace(.sRGB))
        let right = try XCTUnwrap(bitmap.colorAt(x:Int(30*scale),y:Int(16*scale))?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(left.redComponent,0.8); XCTAssertLessThan(left.greenComponent,0.2)
        XCTAssertGreaterThan(right.redComponent,0.8); XCTAssertGreaterThan(right.greenComponent,0.8)
        XCTAssertLessThan(right.blueComponent,0.2)
    }
}
