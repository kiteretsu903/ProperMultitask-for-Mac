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

    @MainActor func testAllowTaskbarPinningControlsAppContextMenuItems() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: []))
        portal.configure(.init(), alignment: .center, animation: .scale, centeredPresentation: true, allowTaskbarPinning: true)
        portal.start()
        for _ in 0..<200 where !portal.persistenceState.loaded { try await Task.sleep(nanoseconds: 1_000_000) }
        portal.applyCatalogue([
            ShelfApplication(id: "com.example.demo", name: "Demo", url: URL(fileURLWithPath: "/Applications/Demo.app"), alternatives: [], revision: "1", keys: [])
        ], confirmed: true)
        portal.toggleFromShortcut(at: .zero, on: screen, style: .init())
        let canvas = try XCTUnwrap(portal.canvas)

        portal.isPinnedToTaskbar = { _ in false }
        let unpinnedItems = try XCTUnwrap(canvas.contextMenuForItem?("com.example.demo").items)
        XCTAssertTrue(unpinnedItems.contains { $0.title == L10n.tr("Pin to Taskbar") })

        portal.isPinnedToTaskbar = { _ in true }
        let pinnedItems = try XCTUnwrap(canvas.contextMenuForItem?("com.example.demo").items)
        XCTAssertTrue(pinnedItems.contains { $0.title == L10n.tr("Unpin from Taskbar") })

        portal.configure(.init(), alignment: .center, animation: .scale, centeredPresentation: true, allowTaskbarPinning: false)
        let hiddenPinItems = try XCTUnwrap(canvas.contextMenuForItem?("com.example.demo").items)
        XCTAssertFalse(hiddenPinItems.contains { $0.title == L10n.tr("Pin to Taskbar") || $0.title == L10n.tr("Unpin from Taskbar") })
        XCTAssertTrue(hiddenPinItems.contains { $0.title == L10n.tr("Open") })
        XCTAssertTrue(hiddenPinItems.contains { $0.title == L10n.tr("Show in Finder") })
        XCTAssertTrue(hiddenPinItems.contains { $0.title == L10n.tr("Edit Apps…") })

        try await portal.stop()
    }

    @MainActor func testOutsideDismissRecordsDebounceUptimeOnlyWhenDismissingPresentedShelf() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: []), gestureReduceMotion: { true })
        portal.configure(.init(), alignment: .center, animation: .scale, centeredPresentation: true)
        portal.start()

        XCTAssertNil(portal.lastOutsideDismissUptime)
        portal.dismiss(.outsideInteraction)
        XCTAssertNil(portal.lastOutsideDismissUptime, "Dismissing an already-closed shelf must not record an outside-dismiss timestamp")

        portal.toggleFromShortcut(at: .zero, on: screen, style: .init())
        portal.dismiss(.escape)
        XCTAssertNil(portal.lastOutsideDismissUptime, "Escape dismissal must not record an outside-dismiss timestamp")
        for _ in 0..<200 where portal.occupied { try await Task.sleep(nanoseconds: 5_000_000) }

        portal.toggleFromShortcut(at: .zero, on: screen, style: .init())
        let before = ProcessInfo.processInfo.systemUptime
        portal.dismiss(.outsideInteraction)
        let after = ProcessInfo.processInfo.systemUptime
        let recorded = try XCTUnwrap(portal.lastOutsideDismissUptime)
        XCTAssertGreaterThanOrEqual(recorded, before)
        XCTAssertLessThanOrEqual(recorded, after)

        try await portal.stop()
    }

    func testSetupAlertItemBuildUsesAppPanelOnlyAccessibilitySummary() {
        let standard = SetupAlertItem.build(from: [.accessibility])
        XCTAssertEqual(standard.first?.summary, L10n.tr("Required for windows, shortcuts, and gestures."))

        let appPanelOnly = SetupAlertItem.build(from: [.accessibility], appPanelOnly: true)
        XCTAssertEqual(appPanelOnly.first?.summary, L10n.tr("Required for shortcuts, gestures, and badges."))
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
