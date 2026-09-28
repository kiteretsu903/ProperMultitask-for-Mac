import XCTest
import AppKit
@testable import MacTaskbar

final class ArtworkCacheTests: XCTestCase {
    private func app(_ id: String, revision: String = "1") -> ShelfApplication {
        ShelfApplication(id: id,name: id,url: URL(fileURLWithPath: "/fixture/\(id).app"),alternatives: [],revision: revision,keys: [id])
    }
    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<5000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Icon preparation did not finish")
    }
    @MainActor func testAnimationHoldsNewDecodeWorkAndResumesCatalogue() async throws {
        let worker = IconPreparer(), queue = ArtworkQueue(prepare: { _,pixels in worker.prepare(pixels) })
        var motion = true
        queue.shouldDefer = { motion }; defer { queue.stop() }
        let apps = (0..<12).map { app("deferred\($0)") }
        queue.preload(apps)
        try await Task.sleep(nanoseconds:80_000_000)
        XCTAssertEqual(worker.count,0); XCTAssertEqual(queue.diagnostics["active"],0)
        XCTAssertEqual(queue.diagnostics["cacheEntries"],0)
        motion = false
        try await waitUntil { queue.diagnostics["cacheEntries"] == apps.count }
        XCTAssertEqual(worker.count,apps.count)
    }
    @MainActor func testInFlightIconsFinishButDoNotFeedMoreWorkDuringMotion() async throws {
        let semaphore = DispatchSemaphore(value:0), worker = IconPreparer(gate:semaphore)
        let queue = ArtworkQueue(prepare: { _,pixels in worker.prepare(pixels) })
        var motion = false; queue.shouldDefer = { motion }
        defer { for _ in 0..<20 { semaphore.signal() }; queue.stop() }
        let apps = (0..<12).map { app("inflight\($0)") }
        queue.preload(apps)
        try await waitUntil { worker.count == 2 }
        motion = true; semaphore.signal(); semaphore.signal()
        try await waitUntil { queue.diagnostics["active"] == 0 }
        try await Task.sleep(nanoseconds:80_000_000)
        XCTAssertEqual(worker.count,2)
        XCTAssertEqual(queue.diagnostics["cacheEntries"],0)
        motion = false; for _ in apps { semaphore.signal() }
        try await waitUntil { queue.diagnostics["cacheEntries"] == apps.count }
        XCTAssertEqual(worker.count,apps.count)
    }
    @MainActor func testWholeCatalogueWarmsWhileHiddenAndRemainsResidentBeyondOldBudget() async throws {
        let worker = IconPreparer()
        let queue = ArtworkQueue(prepare: { _,pixels in worker.prepare(pixels) })
        defer { queue.stop() }
        let apps = (0..<1100).map { app("app\($0)") }
        queue.preload(apps)
        queue.request([apps.last!],scale: 2)
        queue.hide()
        XCTAssertLessThanOrEqual(queue.diagnostics["pending"] ?? 999,96)
        try await waitUntil { queue.diagnostics["cacheEntries"] == apps.count }
        XCTAssertEqual(worker.count,apps.count)
        XCTAssertGreaterThan(queue.bytes,64*1024*1024,"Catalogue icons must not be evicted by the old viewport cache cap")
        for app in apps { XCTAssertNotNil(queue.image(queue.key(app,scale: 2))) }
        queue.preload(apps)
        queue.request(Array(apps.prefix(40)),scale: 1)
        XCTAssertEqual(queue.diagnostics["active"],0)
        XCTAssertEqual(queue.diagnostics["pending"],0)
        XCTAssertEqual(worker.count,apps.count,"Paging and scale changes reuse decoded artwork")
    }
    @MainActor func testDiskCacheSurvivesNewQueueAndCorruptImageIsRepaired() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = app("persistent"), firstWorker = IconPreparer()
        let first = ArtworkQueue(directory: directory,prepare: { _,pixels in firstWorker.prepare(pixels) })
        first.preload([item])
        try await waitUntil { first.diagnostics["cacheEntries"] == 1 }
        first.stop()
        let secondWorker = IconPreparer()
        let second = ArtworkQueue(directory: directory,prepare: { _,pixels in secondWorker.prepare(pixels) })
        second.preload([item])
        try await waitUntil { second.diagnostics["cacheEntries"] == 1 }
        XCTAssertEqual(second.diagnostics["diskHits"],1)
        XCTAssertEqual(secondWorker.count,0,"Reopening the app must not query system icons again")
        second.stop()
        let png = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: nil).first { $0.pathExtension == "png" })
        try Data("invalid image".utf8).write(to: png,options: .atomic)
        let repaired = ArtworkQueue(directory: directory,prepare: { _,pixels in secondWorker.prepare(pixels) })
        defer { repaired.stop() }
        repaired.preload([item])
        try await waitUntil { repaired.diagnostics["cacheEntries"] == 1 }
        XCTAssertEqual(secondWorker.count,1)
        XCTAssertNotNil(ShelfIconStore(directory: directory).load(repaired.key(item,scale: 2),current: true))
    }
    @MainActor func testRevisionRefreshKeepsOldBitmapUntilReplacementIsReady() async throws {
        let gate = DispatchSemaphore(value: 1), worker = IconPreparer(gate: gate)
        let queue = ArtworkQueue(prepare: { _,pixels in worker.prepare(pixels) })
        defer { gate.signal(); queue.stop() }
        let first = app("updated"), second = app("updated",revision: "2")
        queue.preload([first])
        try await waitUntil { queue.diagnostics["cacheEntries"] == 1 }
        let old = try XCTUnwrap(queue.image(queue.key(first,scale: 2)))
        queue.preload([second])
        try await waitUntil { worker.count == 2 }
        XCTAssertTrue(queue.image(queue.key(second,scale: 2)) === old)
        queue.hide()
        gate.signal()
        try await waitUntil { queue.diagnostics["prepared"] == 2 }
        XCTAssertNotNil(queue.image(queue.key(second,scale: 2)))
        XCTAssertFalse(queue.image(queue.key(second,scale: 2)) === old)
        XCTAssertEqual(queue.diagnostics["cacheEntries"],1)
    }
}

private final class IconPreparer: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let gate: DispatchSemaphore?
    init(gate: DispatchSemaphore? = nil) { self.gate = gate }
    var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
    func prepare(_ pixels: Int) -> CGImage? {
        lock.lock(); calls += 1; lock.unlock()
        if let gate { _ = gate.wait(timeout: .now()+5) }
        return CGContext(data: nil,width: pixels,height: pixels,bitsPerComponent: 8,bytesPerRow: pixels*4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
}
