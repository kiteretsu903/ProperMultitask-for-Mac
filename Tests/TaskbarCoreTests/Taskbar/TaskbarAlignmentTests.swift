import XCTest
@testable import TaskbarCore

final class TaskbarAlignmentTests: XCTestCase {
    func testCrowdedItemsKeepUtilityClearance() {
        let cases: [(TaskbarAlignment,Double,Double,Double)] = [
            (.left,400,36,3),(.center,0,36,3),(.center,400,36,520),
            (.center,1368,69,3),(.center,1360,69,11)
        ]
        for (alignment,width,trailing,expected) in cases {
            let origin = alignment.origin(contentWidth: width,panelWidth: 1440,leading: 3,trailing: trailing)
            XCTAssertEqual(origin,expected)
            XCTAssertGreaterThanOrEqual(origin,3)
            XCTAssertLessThanOrEqual(origin+width,1440-trailing)
        }
    }
}
