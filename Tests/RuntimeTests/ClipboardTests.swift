import AppKit
import XCTest

@testable import MacTaskbar

final class ClipboardTests: XCTestCase {
    @MainActor func testPasteboardRoundTripAndSensitiveItems() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let a = NSPasteboardItem()
        a.setString("日文\n  縮進", forType: .string)
        a.setString("<b>日文</b>", forType: .html)
        let b = NSPasteboardItem()
        b.setString("file:///tmp/example%20file.pdf", forType: .fileURL)
        XCTAssertTrue(board.writeObjects([a, b]))
        let payload = try XCTUnwrap(ClipPayload.read(board, options: .init()))
        XCTAssertEqual(payload.fileURLs.first?.lastPathComponent, "example file.pdf")
        var options = ClipboardOptions()
        options.files = false
        XCTAssertNil(ClipPayload.read(board, options: options))
        board.clearContents()
        XCTAssertTrue(board.writeObjects(payload.pasteboardItems()))
        XCTAssertEqual(board.pasteboardItems?.first?.string(forType: .html), "<b>日文</b>")
        XCTAssertEqual(board.pasteboardItems?.first?.string(forType: .string), "日文\n  縮進")
        XCTAssertEqual(board.pasteboardItems?.count, 2)
        board.clearContents()
        for value in [
            "file:relative", "file://user:pass@host:88/tmp", "file:///tmp/%00", "file://%ff/share",
            "file://localhost:9999999999999999999999999999999/tmp/foo",
        ] {
            let broken = NSPasteboardItem()
            broken.setString(value, forType: .fileURL)
            broken.setString("fallback.txt", forType: .string)
            XCTAssertTrue(board.writeObjects([broken, URL(fileURLWithPath: "/tmp/valid") as NSURL]))
            XCTAssertNil(ClipPayload.read(board, options: .init()))
            board.clearContents()
        }
        board.setString("private", forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        XCTAssertNil(ClipPayload.read(board, options: .init()))
    }

    func testContentRecognition() {
        for (text, kind) in [
            ("https://example.org", ClipKind.link), ("#abcd", .color), ("rgba(30, 40, 50, 0.4)", .color),
            ("rgb(512,0,0)", .text), ("a\n b", .text), ("javascript:alert(1)", .text),
        ] {
            let value = ClipPayload(items: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]])
            XCTAssertEqual(value.record(app: "", bundle: "", time: Date()).kind, kind)
        }
        XCTAssertEqual(NSColor.clipColor("#abcd")?.clipHex, "#AABBCCDD")
    }

    func testPersistenceSearchDeduplicationAndLimits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("clipboard.sqlite")
        var store = ClipboardStore(url: path)
        let primary = ClipPayload(items: [[NSPasteboard.PasteboardType.string.rawValue: Data("ÉCOLE 世界".utf8)]])
        var formatted = primary
        formatted.items[0]["public.html"] = Data("<b>ÉCOLE 世界</b>".utf8)
        var options = ClipboardOptions()
        options.days = 0
        let old = Date(timeIntervalSinceNow: -200000)
        try await store.capture(primary, app: "Notes", bundle: "", time: old, options: options)
        try await store.favorite(primary.digest)
        try await store.capture(formatted, app: "Notes", bundle: "", time: old, options: options)
        try await store.capture(primary, app: "Über", bundle: "", time: old.addingTimeInterval(1), options: options)
        store = ClipboardStore(url: path)
        let found = try await store.list(query: "世界", favorites: false, kind: .text, offset: 0, limit: 10)
        XCTAssertEqual(found.map(\.app), ["Über", "Notes"])
        let reverse = try await store.list(query: "école", favorites: false, kind: .text, offset: 0, limit: 1, fromEnd: true)
        XCTAssertEqual(reverse.map(\.app), ["Notes"])
        let pinned = try await store.list(query: "über", favorites: true, kind: nil, offset: 0, limit: 10)
        XCTAssertEqual(pinned.map(\.id), [primary.digest])
        let value = try await store.payload(primary.digest)
        XCTAssertEqual(value.items, primary.items)
        options.days = 1
        try await store.prune(options)
        let afterExpiry = try await store.usage()
        XCTAssertEqual(afterExpiry.0, 1)
        XCTAssertEqual(afterExpiry.1, 0)
        XCTAssertGreaterThan(afterExpiry.2, 0)
        options.megabytes = 1
        for byte in [UInt8(1), 2] {
            let image = ClipPayload(items: [["public.png": Data(repeating: byte, count: 600000)]])
            try await store.capture(image, app: "Photos", bundle: "", time: Date(), options: options)
        }
        let oversized = ClipPayload(items: [["public.png": Data(repeating: 0, count: 1_100_000)]])
        do {
            try await store.capture(oversized, app: "Photos", bundle: "", time: Date(), options: options)
            XCTFail("An oversized item must not displace history")
        } catch CocoaError.fileWriteOutOfSpace {}
        try await store.capture(oversized, app: "Photos", bundle: "", time: Date(), options: .init(megabytes: 0))
        try await store.prune(options)
        let count = try await store.usage()
        XCTAssertEqual(count.0, 2)
        try await store.clear(all: false)
        let kept = try await store.usage()
        XCTAssertEqual(kept.0, 1)
        try await store.clear(all: true)
        let cleared = try await store.usage()
        XCTAssertEqual(cleared.0, 0)
        XCTAssertEqual(cleared.2, 0)
    }

    func testCorruptStoreIsNotReplaced() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let original = Data("damaged database".utf8)
        try original.write(to: path)
        let store = ClipboardStore(url: path)
        do {
            _ = try await store.usage()
            XCTFail("Expected an error")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: path), original)
    }
}

