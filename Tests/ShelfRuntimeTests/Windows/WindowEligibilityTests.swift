import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowEligibilityTests: XCTestCase {
    let id = WindowIdentity(pid: 42,launched: 1,windowID: 7)
    var popup: WindowEligibilityFacts {
        .init(layer: 101,main: false,modal: false,fullscreen: false,
              closeAbsent: true,minimizeAbsent: true,zoomAbsent: true,movable: true,resizable: false)
    }
    func testNewUnknownWaitsForLateServerEvidenceWithoutFlashing() {
        var history = WindowEligibilityHistory()
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:0))
        let resolved = history.resolve(.auxiliary,identity:id)
        XCTAssertFalse(history.includes(resolved,identity:id,now:0.1))
        XCTAssertTrue(history.isExcluded(id))
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:1))
        XCTAssertTrue(history.includes(history.resolve(.independent,identity:id),identity:id,now:2))
        XCTAssertFalse(history.isExcluded(id))
        XCTAssertTrue(history.includes(.unresolved,identity:id,now:3))
        _ = history.resolve(.auxiliary,identity:id)
        history.retain([])
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:4))
    }
}
