import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class ContentWindowAdmissionTests: XCTestCase {
    private let id = WindowIdentity(pid: 42,launched: 10,windowID: 1)
    func testDeferredWindowAppearsAndThenSurvivesContentClearing() throws {
        var gate = ContentWindowAdmission()
        let first = gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 0)
        XCTAssertFalse(first.include)
        XCTAssertTrue(gate.complete(id,token: try XCTUnwrap(first.request),evidence: .clear,now: 0.1))
        XCTAssertFalse(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 0.2).include)
        let retry = gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 0.7)
        XCTAssertTrue(gate.complete(id,token: try XCTUnwrap(retry.request),evidence: .visible,now: 0.8))
        XCTAssertFalse(gate.needsInspection(id))
        XCTAssertTrue(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 1).include)
    }
    func testFailureFailsOpenButCannotPromotePreviouslyClearWindow() throws {
        for evidence: WindowContentEvidence in [.unavailable,.clear] {
            var gate = ContentWindowAdmission()
            let first = gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 0)
            gate.complete(id,token: try XCTUnwrap(first.request),evidence: evidence,now: 0)
            if case .unavailable = evidence { XCTAssertFalse(gate.needsInspection(id)); continue }
            let retry = gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 1)
            gate.complete(id,token: try XCTUnwrap(retry.request),evidence: .unavailable,now: 1)
            XCTAssertFalse(gate.includes(id,suspect: true,onScreen: false,hidden: true,minimized: false,now: 2).include)
            XCTAssertTrue(gate.includes(id,suspect: true,onScreen: false,hidden: true,minimized: true,now: 3).include)
        }
    }
    func testOrdinaryHiddenOffscreenAndMinimizedWindowsDoNotWait() {
        for values in [(false,true,false,false),(true,false,false,false),(true,true,true,false),(true,true,false,true)] {
            var gate = ContentWindowAdmission()
            let result = gate.includes(id,suspect: values.0,onScreen: values.1,hidden: values.2,minimized: values.3,now: 0)
            XCTAssertTrue(result.include); XCTAssertNil(result.request)
        }
    }
    func testLateCompletionCannotReviveClosedWindowOrOverwriteNewRequest() throws {
        var gate = ContentWindowAdmission()
        let old = try XCTUnwrap(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 0).request)
        gate.retain([])
        let new = try XCTUnwrap(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: 1).request)
        XCTAssertFalse(gate.complete(id,token: old,evidence: .visible,now: 1))
        XCTAssertTrue(gate.isCurrent(id,token: new))
        gate.complete(id,token: new,evidence: .clear,now: 2)
        XCTAssertFalse(gate.complete(id,token: new,evidence: .visible,now: 3))
    }
    func testClearWindowUsesSteadyDeadlineAndGenerationDoesNotAlias() throws {
        var gate = ContentWindowAdmission()
        for index in 0..<10 {
            let now = Double(index)
            let token = try XCTUnwrap(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: now).request)
            gate.complete(id,token: token,evidence: .clear,now: now)
        }
        XCTAssertFalse(gate.needsEarlyRetry(id))
        let deadline = try XCTUnwrap(gate.retryAt(id))
        XCTAssertGreaterThan(deadline,9)
        XCTAssertNil(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: deadline-0.01).request)
        XCTAssertNotNil(gate.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: deadline).request)
        let reused = WindowIdentity(pid: 42,launched: 20,windowID: 1)
        XCTAssertTrue(gate.includes(reused,suspect: false,onScreen: true,hidden: false,minimized: false,now: deadline+1).include)
        XCTAssertTrue(gate.needsInspection(id))
    }
    func testPixelClassifierKeepsOneVisiblePixelAndRejectsUnavailableAlpha() throws {
        let context = try XCTUnwrap(CGContext(data: nil,width: 64,height: 64,bitsPerComponent: 8,bytesPerRow: 256,
            space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if case .clear = WindowContentCapture.classify(try XCTUnwrap(context.makeImage())) {} else { XCTFail("Expected clear") }
        context.setFillColor(CGColor(red: 1,green: 0,blue: 0,alpha: 1))
        context.fill(CGRect(x: 17,y: 19,width: 1,height: 1))
        if case .visible = WindowContentCapture.classify(try XCTUnwrap(context.makeImage())) {} else { XCTFail("Sparse pixel lost") }
        let opaque = try XCTUnwrap(CGContext(data: nil,width: 8,height: 8,bitsPerComponent: 8,bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if case .unavailable = WindowContentCapture.classify(try XCTUnwrap(opaque.makeImage())) {} else { XCTFail("Missing alpha treated as evidence") }
    }
}
