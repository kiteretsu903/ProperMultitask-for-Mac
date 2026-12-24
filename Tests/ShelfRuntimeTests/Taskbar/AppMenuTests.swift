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
        for title in ["Open", "Show in Finder"] {
            XCTAssertFalse(try XCTUnwrap(closed.first { $0.title == title }).enabled)
        }
        XCTAssertFalse(closed.contains { $0.title.hasPrefix("Quit ") })

        let id = "com.apple.finder"
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
            throw XCTSkip("Requires a running Finder")
        }
        func titles() -> Set<String> { Set(controller.pinnedContextMenu(id).items.filter(\.enabled).map(\.title)) }
        let running = titles()
        XCTAssertTrue(["Open", "Show in Finder", "Quit \(finder.localizedName ?? id)"].allSatisfy(running.contains))
        XCTAssertFalse(running.contains("Close Window"))

        for number in 1...2 {
            controller.windows.append(TrackedWindow(
                identity: .init(pid: finder.processIdentifier, launched: 1, windowID: UInt32(number)),
                appName: "Finder", bundleID: id, title: "Window \(number)",
                frame: NSRect(x: 100, y: 100, width: 480, height: 320), spaces: [2],
                minimized: false, appHidden: false, focused: false))
            let menu = titles()
            XCTAssertFalse(menu.contains("Open"))
            XCTAssertTrue(menu.contains("Show in Finder"))
            XCTAssertTrue(menu.contains(number == 1 ? "Close Window" : "Close All"))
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

        for title in ["Display Style", "Pin to Taskbar", "Exclude from Taskbar"] {
            let item = try XCTUnwrap(windowMenu.items.first { $0.title == title }, "Missing item \(title)")
            XCTAssertNotNil(item.image, "Expected image on \(title)")
            if #available(macOS 27.0, *) {
                XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
            }
        }
        for title in ["Minimize", "Close Window", "Quit Fixture"] {
            let item = try XCTUnwrap(windowMenu.items.first { $0.title == title }, "Missing item \(title)")
            XCTAssertNil(item.image, "Expected no image on \(title)")
        }

        let statusMenu = NSHostingMenu(rootView: AppMenuContent(menu: controller.statusMenu()))
        statusMenu.update()

        for title in ["Taskbar Style", "Show Windows From", "Settings…"] {
            let item = try XCTUnwrap(statusMenu.items.first { $0.title == title })
            XCTAssertNotNil(item.image, "Expected image on \(title)")
            if #available(macOS 27.0, *) {
                XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
            }
        }
        for title in ["Auto-hide Taskbar", "Quit ProperTaskbar"] {
            let item = try XCTUnwrap(statusMenu.items.first { $0.title == title }, "Missing item \(title)")
            XCTAssertNil(item.image, "Expected no image on \(title)")
        }

        let styleSubmenu = try XCTUnwrap(statusMenu.items.first { $0.title == "Taskbar Style" }?.submenu)
        styleSubmenu.delegate?.menuNeedsUpdate?(styleSubmenu)
        styleSubmenu.update()
        for title in ["Continuous Bar", "Floating Capsules"] {
            let item = try XCTUnwrap(styleSubmenu.items.first { $0.title == title }, "Missing style item \(title)")
            XCTAssertNotNil(item.image, "Expected image on \(title)")
            if #available(macOS 27.0, *) {
                XCTAssertEqual(item.preferredImageVisibility, .visible, "Expected .visible on \(title)")
            }
        }

        let scopeSubmenu = try XCTUnwrap(statusMenu.items.first { $0.title == "Show Windows From" }?.submenu)
        scopeSubmenu.delegate?.menuNeedsUpdate?(scopeSubmenu)
        scopeSubmenu.update()
        let currentDesktopItem = try XCTUnwrap(scopeSubmenu.items.first { $0.title == "Current Desktop" })
        let allDesktopsItem = try XCTUnwrap(scopeSubmenu.items.first { $0.title == "All Desktops" })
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
        for title in ["Taskbar Style", "Show Windows From", "Auto-hide Taskbar", "Settings…", "Quit ProperTaskbar"] {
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
        let autoHideItem = try XCTUnwrap(hosted.items.first { $0.title == "Auto-hide Taskbar" })
        XCTAssertEqual(autoHideItem.state, .on)
        let scopeSubmenu = try XCTUnwrap(hosted.items.first { $0.title == "Show Windows From" }?.submenu)
        scopeSubmenu.delegate?.menuNeedsUpdate?(scopeSubmenu)
        scopeSubmenu.update()
        XCTAssertEqual(try XCTUnwrap(scopeSubmenu.items.first { $0.title == "Current Desktop" }).state, .off)
        XCTAssertEqual(try XCTUnwrap(scopeSubmenu.items.first { $0.title == "All Desktops" }).state, .on)
    }
}
