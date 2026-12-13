import AppKit
import Foundation
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class StickyNotesRuntimeTests: XCTestCase {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("stickies-test-" + UUID().uuidString)
    }

    func testStoreHandlesMissingRoundTripAndCorruptPreservation() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")

        let store = StickyNotesStore(url: url)
        let empty = await store.load()
        XCTAssertNil(empty.loadError)
        XCTAssertTrue(empty.document.notes.isEmpty)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let doc = StickyNotesDocument(notes: [StickyNote(content: "Hello", color: .cyan, createdAt: fixedDate, updatedAt: fixedDate)])
        let saved = try await store.save(doc)
        XCTAssertNil(saved.loadError)
        XCTAssertEqual(saved.document, doc)

        let reloaded = await StickyNotesStore(url: url).load()
        XCTAssertNil(reloaded.loadError)
        XCTAssertEqual(reloaded.document, doc)

        let corruptBytes = Data("{not-valid-json".utf8)
        try corruptBytes.write(to: url, options: .atomic)
        let corruptStore = StickyNotesStore(url: url)
        let corruptSnap = await corruptStore.load()
        XCTAssertNotNil(corruptSnap.loadError)
        do {
            _ = try await corruptStore.save(doc)
            XCTFail("Expected corrupt store to block ordinary save")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), corruptBytes)

        let imported = try await corruptStore.replaceFromImport(doc)
        XCTAssertNil(imported.loadError)
        XCTAssertEqual(imported.document, doc)
    }

    func testSettingsDefaultsAndPersistence() {
        let suite = "app.mactaskbar.stickies-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = Settings(suite: suite)
        XCTAssertFalse(settings.stickiesEnabled)
        XCTAssertEqual(settings.stickiesCardSize, .standard)

        settings.stickiesEnabled = true
        settings.stickiesCardSize = .large

        let reloaded = Settings(suite: suite)
        XCTAssertTrue(reloaded.stickiesEnabled)
        XCTAssertEqual(reloaded.stickiesCardSize, .large)
    }

    @MainActor
    func testControllerCreateUndoDeleteFlushAndHoverPromoteDismiss() async throws {
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")

        let controller = StickiesController(url: url)
        await controller.loadNow()

        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY, width: 32, height: 32)
        let style = TaskbarStyle()

        controller.scheduleHover(anchor: anchor, screen: screen, style: style, cardSize: .standard, showDelay: 0)
        // Open explicitly via toggle when hover is not triggered by pointer position in headless tests.
        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.isLockedOpen)

        controller.createNewNote()
        controller.createNewNote()
        XCTAssertEqual(controller.noteCount, 2)
        let firstID = controller.document.notes[0].id
        let secondID = controller.document.notes[1].id

        controller.updateContent(noteID: firstID, content: "First note")
        controller.updateContent(noteID: secondID, content: "Second note")
        controller.reorderNote(noteID: secondID, toIndex: 0)
        XCTAssertEqual(controller.document.notes.map(\.id), [secondID, firstID])

        controller.deleteNote(noteID: firstID)
        XCTAssertEqual(controller.noteCount, 1)
        controller.undoDelete()
        XCTAssertEqual(controller.noteCount, 2)
        XCTAssertEqual(controller.document.notes[1].id, firstID)

        // Clicking outside while locked open dismisses the strip.
        controller.pointerEvent(.leftMouseDown, at: NSPoint(x: screen.frame.maxX - 5, y: screen.frame.maxY - 5),
                                overButton: false, trackingMenu: false, hideDelay: 0.1)
        XCTAssertFalse(controller.isVisible)

        await controller.flush()
        let reloaded = await StickyNotesStore(url: url).load()
        XCTAssertNil(reloaded.loadError)
        XCTAssertEqual(reloaded.document.notes.map(\.content), ["Second note", "First note"])
    }

    @MainActor
    func testCorruptFileBlocksNoteCreationAndFlushWaitsForInitialLoad() async throws {
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("stickies.json")

        let existing = StickyNotesDocument(notes: [StickyNote(content: "Keep me", color: .green)])
        try existing.encode().write(to: url, options: .atomic)

        // Calling flush() right after start() must await the initial load instead of overwriting with empty.
        let fastQuit = StickiesController(url: url)
        fastQuit.start()
        await fastQuit.flush()
        XCTAssertEqual(fastQuit.document.notes.map(\.content), ["Keep me"])

        // Corrupt file on disk blocks note creation.
        let corruptBytes = Data("corrupt!".utf8)
        try corruptBytes.write(to: url, options: .atomic)
        let blocked = StickiesController(url: url)
        await blocked.loadNow()
        XCTAssertNotNil(blocked.loadError)
        blocked.createNewNote()
        XCTAssertEqual(blocked.noteCount, 0)
        XCTAssertEqual(try Data(contentsOf: url), corruptBytes)
    }
}
