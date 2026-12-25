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

        for title in [L10n.tr("Display Style"), L10n.tr("Pin to Taskbar"), L10n.tr("Exclude from Taskbar")] {
            let item = try XCTUnwrap(windowMenu.items.first { $0.title == title }, "Missing item \(title)")
            XCTAssertNotNil(item.image, "Expected image on \(title)")
            if #available(macOS 27.0, *) {
                XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
            }
        }
        for title in [L10n.tr("Minimize"), L10n.tr("Close Window"), L10n.fmt("Quit %@", "Fixture")] {
            let item = try XCTUnwrap(windowMenu.items.first { $0.title == title }, "Missing item \(title)")
            XCTAssertNil(item.image, "Expected no image on \(title)")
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
}
