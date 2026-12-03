import XCTest
@testable import GenieWarpMesh

final class GenieSubmissionDiagnosticsTests: XCTestCase {
    func testTargetCadenceAndDuplicateTargetsAreDistinctFromCallbackTiming() {
        var d = GenieAnimationDiagnostics()
        d.recordTarget(10)
        d.recordTarget(10 + 1.0/60)
        d.recordTarget(10 + 1.0/60)
        d.recordTarget(10 + 3.0/60)
        XCTAssertEqual(d.maxTargetGap,2.0/60,accuracy:0.000001)
        XCTAssertEqual(d.repeatedTargets,1)
        XCTAssertEqual(d.maxCallbackGap,0)
    }
    func testSubmissionDeadlineDoesNotClaimPresentedFrames() {
        var d = GenieAnimationDiagnostics()
        d.recordSubmission(start:9,end:9.001) // Initial pose has no target.
        XCTAssertEqual(d.lateSubmissions,0)
        d.recordTarget(10)
        d.recordSubmission(start:9.998,end:9.999)
        d.recordSubmission(start:9.999,end:10.002)
        XCTAssertEqual(d.lateSubmissions,1)
        XCTAssertEqual(d.maxWarpSubmission,0.003,accuracy:0.000001)
        XCTAssertEqual(d.frameCount,0)
    }
    func testInvalidSamplesAndFreshSessionCannotContaminateDiagnostics() {
        var d = GenieAnimationDiagnostics()
        d.recordTarget(.nan); d.recordTarget(-1)
        d.recordSubmission(start:.nan,end:1)
        d.recordSubmission(start:2,end:1)
        XCTAssertEqual(d.maxWarpSubmission,0)
        d.recordTarget(10); d.recordSubmission(start:10,end:11)
        d = GenieAnimationDiagnostics()
        d.recordTarget(100)
        XCTAssertEqual(d.maxTargetGap,0)
        XCTAssertEqual(d.lateSubmissions,0)
        XCTAssertEqual(d.maxWarpSubmission,0)
    }
}