extension ClipboardTests {
    func testFavoriteOrderingSurvivesReuseAndRemoval() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = ClipboardStore(url: dir.appendingPathComponent("history.sqlite"))
        let values = ["1", "2", "3"].map { ClipPayload(items: [["public.utf8-plain-text": Data($0.utf8)]]) }
        for value in values {
            try await db.capture(value, app: "Notes", bundle: "", time: Date(), options: .init())
            try await db.favorite(value.digest)
        }
        try await db.favorite(values[0].digest, onto: values[2].digest)
        try await db.touch(values[1].digest)
        let page = try await db.list(query: "", favorites: true, kind: nil, offset: 0, limit: 3)
        XCTAssertEqual(page.map(\.text), ["1", "3", "2"])
        try await db.favorite(values[0].digest)
        try await db.clear(all: false)
        try await db.favorite(values[2].digest, onto: values[1].digest)
        let last = try await db.list(query: "", favorites: true, kind: nil, offset: 0, limit: 2)
        XCTAssertEqual(last.map(\.text), ["2", "3"])
    }

    func testUndoAfterReusingFavoritePosition() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = ClipboardStore(url: dir.appendingPathComponent("history.sqlite"))
        let items = ["A", "B", "C"].map { ClipPayload(items: [["public.utf8-plain-text": Data($0.utf8)]]) }
        for item in items {
            try await db.capture(item, app: "Notes", bundle: "", time: Date(), options: .init())
        }
        try await db.favorite(items[0].digest)
        let favorites = try await db.list(query: "", favorites: true, kind: nil, offset: 0, limit: 1)
        let deleted = try XCTUnwrap(favorites.first)
        try await db.remove(deleted.id)
        try await db.favorite(items[1].digest)
        try await db.insert(deleted, items[0], options: .init())
        try await db.favorite(items[2].digest)
        try await db.favorite(deleted.id, onto: items[2].digest)
        try await db.clear(all: false)
        let result = try await db.list(query: "", favorites: true, kind: nil, offset: 0, limit: 3)
        XCTAssertEqual(result.map(\.text), ["A", "C", "B"])
    }

    @MainActor func testDamagedPreferencesPreserveOldRecordsAtShutdown() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "app.clipboard.test." + UUID().uuidString
        let host = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        defer { host.settings.defaults.removePersistentDomain(forName: suite) }
        host.settings.clipboardActivated = true
        host.settings.clipboardOptions = Data("bad".utf8)
        let model = host.clipboard
        let value = ClipPayload(items: [["public.utf8-plain-text": Data("old".utf8)]])
        try await model.store.capture(value, app: "Notes", bundle: "", time: Date(timeIntervalSince1970: 1), options: .init(days: 0))
        model.start()
        model.stop()
        await model.pendingWrite?.value
        XCTAssertNotNil(model.message)
        XCTAssertEqual(model.usage.0, 1)
        let rows = try await model.store.list(query: "", favorites: false, kind: nil, offset: 0, limit: 1)
        model.delete(try XCTUnwrap(rows.first))
        await model.pendingWrite?.value
        let result = try await model.store.usage()
        XCTAssertEqual(result.0, 0)
    }

    @MainActor func testPagingAndVisibleShortcuts() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "app.clipboard.test." + UUID().uuidString
        let host = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        host.settings.clipboardOptions = try PropertyListEncoder().encode(ClipboardOptions())
        host.settings.clipboardActivated = true
        let model = host.clipboard
        defer {
            model.stop()
            host.settings.defaults.removePersistentDomain(forName: suite)
        }
        let time = Date()
        for i in 0..<247 {
            let item = ClipPayload(items: [["public.utf8-plain-text": Data("Item \(i)".utf8)]])
            try await model.store.capture(item, app: "Notes", bundle: "", time: time, options: .init())
        }
        model.start()
        await model.pendingWrite?.value
        model.show(at: screen.frame, screen: screen, id: 1, hover: false)
        let panel = try XCTUnwrap(model.panel)
        func press(_ key: UInt16, flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
            panel.sendEvent(event)
        }
        func waitFor(_ label: String, _ condition: () -> Bool) async throws {
            let deadline = CACurrentMediaTime() + 3
            while !condition() && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertTrue(condition(), label)
        }
        try await waitFor("initial cards") { model.visibleRows.first?.text == "Item 246" }
        XCTAssertNil(model.selected)
        try press(124)
        XCTAssertEqual(model.current?.text, "Item 246")
        model.kind = .text
        try await waitFor("filtered cards") { !model.rows.isEmpty }
        XCTAssertNil(model.selected)
        try press(119)
        try await waitFor("End") { model.current?.text == "Item 0" && model.visibleRows.last?.id == model.selected }
        XCTAssertLessThan(model.rows.count, model.usage.0)
        for _ in 0..<76 { try press(123) }
        try await waitFor("previous page") { model.rows.contains { $0.text == "Item 80" } }
        for _ in 0..<9 { try press(123) }
        try await waitFor("selection survives paging") {
            model.current?.text == "Item 85" && model.visibleRows.contains(where: { $0.id == model.selected })
        }
        try press(115)
        try await waitFor("Home") { model.current?.text == "Item 246" && model.visibleRows.first?.id == model.selected }
        let old = ClipPayload(items: [["public.utf8-plain-text": Data("Saved".utf8)]])
        try await model.store.capture(old, app: "Notes", bundle: "", time: .distantPast, options: .init(days: 0))
        try await model.store.favorite(old.digest)
        model.favorites = true
        try await waitFor("unselected favorite") { model.visibleRows.first?.id == old.digest }
        XCTAssertNil(model.selected)
        try press(2, flags: .command)
        await model.pendingWrite?.value
        let retained = try await model.store.list(query: "Saved", favorites: false, kind: nil, offset: 0, limit: 1)
        XCTAssertEqual(retained.first?.id, old.digest)
        host.activeSpaceDidChange()
        XCTAssertFalse(model.visible)
        XCTAssertFalse(model.locked)
        XCTAssertNil(model.displayID)
        model.show(at: screen.frame, screen: screen, id: 1, hover: false)
        XCTAssertTrue(host.screenParametersDidChange(DisplayState.read()))
        XCTAssertFalse(model.visible)
    }

    @MainActor func testClipboardPanelSearchAndOutsideClick() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "app.clipboard.test." + UUID().uuidString
        let host = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        let model = host.clipboard
        defer {
            model.stop()
            host.settings.defaults.removePersistentDomain(forName: suite)
        }
        host.settings.clipboardActivated = true
        let anchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY + 12, width: 30, height: 30)
        model.show(at: anchor, screen: screen, id: 1, hover: true)
        let panel = try XCTUnwrap(model.panel)
        XCTAssertFalse(panel.canBecomeKey)
        model.pointer(NSPoint(x: anchor.midX, y: anchor.maxY + 4), event: .mouseMoved)
        model.lock()
        XCTAssertTrue(panel.canBecomeKey)
        let typed = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        panel.sendEvent(typed)
        XCTAssertTrue(model.searching)
        XCTAssertEqual(model.query, "s")
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 1, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(model.query, "s")
        editor.insertText("你", replacementRange: editor.markedRange())
        XCTAssertEqual(model.query, "s你")
        panel.cancelOperation(nil)
        XCTAssertEqual(model.query, "")
        XCTAssertTrue(model.searching)
        panel.cancelOperation(nil)
        XCTAssertFalse(model.searching)
        XCTAssertTrue(model.visible)
        let pose = try XCTUnwrap(model.visiblePlatePose)
        model.pointer(.init(x: anchor.maxX + 900, y: anchor.minY), event: .leftMouseDown)
        XCTAssertFalse(model.visible)
        model.show(at: anchor, screen: screen, id: 1, hover: true)
        XCTAssertFalse(panel.isVisible)
        model.hide(animated: false)
        model.show(at: anchor, screen: screen, id: 1, hover: true, handoffFrom: pose)
        model.lock()
        XCTAssertEqual(try XCTUnwrap(model.visiblePlatePose).plateFrame.minY, anchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)
        XCTAssertTrue(model.locked)
    }
}
