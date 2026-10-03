import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class SnapshotBlockingTests: XCTestCase {
    func id(_ number: UInt32) -> WindowIdentity { .init(pid:42,launched:1,windowID:number) }
    func settle() async { for _ in 0..<80 { await Task.yield() } }

    func testHungCapturesExpireUIWaitsWithoutReleasingPhysicalSlotsOrAcceptingLatePixels() async throws {
        let source = PreviewReadinessTests.Captures()
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true },captureTimeout:0.1)
        var completed: [Int] = []
        let tasks = [1,1,2,3].enumerated().map { index,number in
            Task { let image = await snapshots.capture(id(UInt32(number))); completed.append(index); return image }
        }
        defer { tasks.forEach { $0.cancel() }; source.finishAll() }
        await settle()
        XCTAssertEqual(Set(source.started),[id(1),id(2)])
        XCTAssertEqual(snapshots.activeCaptureCount,2)
        let deadline = ProcessInfo.processInfo.systemUptime+2
        while completed.count < tasks.count && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertEqual(completed.count,4,"Both duplicate waiters and the queued request must finish despite missing SDK callbacks")
        XCTAssertEqual(snapshots.activeCaptureCount,2,"Logical expiry cannot admit more SDK work")
        XCTAssertEqual(snapshots.waitingCaptureCount,0)
        tasks.forEach { $0.cancel() }
        for task in tasks { let image = await task.value; XCTAssertNil(image) }
        let image = NSImage(size:CGSize(width:100,height:80))
        source.finish(id(1),image); source.finish(id(2),image); await settle()
        XCTAssertEqual(snapshots.activeCaptureCount,0)
        XCTAssertEqual(source.started.count,2,"Expired queued requests must never reach the SDK")
        XCTAssertEqual(snapshots.cachedBytes,0,"A timed-out result must not repopulate the cache or revive a preview")
        let retry = Task { await snapshots.capture(id(1)) }; await settle()
        source.finish(id(1),image)
        let retried = await retry.value
        XCTAssertTrue(retried === image,"A later hover can retry once physical work has actually returned")
    }

    func testWaitingQueueKeepsNewestHoverAndCancelledRequestsDoNotConsumeCapacity() async {
        let source = PreviewReadinessTests.Captures()
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true },maximumWaiting:2)
        var displaced = false
        let first = Task { await snapshots.capture(id(1)) }
        let second = Task { await snapshots.capture(id(2)) }
        await settle()
        let oldest = Task { let result = await snapshots.capture(id(3)); displaced = true; return result }
        await settle()
        let cancelled = Task { await snapshots.capture(id(4)) }; await settle()
        cancelled.cancel(); await settle()
        XCTAssertEqual(snapshots.waitingCaptureCount,1)
        let fourth = Task { await snapshots.capture(id(5)) }; await settle()
        let newest = Task { await snapshots.capture(id(6)) }; await settle()
        XCTAssertTrue(displaced,"Queue overflow must settle the oldest queued demand and admit the latest hover")
        XCTAssertEqual(snapshots.waitingCaptureCount,2)
        XCTAssertEqual(snapshots.activeCaptureCount,2)
        let image = NSImage(size:CGSize(width:100,height:80))
        source.finish(id(1),image); await settle()
        source.finish(id(2),image); await settle()
        XCTAssertEqual(Set(source.started),[id(1),id(2),id(5),id(6)])
        XCTAssertEqual(snapshots.activeCaptureCount,2)
        source.finishAll(); await settle()
        let tasks = [first,second,oldest,cancelled,fourth,newest]
        tasks.forEach { $0.cancel() }
        for task in tasks { _ = await task.value }
        XCTAssertEqual(snapshots.activeCaptureCount,0)
        XCTAssertEqual(snapshots.waitingCaptureCount,0)
    }

    func testColdPreviewFaultTimeoutSettlesUnavailableAndLateImageCannotReviveIt() async throws {
        let readiness = PreviewReadinessTests(), source = PreviewReadinessTests.Captures(), preview = PreviewController()
        let snapshots = SnapshotService(captureImage:source.capture,permission:{ true },captureTimeout:0.1)
        let window = readiness.window(1)
        defer { preview.hide(animated:false); source.finishAll() }
        try readiness.show(preview,[window],snapshots)
        await settle()
        XCTAssertTrue(preview.isPreparing); XCTAssertNil(preview.panel)
        let deadline = ProcessInfo.processInfo.systemUptime+2
        while preview.isPreparing && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertFalse(preview.isPreparing)
        XCTAssertNotNil(preview.panel)
        XCTAssertEqual(preview.cards.first?.badge.stringValue,"Preview unavailable")
        source.finish(window.identity,NSImage(size:window.frame.size)); await settle()
        XCTAssertNil(preview.cards.first?.image.image)
        XCTAssertNil(snapshots.cached(window.identity))
        XCTAssertEqual(source.started.count,1,"Failure presentation must not automatically loop into another capture")
    }

    func testBlockedPixelProcessingLeavesMainActorResponsiveAndPreservesExactPixels() async throws {
        let context = try XCTUnwrap(CGContext(data:nil,width:32,height:24,bitsPerComponent:8,bytesPerRow:128,
                                             space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.blue.cgColor); context.fill(CGRect(x:0,y:0,width:32,height:24))
        let image = try XCTUnwrap(context.makeImage())
        let entered = expectation(description:"Pixel worker entered"), gate = DispatchSemaphore(value:0)
        let processed = Task {
            await WindowSnapshotCapture.processImage {
                XCTAssertFalse(Thread.isMainThread,"Pixel decoding and alpha scans must not run on the UI thread")
                entered.fulfill()
                XCTAssertEqual(gate.wait(timeout:.now()+2),.success,"The main actor must run while pixels are being processed")
                return PreviewImageValidation.hasVisiblePixels(image) ? image : nil
            }
        }
        await fulfillment(of:[entered],timeout:1)
        gate.signal()
        let result = await processed.value
        XCTAssertTrue(result === image,"Processing must retain the original capture pixels and dimensions")
    }
}
