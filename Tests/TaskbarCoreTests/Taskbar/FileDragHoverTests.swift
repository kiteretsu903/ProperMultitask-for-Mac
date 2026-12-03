import XCTest
@testable import TaskbarCore

final class FileDragHoverTests: XCTestCase {
    func testPassingOverDoesNotActivateAndDwellingActivatesOnlyOnce() {
        var hover = FileDragHover()
        hover.enter(at: 10)
        XCTAssertFalse(hover.update(at: 10.3))
        XCTAssertTrue(hover.update(at: 10.7))
        XCTAssertFalse(hover.update(at: 12))
        hover.cancel(); hover.enter(at: 13)
        XCTAssertFalse(hover.update(at: 13.2))
        XCTAssertTrue(hover.update(at: 13.7))
    }
    func testExitOrReleaseCancelsPendingActivation() {
        var hover = FileDragHover()
        hover.enter(at: 10)
        hover.cancel()
        XCTAssertFalse(hover.update(at: 12))
        hover.enter(at: 13)
        XCTAssertFalse(hover.update(at: 13.3))
        XCTAssertTrue(hover.update(at: 13.7))
    }
}
