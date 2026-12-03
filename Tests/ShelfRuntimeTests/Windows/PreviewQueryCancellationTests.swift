import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class PreviewQueryCancellationTests: XCTestCase {
    final class Queries {
        var active = 0, maximumActive = 0, started = 0, cancelled = 0
        func query(_ window: TrackedWindow) async -> Bool {
            active += 1; started += 1; maximumActive = max(maximumActive,active)
            defer { active -= 1 }
            do { try await Task.sleep(for:.seconds(30)); return true }
            catch { cancelled += 1; return false }
        }
    }
    func settle() async { for _ in 0..<80 { await Task.yield() } }

    func testRepeatedPreviewReplacementAndHideCancelQueriesAndShareOneQueryPerApp() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), preview = PreviewController(), queries = Queries()
        let snapshots = SnapshotService(permission:{ false })
        defer { preview.hide(animated:false) }
        for round in 0..<3 {
            let windows = (1...2).map { offset in
                TrackedWindow(identity:.init(pid:42,launched:1,windowID:UInt32(round*2+offset)),appName:"Fixture",bundleID:"test.query",
                              title:"Window",frame:CGRect(x:100,y:100,width:480,height:320),spaces:[],
                              minimized:false,fullScreen:false,appHidden:false,focused:false)
            }
            preview.show(windows:windows,anchor:CGRect(x:screen.frame.midX,y:screen.frame.minY+40,width:80,height:32),
                         screen:screen,snapshots:snapshots,style:TaskbarStyle(),previewHeight:160,
                         canCreateWindow:queries.query,choose:{ _ in },perform:{ _,_ in })
            await settle()
            XCTAssertEqual(queries.started,round+1,"Cards belonging to the same app must share one menu query")
            XCTAssertEqual(queries.active,1,"Replacing a preview must cancel its previous suspended menu lookup")
            XCTAssertEqual(queries.cancelled,round)
        }
        preview.hide(animated:false); await settle()
        XCTAssertEqual(queries.active,0)
        XCTAssertEqual(queries.cancelled,queries.started)
        XCTAssertLessThanOrEqual(queries.maximumActive,2,"At most the current request and a cancellation awaiting its executor may overlap")
    }
}
