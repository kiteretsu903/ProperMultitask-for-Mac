import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class ShelfServiceTests: XCTestCase {
    @MainActor func testFailedQuitKeepOpenPreservesUnsavedSnapshotAndRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("launcher-layout.json")
        let original = ShelfArrangement(root: ["a","b"])
        try JSONEncoder().encode(original).write(to: url)
        let fault = RuntimeSaveFault()
        let writer = ShelfSnapshotWriter(url: url,fail: { try fault.fail($0) })
        let portal = ShelfPortal(directory: directory,catalogueProvider: ApplicationIndex(directory: directory,roots: [url]),storage: writer)
        portal.start()
        for _ in 0..<200 where !portal.persistenceState.loaded { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(portal.change(.move("a",folder: nil,index: 2)))
        await portal.drainSaves(); XCTAssertNotNil(portal.persistenceState.error)
        do { try await portal.stop(); XCTFail("Failed save must be reported to the host") } catch {}
        portal.start() // same path as Keep App Open
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(portal.persistenceState.layout.root,["b","a"])
        XCTAssertNotNil(portal.persistenceState.error)
        fault.disable(); portal.retrySave(); await portal.drainSaves()
        XCTAssertNil(portal.persistenceState.error); XCTAssertEqual(portal.persistenceState.durable,1)
        let restored = await writer.load(); XCTAssertEqual(restored.layout.root,["b","a"])
        try await portal.stop()
    }
}
private final class RuntimeSaveFault: @unchecked Sendable {
    private let lock = NSLock(); private var enabled = true
    func disable() { lock.lock(); enabled = false; lock.unlock() }
    func fail(_ stage: ShelfSnapshotWriter.Stage) throws {
        lock.lock(); defer { lock.unlock() }
        if enabled && stage == .replacement { throw NSError(domain: NSPOSIXErrorDomain,code: Int(ENOSPC)) }
    }
}
