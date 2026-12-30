import AppKit
import Foundation
import TaskbarCore
import XCTest
@testable import ProperMultitask

final class StickyNotesRuntimeTests: XCTestCase {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("stickies-rt-" + UUID().uuidString)
    }

    private func findView(_ id: String, in root: NSView?) -> NSView? {
        guard let root else { return nil }
        if root.accessibilityIdentifier() == id { return root }
        for child in root.subviews { if let match = findView(id, in: child) { return match } }
        return nil
    }

    @MainActor
    func testCorruptFileBlocksCreationImportRecoversAndFlushWaitsForInitialLoad() async throws {
        _ = NSApplication.shared
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("stickies.json")

        let existing = StickyNotesDocument(notes: [StickyNote(content: "Keep me", color: .green)])
        try existing.encode().write(to: url, options: .atomic)

        // Calling flush() right after start() waits for initial load instead of overwriting with empty.
        let fastQuit = StickiesController(url: url); fastQuit.start(); await fastQuit.flush()
        XCTAssertEqual(fastQuit.document.notes.map(\.content), ["Keep me"])

        // Corrupt file on disk preserves bytes and blocks ordinary save and note creation.
        let corruptBytes = Data("{not-valid-json".utf8); try corruptBytes.write(to: url, options: .atomic)
        let corruptStore = StickyNotesStore(url: url); let corruptSnap = await corruptStore.load()
        XCTAssertNotNil(corruptSnap.loadError)
        do { _ = try await corruptStore.save(existing); XCTFail("Expected corrupt save failure") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), corruptBytes)

        let blocked = StickiesController(url: url); await blocked.loadNow()
        XCTAssertNotNil(blocked.loadError); blocked.createNewNote()
        XCTAssertEqual(blocked.noteCount, 0); XCTAssertEqual(try Data(contentsOf: url), corruptBytes)

        let imported = try await corruptStore.replaceFromImport(existing)
        XCTAssertNil(imported.loadError); XCTAssertEqual(imported.document.notes.map(\.content), ["Keep me"])
    }

    @MainActor
    func testUndoDeleteAndRestoreFloatingNotes() async throws {
        _ = NSApplication.shared
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")
        let controller = StickiesController(url: url); await controller.loadNow()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY, width: 32, height: 32)
        let style = TaskbarStyle()
        defer { controller.hide(animated: false) }

        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        XCTAssertTrue(controller.isVisible && controller.isLockedOpen)
        controller.createNewNote()
        let alphaID = try XCTUnwrap(controller.document.notes.first?.id)
        controller.updateContent(noteID: alphaID, content: "# Alpha\n- [x] Done\n- [ ] Pending")
        controller.deleteNote(noteID: alphaID)
        XCTAssertEqual(controller.noteCount, 0)
        controller.undoDelete()
        XCTAssertEqual(controller.document.notes.map(\.id), [alphaID])

        // Pinning opens a floating panel, hides the strip, syncs edits, and persists frame across reload.
        controller.toggleFloating(noteID: alphaID); XCTAssertFalse(controller.isVisible)
        let floating = try XCTUnwrap(controller.floatingWindows[alphaID])
        controller.updateContent(noteID: alphaID, content: "# Alpha\n- [x] Done\n- [x] Pending")
        XCTAssertEqual(floating.model.note.todoProgress, StickyTodoProgress(completed: 2, total: 2))

        let movedRect = NSRect(x: screen.visibleFrame.minX + 140, y: screen.visibleFrame.minY + 160, width: 320, height: 300)
        floating.panel.setFrame(movedRect, display: true)
        controller.setEnabled(false, style: style, cardSize: .standard); await controller.flush()

        let reloaded = StickiesController(url: url); reloaded.setEnabled(false, style: style, cardSize: .standard); await reloaded.loadNow()
        XCTAssertTrue(reloaded.floatingWindows.isEmpty)
        XCTAssertEqual(reloaded.document.notes[0].floatingFrame,
                       StickyWindowFrame(StickyFloatingWindowController.clampedFrame(movedRect, on: NSScreen.screens)))
        reloaded.setEnabled(true, style: style, cardSize: .standard); XCTAssertNotNil(reloaded.floatingWindows[alphaID])
        reloaded.dockNote(noteID: alphaID); XCTAssertNil(reloaded.floatingWindows[alphaID]); XCTAssertNil(reloaded.document.notes[0].floatingFrame)
    }

    @MainActor
    func testTabCanRecolorStickyWithoutHover() async throws {
        _ = NSApplication.shared
        try XCTSkipUnless(NSApp.isFullKeyboardAccessEnabled, "Enable Keyboard navigation to Tab through buttons")
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("stickies.json")
        let note = StickyNote(content: "One", color: .pink)
        try StickyNotesDocument(notes: [note]).encode().write(to: url, options: .atomic)
        let controller = StickiesController(url: url)
        await controller.loadNow()
        defer { controller.hide(animated: false) }
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY, width: 32, height: 32)
        controller.toggle(at: anchor, on: screen, style: TaskbarStyle(), cardSize: .standard)
        let panel = try XCTUnwrap(controller.panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        // Search, New Sticky, then the first color.
        for _ in 0..<3 {
            panel.selectNextKeyView(nil)
            await Task.yield()
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        panel.sendEvent(space)
        let deadline = CACurrentMediaTime() + 2
        while controller.document.notes.first?.color == .pink && CACurrentMediaTime() < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        await controller.flush()
        XCTAssertEqual(controller.document.notes.first?.color, .yellow)
    }

    @MainActor
    func testOpeningLeavesFocusOnPanelAndResizingPreservesEditorSelection() async throws {
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("stickies.json")
        let notes = [StickyNote(content: "One"), StickyNote(content: "Two")]
        try StickyNotesDocument(notes: notes).encode().write(to: url, options: .atomic)
        let controller = StickiesController(url: url)
        await controller.loadNow()
        defer { controller.hide(animated: false) }
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.frame.midX, y: screen.frame.minY, width: 32, height: 32)
        controller.toggle(at: anchor, on: screen, style: TaskbarStyle(), cardSize: .standard)
        let panel = try XCTUnwrap(controller.panel)
        let chrome = try XCTUnwrap(panel.contentView as? StickiesChrome)
        chrome.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.firstResponder === panel)
        let firstID = "sticky-editor-\(notes[0].id.uuidString)"
        let editor = try XCTUnwrap(findView(firstID, in: chrome) as? StickyMarkdownTextView)
        XCTAssertTrue(panel.makeFirstResponder(editor))
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        let initialHeight = panel.frame.height
        controller.previewCardHeight(221)
        controller.commitCardHeight(221)
        chrome.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(panel.frame.height, initialHeight)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), selection)
        await controller.flush()
    }

    @MainActor
    func testStickiesNativeKeyEquivalentsPreserveActionsAndAvoidMainMenuSideEffects() throws {
        _ = NSApplication.shared
        let originalMainMenu = NSApp.mainMenu

        let panel = StickiesPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.allowKeyFocus = true
        let textView = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 200))
        textView.allowsUndo = true
        panel.contentView = textView
        panel.makeKeyAndOrderFront(nil)
        defer {
            panel.makeFirstResponder(nil)
            panel.orderOut(nil)
            panel.contentView = nil
        }

        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags, _ chars: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            ))
        }

        XCTAssertTrue(panel.makeFirstResponder(textView))
        textView.string = "word"
        textView.setSelectedRange(NSRange(location: 0, length: 4))

        XCTAssertTrue(panel.performKeyEquivalent(with: try key(11, [.command], "b")))
        XCTAssertEqual(textView.string, "**word**")
        // Strip sticky without onCloseFloating does not consume Cmd+W.
        XCTAssertFalse(panel.performKeyEquivalent(with: try key(13, [.command], "w")))

        // Standard editing (Select All, Undo, Redo) works inside a non-activating panel.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(0, [.command], "a")))
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: (textView.string as NSString).length))
        textView.undoManager?.removeAllActions()
        textView.insertText("edit", replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))
        XCTAssertEqual(textView.string, "edit")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(6, [.command], "z")))
        XCTAssertEqual(textView.string, "**word**")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(6, [.command, .shift], "Z")))
        XCTAssertEqual(textView.string, "edit")

        XCTAssertTrue(NSApp.mainMenu === originalMainMenu)
    }
}
