import AppKit
import CryptoKit
import os
import Security
import SQLite3
import SwiftUI
import XCTest

@testable import ProperMultitask

private let testKey = SymmetricKey(size: .bits256)
private let testCrypto = ClipboardCrypto(master: testKey)

private extension ClipboardStore {
    @MainActor func results(query: String, favorites: Bool, kind: ClipKind?, offset: Int, limit: Int, fromEnd: Bool = false) async throws -> [ClipRecord] {
        var matches: [String]?
        if !query.isEmpty {
            matches = []
            try await search(query, favorites: favorites, kind: kind) { @MainActor batch, damaged in
                XCTAssertFalse(damaged)
                matches?.append(contentsOf: batch)
            }
        }
        let page = try await list(matches: matches, favorites: favorites, kind: kind, offset: offset, limit: limit, fromEnd: fromEnd)
        XCTAssertFalse(page.damaged)
        return page.rows
    }
}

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
            XCTAssertEqual(value.record(id: "sample", app: "", bundle: "", time: Date()).kind, kind)
        }
        XCTAssertEqual(NSColor.clipColor("#abcd")?.clipHex, "#AABBCCDD")
        let prefix = "https://example.org/"
        let link = prefix + String(repeating: "a", count: 8191 - prefix.count)
        XCTAssertNotNil(ClipPayload(items: [["public.url": Data(link.utf8)]]).link)
        XCTAssertNil(ClipPayload(items: [["public.url": Data((link + "b").utf8)]]).link)
    }

    func testPersistenceSearchDeduplicationAndLimits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("clipboard.sqlite")
        var store = ClipboardStore(url: path, loadKey: { _ in testKey })
        let primary = ClipPayload(items: [[NSPasteboard.PasteboardType.string.rawValue: Data("ÉCOLE 世界".utf8)]])
        var formatted = primary
        formatted.items[0]["public.html"] = Data("<b>ÉCOLE 世界</b>".utf8)
        var options = ClipboardOptions()
        options.days = 0
        let old = Date(timeIntervalSinceNow: -200000)
        try await store.capture(primary, app: "Notes", bundle: "", time: old, options: options)
        try await store.favorite(primary.digest(using: testCrypto.deduplication))
        try await store.capture(formatted, app: "Notes", bundle: "", time: old, options: options)
        try await store.capture(primary, app: "Über", bundle: "", time: old.addingTimeInterval(1), options: options)
        store = ClipboardStore(url: path, loadKey: { _ in testKey })
        let found = try await store.results(query: "世界", favorites: false, kind: .text, offset: 0, limit: 10)
        XCTAssertEqual(found.map(\.app), ["Über", "Notes"])
        let reverse = try await store.results(query: "e\u{301}cole", favorites: false, kind: .text, offset: 0, limit: 1, fromEnd: true)
        XCTAssertEqual(reverse.map(\.app), ["Notes"])
        let pinned = try await store.results(query: "über", favorites: true, kind: nil, offset: 0, limit: 10)
        XCTAssertEqual(pinned.map(\.id), [primary.digest(using: testCrypto.deduplication)])
        let value = try await store.payload(primary.digest(using: testCrypto.deduplication))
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

    func testEncryptedMixedItemsSurviveMissingAndWrongKeys() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("history.sqlite")
        let store = ClipboardStore(url: path, loadKey: { create in
            XCTAssertTrue(create)
            return testKey
        })
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGP4zwAE/wEHAAH/4iOeWQAAAABJRU5ErkJggg=="))
        let value = ClipPayload(items: [
            ["public.png": png],
            ["public.utf8-plain-text": Data("private-body".utf8), "public.html": Data("<i>private-format</i>".utf8)],
        ])
        let app = "StraßeStudio"
        let bundle = "test.PrivateBundle"
        try await store.capture(value, app: app, bundle: bundle, time: Date(), options: .init())
        let markers = [png, Data("private-body".utf8), Data("private-format".utf8), Data(bundle.utf8),
                       Data("strassestudio".utf8), try XCTUnwrap(app.data(using: .utf16BigEndian))]
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: file)
            for marker in markers { XCTAssertNil(bytes.range(of: marker), file.lastPathComponent) }
        }
        await store.setLocked(true)
        let original = try Data(contentsOf: path)
        for status in [errSecItemNotFound, errSecDecode] {
            let invalid = ClipboardStore(url: path, loadKey: { create in
                XCTAssertFalse(create)
                if status == errSecItemNotFound { throw ClipboardKeyError(status: status) }
                return SymmetricKey(size: .bits256)
            })
            do {
                try await invalid.clear(all: true)
                XCTFail("Cleared history without its key")
            } catch let error as ClipboardKeyError { XCTAssertEqual(error.status, status) }
            XCTAssertEqual(try Data(contentsOf: path), original)
        }
        let reopened = ClipboardStore(url: path, loadKey: { _ in testKey })
        let rows = try await reopened.results(query: "STRASSE", favorites: false, kind: .image, offset: 0, limit: 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.app, app)
        XCTAssertEqual(row.bundle, bundle)
        XCTAssertEqual(row.text, "2 × 1")
        let restored = try await reopened.payload(row.id)
        XCTAssertEqual(restored.items, value.items)
    }

    @MainActor func testDamagedFieldsAreReportedAndSkipped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("history.sqlite")
        let store = ClipboardStore(url: path, loadKey: { _ in testKey })
        for text in ["item one", "item two"] {
            let value = ClipPayload(items: [["public.utf8-plain-text": Data(text.utf8)]])
            try await store.capture(value, app: "Notes", bundle: "", time: Date(), options: .init())
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let swap = """
            UPDATE clips SET display=(SELECT display FROM clips ORDER BY rowid LIMIT 1), search=payload
            WHERE rowid=(SELECT max(rowid) FROM clips)
            """
        XCTAssertEqual(sqlite3_exec(db, swap, nil, nil, nil), SQLITE_OK)
        let page = try await store.list(matches: nil, favorites: false, kind: nil, offset: 0, limit: 1)
        XCTAssertTrue(page.damaged)
        XCTAssertEqual(page.rows.map(\.text), ["item one"])
        var ids: [String] = []
        var reported = false
        try await store.search("item", favorites: false, kind: nil) { batch, damaged in
            ids += batch
            if damaged { reported = true }
        }
        XCTAssertTrue(reported)
        XCTAssertEqual(ids, page.rows.map(\.id))
    }

    func testCorruptStoreIsNotReplaced() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let original = Data("damaged database".utf8)
        try original.write(to: path)
        let store = ClipboardStore(url: path, loadKey: { _ in testKey })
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
        let db = ClipboardStore(url: dir.appendingPathComponent("history.sqlite"), loadKey: { _ in testKey })
        let values = ["1", "2", "3"].map { ClipPayload(items: [["public.utf8-plain-text": Data($0.utf8)]]) }
        for value in values {
            try await db.capture(value, app: "Notes", bundle: "", time: Date(), options: .init())
            try await db.favorite(value.digest(using: testCrypto.deduplication))
        }
        try await db.favorite(values[0].digest(using: testCrypto.deduplication), onto: values[2].digest(using: testCrypto.deduplication))
        try await db.touch(values[1].digest(using: testCrypto.deduplication))
        let page = try await db.results(query: "", favorites: true, kind: nil, offset: 0, limit: 3)
        XCTAssertEqual(page.map(\.text), ["1", "3", "2"])
        try await db.favorite(values[0].digest(using: testCrypto.deduplication))
        try await db.clear(all: false)
        try await db.favorite(values[2].digest(using: testCrypto.deduplication), onto: values[1].digest(using: testCrypto.deduplication))
        let last = try await db.results(query: "", favorites: true, kind: nil, offset: 0, limit: 2)
        XCTAssertEqual(last.map(\.text), ["2", "3"])
    }

    func testUndoAfterReusingFavoritePosition() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = ClipboardStore(url: dir.appendingPathComponent("history.sqlite"), loadKey: { _ in testKey })
        let items = ["A", "B", "C"].map { ClipPayload(items: [["public.utf8-plain-text": Data($0.utf8)]]) }
        for item in items {
            try await db.capture(item, app: "Notes", bundle: "", time: Date(), options: .init())
        }
        try await db.favorite(items[0].digest(using: testCrypto.deduplication))
        let favorites = try await db.results(query: "", favorites: true, kind: nil, offset: 0, limit: 1)
        let deleted = try XCTUnwrap(favorites.first)
        try await db.remove(deleted.id)
        try await db.favorite(items[1].digest(using: testCrypto.deduplication))
        try await db.insert(deleted, items[0], options: .init())
        try await db.favorite(items[2].digest(using: testCrypto.deduplication))
        try await db.favorite(deleted.id, onto: items[2].digest(using: testCrypto.deduplication))
        try await db.clear(all: false)
        let result = try await db.results(query: "", favorites: true, kind: nil, offset: 0, limit: 3)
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
        host.clipboard = ClipboardController(host: host, loadKey: { _ in testKey })
        let model = host.clipboard
        let value = ClipPayload(items: [["public.utf8-plain-text": Data("old".utf8)]])
        try await model.store.capture(value, app: "Notes", bundle: "", time: Date(timeIntervalSince1970: 1), options: .init(days: 0))
        model.start()
        model.stop()
        await model.pendingWrite?.value
        XCTAssertNotNil(model.message)
        XCTAssertEqual(model.usage.0, 1)
        let rows = try await model.store.results(query: "", favorites: false, kind: nil, offset: 0, limit: 1)
        model.delete(try XCTUnwrap(rows.first))
        await model.pendingWrite?.value
        let result = try await model.store.usage()
        XCTAssertEqual(result.0, 0)
    }

    @MainActor func testKeyFailureSuspendsAccessUntilUnlock() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "app.clipboard.test." + UUID().uuidString
        let host = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        host.settings.clipboardOptions = try PropertyListEncoder().encode(ClipboardOptions())
        host.settings.clipboardActivated = true
        let requests = OSAllocatedUnfairLock(initialState: 0)
        host.clipboard = ClipboardController(host: host, loadKey: { _ in
            let attempt = requests.withLock { $0 += 1; return $0 }
            if attempt == 2 { throw ClipboardKeyError(status: errSecInteractionNotAllowed) }
            return testKey
        })
        let model = host.clipboard
        defer {
            model.stop()
            host.settings.defaults.removePersistentDomain(forName: suite)
        }
        let value = ClipPayload(items: [["public.utf8-plain-text": Data("Saved".utf8)]])
        try await model.store.capture(value, app: "Notes", bundle: "", time: Date(), options: .init())
        model.start()
        await model.pendingWrite?.value
        model.monitor.setLocked(true)
        await model.pendingWrite?.value
        model.show(at: screen.frame, screen: screen, id: 1, hover: false)
        XCTAssertFalse(model.visible)
        do {
            _ = try await model.store.usage()
            XCTFail("Read history while locked")
        } catch is CancellationError {}
        model.monitor.setLocked(false)
        await model.pendingWrite?.value
        XCTAssertTrue(model.keyUnavailable)
        XCTAssertNotNil(model.message)
        model.show(at: screen.frame, screen: screen, id: 1, hover: false)
        XCTAssertTrue(model.visible)
        model.query = "Saved"
        XCTAssertFalse(model.scanning)
        model.monitor.setLocked(true)
        await model.pendingWrite?.value
        XCTAssertEqual(requests.withLock { $0 }, 2)
        model.monitor.setLocked(false)
        await model.pendingWrite?.value
        XCTAssertFalse(model.keyUnavailable)
        XCTAssertNil(model.message)
        let restored = try await model.store.payload(value.digest(using: testCrypto.deduplication))
        XCTAssertEqual(restored.items, value.items)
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
        host.clipboard = ClipboardController(host: host, loadKey: { _ in testKey })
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
        func press(_ key: UInt16, flags: NSEvent.ModifierFlags = []) throws {
            let panel = try XCTUnwrap(model.panel)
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
        let panel = try XCTUnwrap(model.panel)
        let strip = try XCTUnwrap(model.cardStrip)
        let second = NSPoint(x: model.cardStride * 1.5, y: strip.bounds.midY)
        let point = panel.convertPoint(toScreen: strip.convert(second, to: nil))
        model.pointer(point, event: .mouseMoved)
        XCTAssertEqual(model.current?.text, "Item 245")
        try press(124)
        model.pointer(point, event: .mouseMoved)
        XCTAssertEqual(model.current?.text, "Item 244")
        model.pointer(NSPoint(x: point.x + 1, y: point.y), event: .mouseMoved)
        XCTAssertEqual(model.current?.text, "Item 245")
        try press(124)
        model.pointer(NSPoint(x: point.x + model.cardStride, y: point.y), event: .mouseMoved)
        XCTAssertEqual(model.current?.text, "Item 244")
        let scroller = try XCTUnwrap(strip.enclosingScrollView)
        scroller.contentView.scroll(to: NSPoint(x: model.cardStride * 3, y: 0))
        scroller.reflectScrolledClipView(scroller.contentView)
        try await waitFor("scrolled past hovered card") { model.visibleRows.first?.text == "Item 243" }
        XCTAssertNil(model.current)
        // Browse across a page boundary where the older page is shorter.
        model.query = "Item 1"
        try await waitFor("search cards") { !model.scanning && model.visibleRows.first?.text == "Item 199" }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let content = try XCTUnwrap(model.panel?.contentView)
        let scroll = try XCTUnwrap(descendants(content).compactMap { $0 as? NSScrollView }.first)
        let clip = scroll.contentView
        let document = try XCTUnwrap(scroll.documentView)
        let initialCount = model.visibleRows.count
        try press(124)
        try press(51, flags: .command)
        try await waitFor("next item selected after deletion") { model.current?.text == "Item 198" }
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(clip.bounds.minX, 0, accuracy: 1)
        XCTAssertEqual(model.visibleRows.count, initialCount)
        let last = model.rows.last?.id
        let end = document.bounds.width - clip.bounds.width - 73
        clip.scroll(to: NSPoint(x: end, y: 0))
        scroll.reflectScrolledClipView(clip)
        content.layoutSubtreeIfNeeded()
        try await waitFor("scroll into older page") {
            model.rows.last?.id != last && model.visibleRows.last?.id == last
        }
        let shift = end - clip.bounds.minX
        let first = model.rows.first?.id
        clip.scroll(to: NSPoint(x: 47, y: 0))
        scroll.reflectScrolledClipView(clip)
        content.layoutSubtreeIfNeeded()
        try await waitFor("scroll back to newer page") {
            model.rows.last?.id == last && model.visibleRows.first?.id == first
        }
        XCTAssertEqual(clip.bounds.minX, 47 + shift, accuracy: 1)
        model.query = ""
        try await waitFor("newest card") { model.visibleRows.first?.text == "Item 246" }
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
        model.query = "Item"
        model.query = "Item 2"
        model.query = "item 24"
        try await waitFor("latest query across timestamp ties") { !model.scanning && model.rows.last?.text == "Item 24" }
        XCTAssertEqual(model.rows.map(\.text), [246, 245, 244, 243, 242, 241, 240, 24].map { "Item \($0)" })
        try press(119)
        try await waitFor("filtered End") { model.current?.text == "Item 24" }
        try press(115)
        try await waitFor("filtered Home") { model.current?.text == "Item 246" }
        try press(49)
        XCTAssertTrue(model.previewing)
        model.delete(try XCTUnwrap(model.rows.last))
        await model.pendingWrite?.value
        XCTAssertNotNil(model.deleted)
        model.monitor.setLocked(true)
        await model.pendingWrite?.value
        XCTAssertNil(model.deleted)
        XCTAssertFalse(model.previewing)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertTrue(model.query.isEmpty)
        XCTAssertFalse(model.scanning)
        XCTAssertFalse(model.visible)
        model.monitor.setLocked(false)
        await model.pendingWrite?.value
        model.show(at: screen.frame, screen: screen, id: 1, hover: false)
        let old = ClipPayload(items: [["public.utf8-plain-text": Data("Saved".utf8)]])
        try await model.store.capture(old, app: "Notes", bundle: "", time: .distantPast, options: .init(days: 0))
        try await model.store.favorite(old.digest(using: testCrypto.deduplication))
        model.favorites = true
        try await waitFor("unselected favorite") { model.visibleRows.first?.id == old.digest(using: testCrypto.deduplication) }
        XCTAssertNil(model.selected)
        try press(2, flags: .command)
        await model.pendingWrite?.value
        let retained = try await model.store.results(query: "Saved", favorites: false, kind: nil, offset: 0, limit: 1)
        XCTAssertEqual(retained.first?.id, old.digest(using: testCrypto.deduplication))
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
        host.clipboard = ClipboardController(host: host, loadKey: { _ in testKey })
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
        let saved = host.settings.clipboardOptions
        let original = panel.frame.height
        let originalSample = NSHostingView(rootView: ClipboardSample(model: model)).fittingSize.height
        model.resize(cardHeight: model.options.width + 40)
        XCTAssertEqual(panel.frame.height, original + 40, accuracy: 1)
        XCTAssertEqual(host.settings.clipboardOptions, saved)
        model.options.height = model.options.width + 40
        XCTAssertEqual(panel.frame.height, original + 40, accuracy: 1)
        let resizedSample = NSHostingView(rootView: ClipboardSample(model: model)).fittingSize.height
        XCTAssertEqual(resizedSample - originalSample, panel.frame.height - original, accuracy: 1)
        XCTAssertNotEqual(host.settings.clipboardOptions, saved)
        XCTAssertNil(panel.searchField)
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
        model.show(at: anchor, screen: screen, id: 1, hover: true) { pose }
        model.lock()
        XCTAssertEqual(try XCTUnwrap(model.visiblePlatePose).plateFrame.minY, anchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)
        XCTAssertTrue(model.locked)
    }
}

