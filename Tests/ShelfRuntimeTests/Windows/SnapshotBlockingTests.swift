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

}
