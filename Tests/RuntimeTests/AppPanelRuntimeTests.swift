import AppKit
import Foundation
import TaskbarCore
import XCTest
@testable import ProperMultitask

final class AppPanelRuntimeTests: XCTestCase {
    private func tempDir(_ prefix: String = "panel-rt-") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
    }

    @discardableResult
    private func makeAppBundle(in root: URL, id: String, name: String) throws -> URL {
        let app = root.appendingPathComponent(name + ".app"), contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL", "CFBundleExecutable": "fixture"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let exec = contents.appendingPathComponent("MacOS/fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)
        return app.resolvingSymlinksInPath().standardizedFileURL
    }

    @MainActor
    private func waitUntil(_ message: String, timeout: TimeInterval = 4.0, _ predicate: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !predicate() && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertTrue(predicate(), message)
    }

    @MainActor
    func testReopeningClearsBrowseSelectionButSearchHasAResult() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Applications")
        try makeAppBundle(in: root, id: "test.browser", name: "Browser")
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [root]))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start()
        try await waitUntil("Loaded application") { portal.categoryApplications.count == 1 }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 30, height: 30)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Open") { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        canvas.search.moveDown?()
        XCTAssertNotNil(canvas.selected)
        portal.dismiss(.escape)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Reopened") { !portal.presentationAnimating }
        let reopened = try XCTUnwrap(portal.canvas)
        XCTAssertFalse(reopened.items.isEmpty)
        XCTAssertNil(reopened.selected)
        reopened.search.text = "brow"
        reopened.search.changed?("brow")
        try await waitUntil("First search result") { reopened.selected == "test.browser" }
        portal.dismiss(.escape)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("After search") { !portal.presentationAnimating }
        let current = try XCTUnwrap(portal.canvas)
        let window = try XCTUnwrap(current.window)
        let tab = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        window.sendEvent(tab)
        XCTAssertEqual(current.selected, "test.browser")
        XCTAssertTrue(current.keyboardFocusVisible)
        try await portal.stop()
    }

    @MainActor
    func testTabFollowsPlacedRowsAndReversesAcrossPages() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0, y: 0, width: 760, height: 570))
        canvas.rootPositions = [
            "folder": .init(page: 0, column: 0, row: 0),
            "right": .init(page: 0, column: 2, row: 0),
            "below": .init(page: 0, column: 2, row: 1),
            "last": .init(page: 1, column: 0, row: 0)
        ]
        let tiles = ["below", "folder", "last", "right"].map { id in
            ShelfTileContent(id: id, name: id, detail: "", folder: id == "folder", available: true,
                             size: id == "folder" ? .four : .small)
        }
        canvas.project(tiles, scope: nil, title: "", searching: false, selection: nil)
        canvas.navigate = { [weak canvas] in canvas?.targetPage = $0 }
        func tab(_ reverse: Bool = false) throws -> String? {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: reverse ? .shift : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
            _ = canvas.key(event)
            return canvas.selected
        }
        XCTAssertEqual(try [tab(), tab(), tab(), tab()], ["folder", "right", "below", "last"])
        XCTAssertEqual(try [tab(true), tab(true), tab(true)], ["below", "right", "folder"])
    }

    @MainActor
    func testSearchSubmissionStaysOnTheVisiblePageAfterBadgeRefresh() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Applications")
        var urls = [String: URL]()
        for i in 0..<24 {
            urls["test.\(i)"] = try makeAppBundle(in: root, id: "test.\(i)", name: "Result \(i)")
        }
        var launched: URL?
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [root]),
                                 applicationLauncher: { url, done in launched = url; done(nil) })
        portal.configure(.init(density: .spacious, width: 760, height: 570), alignment: .center, animation: .scale)
        portal.start()
        try await waitUntil("Loaded results") { portal.categoryApplications.count == urls.count }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 30, height: 30)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Open") { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        canvas.search.text = "result"
        canvas.search.changed?("result")
        try await waitUntil("Paged search") { canvas.searching && canvas.pages > 1 }
        canvas.pageIndicators.state.choose(1)
        try await waitUntil("Page two") { canvas.settledPage == 1 }
        let visible = canvas.pageLayout.geometry.indices(on: 1).map { canvas.items[$0].id }
        let selected = try XCTUnwrap(canvas.selected)
        XCTAssertTrue(visible.contains(selected))
        portal.updateNotificationBadges([selected: "1"])
        canvas.search.submit?()
        XCTAssertEqual(try XCTUnwrap(launched), try XCTUnwrap(urls[selected]))
        try await portal.stop()
    }

    @MainActor
    func testDragTransactionCommitCancelAndReload() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = tempDir("drag-rt-"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let ids = (0..<8).map { "app:\($0)" }
        var tree = ShelfArrangement(root: ids); tree.applePresetApplied = true
        let layoutURL = dir.appendingPathComponent("shelf-layout.json")
        try JSONEncoder().encode(tree).write(to: layoutURL)
        let apps = ids.map { ShelfApplication(id: $0, name: $0, url: dir.appendingPathComponent($0 + ".app"), alternatives: [], revision: "1", keys: [], category: "public.app-category.utilities") }
        try JSONEncoder().encode(apps).write(to: dir.appendingPathComponent("shelf-catalogue.json"))
        let badRoot = dir.appendingPathComponent("not-a-dir"); try Data().write(to: badRoot)

        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [badRoot]))
        portal.start(); try await waitUntil("Catalogue load") { portal.persistenceState.loaded && portal.categoryApplications.count == ids.count }
        portal.toggle(at: NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 30, height: 30), on: screen, style: .init())
        try await waitUntil("Open") { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)

        func center(_ id: String) throws -> NSPoint {
            let frame = try XCTUnwrap(canvas.pageLayout.frame(at: try XCTUnwrap(canvas.items.firstIndex { $0.id == id })))
            return NSPoint(x: frame.midX, y: frame.midY)
        }
        func hoverDrop(_ src: String, _ dst: String) throws {
            let native = canvas.nativeDragSource(id: src, nonce: try XCTUnwrap(canvas.beginDrag?(src)))
            let p = try center(dst)
            _ = canvas.updateDrop(source: src, point: p, time: 1); _ = canvas.updateDrop(source: src, point: p, time: 1.5)
            XCTAssertEqual(canvas.dropFolderTarget, dst)
            XCTAssertTrue(canvas.commitPreparedDrop(source: src)); XCTAssertFalse(canvas.commitPreparedDrop(source: src))
            native.finished()
        }

        try hoverDrop(ids[0], ids[1])
        let folder = try XCTUnwrap(canvas.items.first(where: \.folder)?.id)
        try hoverDrop(ids[2], folder)
        XCTAssertTrue(portal.change(.rename(folder, "My tools")))
        canvas.activate?(folder); try await waitUntil("Folder open") { canvas.scope == folder && !canvas.contentMotionActive }

        let extract = canvas.nativeDragSource(id: ids[0], nonce: try XCTUnwrap(canvas.beginDrag?(ids[0])))
        canvas.dragBack(); XCTAssertNil(canvas.scope)
        let targetFrame = try XCTUnwrap(canvas.pageLayout.frame(at: try XCTUnwrap(canvas.items.firstIndex { $0.id == ids[4] })))
        let pt = NSPoint(x: targetFrame.minX + 2, y: targetFrame.midY)
        _ = canvas.updateDrop(source: ids[0], point: pt, time: 4); _ = canvas.updateDrop(source: ids[0], point: pt, time: 4.25)
        XCTAssertTrue(canvas.commitPreparedDrop(source: ids[0])); extract.finished()

        let beforeCancel = portal.persistenceState.layout
        let cancelled = canvas.nativeDragSource(id: ids[4], nonce: try XCTUnwrap(canvas.beginDrag?(ids[4])))
        _ = canvas.updateDrop(source: ids[4], point: try center(ids[5]), time: 6)
        XCTAssertEqual(canvas.dropFolderTarget, ids[5])
        cancelled.finished()
        XCTAssertEqual(portal.persistenceState.layout, beforeCancel)

        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self, from: Data(contentsOf: layoutURL))
        try saved.validate()
        XCTAssertEqual(saved, beforeCancel)
        XCTAssertEqual(Set(saved.root.flatMap { saved.folders[$0]?.apps ?? [$0] }), Set(ids))
        XCTAssertEqual(saved.folders[folder]?.name, "My tools"); XCTAssertTrue(saved.root.contains(ids[0]))
        try await portal.stop()
    }

    func testCatalogueRecoversFromFailedWriteWithoutAnotherAppChange() async throws {
        let dir = tempDir()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Applications")
        let state = dir.appendingPathComponent("State")
        let offline = dir.appendingPathComponent("Offline")
        let index = ApplicationIndex(directory: state, roots: [root])
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        try makeAppBundle(in: root, id: "test.old", name: "Old")
        _ = await index.scan()

        try fm.moveItem(at: state, to: offline)
        try makeAppBundle(in: root, id: "test.new", name: "New")
        let live = await index.scan().apps
        XCTAssertEqual(Set(live.map(\.id)), ["test.old", "test.new"])
        try fm.moveItem(at: offline, to: state)
        let current = await index.cached()
        XCTAssertEqual(current, live)

        _ = await index.scan()
        let restored = await ApplicationIndex(directory: state, roots: [root]).cached()
        XCTAssertEqual(restored, live)
    }

    func testLinkedUpgradeDoesNotConfirmRemovalWhileCopying() async throws {
        let dir = tempDir(), fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Applications")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("Alias.app")
        let old = try makeAppBundle(in: dir, id: "test.upgrade", name: "Old")
        try fm.createSymbolicLink(at: link, withDestinationURL: old)
        let index = ApplicationIndex(directory: dir, roots: [root])
        let installed = await index.scan()
        try fm.removeItem(at: link)
        let new = dir.appendingPathComponent("Versions/2")
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: new)
        let copying = await index.scan()
        XCTAssertFalse(copying.complete)
        XCTAssertEqual(copying.apps, installed.apps)
        XCTAssertTrue(copying.linkedPaths.contains(try XCTUnwrap((new as NSURL).fileReferenceURL()?.path)))
        let staged = try makeAppBundle(in: dir, id: "test.upgrade", name: "New")
        try fm.moveItem(at: staged.appendingPathComponent("Contents"), to: new.appendingPathComponent("Contents"))
        let finished = await index.scan()
        XCTAssertTrue(finished.complete)
        XCTAssertEqual(finished.apps.first?.name, "New")
    }

    func testCorruptCategoryStoreRejectsEdits() async throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let corruptURL = dir.appendingPathComponent("corrupt-cat.json"), badBytes = Data("{broken".utf8)
        try badBytes.write(to: corruptURL)
        let corruptStore = ShelfCategoryStore(url: corruptURL)
        let corruptLoaded = await corruptStore.load()
        XCTAssertNotNil(corruptLoaded.loadError)
        do { _ = try await corruptStore.update(.grouping(.custom), apps: [.init(id: "a", categoryID: "category:Music", categoryName: "Music")]); XCTFail("Expected error") } catch {}
        XCTAssertEqual(try Data(contentsOf: corruptURL), badBytes)
    }

    @MainActor
    func testFailedLayoutSaveSurvivesDisableAndRetry() async throws {
        let dir = tempDir("store-rt-"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutURL = dir.appendingPathComponent("shelf-layout.json")
        var layout = ShelfArrangement(root: ["a", "b"]); layout.applePresetApplied = true
        try JSONEncoder().encode(layout).write(to: layoutURL)
        final class Fault: @unchecked Sendable {
            private let lock = NSLock(); private var armed = true
            func disarm() { lock.withLock { armed = false } }
            func check(_ stage: ShelfSnapshotWriter.Stage) throws { if lock.withLock({ armed }) && stage == .replacement { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) } }
        }
        let fault = Fault(), index = ApplicationIndex(directory: dir, roots: [layoutURL])
        let portal = ShelfPortal(directory: dir, catalogueProvider: index, storage: ShelfSnapshotWriter(url: layoutURL, fail: { try fault.check($0) }))
        portal.start(); try await waitUntil("Load") { portal.persistenceState.loaded }
        let scan = await index.scan()
        XCTAssertFalse(scan.complete)
        XCTAssertTrue(portal.change(.move("a", folder: nil, index: 2)))
        await portal.drainSaves(); XCTAssertNotNil(portal.persistenceState.error)

        portal.disable()
        try await waitUntil("Disable drained") { portal.intent.lifecycle == .stopped }
        XCTAssertEqual(portal.persistenceState.layout.root, ["b", "a"])
        XCTAssertNotNil(portal.persistenceState.error)
        do { try await portal.stop(); XCTFail("Expected save error after disable drain") } catch {}

        // Retrying save after disarming while disabled flushes on stop() and clears the error.
        fault.disarm(); portal.retrySave()
        try await portal.stop()
        XCTAssertNil(portal.persistenceState.error)
        let persisted = try JSONDecoder().decode(ShelfArrangement.self, from: Data(contentsOf: layoutURL))
        XCTAssertEqual(persisted.root, ["b", "a"])
    }

    func testRemovalRejectsReplacedBundleAndSymlink() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeAppBundle(in: dir, id: "test.removal", name: "Removable")
        let target = try ShelfRemovalTarget(url: app); try target.validate()
        try FileManager.default.moveItem(at: app, to: dir.appendingPathComponent("Moved.app"))
        _ = try makeAppBundle(in: dir, id: "test.removal", name: "Removable")
        XCTAssertThrowsError(try target.validate())
        let alias = dir.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: app)
        XCTAssertThrowsError(try ShelfRemovalTarget(url: alias))
    }
}
