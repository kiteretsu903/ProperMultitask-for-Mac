import XCTest
@testable import TaskbarCore

final class TaskbarAlignmentTests: XCTestCase {
    func testLeftAndEmptyKeepOuterMargin() {
        XCTAssertEqual(TaskbarAlignment.left.origin(contentWidth: 400,panelWidth: 1440,leading: 3,trailing: 36),3)
        XCTAssertEqual(TaskbarAlignment.center.origin(contentWidth: 0,panelWidth: 1440,leading: 3,trailing: 36),3)
    }
    func testCentersOnWholeDisplay() {
        XCTAssertEqual(TaskbarAlignment.center.origin(contentWidth: 400,panelWidth: 1440,leading: 3,trailing: 36),520)
    }
    func testCrowdedItemsKeepUtilityClearance() {
        let origin = TaskbarAlignment.center.origin(contentWidth: 1368,panelWidth: 1440,leading: 3,trailing: 69)
        XCTAssertEqual(origin,3)
        XCTAssertLessThanOrEqual(origin+1368,1440-69)
        XCTAssertEqual(TaskbarAlignment.center.origin(contentWidth: 1360,panelWidth: 1440,leading: 3,trailing: 69),11)
    }
}
