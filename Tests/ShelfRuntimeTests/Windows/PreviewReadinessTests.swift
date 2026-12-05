import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class PreviewReadinessTests: XCTestCase {
    @MainActor final class Captures {
        var started: [WindowIdentity] = []
        var pending: [WindowIdentity:CheckedContinuation<NSImage?,Never>] = [:]
        func capture(_ id: WindowIdentity) async -> NSImage? {
            started.append(id)
            return await withCheckedContinuation { pending[id] = $0 }
        }
        func finish(_ id: WindowIdentity, _ image: NSImage?) { pending.removeValue(forKey:id)?.resume(returning:image) }
        func finishAll() { let values = pending.values; pending.removeAll(); for value in values { value.resume(returning:nil) } }
    }
    func window(_ id: UInt32) -> TrackedWindow {
        TrackedWindow(identity:.init(pid:42,launched:1,windowID:id),appName:"Fixture",bundleID:"test.preview-ready",
                      title:"Window \(id)",frame:NSRect(x:100,y:100,width:480,height:320),spaces:[],
                      minimized:false,fullScreen:false,appHidden:false,focused:false)
    }
    func settle() async { for _ in 0..<40 { await Task.yield() } }
    func show(_ preview: PreviewController, _ windows: [TrackedWindow], _ snapshots: SnapshotService,
              valid: @escaping () -> Bool = { true }) throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        preview.show(windows:windows,anchor:NSRect(x:screen.frame.midX,y:screen.frame.minY+40,width:100,height:30),
                     screen:screen,snapshots:snapshots,style:TaskbarStyle(layout:.floating),previewHeight:180,
                     isStillValid:valid,canCreateWindow:{ _ in false },choose:{ _ in },perform:{ _,_ in })
    }
    func testColdPreviewWaitsForUsableFirstFrameAcrossWindowStates() async throws {
        for state in ["ordinary","minimized","hidden"] {
            let source = Captures(), preview = PreviewController()
            var item = window(1)
            item.minimized = state == "minimized"; item.appHidden = state == "hidden"
            let snapshots = SnapshotService(captureImage:source.capture,permission:{ true })
            defer { preview.hide(animated:false); source.finishAll() }
            try show(preview,[item],snapshots); await settle()
            XCTAssertTrue(preview.isPreparing); XCTAssertNil(preview.panel,state)
            if state == "ordinary" {
                try await Task.sleep(for:.milliseconds(250))
                XCTAssertNil(preview.panel,"Cold capture has no presentation deadline")
            }
            let image = NSImage(size:item.frame.size)
            source.finish(item.identity,image); await settle()
            XCTAssertNotNil(preview.panel,state)
            XCTAssertTrue(preview.cards.first?.thumbnail === image,state)
            XCTAssertEqual(preview.cards.first.map { $0.thumbnail != nil },true,state)
            XCTAssertEqual(source.started,[item.identity],"The first capture must not immediately repeat")
        }
    }

}
