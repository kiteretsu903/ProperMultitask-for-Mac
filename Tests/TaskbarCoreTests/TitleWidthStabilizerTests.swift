import XCTest
@testable import TaskbarCore

final class TitleWidthStabilizerTests: XCTestCase {
    private func sample(_ width: CGFloat, _ title: String = "Title") -> [String:TitleWidthStabilizer.Sample] {
        ["window":.init(title: title,width: width)]
    }
    func testSmallChangesAccumulateAgainstAppliedWidth() {
        var policy = TitleWidthStabilizer()
        _ = policy.resolve(sample(100),at: 0)
        XCTAssertEqual(policy.resolve(sample(104),at: 1).widths["window"],100)
        XCTAssertEqual(policy.resolve(sample(108),at: 2).widths["window"],100)
        let pending = policy.resolve(sample(112),at: 3)
        XCTAssertEqual(pending.widths["window"],100)
        XCTAssertEqual(pending.nextDeadline!,3.3,accuracy: 0.0001)
        let settled = policy.resolve(sample(112),at: 3.31)
        XCTAssertEqual(settled.widths["window"],112)
        XCTAssertTrue(settled.resized)
    }
    func testRepeatedRefreshDoesNotRestartDelayButNewTitleDoes() {
        var policy = TitleWidthStabilizer()
        _ = policy.resolve(sample(100),at: 0)
        _ = policy.resolve(sample(160,"Loading"),at: 1)
        XCTAssertEqual(policy.resolve(sample(160,"Loading"),at: 1.2).nextDeadline!,1.3,accuracy: 0.0001)
        let updated = policy.resolve(sample(160,"Loaded"),at: 1.25)
        XCTAssertEqual(updated.nextDeadline!,1.55,accuracy: 0.0001)
        XCTAssertEqual(policy.resolve(sample(160,"Loaded"),at: 1.4).widths["window"],100)
        XCTAssertEqual(policy.resolve(sample(160,"Loaded"),at: 1.56).widths["window"],160)
    }
    func testReturningToToleranceCancelsPendingResizeAndShrinkAlsoWaits() {
        var policy = TitleWidthStabilizer()
        _ = policy.resolve(sample(160),at: 0)
        _ = policy.resolve(sample(80),at: 1)
        let returned = policy.resolve(sample(156),at: 1.1)
        XCTAssertNil(returned.nextDeadline)
        XCTAssertEqual(returned.widths["window"],160)
        XCTAssertEqual(policy.resolve(sample(80),at: 2).widths["window"],160)
        XCTAssertEqual(policy.resolve(sample(80),at: 2.31).widths["window"],80)
    }
    func testStructuralOrConstraintChangesApplyImmediatelyAndDiscardPendingWork() {
        var policy = TitleWidthStabilizer()
        _ = policy.resolve(sample(100),at: 0)
        _ = policy.resolve(sample(160),at: 1)
        var inserted = sample(160)
        inserted["new"] = .init(title: "New",width: 120)
        let changed = policy.resolve(inserted,at: 1.1)
        XCTAssertEqual(changed.widths["window"],160)
        XCTAssertNil(changed.nextDeadline)
        XCTAssertFalse(changed.resized)
        let constraints = policy.resolve(sample(80),at: 1.2,immediate: true)
        XCTAssertEqual(constraints.widths["window"],80)
        XCTAssertNil(constraints.nextDeadline)
    }
}
