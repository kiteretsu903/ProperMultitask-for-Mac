import XCTest
@testable import TaskbarCore

final class ShelfOpeningTests: XCTestCase {
    func testEveryOpeningStartsAtRootPageZeroIncludingInterruptedCloseAndOtherDisplay() {
        for finishClose in [false,true] {
            for display: UInt32 in [1,2] {
                var state = ShelfIntent(); state.start(); state.toggle(display: 1)
                state.page = 3; state.rootPage = 3; state.rootFocus = "old"
                state.openFolder("folder:test"); state.search("old query")
                state.dismiss(immediate: finishClose)
                state.toggle(display: display)
                XCTAssertTrue(state.wantsVisible)
                XCTAssertEqual(state.page,0); XCTAssertEqual(state.target,0); XCTAssertEqual(state.offset,0)
                XCTAssertEqual(state.rootPage,0); XCTAssertNil(state.focus); XCTAssertNil(state.rootFocus)
                XCTAssertNil(state.folder); XCTAssertTrue(state.query.isEmpty)
                state.search(""); XCTAssertNil(state.folder); XCTAssertEqual(state.page,0)
            }
        }
    }
    func testOpeningOnAnotherDisplayResetsAnAlreadyVisiblePanel() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 1)
        state.page = 3; state.offset = 3; state.toggle(display: 2)
        XCTAssertTrue(state.wantsVisible); XCTAssertEqual(state.page,0); XCTAssertEqual(state.offset,0)
    }
    func testFolderBackStillReturnsToItsRootPageWithinTheSameOpening() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 1)
        state.page = 3; state.focus = "folder:test"; state.openFolder("folder:test")
        state.back()
        XCTAssertEqual(state.page,3); XCTAssertEqual(state.focus,"folder:test")
    }
}
