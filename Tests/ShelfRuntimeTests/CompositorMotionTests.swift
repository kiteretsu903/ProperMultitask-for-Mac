import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class CompositorMotionTests: XCTestCase {
    @MainActor func testPanelMovesContentWithoutResizingWindowEveryFrame() async throws {
        _ = NSApplication.shared
        let initial = NSRect(x:210,y:140,width:300,height:180)
        let target = NSRect(x:245,y:170,width:460,height:240)
        let panel = NSPanel(contentRect:initial,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let content = NSView(frame:NSRect(origin:.zero,size:initial.size))
        let button = NSButton(title:"Test",target:nil,action:nil); button.frame = NSRect(x:20,y:20,width:80,height:30)
        content.addSubview(button); panel.contentView = content; panel.hasShadow = true; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        var completed = false
        let motion = PanelMotion(panel:panel,to:target,alpha:1,duration:0.25,timing:CAMediaTimingFunction(name:.linear)) { completed = true }
        XCTAssertTrue(panel.hasShadow)
        let envelope = panel.frame
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertEqual(panel.frame,envelope)
        XCTAssertTrue(panel.hasShadow)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertNotEqual(motion.visibleFrame,initial)
        XCTAssertNotEqual(motion.visibleFrame,target)
        XCTAssertNotNil(content.layer?.animation(forKey:"panel-motion"))
        try await Task.sleep(nanoseconds:250_000_000)
        XCTAssertTrue(completed); XCTAssertTrue(panel.contentView === content)
        XCTAssertTrue(panel.hasShadow)
        XCTAssertEqual(panel.frame,target); XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(content.hitTest(NSPoint(x:40,y:30)) === button)
    }
    @MainActor func testCancelPreservesDisplayedFrameAndSuppressesStaleCompletion() async throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:NSRect(x:200,y:100,width:200,height:100),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.contentView = NSView(frame:NSRect(x:0,y:0,width:200,height:100)); panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        var completed = false
        let motion = PanelMotion(panel:panel,to:NSRect(x:400,y:300,width:400,height:200),alpha:0.2,duration:0.3,timing:CAMediaTimingFunction(name:.linear)) { completed = true }
        try await Task.sleep(nanoseconds:100_000_000)
        let visible = motion.visibleFrame, alpha = motion.visibleAlpha
        XCTAssertLessThan(alpha, 1); XCTAssertGreaterThan(alpha, 0.2)
        XCTAssertEqual(panel.alphaValue, 1, "The stationary window does not carry the content fade")
        motion.cancel()
        XCTAssertEqual(panel.alphaValue, alpha, accuracy: 0.02)
        XCTAssertEqual(motion.visibleAlpha, panel.alphaValue)
        XCTAssertEqual(panel.frame.minX,visible.minX,accuracy:2)
        XCTAssertEqual(panel.frame.minY,visible.minY,accuracy:2)
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertFalse(completed)
    }
    @MainActor func testPageViewportReachesEdgesWithoutChangingRestingGrid() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let items = (0..<80).map { ShelfTileContent(id:"a\($0)",name:"A",detail:"",folder:false,available:true) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.scroll.frame.minX,0)
        XCTAssertEqual(canvas.scroll.frame.maxX,canvas.bounds.maxX)
        let first = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:0,section:0))).frame
        XCTAssertEqual(first.minX,24)
        XCTAssertEqual(first.width,119)
        canvas.setOffset(0.08)
        let moving = canvas.convert(first,from:canvas.collection)
        XCTAssertLessThan(moving.minX,0)
        XCTAssertGreaterThan(moving.maxX,0)
        XCTAssertEqual(canvas.scroll.contentView.bounds.width,1000)
        canvas.project(items,scope:"folder:f",title:"F",searching:false,selection:nil)
        XCTAssertEqual(canvas.scroll.frame.minX,40)
        XCTAssertEqual(canvas.scroll.frame.maxX,canvas.bounds.maxX-40)
        XCTAssertEqual(canvas.pageLayout.horizontalInset,16)
    }
    @MainActor func testPagingUsesVisibleCollectionOffsetThroughSettleAndReversal() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.project((0..<160).map { ShelfTileContent(id:"a\($0)",name:"A\($0)",detail:"",folder:false,available:true) },scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded()
        var motion = ShelfPageMotion(position:0.2,velocity:1,target:1)
        for _ in 0..<12 {
            motion.advance(seconds:1.0/120)
            canvas.setOffset(motion.position)
            XCTAssertEqual(canvas.scroll.contentView.bounds.minX,canvas.offset*canvas.pageLayout.width,accuracy:0.01)
            XCTAssertFalse(canvas.collection.isHidden)
        }
        let displayed = canvas.offset
        canvas.setOffset(displayed-0.05)
        XCTAssertEqual(canvas.offset,displayed-0.05,accuracy:0.001)
        XCTAssertEqual(canvas.scroll.contentView.bounds.minX,canvas.offset*canvas.pageLayout.width,accuracy:0.01)
    }
}
