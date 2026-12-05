import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class FullSizePreviewTests: XCTestCase {
    @MainActor final class Captures {
        var qualities: [PreviewCaptureQuality] = []
        var pending: [PreviewCaptureQuality:CheckedContinuation<NSImage?,Never>] = [:]
        func capture(_ id: WindowIdentity, _ quality: PreviewCaptureQuality) async -> NSImage? {
            qualities.append(quality)
            return await withCheckedContinuation { pending[quality] = $0 }
        }
        func finish(_ quality: PreviewCaptureQuality, _ image: NSImage?) { pending.removeValue(forKey:quality)?.resume(returning:image) }
        func finishAll() { let values = pending.values; pending.removeAll(); for value in values { value.resume(returning:nil) } }
    }
    func window(_ id: UInt32 = 1) throws -> TrackedWindow {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let ns = CGRect(x:screen.frame.minX+100,y:screen.frame.minY+200,width:480,height:320)
        let cg = CGRect(x:ns.minX,y:DisplayState.primaryHeight-ns.maxY,width:ns.width,height:ns.height)
        return TrackedWindow(identity:.init(pid:42,launched:1,windowID:id),appName:"Fixture",bundleID:"test.full-preview",
                             title:"Full preview",frame:cg,spaces:[],minimized:false,fullScreen:false,appHidden:false,focused:false)
    }
    func settle() async { for _ in 0..<80 { await Task.yield() } }
    func testWaitsForSeparateFullQualityAndNeverPresentsThumbnail() async throws {
        let source = Captures(), item = try window(), full = FullSizePreviewController()
        let snapshots = SnapshotService(captureQualityImage:source.capture,permission:{ true })
        defer { full.cancel(); source.finishAll() }
        let small = Task { await snapshots.capture(item.identity) }; await settle()
        let thumbnail = NSImage(size:CGSize(width:48,height:32))
        source.finish(.high,thumbnail); _ = await small.value
        full.schedule(item,snapshots:snapshots,quality:.native,delay:0,hovered:{ true },resolve:{ item })
        await settle()
        XCTAssertEqual(source.qualities,[.high,.native]); XCTAssertNil(full.panel); XCTAssertTrue(full.isPreparing)
        let image = NSImage(size:item.frame.size); source.finish(.native,image); await settle()
        let panel = try XCTUnwrap(full.panel)
        XCTAssertTrue((panel.contentView as? FullSizePreviewSurface)?.image === image)
        XCTAssertTrue(panel.ignoresMouseEvents); XCTAssertEqual(panel.level.rawValue,NSWindow.Level.popUpMenu.rawValue-1)
        XCTAssertEqual(panel.frame,FullSizePreviewController.screenFrame(item.frame,primaryHeight:DisplayState.primaryHeight))
        XCTAssertTrue(snapshots.cached(item.identity) === thumbnail)
        XCTAssertTrue(snapshots.cached(item.identity,quality:.native,fullSize:true,size:item.frame.size) === image)
    }

}
