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
        XCTAssertTrue(settings.stickiesEnabled)
        XCTAssertEqual(settings.stickiesCardSize, .standard)
        XCTAssertNil(settings.stickiesCardHeight)

        settings.stickiesEnabled = false
        settings.stickiesCardSize = .large
        settings.stickiesCardHeight = 999

        let reloaded = Settings(suite: suite)
        XCTAssertFalse(reloaded.stickiesEnabled)
        XCTAssertEqual(reloaded.stickiesCardSize, .large)
        XCTAssertEqual(reloaded.stickiesCardHeight, Double(StickyStripLayout.cardHeightRange.upperBound))

        reloaded.stickiesCardSize = .compact
        XCTAssertNil(reloaded.stickiesCardHeight)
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
        controller.adjustFontSize(noteID: firstID, delta: 2)
        XCTAssertEqual(controller.document.notes[0].fontSize, 15)
        controller.adjustFontSize(noteID: firstID, delta: 50)
        XCTAssertEqual(controller.document.notes[0].fontSize, StickyNote.fontSizeRange.upperBound)
        controller.resetFontSize(noteID: firstID)
        XCTAssertNil(controller.document.notes[0].fontSize)
        controller.adjustFontSize(noteID: firstID, delta: -2)
        XCTAssertEqual(controller.document.notes[0].fontSize, 11)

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

    @MainActor
    func testLivePreviewHidesInactiveLineMarkersAndRevealsActiveLine() {
        _ = NSApplication.shared
        let panel = StickiesPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.allowKeyFocus = true
        let textView = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let otherField = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 264))
        container.addSubview(textView)
        container.addSubview(otherField)
        let delegate = StickyLayoutManagerDelegate()
        textView.layoutManager?.delegate = delegate
        panel.contentView = container
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
        defer { panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil }

        textView.string = "**bold**\n_italic_\n1. item"
        textView.applyMarkdownStyling()

        let storage = textView.textStorage!
        // Unfocused: both line 1 '**' and line 2 '_' are hidden, while list prefix '1. ' stays visible.
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 9, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 18, effectiveRange: nil))

        // Focus line 1: line 1 '**' becomes revealed, line 2 '_' remains hidden.
        XCTAssertTrue(panel.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertNil(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 0, effectiveRange: nil))
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 9, effectiveRange: nil) as? Bool, true)

        // Move caret to line 2: line 1 '**' hides again and line 2 '_' reveals.
        textView.setSelectedRange(NSRange(location: 11, length: 0))
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 9, effectiveRange: nil))

        // Transferring focus away hides line 2 '_' immediately during resignFirstResponder.
        XCTAssertTrue(panel.makeFirstResponder(otherField))
        XCTAssertEqual(storage.attribute(StickyMarkdownTextView.hiddenSyntaxAttributeKey, at: 9, effectiveRange: nil) as? Bool, true)
    }

    @MainActor
    func testBlockquoteDrawsContinuousBarAcrossWrappedAndConsecutiveLines() throws {
        _ = NSApplication.shared
        let textView = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 180, height: 400))
        let delegate = StickyLayoutManagerDelegate()
        textView.layoutManager?.delegate = delegate

        textView.string = "> First quote paragraph that wraps across multiple visual lines in narrow sticky width.\n>\n> Second consecutive quote line.\n\n> Separate quote block."
        textView.applyMarkdownStyling(forceInactive: true)

        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let textContainer = try XCTUnwrap(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)

        let bars = textView.blockquoteBarRects(in: textView.bounds)
        XCTAssertEqual(bars.count, 2)

        let firstLineRect = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        XCTAssertGreaterThan(bars[0].height, firstLineRect.height * 3)

        // Redrawing only a middle strip of the first block still produces the complete unified bar.
        let midStrip = NSRect(x: 0, y: bars[0].midY - 2, width: textView.bounds.width, height: 4)
        let partialBars = textView.blockquoteBarRects(in: midStrip)
        XCTAssertEqual(partialBars.count, 1)
        XCTAssertEqual(partialBars[0], bars[0])
    }

    @MainActor
    func testControllerSearchFilteringAndFloatingWindowLifecycle() async throws {
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")

        let controller = StickiesController(url: url)
        await controller.loadNow()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY, width: 32, height: 32)
        let style = TaskbarStyle()

        func findView(withIdentifier id: String, in root: NSView?) -> NSView? {
            guard let root else { return nil }
            if root.accessibilityIdentifier() == id { return root }
            for child in root.subviews {
                if let match = findView(withIdentifier: id, in: child) { return match }
            }
            return nil
        }

        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        controller.createNewNote()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(findView(withIdentifier: "stickies-search-toggle", in: controller.panel?.contentView),
                     "Search icon stays hidden when only one sticky exists")

        controller.createNewNote()
        let alphaID = controller.document.notes[0].id
        let betaID = controller.document.notes[1].id
        controller.updateContent(noteID: alphaID, content: "# Alpha\n- [x] Done\n- [ ] Pending")
        controller.updateContent(noteID: betaID, content: "# Beta\nGroceries")

        try await Task.sleep(for: .milliseconds(350))
        let stripPanel = try XCTUnwrap(controller.panel)
        let toggle = try XCTUnwrap(findView(withIdentifier: "stickies-search-toggle", in: stripPanel.contentView))
        let contentView = try XCTUnwrap(stripPanel.contentView)
        let toggleFrame = toggle.convert(toggle.bounds, to: contentView)
        XCTAssertLessThan(toggleFrame.midX, contentView.bounds.midX, "Search icon sits on top-left")

        // Open search while editing Alpha: panel height stays fixed, pill expands via CA, focus leaves Alpha, and create dismisses filter.
        let frameBeforeSearch = stripPanel.frame
        let alphaEditor = findView(withIdentifier: "sticky-editor-\(alphaID.uuidString)", in: stripPanel.contentView)
        stripPanel.makeFirstResponder(alphaEditor)
        controller.openSearch()
        XCTAssertEqual(stripPanel.frame, frameBeforeSearch, "Expanding search pill must not change panel frame height")
        contentView.layoutSubtreeIfNeeded()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pillSublayers = toggle.superview?.layer?.sublayers ?? []
            XCTAssertTrue(pillSublayers.contains { $0.animation(forKey: "stickies-search-width") != nil })
        }
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNotNil(findView(withIdentifier: "stickies-search-input", in: stripPanel.contentView))
        XCTAssertFalse(stripPanel.firstResponder === alphaEditor)

        controller.updateSearchQuery("alpha")
        controller.createNewNote()
        XCTAssertEqual(controller.noteCount, 3)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNil(findView(withIdentifier: "stickies-search-input", in: stripPanel.contentView))
        XCTAssertNotNil(findView(withIdentifier: "sticky-editor-\(controller.document.notes[2].id.uuidString)", in: stripPanel.contentView))

        // Liquid Glass mode hides the Normal CALayer pill while preserving hit-testing, crisp glyph contrast, and search controls.
        controller.applyStyle(TaskbarStyle(renderingMode: .liquidGlass), cardSize: .standard)
        try await Task.sleep(for: .milliseconds(80))
        contentView.layoutSubtreeIfNeeded()
        let glassToggle = try XCTUnwrap(findView(withIdentifier: "stickies-search-toggle", in: stripPanel.contentView) as? NSButton)
        let searchControl = try XCTUnwrap(glassToggle.superview)
        XCTAssertEqual(glassToggle.contentTintColor?.alphaComponent ?? 0, 1.0, accuracy: 0.01,
                       "Liquid Glass magnifying glass icon should use crisp full-contrast tint")
        let collapsedToggleCenter = glassToggle.convert(NSPoint(x: glassToggle.bounds.midX, y: glassToggle.bounds.midY), to: contentView)
        XCTAssertTrue(contentView.hitTest(collapsedToggleCenter) === glassToggle,
                      "Collapsed Liquid Glass search button must receive hits through panel contentView")
        let expandedRegionPoint = NSPoint(x: StickyStripLayout.topBarHeight + 24, y: StickyStripLayout.topBarHeight / 2)
        let expandedPointInContent = searchControl.convert(expandedRegionPoint, to: contentView)
        let collapsedOutsideHit = contentView.hitTest(expandedPointInContent)
        XCTAssertFalse(collapsedOutsideHit === searchControl || collapsedOutsideHit?.isDescendant(of: searchControl) == true,
                       "Collapsed Liquid Glass search pill must not steal hits outside the circular button")
        XCTAssertTrue((searchControl.layer?.sublayers ?? []).contains(where: \.isHidden),
                      "Liquid Glass search pill hides the Normal-mode CALayer backing")
        controller.openSearch()
        try await Task.sleep(for: .milliseconds(280))
        let glassSearchInput = try XCTUnwrap(findView(withIdentifier: "stickies-search-input", in: stripPanel.contentView))
        XCTAssertNotNil(findView(withIdentifier: "stickies-search-clear", in: stripPanel.contentView))
        let expandedHit = contentView.hitTest(expandedPointInContent)
        XCTAssertTrue(expandedHit === searchControl || expandedHit?.isDescendant(of: searchControl) == true,
                      "Expanded Liquid Glass search pill accepts hits across its expanded width")
        XCTAssertTrue((stripPanel.firstResponder as? NSView)?.isDescendant(of: glassSearchInput) == true || stripPanel.firstResponder === glassSearchInput)
        controller.closeSearch()
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertNil(findView(withIdentifier: "stickies-search-input", in: stripPanel.contentView))
        controller.applyStyle(style, cardSize: .standard)

        // Pinning Alpha opens the floating window and hides the large strip panel.
        controller.toggleFloating(noteID: alphaID)
        XCTAssertFalse(controller.isVisible)
        let floating = try XCTUnwrap(controller.floatingWindows[alphaID])
        XCTAssertEqual(floating.panel.level, .floating)
        XCTAssertTrue(floating.panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertNotNil(controller.document.notes[0].floatingFrame)

        controller.updateContent(noteID: alphaID, content: "# Alpha\n- [x] Done\n- [x] Pending")
        XCTAssertEqual(floating.model.note.todoProgress, StickyTodoProgress(completed: 2, total: 2))
        controller.updateColor(noteID: alphaID, color: .cyan)
        XCTAssertEqual(floating.model.note.color, .cyan)
        controller.adjustFontSize(noteID: alphaID, delta: 3)
        XCTAssertEqual(floating.model.note.fontSize, 16)

        // Command-N inside a floating note creates and focuses a new floating sticky.
        floating.model.onCreateNew?()
        XCTAssertEqual(controller.noteCount, 4)
        let fourthID = controller.document.notes[3].id
        XCTAssertNotNil(controller.floatingWindows[fourthID])

        // Reopening the strip and unpinning from inside keeps the strip open while closing the floating window.
        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        XCTAssertTrue(controller.isVisible)
        controller.toggleFloating(noteID: alphaID)
        XCTAssertTrue(controller.isVisible)
        XCTAssertNil(controller.floatingWindows[alphaID])
        XCTAssertNil(controller.document.notes[0].floatingFrame)

        controller.toggleFloating(noteID: alphaID)
        XCTAssertFalse(controller.isVisible)
        let activeFloating = try XCTUnwrap(controller.floatingWindows[alphaID])

        let movedRect = NSRect(x: screen.visibleFrame.minX + 120, y: screen.visibleFrame.minY + 140, width: 310, height: 290)
        activeFloating.panel.setFrame(movedRect, display: true)
        await controller.flush()
        let expectedMovedFrame = StickyWindowFrame(StickyFloatingWindowController.clampedFrame(movedRect, on: NSScreen.screens))
        XCTAssertEqual(controller.document.notes[0].floatingFrame, expectedMovedFrame)

        let secondMovedRect = NSRect(x: screen.visibleFrame.minX + 160, y: screen.visibleFrame.minY + 180, width: 324, height: 304)
        activeFloating.panel.setFrame(secondMovedRect, display: true)
        controller.setEnabled(false, style: style, cardSize: .standard)
        await controller.flush()

        let reloaded = StickiesController(url: url)
        reloaded.setEnabled(false, style: style, cardSize: .standard)
        await reloaded.loadNow()
        XCTAssertTrue(reloaded.floatingWindows.isEmpty)
        XCTAssertEqual(reloaded.document.notes[0].floatingFrame,
                       StickyWindowFrame(StickyFloatingWindowController.clampedFrame(secondMovedRect, on: NSScreen.screens)))

        reloaded.setEnabled(true, style: style, cardSize: .standard)
        XCTAssertNotNil(reloaded.floatingWindows[alphaID])

        reloaded.dockNote(noteID: alphaID)
        XCTAssertNil(reloaded.floatingWindows[alphaID])
        XCTAssertNil(reloaded.document.notes[0].floatingFrame)

        reloaded.deleteNote(noteID: alphaID)
        reloaded.undoDelete()
        XCTAssertEqual(reloaded.noteCount, 4)
        reloaded.dockNote(noteID: fourthID)
        reloaded.deleteNote(noteID: fourthID)
        await reloaded.flush()
        controller.hide(animated: false)
    }

    @MainActor
    func testMarkdownTextViewDesiredCursorStates() throws {
        let textView = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 140))
        textView.updateStyle(palette: StickyColorPalette.palette(for: .yellow, dark: false), fontSize: 13)
        textView.string = "- [ ] Check item\nPlain text line\nhttps://example.com"
        textView.applyMarkdownStyling(forceInactive: true)

        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let textContainer = try XCTUnwrap(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)

        func centerPoint(ofUTF16Offset offset: Int) -> NSPoint {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: offset)
            let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
            return NSPoint(
                x: textView.textContainerOrigin.x + rect.midX,
                y: textView.textContainerOrigin.y + rect.midY
            )
        }

        let ns = textView.string as NSString
        let checkboxPoint = centerPoint(ofUTF16Offset: 2)
        let plainOffset = ns.range(of: "Plain").location
        let plainPoint = centerPoint(ofUTF16Offset: plainOffset)
        let linkOffset = ns.range(of: "https://example.com").location + 2
        let linkPoint = centerPoint(ofUTF16Offset: linkOffset)

        textView.isLockedOpen = false
        XCTAssertEqual(textView.desiredCursor(at: plainPoint, modifierFlags: []), .iBeam)
        XCTAssertEqual(textView.desiredCursor(at: checkboxPoint, modifierFlags: []), .pointingHand)
        XCTAssertEqual(textView.desiredCursor(at: linkPoint, modifierFlags: []), .pointingHand)

        textView.isLockedOpen = true
        XCTAssertEqual(textView.desiredCursor(at: plainPoint, modifierFlags: []), .iBeam)
        XCTAssertEqual(textView.desiredCursor(at: checkboxPoint, modifierFlags: []), .pointingHand)
        XCTAssertEqual(textView.desiredCursor(at: linkPoint, modifierFlags: []), .iBeam)
        XCTAssertEqual(textView.desiredCursor(at: linkPoint, modifierFlags: [.command]), .pointingHand)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        textView.allowsUndo = true
        window.contentView = textView
        window.makeFirstResponder(textView)

        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        let longerText = "# Longer heading text with extra words"
        XCTAssertTrue(textView.shouldChangeText(in: fullRange, replacementString: longerText))
        textView.textStorage?.replaceCharacters(in: fullRange, with: longerText)
        textView.didChangeText()
        XCTAssertEqual(textView.undoManager?.canUndo, true)

        textView.updateExternalText("# Short")
        XCTAssertEqual(textView.string, "# Short")
        XCTAssertEqual(textView.undoManager?.canUndo, false)
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "# Short")
    }

    @MainActor
    func testWarmPanelReuseAndSingleNoteModelIsolation() async throws {
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")

        let controller = StickiesController(url: url)
        await controller.loadNow()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY, width: 32, height: 32)
        let style = TaskbarStyle()

        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        controller.createNewNote()
        controller.createNewNote()
        let alphaID = controller.document.notes[0].id
        let betaID = controller.document.notes[1].id

        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(panel.acceptsMouseMovedEvents)

        let chrome = try XCTUnwrap(panel.contentView as? StickiesChrome)
        let betaCardModel = try XCTUnwrap(chrome.model.cardModelsByID[betaID])
        var dataChangedCount = 0
        controller.onDataChanged = { dataChangedCount += 1 }

        controller.updateContent(noteID: alphaID, content: "Updated Alpha")
        XCTAssertEqual(chrome.model.cardModelsByID[alphaID]?.note.content, "Updated Alpha")
        XCTAssertTrue(chrome.model.cardModelsByID[betaID] === betaCardModel)
        XCTAssertEqual(dataChangedCount, 0)

        controller.toggleFloating(noteID: alphaID)
        let floating = try XCTUnwrap(controller.floatingWindows[alphaID])
        XCTAssertTrue(floating.panel.acceptsMouseMovedEvents)
        controller.dockNote(noteID: alphaID)

        controller.hide(animated: false)
        XCTAssertFalse(controller.isVisible)
        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.panel === panel)

        controller.setEnabled(false, style: style, cardSize: .standard)
        XCTAssertNil(controller.panel)
        controller.setEnabled(true, style: style, cardSize: .standard)

        // Superseding the opening note with Cmd-N during the presentation fade must keep focus on the newer note.
        controller.openLockedAndCreate(at: anchor, on: screen, style: style, cardSize: .standard)
        let firstCreatedID = try XCTUnwrap(controller.document.notes.last?.id)
        controller.createNewNote()
        let newestID = try XCTUnwrap(controller.document.notes.last?.id)
        XCTAssertNotEqual(firstCreatedID, newestID)
        try await Task.sleep(for: .milliseconds(250))
        if let currentPanel = controller.panel, currentPanel.isKeyWindow {
            XCTAssertEqual((currentPanel.firstResponder as? NSView)?.accessibilityIdentifier(),
                           "sticky-editor-\(newestID.uuidString)")
        } else if let currentChrome = controller.panel?.contentView as? StickiesChrome {
            XCTAssertNotEqual(currentChrome.model.focusedNoteID, firstCreatedID)
        }
        controller.hide(animated: false)
        await controller.flush()
    }

    @MainActor
    func testOnDemandEditorScrollersStaySilentUntilScrollAndResetOnHide() async throws {
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")

        let controller = StickiesController(url: url)
        await controller.loadNow()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY, width: 32, height: 32)
        let style = TaskbarStyle()

        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        controller.createNewNote()
        let noteID = try XCTUnwrap(controller.document.notes.first?.id)
        let longText = (1...45).map { "Overflow line \($0)" }.joined(separator: "\n")
        controller.updateContent(noteID: noteID, content: longText)

        try await Task.sleep(for: .milliseconds(250))
        let panel = try XCTUnwrap(controller.panel)
        panel.contentView?.layoutSubtreeIfNeeded()

        func findScrollView(forNoteID id: UUID, in root: NSView?) -> StickyEditorScrollView? {
            guard let root else { return nil }
            let targetID = "sticky-editor-\(id.uuidString)"
            if let sv = root as? StickyEditorScrollView,
               let doc = sv.documentView,
               doc.accessibilityIdentifier() == targetID {
                return sv
            }
            for child in root.subviews {
                if let match = findScrollView(forNoteID: id, in: child) {
                    return match
                }
            }
            return nil
        }

        let scrollView = try XCTUnwrap(findScrollView(forNoteID: noteID, in: panel.contentView))
        panel.contentView?.displayIfNeeded()
        XCTAssertGreaterThan(
            try XCTUnwrap(scrollView.documentView).bounds.height,
            scrollView.contentView.bounds.height + 200
        )
        XCTAssertTrue(scrollView.hasVerticalScroller)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        XCTAssertFalse(scrollView.isScrollerRevealedForSession)
        XCTAssertEqual(scrollView.verticalScroller?.alphaValue, 0)
        scrollView.flashScrollers()
        XCTAssertEqual(scrollView.verticalScroller?.alphaValue, 0)

        let cgDown = try XCTUnwrap(
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -5, wheel2: 0, wheel3: 0)
        )
        scrollView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cgDown)))
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(scrollView.isScrollerRevealedForSession)
        XCTAssertEqual(scrollView.verticalScroller?.alphaValue, 1)
        let knobLayer = try XCTUnwrap(scrollView.verticalScroller?.layer?.sublayers?.last)
        XCTAssertGreaterThan(knobLayer.presentation()?.opacity ?? knobLayer.opacity, 0.5)

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        controller.openSearch()
        controller.updateSearchQuery("Overflow")
        let cgUp = try XCTUnwrap(
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 5, wheel2: 0, wheel3: 0)
        )
        scrollView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cgUp)))
        let chrome = try XCTUnwrap(panel.contentView as? StickiesChrome)
        XCTAssertTrue(chrome.model.outerScrollerVisible)

        controller.hide(animated: false)
        XCTAssertFalse(scrollView.isScrollerRevealedForSession)
        XCTAssertEqual(scrollView.verticalScroller?.alphaValue, 0)
        XCTAssertFalse(chrome.model.outerScrollerVisible)
        await controller.flush()
    }

    func testNewStickyButtonClearsLastCardOnFullAndPartialRows() {
        for (count, width) in [(1, 900), (3, 900), (4, 900), (3, 800)] {
            let layout = StickyStripLayout(noteCount: count, cardSize: .standard, availableWidth: CGFloat(width), availableHeight: 900)
            let grid = StickyGridGeometry(columns: layout.columns, cardWidth: StickyCardSize.standard.cardWidth, cardHeight: layout.rowHeight)
            let button = CGRect(origin: grid.addButtonOrigin(noteCount: count, newRow: layout.addButtonOnNewRow),
                                size: CGSize(width: StickyStripLayout.addButtonWidth, height: grid.cardHeight))
            XCTAssertTrue(CGRect(origin: .zero, size: layout.documentSize).contains(button))
            for index in 0..<count {
                XCTAssertFalse(button.intersects(CGRect(origin: grid.slotOrigin(index: index), size: CGSize(width: grid.cardWidth, height: grid.cardHeight))))
            }
        }
    }

    func testReorderMathDecouplesSourceSlotAndPreventsHysteresisPingPong() {
        // Dragged source card stays anchored at its source slot while bystanders shift around preview target.
        XCTAssertEqual((0..<4).map { StickyGridGeometry.visualSlot(for: $0, sourceIndex: 0, targetIndex: 2) },
                       [0, 0, 1, 3])
        XCTAssertEqual((0..<4).map { StickyGridGeometry.visualSlot(for: $0, sourceIndex: 3, targetIndex: 1) },
                       [0, 2, 3, 3])
        // During post-drop settle after immediate logical reorder, only the dropped card stays at sourceIndex.
        XCTAssertEqual((0..<4).map { StickyGridGeometry.visualSlot(for: $0, sourceIndex: 0, targetIndex: 2, isSettling: true) },
                       [0, 1, 0, 3])
        XCTAssertEqual((0..<4).map { StickyGridGeometry.visualSlot(for: $0, sourceIndex: 3, targetIndex: 1, isSettling: true) },
                       [0, 3, 2, 3])

        let grid = StickyGridGeometry(columns: 4, cardWidth: 244, cardHeight: 290)
        var target = grid.updatedTargetIndex(
            currentTarget: 0,
            sourceIndex: 0,
            translation: CGSize(width: grid.stepWidth * 0.51, height: 0),
            noteCount: 6
        )
        XCTAssertEqual(target, 0)

        target = grid.updatedTargetIndex(
            currentTarget: target,
            sourceIndex: 0,
            translation: CGSize(width: grid.stepWidth * 0.60, height: 0),
            noteCount: 6
        )
        XCTAssertEqual(target, 1)

        // Small backward tremor must not ping-pong back to 0 until crossing 1 - 0.56 = 0.44.
        target = grid.updatedTargetIndex(
            currentTarget: target,
            sourceIndex: 0,
            translation: CGSize(width: grid.stepWidth * 0.48, height: 0),
            noteCount: 6
        )
        XCTAssertEqual(target, 1)

        target = grid.updatedTargetIndex(
            currentTarget: target,
            sourceIndex: 0,
            translation: CGSize(width: grid.stepWidth * 0.38, height: 0),
            noteCount: 6
        )
        XCTAssertEqual(target, 0)

        // Short bottom-row round-trip: row 0 col 3 -> row 1 clamped col 1 (index 5) -> row 0 col 1..3.
        let downTarget = grid.updatedTargetIndex(
            currentTarget: 3,
            sourceIndex: 3,
            translation: CGSize(width: 0, height: grid.stepHeight * 0.65),
            noteCount: 6
        )
        XCTAssertEqual(downTarget, 5)

        let backUpTarget = grid.updatedTargetIndex(
            currentTarget: downTarget,
            sourceIndex: 3,
            translation: CGSize(width: 0, height: 0),
            noteCount: 6
        )
        XCTAssertEqual(backUpTarget, 3)
    }

    @MainActor
    func testStripAndFloatingCoreAnimationLifecycle() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "Motion-mode assertions require normal motion")
        _ = NSApplication.shared
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stickies.json")

        let controller = StickiesController(url: url)
        await controller.loadNow()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY, width: 32, height: 32)
        let style = TaskbarStyle()

        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        controller.createNewNote()
        let noteID = try XCTUnwrap(controller.document.notes.first?.id)
        let panel = try XCTUnwrap(controller.panel)
        let chrome = try XCTUnwrap(panel.contentView as? StickiesChrome)
        let motionLayer = try XCTUnwrap(chrome.subviews.first?.layer)

        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertNotNil(motionLayer.animation(forKey: "stickies-opacity"))
        XCTAssertNotNil(motionLayer.animation(forKey: "stickies-translation-y"))

        try await Task.sleep(for: .milliseconds(250))
        controller.openSearch()
        XCTAssertTrue(chrome.model.isSearchActive)

        // Clicking outside while locked open runs CA fade-out while freezing transient UI until settlement.
        controller.pointerEvent(.leftMouseDown, at: NSPoint(x: screen.frame.maxX - 5, y: screen.frame.maxY - 5),
                                overButton: false, trackingMenu: false, hideDelay: 0.1)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(panel.allowKeyFocus)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertTrue(chrome.model.isSearchActive, "Transient search state stays frozen during CA close")
        XCTAssertNotNil(motionLayer.animation(forKey: "stickies-opacity"))
        XCTAssertNotNil(motionLayer.animation(forKey: "stickies-translation-y"))

        // Key events and key equivalents sent to the closing panel are ignored before first responder resigns.
        if let keyEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ) {
            panel.sendEvent(keyEvent)
        }
        if let cutEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: false,
            keyCode: 7
        ) {
            XCTAssertFalse(panel.performKeyEquivalent(with: cutEvent))
        }
        XCTAssertEqual(controller.document.notes.first?.content, "")

        // Reopening mid-close cancels the pending close order-out, clears stale focus, and reverses into an open animation.
        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(chrome.model.isSearchActive)
        XCTAssertNil(panel.firstResponder as? StickyMarkdownTextView)
        XCTAssertNotNil(motionLayer.animation(forKey: "stickies-opacity"))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(panel.isVisible)

        // Full close (including duplicate hide calls mid-close) settles by ordering out the panel and resetting transient state.
        controller.hide(animated: true)
        controller.hide(animated: true)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.firstResponder as? StickyMarkdownTextView)

        // Interactive pin/unpin animates the floating window via its permanent host layer.
        controller.floatNote(noteID: noteID)
        let floating = try XCTUnwrap(controller.floatingWindows[noteID])
        let floatingLayer = try XCTUnwrap(floating.panel.contentView?.subviews.first?.layer)
        XCTAssertTrue(floating.panel.isVisible)
        XCTAssertNotNil(floatingLayer.animation(forKey: "floating-opacity"))
        XCTAssertNotNil(floatingLayer.animation(forKey: "floating-transform"))
        try await Task.sleep(for: .milliseconds(220))

        controller.dockNote(noteID: noteID)
        XCTAssertNil(controller.floatingWindows[noteID])
        XCTAssertTrue(floating.panel.isVisible)
        XCTAssertNotNil(floatingLayer.animation(forKey: "floating-opacity"))
        XCTAssertNotNil(floatingLayer.animation(forKey: "floating-transform"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(floating.panel.isVisible)

        controller.floatNote(noteID: noteID)
        let nextFloating = try XCTUnwrap(controller.floatingWindows[noteID])
        controller.dockNote(noteID: noteID)
        controller.setEnabled(false, style: style, cardSize: .standard)
        XCTAssertFalse(nextFloating.panel.isVisible)

        // Deleting down to 1 note automatically closes an active filter.
        controller.setEnabled(true, style: style, cardSize: .standard)
        controller.toggle(at: anchor, on: screen, style: style, cardSize: .standard)
        let refreshedChrome = try XCTUnwrap(controller.panel?.contentView as? StickiesChrome)
        controller.createNewNote()
        let secondID = try XCTUnwrap(controller.document.notes.last?.id)
        controller.openSearch()
        XCTAssertTrue(refreshedChrome.model.isSearchActive)
        controller.deleteNote(noteID: secondID)
        XCTAssertFalse(refreshedChrome.model.isSearchActive)
        controller.hide(animated: false)
        await controller.flush()
    }

    @MainActor
    func testFirstEditLaysOutFallbackGlyphs() throws {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 224),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        let editor = StickyMarkdownTextView(frame: panel.contentLayoutRect)
        editor.isRichText = false
        panel.contentView = editor
        editor.applyMarkdownStyling()
        XCTAssertTrue(panel.makeFirstResponder(editor))
        let layout = try XCTUnwrap(editor.layoutManager)
        let text = "验收笔记 · Tahoe\nCafé ☀"
        func checkInsertion() throws {
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            layout.ensureLayout(for: try XCTUnwrap(editor.textContainer))
            XCTAssertEqual(editor.string, text)
            for index in [0, 1, 2, 3, text.utf16.count - 1] {
                XCTAssertNotEqual(layout.glyph(at: layout.glyphIndexForCharacter(at: index)), 0)
            }
        }
        try checkInsertion()
        editor.selectAll(nil)
        editor.setMarkedText("yanshou", selectedRange: NSRange(location: 7, length: 0),
                             replacementRange: editor.selectedRange())
        try checkInsertion()
    }

    @MainActor
    func testIncrementalEditingAndCursorSwitchMatchFreshFullRestyle() {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 220),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        let refPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 220),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 220))
        let refContainer = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 220))
        let edited = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        let reference = StickyMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        container.addSubview(edited)
        refContainer.addSubview(reference)
        let editedLayout = StickyLayoutManagerDelegate()
        let referenceLayout = StickyLayoutManagerDelegate()
        edited.layoutManager?.delegate = editedLayout
        reference.layoutManager?.delegate = referenceLayout
        panel.contentView = container
        refPanel.contentView = refContainer
        panel.makeKeyAndOrderFront(nil)
        refPanel.orderFront(nil)
        defer {
            panel.makeFirstResponder(nil); panel.orderOut(nil); panel.contentView = nil
            refPanel.makeFirstResponder(nil); refPanel.orderOut(nil); refPanel.contentView = nil
        }

        // Start on plain note: desiredCursor skips attribute scan (!hasInteractiveSpans).
        edited.string = "Plain first line\nSecond plain line"
        edited.applyMarkdownStyling()
        XCTAssertEqual(edited.desiredCursor(at: NSPoint(x: 12, y: 10), modifierFlags: []), .iBeam)

        // Transition into rich markdown via incremental edits + caret switches.
        XCTAssertTrue(panel.makeFirstResponder(edited))
        edited.setSelectedRange(NSRange(location: 0, length: 0))
        let storage = edited.textStorage!
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "# ")
        edited.didChangeText()

        let tailLoc = (edited.string as NSString).length
        edited.setSelectedRange(NSRange(location: tailLoc, length: 0))
        storage.replaceCharacters(in: NSRange(location: tailLoc, length: 0), with: "\n- [ ] call https://example.com\n> **bold** ~~strike~~")
        edited.didChangeText()
        edited.setSelectedRange(NSRange(location: 2, length: 0))

        // Delete newline in middle and move cursor to last line.
        let nsBefore = edited.string as NSString
        let sepLoc = nsBefore.range(of: "\nSecond").location
        storage.replaceCharacters(in: NSRange(location: sepLoc, length: 1), with: " ")
        edited.didChangeText()
        let endLoc = (edited.string as NSString).length
        edited.setSelectedRange(NSRange(location: endLoc, length: 0))

        // Compare focused active-line attributes against a fresh full-restyle view.
        reference.updateExternalText(edited.string)
        XCTAssertTrue(refPanel.isVisible)
        XCTAssertTrue(refPanel.makeFirstResponder(reference))
        reference.setSelectedRange(edited.selectedRange())
        reference.applyMarkdownStyling()

        let keys: [NSAttributedString.Key] = [
            .font, .foregroundColor, .paragraphStyle, .strikethroughStyle,
            StickyMarkdownTextView.linkAttributeKey,
            StickyMarkdownTextView.checkboxAttributeKey,
            StickyMarkdownTextView.blockquoteAttributeKey,
            StickyMarkdownTextView.hiddenSyntaxAttributeKey,
        ]
        func assertAttributesMatch(phase: String) {
            let len = (edited.string as NSString).length
            let refStorage = reference.textStorage!
            XCTAssertEqual(storage.length, refStorage.length, phase)
            for idx in 0..<len {
                let eAttrs = storage.attributes(at: idx, effectiveRange: nil)
                let rAttrs = refStorage.attributes(at: idx, effectiveRange: nil)
                for key in keys {
                    let lhs = eAttrs[key] as? NSObject
                    let rhs = rAttrs[key] as? NSObject
                    XCTAssertEqual(lhs, rhs, "\(phase): Mismatch for \(key.rawValue) at utf16 index \(idx)")
                }
            }
        }
        assertAttributesMatch(phase: "focused")

        // Also verify unfocused incremental resign symmetry.
        panel.makeFirstResponder(nil)
        refPanel.makeFirstResponder(nil)
        assertAttributesMatch(phase: "unfocused")
    }
}
