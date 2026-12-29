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
    private func makeAppBundle(in root: URL, id: String, name: String, category: String? = nil, extraPlist: [String: Any] = [:]) throws -> URL {
        let app = root.appendingPathComponent(name + ".app"), contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL", "CFBundleExecutable": "fixture"]
        if let category { plist["LSApplicationCategoryType"] = "public.app-category." + category }
        for (k, v) in extraPlist { plist[k] = v }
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
    func testNavigationSearchCategoriesCustomPersistenceAndPinningMenu() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Apps")
        _ = try makeAppBundle(in: root, id: "test.app.a", name: "Alpha", category: "music")
        _ = try makeAppBundle(in: root, id: "test.app.b", name: "Beta", category: "utilities")
        _ = try makeAppBundle(in: root, id: "test.app.c", name: "Gamma")

        var home = ShelfArrangement(root: ["test.app.b", "test.app.a", "test.app.c"]); home.applePresetApplied = true
        let layoutURL = dir.appendingPathComponent("shelf-layout.json")
        let homeBytes = try JSONEncoder().encode(home); try homeBytes.write(to: layoutURL)

        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [root]))
        portal.configure(.init(), alignment: .center, animation: .scale, allowTaskbarPinning: true)
        portal.start(); try await waitUntil("Categories load") { portal.categoryControlsReady }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 5, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        try await waitUntil("Open settle") { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertEqual(canvas.browseMode, .custom); XCTAssertEqual(canvas.settledPage, 0)

        portal.isPinnedToTaskbar = { _ in false }
        XCTAssertTrue(canvas.contextMenuForItem?("test.app.a").items.contains { $0.title == L10n.tr("Pin to Taskbar") } == true)
        portal.isPinnedToTaskbar = { _ in true }
        XCTAssertTrue(canvas.contextMenuForItem?("test.app.a").items.contains { $0.title == L10n.tr("Unpin from Taskbar") } == true)
        portal.configure(.init(), alignment: .center, animation: .scale, allowTaskbarPinning: false)
        XCTAssertFalse(canvas.contextMenuForItem?("test.app.a").items.contains { $0.title == L10n.tr("Pin to Taskbar") || $0.title == L10n.tr("Unpin from Taskbar") } == true)

        // Search filters items, keeps IME composition out of query, and clears on reopen.
        canvas.focusSearch(explicit: false)
        try await Task.sleep(for: .milliseconds(30))
        let editor = try XCTUnwrap(canvas.search.activeEditor)
        editor.insertText("Alpha", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil("Search filter") { canvas.searching && canvas.items.map(\.id) == ["test.app.a"] }
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 5))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(canvas.composing); XCTAssertEqual(portal.intent.query, "Alpha")
        editor.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        portal.dismiss(.escape); try await waitUntil("Close") { !portal.occupied }
        portal.toggle(at: anchor, on: screen, style: .init()); try await waitUntil("Reopen") { !portal.presentationAnimating }
        XCTAssertFalse(canvas.searching); XCTAssertTrue(portal.intent.query.isEmpty)

        // Categories enter/exit, custom edits, reload, and reset preserve Home layout.
        portal.switchBrowseMode(.categories)
        try await waitUntil("Categories switch") { canvas.browseMode == .categories && !canvas.browseTransition.active }
        XCTAssertEqual(Set(canvas.items.map(\.id)), ["category:Music", "category:Utilities", ShelfCategoryLayout.otherID])
        canvas.activate?("category:Music")
        try await waitUntil("Category enter") { !canvas.contentMotionActive }
        XCTAssertEqual(portal.intent.folder, "category:Music"); XCTAssertEqual(canvas.items.map(\.id), ["test.app.a"])
        canvas.goBack?()
        try await waitUntil("Category exit") { !canvas.contentMotionActive && canvas.scope == nil }

        let enabledCustom = await portal.changeCategories(.grouping(.custom))
        let createdWork = await portal.changeCategories(.edit(.create("Work", id: "category:custom:work")))
        let renamedMusic = await portal.changeCategories(.edit(.rename("category:Music", "Leisure")))
        XCTAssertTrue(enabledCustom && createdWork && renamedMusic)
        let moveMenu = try XCTUnwrap(canvas.contextMenuForItem?("test.app.a").items.first { $0.title == L10n.tr("Move to Category") }?.children)
        try XCTUnwrap(moveMenu.items.first { $0.title == "Work" }).perform()
        try await waitUntil("Category move") { !portal.categoryBusy && portal.categorySnapshot.state.custom?.assignments["test.app.a"] == "category:custom:work" }
        let savedState = portal.categorySnapshot.state
        try await portal.stop()

        let resumed = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [root]))
        resumed.start(); try await waitUntil("Resume categories") { resumed.categoryControlsReady }
        XCTAssertEqual(resumed.categorySnapshot.state, savedState)
        let resetOK = await resumed.changeCategories(.reset)
        XCTAssertTrue(resetOK)
        XCTAssertEqual(resumed.categorySnapshot.state.custom?.assignments["test.app.a"], "category:Music")
        try await resumed.stop()
        XCTAssertEqual(try Data(contentsOf: layoutURL), homeBytes, "Category edits must not rewrite Home")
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
            native.finished(); XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { $0.alphaValue == 1 })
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

        let cancelled = canvas.nativeDragSource(id: ids[4], nonce: try XCTUnwrap(canvas.beginDrag?(ids[4])))
        _ = canvas.updateDrop(source: ids[4], point: try center(ids[5]), time: 6)
        cancelled.finished(); XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { $0.alphaValue == 1 })

        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self, from: Data(contentsOf: layoutURL))
        try saved.validate()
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

    @MainActor
    func testHiddenPanelDiscoversChangesUnderNewApplicationRoot() async throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // FSEvents reports the physical /private/var path, not the /var alias.
        let path = try XCTUnwrap((dir as NSURL).fileReferenceURL()?.path)
        let root = URL(fileURLWithPath: path).appendingPathComponent("Applications")
        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [root]))
        portal.start()
        try await waitUntil("Startup scan") { portal.categoryControlsReady }
        let app = try makeAppBundle(in: root.appendingPathComponent("Tools"), id: "test.new", name: "New")
        try await waitUntil("Install while hidden") { portal.categoryApplications.map(\.id) == ["test.new"] }
        try FileManager.default.removeItem(at: app)
        try await waitUntil("Remove while hidden") { portal.categoryApplications.isEmpty }

        let external = dir.appendingPathComponent("External")
        let target = try makeAppBundle(in: external, id: "test.link", name: "Linked")
        let link = root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try await waitUntil("Linked install") { portal.categoryApplications.map(\.id) == ["test.link"] }
        try FileManager.default.moveItem(at: target, to: external.appendingPathComponent("Old.app"))
        try await waitUntil("Target removed while link remains") { portal.categoryApplications.isEmpty }
        try makeAppBundle(in: external, id: "test.replacement", name: "Linked")
        try await waitUntil("Replace target without touching the link") { portal.categoryApplications.map(\.id) == ["test.replacement"] }

        // A version manager can switch an intermediate link without writing
        // to either the Applications directory or the previous app bundle.
        let current = external.appendingPathComponent("current")
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: external.appendingPathComponent("Old.app"))
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: current)
        try await waitUntil("Versioned install") { portal.categoryApplications.map(\.id) == ["test.link"] }
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: target)
        portal.toggle(at: .zero, on: try XCTUnwrap(NSScreen.main), style: .init())
        try await waitUntil("Switch version outside the watched roots") { portal.categoryApplications.map(\.id) == ["test.replacement"] }
        portal.dismiss(.escape)
        try await waitUntil("Close before reset") { !portal.occupied && portal.categoryControlsReady }
        let custom = await portal.changeCategories(.grouping(.custom))
        XCTAssertTrue(custom)
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: external.appendingPathComponent("Old.app"))
        let reset = await portal.changeCategories(.reset)
        XCTAssertTrue(reset)
        try makeAppBundle(in: external, id: "test.link", name: "Old", extraPlist: ["CFBundleName": "Updated"])
        try await waitUntil("Watch the target discovered by reset") { portal.categoryApplications.first?.name == "Updated" }
        try await portal.stop()
    }

    @MainActor
    func testCategoryStoreSaveRetryFailedScanAndRemovalValidation() async throws {
        let dir = tempDir("store-rt-"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Corrupt category store preserves bytes and blocks edits; applyLayout checks revision & reconciles new apps.
        let corruptURL = dir.appendingPathComponent("corrupt-cat.json"), badBytes = Data("{broken".utf8)
        try badBytes.write(to: corruptURL)
        let corruptStore = ShelfCategoryStore(url: corruptURL)
        let corruptLoaded = await corruptStore.load()
        XCTAssertNotNil(corruptLoaded.loadError)
        do { _ = try await corruptStore.update(.grouping(.custom), apps: [.init(id: "a", categoryID: "category:Music", categoryName: "Music")]); XCTFail("Expected error") } catch {}
        XCTAssertEqual(try Data(contentsOf: corruptURL), badBytes)

        let catURL = dir.appendingPathComponent("category-groups.json"), catStore = ShelfCategoryStore(url: catURL)
        let apps = ["a", "b", "c", "d"].map { ShelfCategoryApplication(id: $0, categoryID: "category:Utilities", categoryName: "Utilities") }
        let before = try await catStore.update(.visibility(["b"], hidden: true), apps: Array(apps.prefix(2)))
        let fresh = try ShelfAIProposalBuilder.buildFreshLayout(apps: Array(apps.prefix(2)), assignedCategories: ["a": .media, "b": .media])
        let applied = try await catStore.update(.applyLayout(fresh, expectedRevision: before.revision, newApplications: .appleIntelligence), apps: Array(apps.prefix(3)))
        XCTAssertEqual(applied.state.custom?.assignments["c"], ShelfCategoryLayout.otherID)
        do { _ = try await catStore.update(.applyLayout(fresh, expectedRevision: before.revision, newApplications: nil), apps: Array(apps.prefix(3))); XCTFail("Expected stale revision") } catch {}
        let reconciled = try await catStore.update(.reconcile, apps: apps)
        XCTAssertEqual(reconciled.newlyReconciledOtherIDs, ["d"])
        let assigned = try await catStore.update(.assignNewApplications(["d": ShelfModernCategory.media.groupID]), apps: apps)
        let reloadedCat = await ShelfCategoryStore(url: catURL).load()
        XCTAssertEqual(reloadedCat.state, assigned.state)

        // Failed save reports error on stop, retains unsaved layout across restart, and retries; failed scan preserves missing entries.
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

        // Disabling drains and releases UI, but preserves in-memory layout, error visibility, and quit protection on stop().
        portal.disable()
        try await waitUntil("Disable drained") { portal.intent.lifecycle == .stopped }
        XCTAssertNil(portal.panel)
        XCTAssertEqual(portal.persistenceState.layout.root, ["b", "a"])
        XCTAssertNotNil(portal.persistenceState.error)
        do { try await portal.stop(); XCTFail("Expected save error after disable drain") } catch {}

        // Re-enabling keeps unsaved in-memory layout and error visibility without reloading stale disk layout.
        portal.start()
        XCTAssertEqual(portal.persistenceState.layout.root, ["b", "a"])
        XCTAssertNotNil(portal.persistenceState.error)
        do { try await portal.stop(); XCTFail("Expected save error") } catch {}

        // Retrying save after disarming while disabled flushes on stop() and clears the error.
        fault.disarm(); portal.retrySave()
        try await portal.stop()
        XCTAssertNil(portal.persistenceState.error)
        let persisted = try JSONDecoder().decode(ShelfArrangement.self, from: Data(contentsOf: layoutURL))
        XCTAssertEqual(persisted.root, ["b", "a"])

        // Disabling while a failing save is still in flight still propagates saveError on immediate stop().
        let secondFault = Fault()
        let portal2 = ShelfPortal(directory: dir, catalogueProvider: index, storage: ShelfSnapshotWriter(url: layoutURL, fail: { try secondFault.check($0) }))
        portal2.start(); try await waitUntil("Reload") { portal2.persistenceState.loaded }
        XCTAssertTrue(portal2.change(.move("b", folder: nil, index: 2)))
        portal2.disable()
        do { try await portal2.stop(); XCTFail("Expected in-flight save error on stop after disable") } catch {}
        XCTAssertEqual(portal2.persistenceState.layout.root, ["a", "b"])
        XCTAssertNotNil(portal2.persistenceState.error)

        // Confirmed removal target rejects replaced bundles and symlinks.
        let app = try makeAppBundle(in: dir, id: "test.removal", name: "Removable")
        let target = try ShelfRemovalTarget(url: app); try target.validate()
        try FileManager.default.moveItem(at: app, to: dir.appendingPathComponent("Moved.app"))
        _ = try makeAppBundle(in: dir, id: "test.removal", name: "Removable")
        XCTAssertThrowsError(try target.validate())
        let alias = dir.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: app)
        XCTAssertThrowsError(try ShelfRemovalTarget(url: alias))
    }

    func testAICategorizerInspectionValidationFallbackAndProposalEdits() throws {
        let dir = tempDir("ai-rt-"); defer { try? FileManager.default.removeItem(at: dir) }
        let browserURL = try makeAppBundle(in: dir, id: "com.example.browser", name: "SwiftBrowser", category: "productivity", extraPlist: [
            "CFBundleDisplayName": "Swift Web",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["http", "https"]]],
            "CFBundleDocumentTypes": [["LSItemContentTypes": ["public.html"], "CFBundleTypeExtensions": ["html"]]],
        ])
        let ctx = ShelfAppClassificationContext.inspect(ShelfApplication(
            id: "com.example.browser", name: "SwiftBrowser", url: browserURL,
            alternatives: [], revision: "1", keys: [], category: "public.app-category.productivity"
        ))
        XCTAssertTrue(ctx.isWebBrowser && ctx.hints.contains("web-browser") && ctx.promptLine(key: "a0").contains("com.example.browser"))
        XCTAssertEqual(ShelfAIProposalBuilder.fastPathCategory(for: ctx), .browsers)
        XCTAssertEqual(ShelfAIProposalBuilder.fastPathCategory(for: .init(id: "com.apple.Passwords", name: "Passwords", englishName: nil, appleCategory: "utilities", isWebBrowser: false, hints: "", path: "/System/Applications/Passwords.app")), .securityNetwork)
        XCTAssertNil(ShelfAIProposalBuilder.fastPathCategory(for: .init(id: "org.videolan.vlc", name: "VLC", englishName: nil, appleCategory: "video", isWebBrowser: false, hints: "", path: "/Applications/VLC.app")))

        // Fresh layout keeps >=2-app categories and folds single-app + nil fallback entries into Other.
        let records = ["s1", "s2", "u1", "u2", "fin1", "fb1"].map { ShelfCategoryApplication(id: $0, categoryID: "category:Utilities", categoryName: "Utilities") }
        let fresh = try ShelfAIProposalBuilder.buildFreshLayout(apps: records, assignedCategories: ["s1": .system, "s2": .system, "u1": .utilities, "u2": .utilities, "fin1": .finance, "fb1": nil])
        XCTAssertTrue(fresh.groups.contains { $0.id == ShelfModernCategory.system.groupID } && fresh.groups.contains { $0.id == ShelfModernCategory.utilities.groupID })
        XCTAssertFalse(fresh.groups.contains { $0.id == ShelfModernCategory.finance.groupID })
        XCTAssertEqual(fresh.assignments["fin1"], ShelfCategoryLayout.otherID); XCTAssertEqual(fresh.assignments["fb1"], ShelfCategoryLayout.otherID)

        // Existing layout preserves placement, applies valid moves, and ignores unknown group or uninstalled app IDs.
        var base = fresh
        base.placement = .init(columns: 8, rows: 6, size: .nine, positions: Dictionary(uniqueKeysWithValues: base.groups.enumerated().map { ($1.id, ShelfGrid.Position(page: 0, column: $0 * 2, row: 0)) }))
        let updated = try ShelfAIProposalBuilder.buildExistingLayout(base: base, installed: records, updatedAssignments: [
            "fin1": ShelfModernCategory.utilities.groupID, "fb1": "category:nonexistent", "uninstalled.app": ShelfModernCategory.system.groupID
        ])
        XCTAssertEqual(updated.placement, base.placement)
        XCTAssertEqual(updated.assignments["fin1"], ShelfModernCategory.utilities.groupID)
        XCTAssertEqual(updated.assignments["fb1"], ShelfCategoryLayout.otherID)

        var proposal = ShelfAIOrganizeProposal(mode: .existingCategories(.onlyOther), layout: updated, previousAssignments: base.assignments,
                                               previousGroupNames: Dictionary(uniqueKeysWithValues: records.map { ($0.id, "Other") }), fallbackCount: 1)
        XCTAssertTrue(proposal.didChange("fin1") && !proposal.didChange("s1"))
        try proposal.moveApp("fin1", to: ShelfModernCategory.system.groupID, installed: records)
        try proposal.renameGroup(ShelfModernCategory.system.groupID, to: "Core System", installed: records)
        XCTAssertEqual(proposal.groupName(for: ShelfModernCategory.system.groupID), "Core System")
        XCTAssertThrowsError(try proposal.renameGroup(ShelfCategoryLayout.otherID, to: "Misc", installed: records))
    }

    @MainActor
    func testFreshOpeningSearchFocusAndNormalHeaderCapsuleGeometry() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = tempDir("focus-geom-rt-"); defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("Apps")
        _ = try makeAppBundle(in: root, id: "test.app.a", name: "Alpha")
        _ = try makeAppBundle(in: root, id: "test.app.b", name: "Beta")

        let portal = ShelfPortal(directory: dir, catalogueProvider: ApplicationIndex(directory: dir, roots: [root]))
        portal.configure(.init(), alignment: .center, animation: .scale)
        portal.start(); try await waitUntil("Catalogue load") { portal.categoryControlsReady }

        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 5, width: 36, height: 32)
        portal.toggleFromShortcut(at: anchor, on: screen, style: .init())
        try await waitUntil("Shortcut open") { !portal.presentationAnimating && portal.canvas?.search.activeEditor != nil }
        let canvas = try XCTUnwrap(portal.canvas)

        // Normal mode picker uses the same capsule segment geometry as Liquid Glass.
        let picker = canvas.modePicker
        picker.controlStyle = .normal; picker.layoutSubtreeIfNeeded()
        let normalFrames = ShelfBrowseMode.allCases.map { picker.frame(for: $0) }
        XCTAssertEqual(picker.trackOptics.faceFrame, picker.bounds)
        XCTAssertEqual(picker.selectionOptics.faceFrame, picker.frame(for: picker.mode))
        picker.controlStyle = .glass; picker.layoutSubtreeIfNeeded()
        XCTAssertEqual(ShelfBrowseMode.allCases.map { picker.frame(for: $0) }, normalFrames)
        picker.controlStyle = .normal; picker.layoutSubtreeIfNeeded()

        // Shortcut opening focuses search with hidden caret and accepts immediate typing + IME.
        let shortcutEditor = try XCTUnwrap(canvas.search.activeEditor)
        XCTAssertEqual(shortcutEditor.insertionPointColor, .clear)
        shortcutEditor.insertText("Al", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil("Typing reveals caret") { shortcutEditor.insertionPointColor == .labelColor && portal.intent.query == "Al" }
        shortcutEditor.setMarkedText("p", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 2, length: 0))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(canvas.composing); XCTAssertEqual(portal.intent.query, "Al")
        shortcutEditor.unmarkText()

        portal.dismiss(.escape)
        try await waitUntil("Dismiss before pinch") { !portal.occupied && !portal.presentationAnimating }

        // Fresh pinch opening on the reused panel resets to hidden caret while allowing typing.
        func pose(_ token: UInt, _ dir: ShelfPinchDirection, _ amount: Double, _ phase: ShelfPinchSnapshot.Phase = .tracking, velocity: Double = 0) {
            portal.trackGesture(.init(token: token, direction: dir, ownsGesture: true, amount: amount, velocity: velocity, phase: phase), at: anchor, on: screen, style: .init())
        }
        pose(1, .inward, 0.48); pose(1, .inward, 0.48, .ended, velocity: 2.4)
        try await waitUntil("Pinch open") { portal.intent.wantsVisible && !portal.presentationAnimating && canvas.search.activeEditor != nil }
        let pinchEditor = try XCTUnwrap(canvas.search.activeEditor)
        XCTAssertEqual(pinchEditor.insertionPointColor, .clear)

        // Cmd-F / explicit focus reveals caret; cancelled outward pinch preserves active editing.
        canvas.focusSearch()
        try await waitUntil("Explicit focus reveals caret") { pinchEditor.insertionPointColor == .labelColor }
        pinchEditor.insertText("Beta", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil("Pinch query") { portal.intent.query == "Beta" }
        let caretRange = NSRange(location: 2, length: 0)
        pinchEditor.setSelectedRange(caretRange)

        pose(2, .outward, 0.18); pose(2, .outward, 0.10, .ended)
        try await waitUntil("Cancelled outward pinch settle") { portal.intent.wantsVisible && !portal.presentationAnimating }
        let retainedEditor = try XCTUnwrap(canvas.search.activeEditor)
        XCTAssertEqual(retainedEditor.string, "Beta")
        XCTAssertEqual(retainedEditor.selectedRange(), caretRange)
        XCTAssertEqual(retainedEditor.insertionPointColor, .labelColor)

        // ShelfPanel routes standard Edit shortcuts natively to the search editor without mutating NSApp.mainMenu.
        let originalMainMenu = NSApp.mainMenu
        let panel = try XCTUnwrap(portal.panel)
        let cmdA = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ))
        XCTAssertTrue(panel.performKeyEquivalent(with: cmdA))
        XCTAssertEqual(retainedEditor.selectedRange(), NSRange(location: 0, length: 4))
        // Native Command+F matching ignores Caps Lock and non-US physical keyCodes, and rejects Option+Command+F.
        let colemakCapsCmdF = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .capsLock], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil,
            characters: "f", charactersIgnoringModifiers: "F", isARepeat: false, keyCode: 14
        ))
        let optCmdF = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil,
            characters: "ƒ", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        XCTAssertEqual(LocalKeyEquivalentMenu.command(for: colemakCapsCmdF), "f")
        XCTAssertNil(LocalKeyEquivalentMenu.command(for: optCmdF))
        XCTAssertTrue(NSApp.mainMenu === originalMainMenu)

        try await portal.stop()
    }
}