extension ClipboardTests {
    @MainActor func testMonitorCaptureSearchAndCopyOnPrivatePasteboard() async throws {
        let board = NSPasteboard.withUniqueName()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.propermultitask.test." + UUID().uuidString
        let host = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        host.settings.clipboardActivated = true
        host.settings.clipboardOptions = try PropertyListEncoder().encode(ClipboardOptions(enabled: true, exclusions: []))
        host.clipboard = ClipboardController(host: host, loadKey: { _ in testKey })
        let model = host.clipboard
        model.monitor = ClipboardMonitor(model, board: board)
        defer {
            model.stop()
            board.releaseGlobally()
            host.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = CACurrentMediaTime() + 3
            while !condition() && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertTrue(condition())
        }
        board.setString("preexisting", forType: .string)
        model.start()
        board.clearContents()
        board.setString("私有 Straße", forType: .string)
        board.setString("<b>私有</b>", forType: .html)
        try await waitFor { model.usage.0 == 1 }
        board.clearContents()
        board.setString("next", forType: .string)
        model.monitor.check()
        await model.pendingWrite?.value
        XCTAssertEqual(model.usage.0, 2)
        let screen = try XCTUnwrap(NSScreen.main)
        model.show(at: screen.frame, screen: screen, id: 1, hover: false)
        model.query = "strasse"
        try await waitFor { model.rows.count == 1 }
        let row = try XCTUnwrap(model.rows.first)
        model.perform(row, copy: true)
        try await waitFor { !model.visible }
        await model.pendingWrite?.value
        XCTAssertEqual(board.string(forType: .string), "私有 Straße")
        XCTAssertEqual(board.string(forType: .html), "<b>私有</b>")
        model.monitor.check()
        model.monitor.setAsleep(true)
        board.clearContents()
        board.setString("during sleep", forType: .string)
        model.monitor.setAsleep(false)
        model.monitor.check()
        await model.pendingWrite?.value
        XCTAssertEqual(model.usage.0, 2)
    }
}
