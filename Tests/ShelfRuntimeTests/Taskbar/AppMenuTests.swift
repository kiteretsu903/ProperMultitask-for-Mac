import AppKit
import SwiftUI
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class AppMenuTests: XCTestCase {
    private func makeController() -> (TaskbarController, () -> Void) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("app-menu-test-" + UUID().uuidString)
        let suite = "app.mactaskbar.app-menu-test." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory, e2e: false, settingsSuite: suite, readActiveSpaces: { [:] })
        let cleanup = {
            controller.stopOpeningInputs()
            controller.stopInventoryRefresh()
            controller.debounce?.cancel()
            controller.fullscreenFollowup?.cancel()
            controller.admissionFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate()
            controller.desktopPanelCache.removeAll()
            controller.panels.values.forEach { $0.stopPresentation() }
            controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return (controller, cleanup)
    }

    func testPinnedMenuSeparatesRunningStateFromTrackedWindows() throws {
        _ = NSApplication.shared
        let (controller, cleanup) = makeController()
        defer { cleanup() }

        let closed = controller.pinnedContextMenu("test.closed.\(UUID())").items
        for title in [L10n.tr("Open"), L10n.tr("Show in Finder")] {
            XCTAssertFalse(try XCTUnwrap(closed.first { $0.title == title }).enabled)
        }
        XCTAssertFalse(closed.contains { $0.title == L10n.fmt("Quit %@", "Finder") })

        let id = "com.apple.finder"
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
            throw XCTSkip("Requires a running Finder")
        }
        func titles() -> Set<String> { Set(controller.pinnedContextMenu(id).items.filter(\.enabled).map(\.title)) }
        let running = titles()
        XCTAssertTrue([L10n.tr("Open"), L10n.tr("Show in Finder"), L10n.fmt("Quit %@", finder.localizedName ?? id)].allSatisfy(running.contains))
        XCTAssertFalse(running.contains(L10n.tr("Close Window")))

        for number in 1...2 {
            controller.windows.append(TrackedWindow(
                identity: .init(pid: finder.processIdentifier, launched: 1, windowID: UInt32(number)),
                appName: "Finder", bundleID: id, title: "Window \(number)",
                frame: NSRect(x: 100, y: 100, width: 480, height: 320), spaces: [2],
                minimized: false, appHidden: false, focused: false))
            let menu = titles()
            XCTAssertFalse(menu.contains(L10n.tr("Open")))
            XCTAssertTrue(menu.contains(L10n.tr("Show in Finder")))
            XCTAssertTrue(menu.contains(number == 1 ? L10n.tr("Close Window") : L10n.tr("Close All")))
        }
    }

    func testSelectiveMenuSymbolVisibility() throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Requires NSHostingMenu") }
        _ = NSApplication.shared
        let (controller, cleanup) = makeController()
        defer { cleanup() }

        let window = TrackedWindow(
            identity: .init(pid: 42, launched: 1, windowID: 1),
            appName: "Fixture",
            bundleID: "test.app-menu",
            title: "Window 1",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )

        let windowMenu = NSHostingMenu(rootView: AppMenuContent(menu: controller.contextMenu(window, pinned: false)))
        windowMenu.update()

        let nativeWindowMenu = AppContextMenuPresenter().makeMenu(controller.contextMenu(window, pinned: false))

        for candidate in [windowMenu as NSMenu, nativeWindowMenu] {
            for title in [L10n.tr("Display Style"), L10n.tr("Pin to Taskbar"), L10n.tr("Exclude from Taskbar")] {
                let item = try XCTUnwrap(candidate.items.first { $0.title == title }, "Missing item \(title)")
                XCTAssertNotNil(item.image, "Expected image on \(title)")
                if #available(macOS 27.0, *) {
                    XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
                }
            }
            for title in [L10n.tr("Minimize"), L10n.tr("Close Window"), L10n.fmt("Quit %@", "Fixture")] {
                let item = try XCTUnwrap(candidate.items.first { $0.title == title }, "Missing item \(title)")
                XCTAssertNil(item.image, "Expected no image on \(title)")
            }
        }

        let statusMenu = NSHostingMenu(rootView: AppMenuContent(menu: controller.statusMenu()))
        statusMenu.update()

        for title in [L10n.tr("Taskbar Style"), L10n.tr("Show Windows From"), L10n.tr("Settings…")] {
            let item = try XCTUnwrap(statusMenu.items.first { $0.title == title })
            XCTAssertNotNil(item.image, "Expected image on \(title)")
            if #available(macOS 27.0, *) {
                XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
            }
        }
        for title in [L10n.tr("Auto-hide Taskbar"), L10n.tr("Quit ProperTaskbar")] {
            let item = try XCTUnwrap(statusMenu.items.first { $0.title == title }, "Missing item \(title)")
            XCTAssertNil(item.image, "Expected no image on \(title)")
        }

        let styleSubmenu = try XCTUnwrap(statusMenu.items.first { $0.title == L10n.tr("Taskbar Style") }?.submenu)
        styleSubmenu.delegate?.menuNeedsUpdate?(styleSubmenu)
        styleSubmenu.update()
        for title in [L10n.tr("Continuous Bar"), L10n.tr("Floating Capsules")] {
            let item = try XCTUnwrap(styleSubmenu.items.first { $0.title == title }, "Missing style item \(title)")
            XCTAssertNotNil(item.image, "Expected image on \(title)")
            if #available(macOS 27.0, *) {
                XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
            }
        }

        let scopeSubmenu = try XCTUnwrap(statusMenu.items.first { $0.title == L10n.tr("Show Windows From") }?.submenu)
        scopeSubmenu.delegate?.menuNeedsUpdate?(scopeSubmenu)
        scopeSubmenu.update()
        let currentDesktopItem = try XCTUnwrap(scopeSubmenu.items.first { $0.title == L10n.tr("Current Desktop") })
        let allDesktopsItem = try XCTUnwrap(scopeSubmenu.items.first { $0.title == L10n.tr("All Desktops") })
        XCTAssertEqual(currentDesktopItem.state, .on)
        XCTAssertEqual(allDesktopsItem.state, .off)
        XCTAssertNil(currentDesktopItem.image)
        XCTAssertNil(allDesktopsItem.image)
    }

    func testStatusMenuBarPopulatesAndTracksControllerMutations() throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Requires NSHostingMenu") }
        _ = NSApplication.shared
        let (controller, cleanup) = makeController()
        defer { cleanup() }

        let visibility = StatusMenuBarVisibility()
        let model = StatusMenuBarModel()
        let hosted = NSHostingMenu(rootView: StatusMenuBarContent(model: model))
        hosted.update()
        XCTAssertTrue(hosted.items.isEmpty)

        let sync = { [weak controller] in
            guard let controller else { return }
            visibility.setInserted(controller.settings.showMenuBarIcon)
            model.update(controller.statusMenu())
        }
        controller.onStatusMenuChange = sync
        sync()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        hosted.delegate?.menuNeedsUpdate?(hosted)
        hosted.update()
        for title in [L10n.tr("Taskbar Style"), L10n.tr("Show Windows From"), L10n.tr("Auto-hide Taskbar"), L10n.tr("Settings…"), L10n.tr("Quit ProperTaskbar")] {
            XCTAssertTrue(hosted.items.contains { $0.title == title }, "Missing status menu item \(title)")
        }

        controller.settings.autoHideTaskbar = true
        controller.settings.allSpaces = true
        controller.settings.showMenuBarIcon = false
        controller.refreshSetupAlerts()
        XCTAssertFalse(visibility.isInserted)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        hosted.delegate?.menuNeedsUpdate?(hosted)
        hosted.update()
        let autoHideItem = try XCTUnwrap(hosted.items.first { $0.title == L10n.tr("Auto-hide Taskbar") })
        XCTAssertEqual(autoHideItem.state, .on)
        let scopeSubmenu = try XCTUnwrap(hosted.items.first { $0.title == L10n.tr("Show Windows From") }?.submenu)
        scopeSubmenu.delegate?.menuNeedsUpdate?(scopeSubmenu)
        scopeSubmenu.update()
        XCTAssertEqual(try XCTUnwrap(scopeSubmenu.items.first { $0.title == L10n.tr("Current Desktop") }).state, .off)
        XCTAssertEqual(try XCTUnwrap(scopeSubmenu.items.first { $0.title == L10n.tr("All Desktops") }).state, .on)
    }

    func testNativeContextMenuPreservesAttributesAndOptionAlternate() throws {
        _ = NSApplication.shared
        let presenter = AppContextMenuPresenter()

        var events: [String] = []
        var sub = AppMenu()
        sub.command("Checked Child", checked: true) { events.append("checked") }
        sub.command("Unchecked Child", symbol: "star", checked: false) { events.append("unchecked") }

        var menu = AppMenu()
        menu.command("Disabled Action", enabled: false) { events.append("disabled") }
        menu.divider()
        menu.submenu("Sub", symbol: "folder", sub)
        menu.command(
            "Quit Fixture",
            alternate: .init(title: "Force Quit Fixture", symbol: "exclamationmark.octagon") {
                events.append("force-quit")
            }
        ) {
            events.append("quit")
        }

        let native = presenter.makeMenu(menu)
        XCTAssertFalse(native.autoenablesItems)
        XCTAssertEqual(native.items.count, 5)

        let disabled = native.items[0]
        XCTAssertEqual(disabled.title, "Disabled Action")
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertNil(disabled.image)

        XCTAssertTrue(native.items[1].isSeparatorItem)

        let subItem = native.items[2]
        XCTAssertEqual(subItem.title, "Sub")
        XCTAssertTrue(subItem.isEnabled)
        XCTAssertNotNil(subItem.image)
        if #available(macOS 27.0, *) {
            XCTAssertEqual(subItem.preferredImageVisibility, .visible)
        }
        let submenu = try XCTUnwrap(subItem.submenu)
        XCTAssertFalse(submenu.autoenablesItems)
        XCTAssertEqual(submenu.items.count, 2)
        XCTAssertEqual(submenu.items[0].state, .on)
        XCTAssertNil(submenu.items[0].image)
        XCTAssertEqual(submenu.items[1].state, .off)
        XCTAssertNotNil(submenu.items[1].image)
        if #available(macOS 27.0, *) {
            XCTAssertEqual(submenu.items[1].preferredImageVisibility, .visible)
        }

        let primary = native.items[3]
        let alternate = native.items[4]
        XCTAssertEqual(primary.title, "Quit Fixture")
        XCTAssertFalse(primary.isAlternate)
        XCTAssertEqual(primary.keyEquivalent, "")
        XCTAssertEqual(primary.keyEquivalentModifierMask, [])
        XCTAssertNil(primary.image)

        XCTAssertEqual(alternate.title, "Force Quit Fixture")
        XCTAssertTrue(alternate.isAlternate)
        XCTAssertEqual(alternate.keyEquivalent, "")
        XCTAssertEqual(alternate.keyEquivalentModifierMask, [.option])
        XCTAssertNotNil(alternate.image)
        if #available(macOS 27.0, *) {
            XCTAssertEqual(alternate.preferredImageVisibility, .visible)
        }

        native.performActionForItem(at: 0)
        native.performActionForItem(at: 3)
        native.performActionForItem(at: 4)
        submenu.performActionForItem(at: 0)
        XCTAssertEqual(events, ["quit", "force-quit", "checked"])
    }

    func testAppContextMenusExposeOptionForceQuitAndValidateProcessIdentity() throws {
        _ = NSApplication.shared
        let (controller, cleanup) = makeController()
        defer { cleanup() }

        let presenter = AppContextMenuPresenter()
        let window1 = TrackedWindow(
            identity: .init(pid: 42, launched: 1, windowID: 1),
            appName: "Fixture",
            bundleID: "test.app-menu",
            title: "Window 1",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: true
        )
        let window2 = TrackedWindow(
            identity: .init(pid: 42, launched: 1, windowID: 2),
            appName: "Fixture",
            bundleID: "test.app-menu",
            title: "Window 2",
            frame: NSRect(x: 120, y: 120, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )

        func assertForceQuitPair(in menu: AppMenu, appName: String) throws {
            let quitTitle = L10n.fmt("Quit %@", appName)
            let forceQuitTitle = L10n.fmt("Force Quit %@", appName)
            let modelQuit = try XCTUnwrap(menu.items.first { $0.title == quitTitle }, "Missing \(quitTitle)")
            XCTAssertEqual(modelQuit.alternate?.title, forceQuitTitle)

            let native = presenter.makeMenu(menu)
            let quitIndex = try XCTUnwrap(native.items.firstIndex { $0.title == quitTitle })
            XCTAssertLessThan(quitIndex + 1, native.items.count)
            let primary = native.items[quitIndex]
            let alternate = native.items[quitIndex + 1]
            XCTAssertFalse(primary.isAlternate)
            XCTAssertEqual(primary.keyEquivalent, "")
            XCTAssertEqual(primary.keyEquivalentModifierMask, [])
            XCTAssertEqual(alternate.title, forceQuitTitle)
            XCTAssertTrue(alternate.isAlternate)
            XCTAssertEqual(alternate.keyEquivalent, "")
            XCTAssertEqual(alternate.keyEquivalentModifierMask, [.option])
            XCTAssertTrue(alternate.isEnabled)
            XCTAssertNil(alternate.image)
        }

        // Single capsule / preview card menu
        try assertForceQuitPair(in: controller.contextMenu(window1, pinned: false), appName: "Fixture")
        // Merged capsule menu
        try assertForceQuitPair(in: controller.mergedContextMenu([window1, window2], pinned: true), appName: "Fixture")

        // Windowless running pinned capsule menu + process identity validation
        let finderID = "com.apple.finder"
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first else {
            throw XCTSkip("Requires a running Finder")
        }
        let finderName = finder.localizedName ?? finderID
        let pinnedMenu = controller.pinnedContextMenu(finderID)
        try assertForceQuitPair(in: pinnedMenu, appName: finderName)

        // Stale launch timestamp must be rejected without touching the live process or surfacing a quit error.
        let staleFinderWindow = TrackedWindow(
            identity: .init(pid: finder.processIdentifier, launched: 1, windowID: 99),
            appName: finderName,
            bundleID: finderID,
            title: "Stale",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )
        controller.notice = ""
        controller.forceQuitWindowApp(staleFinderWindow)
        XCTAssertEqual(controller.notice, "")

        // Matching process identity reaches RunningAppsMonitor (which safely refuses Finder) and reports notice.
        let launched = try XCTUnwrap(ProcessLaunch.kernelTime(finder.processIdentifier))
        let liveFinderWindow = TrackedWindow(
            identity: .init(pid: finder.processIdentifier, launched: launched, windowID: 100),
            appName: finderName,
            bundleID: finderID,
            title: "Live",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )
        controller.forceQuitWindowApp(liveFinderWindow)
        XCTAssertEqual(controller.notice, L10n.tr("The app could not quit."))

        // Windowless pinned Force Quit on Finder also routes through RunningAppsMonitor and reports notice.
        controller.notice = ""
        let pinnedNative = presenter.makeMenu(pinnedMenu)
        let forceQuitIndex = try XCTUnwrap(pinnedNative.items.firstIndex { $0.title == L10n.fmt("Force Quit %@", finderName) })
        pinnedNative.performActionForItem(at: forceQuitIndex)
        XCTAssertEqual(controller.notice, L10n.tr("The app could not quit."))
    }
}
