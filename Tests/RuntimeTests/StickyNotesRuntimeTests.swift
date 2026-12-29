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
    func testCreateUndoDeleteSearchFilteringAndFloatingWindowLifecycle() async throws {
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
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(findView("stickies-search-input", in: controller.panel?.contentView))

        controller.createNewNote()
        let alphaID = controller.document.notes[0].id, betaID = controller.document.notes[1].id
        controller.updateContent(noteID: alphaID, content: "# Alpha\n- [x] Done\n- [ ] Pending")
        controller.updateContent(noteID: betaID, content: "# Beta\nGroceries")
        controller.adjustFontSize(noteID: alphaID, delta: 2); XCTAssertEqual(controller.document.notes[0].fontSize, 15)
        controller.resetFontSize(noteID: alphaID); XCTAssertNil(controller.document.notes[0].fontSize)
        controller.reorderNote(noteID: betaID, toIndex: 0)
        XCTAssertEqual(controller.document.notes.map(\.id), [betaID, alphaID])
        controller.reorderNote(noteID: alphaID, toIndex: 0)

        let chrome = try XCTUnwrap(controller.panel?.contentView as? StickiesChrome)
        controller.openSearch()
        let search = try XCTUnwrap(controller.panel?.searchField)
        XCTAssertNotNil(search.currentEditor())
        controller.updateSearchQuery("  GROCERIES ")
        XCTAssertEqual(chrome.model.visibleCards.map(\.id), [betaID])
        controller.updateSearchQuery("alpha")
        controller.updateContent(noteID: betaID, content: "# **Al**pha")
        XCTAssertEqual(chrome.model.visibleCards.map(\.id), [alphaID, betaID])
        controller.updateContent(noteID: betaID, content: "# Beta")
        XCTAssertEqual(chrome.model.visibleCards.map(\.id), [alphaID])
        controller.createNewNote()
        let thirdID = controller.document.notes[2].id
        XCTAssertFalse(chrome.model.isSearchActive)
        controller.updateContent(noteID: thirdID, content: "Temp note")
        controller.deleteNote(noteID: thirdID); XCTAssertEqual(controller.noteCount, 2)
        controller.undoDelete(); XCTAssertEqual(controller.noteCount, 3)
        controller.deleteNote(noteID: thirdID)

        // Pinning opens a floating panel, hides the strip, syncs edits, and persists frame across reload.
        controller.toggleFloating(noteID: alphaID); XCTAssertFalse(controller.isVisible)
        let floating = try XCTUnwrap(controller.floatingWindows[alphaID])
        XCTAssertEqual(floating.panel.level, .floating)
        XCTAssertTrue(floating.panel.collectionBehavior.contains(.canJoinAllSpaces))
        controller.updateContent(noteID: alphaID, content: "# Alpha\n- [x] Done\n- [x] Pending")
        XCTAssertEqual(floating.model.note.todoProgress, StickyTodoProgress(completed: 2, total: 2))
        controller.updateColor(noteID: alphaID, color: .cyan); XCTAssertEqual(floating.model.note.color, .cyan)

        let movedRect = NSRect(x: screen.visibleFrame.minX + 140, y: screen.visibleFrame.minY + 160, width: 320, height: 300)
        floating.panel.setFrame(movedRect, display: true)
        controller.setEnabled(false, style: style, cardSize: .standard); await controller.flush()

        let reloaded = StickiesController(url: url); reloaded.setEnabled(false, style: style, cardSize: .standard); await reloaded.loadNow()
        XCTAssertTrue(reloaded.floatingWindows.isEmpty)
        XCTAssertEqual(reloaded.document.notes[0].floatingFrame,
                       StickyWindowFrame(StickyFloatingWindowController.clampedFrame(movedRect, on: NSScreen.screens)))
        reloaded.setEnabled(true, style: style, cardSize: .standard); XCTAssertNotNil(reloaded.floatingWindows[alphaID])
        reloaded.dockNote(noteID: alphaID); XCTAssertNil(reloaded.floatingWindows[alphaID]); XCTAssertNil(reloaded.document.notes[0].floatingFrame)

        reloaded.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        let reloadedChrome = try XCTUnwrap(reloaded.panel?.contentView as? StickiesChrome)
        reloaded.openSearch(); reloaded.deleteNote(noteID: betaID); XCTAssertFalse(reloadedChrome.model.isSearchActive)
        reloaded.pointerEvent(.leftMouseDown, at: NSPoint(x: screen.frame.maxX - 5, y: screen.frame.maxY - 5), overButton: false, trackingMenu: false, hideDelay: 0.1)
        XCTAssertFalse(reloaded.isVisible); await reloaded.flush()
    }

    @MainActor
    func testResizeAndDragPreserveEditorAndCommitCardOrder() async throws {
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
        let firstID = "sticky-editor-\(notes[0].id.uuidString)"
        let editor = try XCTUnwrap(findView(firstID, in: chrome) as? StickyMarkdownTextView)
        XCTAssertTrue(panel.makeFirstResponder(editor))
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        controller.previewCardHeight(221)
        controller.commitCardHeight(221)
        chrome.layoutSubtreeIfNeeded()
        let first = try XCTUnwrap(editor.enclosingScrollView)
        XCTAssertEqual(first.frame.height, 221)
        XCTAssertTrue(panel.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), selection)

        let second = try XCTUnwrap(findView("sticky-editor-\(notes[1].id.uuidString)", in: chrome)?.enclosingScrollView)
        func header(_ scroll: NSScrollView) -> NSPoint {
            let rect = scroll.convert(scroll.bounds, to: nil)
            return NSPoint(x: rect.midX, y: rect.maxY + StickyStripLayout.titleBarHeight / 2)
        }
        let start = header(first), end = header(second)
        controller.updateMousePassthrough(at: panel.convertPoint(toScreen: start))
        for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.sendEvent(event)
            chrome.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(controller.document.notes.map(\.id), [notes[1].id, notes[0].id])
        let deadline = CACurrentMediaTime() + 2
        while (header(first) != end || header(second) != start) && CACurrentMediaTime() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(header(first), end)
        XCTAssertEqual(header(second), start)
        XCTAssertTrue(findView(firstID, in: chrome) === editor)
        await controller.flush()
    }

    @MainActor
    func testQuoteBarContinuesAcrossPartialRedraws() throws {
        _ = NSApplication.shared
        let editor = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 248, height: 300))
        editor.updateExternalText(String(repeating: "> One\n", count: 40) + "Plain\n> Two")
        let bars = editor.blockquoteBarRects(in: NSRect(x: 0, y: 0, width: 248, height: 1500))
        XCTAssertEqual(bars.count, 2)
        let middle = try XCTUnwrap(bars.first).insetBy(dx: 0, dy: 100)
        let dirty = NSRect(x: 0, y: middle.minY, width: 248, height: middle.height)
        let section = try XCTUnwrap(editor.blockquoteBarRects(in: dirty).first)
        XCTAssertLessThan(section.minY, dirty.minY)
        XCTAssertGreaterThan(section.maxY, dirty.maxY)
    }

    @MainActor
    func testMarkdownLivePreviewIncrementalRestyleParityAndFallbackGlyphLayout() throws {
        _ = NSApplication.shared
        let panel = StickiesPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 240), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let refPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 240), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.allowKeyFocus = true
        let edited = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 220))
        let reference = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 220))
        let otherField = NSTextField(frame: NSRect(x: 0, y: 220, width: 100, height: 20))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 240))
        container.addSubview(edited); container.addSubview(otherField)
        let editedDelegate = StickyLayoutManagerDelegate(), refDelegate = StickyLayoutManagerDelegate()
        edited.layoutManager?.delegate = editedDelegate; reference.layoutManager?.delegate = refDelegate
        panel.contentView = container; refPanel.contentView = reference
        panel.makeKeyAndOrderFront(nil); refPanel.orderFront(nil)
        defer {
            panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil
            refPanel.makeFirstResponder(nil); refPanel.orderOut(nil); refPanel.contentView = nil
        }

        // Live preview hides inactive markers and reveals the active caret line.
        edited.string = "**bold**\n_italic_\n1. item"; edited.applyMarkdownStyling()
        let storage = try XCTUnwrap(edited.textStorage)
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 9, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 18, effectiveRange: nil))
        XCTAssertTrue(panel.makeFirstResponder(edited)); edited.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertNil(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 0, effectiveRange: nil))
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 9, effectiveRange: nil) as? Bool, true)
        XCTAssertTrue(panel.makeFirstResponder(otherField))
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 0, effectiveRange: nil) as? Bool, true)

        // Incremental edits and cursor switches match a fresh full restyle.
        XCTAssertTrue(panel.makeFirstResponder(edited))
        edited.string = "Plain first line\nSecond plain line"; edited.applyMarkdownStyling()
        edited.setSelectedRange(NSRange(location: 0, length: 0))
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "# "); edited.didChangeText()
        let tail = (edited.string as NSString).length
        edited.setSelectedRange(NSRange(location: tail, length: 0))
        storage.replaceCharacters(in: NSRange(location: tail, length: 0), with: "\n- [ ] call https://example.com\n> **bold** ~~strike~~"); edited.didChangeText()
        let sep = (edited.string as NSString).range(of: "\nSecond").location
        storage.replaceCharacters(in: NSRange(location: sep, length: 1), with: " "); edited.didChangeText()
        edited.setSelectedRange(NSRange(location: (edited.string as NSString).length, length: 0))

        reference.updateExternalText(edited.string); XCTAssertTrue(refPanel.makeFirstResponder(reference))
        reference.setSelectedRange(edited.selectedRange()); reference.applyMarkdownStyling()
        let keys: [NSAttributedString.Key] = [
            .font, .foregroundColor, .paragraphStyle, .strikethroughStyle,
            StickyMarkdownTextView.linkAttributeKey, StickyMarkdownTextView.checkboxAttributeKey,
            StickyMarkdownTextView.blockquoteAttributeKey, StickyMarkdownTextView.hiddenSyntaxAttributeKey,
        ]
        func assertMatch(_ phase: String) throws {
            let refStorage = try XCTUnwrap(reference.textStorage)
            XCTAssertEqual(storage.length, refStorage.length, phase)
            for idx in 0..<storage.length {
                let lhs = storage.attributes(at: idx, effectiveRange: nil), rhs = refStorage.attributes(at: idx, effectiveRange: nil)
                for key in keys { XCTAssertEqual(lhs[key] as? NSObject, rhs[key] as? NSObject, "\(phase): \(key.rawValue) at \(idx)") }
            }
        }
        try assertMatch("focused")
        panel.makeFirstResponder(nil); refPanel.makeFirstResponder(nil)
        try assertMatch("unfocused")

        // Fallback font layout for CJK, accents, and symbols across direct insert and IME commit.
        edited.isRichText = false; edited.string = ""; edited.applyMarkdownStyling()
        XCTAssertTrue(panel.makeFirstResponder(edited))
        let layout = try XCTUnwrap(edited.layoutManager), text = "验收笔记 · Tahoe\nCafé ☀"
        func checkFallback() throws {
            edited.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            layout.ensureLayout(for: try XCTUnwrap(edited.textContainer))
            XCTAssertEqual(edited.string, text)
            for idx in [0, 1, 2, 3, text.utf16.count - 1] { XCTAssertNotEqual(layout.glyph(at: layout.glyphIndexForCharacter(at: idx)), 0) }
        }
        try checkFallback()
        edited.selectAll(nil)
        edited.setMarkedText("yanshou", selectedRange: NSRange(location: 7, length: 0), replacementRange: edited.selectedRange())
        try checkFallback()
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
        let searchField = NSTextField(frame: NSRect(x: 0, y: 205, width: 200, height: 24))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 240))
        container.addSubview(textView)
        container.addSubview(searchField)
        panel.contentView = container
        panel.makeKeyAndOrderFront(nil)
        defer {
            panel.makeFirstResponder(nil)
            panel.orderOut(nil)
            panel.contentView = nil
        }

        var searchCalls = 0, newCalls = 0, fontResets = 0, closeFloatingCalls = 0
        var fontDelta = 0.0
        panel.onOpenSearch = { searchCalls += 1 }
        panel.onCreateNew = { newCalls += 1 }
        textView.onOpenSearch = { searchCalls += 1 }
        textView.onCreateNew = { newCalls += 1 }
        textView.onAdjustFontSize = { fontDelta += $0 }
        textView.onResetFontSize = { fontResets += 1 }

        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags, _ chars: String, _ ign: String? = nil) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: ign ?? chars, isARepeat: false, keyCode: code
            ))
        }

        XCTAssertTrue(panel.makeFirstResponder(textView))
        textView.string = "word"
        textView.setSelectedRange(NSRange(location: 0, length: 4))

        // Formatting, Caps Lock, AZERTY shifted Cmd+0, and non-US keyCode character commands work natively.
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(11, [.command], "b")))
        XCTAssertEqual(textView.string, "**word**")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(7, [.command, .shift], "X")))
        XCTAssertEqual(textView.string, "**~~word~~**")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(14, [.command, .capsLock], "f", "F")))
        XCTAssertEqual(searchCalls, 1)
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(45, [.command], "n")))
        XCTAssertEqual(newCalls, 1)
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(24, [.command, .shift], "+")))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(27, [.command], "-")))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(29, [.command, .shift], "0")))
        XCTAssertEqual(fontDelta, 0)
        XCTAssertEqual(fontResets, 1)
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
        XCTAssertEqual(textView.string, "**~~word~~**")
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(6, [.command, .shift], "Z")))
        XCTAssertEqual(textView.string, "edit")

        // Search field editor gets standard Select All via StickiesPanel without activating NSApp.
        searchField.stringValue = "query"
        XCTAssertTrue(panel.makeFirstResponder(searchField))
        let searchEditor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        searchEditor.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(panel.performKeyEquivalent(with: try key(0, [.command], "a")))
        XCTAssertEqual(searchEditor.selectedRange(), NSRange(location: 0, length: 5))

        // Floating panel handles Cmd+W across Caps Lock and non-US keyCodes (e.g. AZERTY keyCode 6 = "w").
        let floating = StickyFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        floating.onCloseFloating = { closeFloatingCalls += 1 }
        XCTAssertTrue(floating.performKeyEquivalent(with: try key(6, [.command, .capsLock], "w", "W")))
        XCTAssertEqual(closeFloatingCalls, 1)
        XCTAssertTrue(NSApp.mainMenu === originalMainMenu)
    }
}
