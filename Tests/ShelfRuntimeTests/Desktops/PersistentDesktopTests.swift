import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class PersistentDesktopTests: XCTestCase {
    @MainActor private func desktops() throws -> (DisplayState,ActiveSpace,UInt64) {
        _ = NSApplication.shared
        let api = PrivateWindowAPI.shared, states = api.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let current = states[display.uuid],
              let other = api.desktopSpaceIDs()?[display.uuid]?.first(where: { $0 != current.id }) else {
            throw XCTSkip("Requires two ordinary desktops")
        }
        return (display,current,other)
    }

    @MainActor private func preparedController(display: DisplayState, current: ActiveSpace, other: UInt64) throws -> (TaskbarController, BarPanel, BarPanel, () -> Void) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.screen-change-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
            readActiveSpaces: { [display.uuid:current] })
        let cleanup: () -> Void = {
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.fullscreenPointerTimer?.invalidate()
            c.desktopPanelCache.removeAll(); c.panels.values.forEach { $0.stopPresentation() }
            c.workArea.stop(); c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false
        c.displays = [display]; c.activeSpaces = [display.uuid:current.id]
        c.desktopPanelCache.desktops[display.geometry.id] = [current.id,other]
        c.rebuildPanels(); c.prepareNextDesktopPanel()
        let inactive = try XCTUnwrap(c.desktopPanelCache.panels[.init(display: display.geometry.id,space: other)])
        let ready = expectation(description: "Both desktop surfaces published")
        inactive.presentationSettled = { inactive.presentationSettled = nil; ready.fulfill() }
        wait(for: [ready],timeout: 2)
        let active = try XCTUnwrap(c.panels[display.geometry.id])
        return (c,active,inactive,cleanup)
    }

    @MainActor func testScreenChangesRetainPublishedDesktopSurfaces() throws {
        let (display,current,other) = try desktops()
        let (c,active,inactive,cleanup) = try preparedController(display: display,current: current,other: other)
        defer { cleanup() }
        let windows = c.desktopPanelCache.panels.mapValues { $0.windowNumber }
        XCTAssertTrue(active.hasPersistentDesktopSurface); XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        // Dock produces duplicate notifications with identical display geometry.
        for _ in 0..<4 {
            XCTAssertFalse(c.screenParametersDidChange([display]))
            XCTAssertEqual(c.desktopPanelCache.panels.mapValues { $0.windowNumber },windows)
            XCTAssertTrue(active.hasPersistentDesktopSurface); XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        }
        var resized = display
        resized.geometry.scale += 1
        XCTAssertTrue(c.screenParametersDidChange([resized]),"Real scale changes still reconcile geometry")
        XCTAssertEqual(c.desktopPanelCache.panels.mapValues { $0.windowNumber },windows)
        XCTAssertTrue(active.hasPersistentDesktopSurface); XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        resized.geometry.frame.origin.x += 20
        XCTAssertTrue(c.screenParametersDidChange([resized]),"Display arrangement changes must be detected")
        XCTAssertEqual(c.desktopPanelCache.panels.mapValues { $0.windowNumber },windows)
        XCTAssertTrue(active.hasPersistentDesktopSurface); XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        c.settings.autoHideTaskbar = true; c.render()
        XCTAssertFalse(inactive.isVisible)
        c.rebuildPanels()
        XCTAssertFalse(inactive.isVisible,"Reconciliation must not publish auto-hidden desktops")
        XCTAssertTrue(c.screenParametersDidChange([]))
        XCTAssertTrue(c.panels.isEmpty); XCTAssertTrue(c.desktopPanelCache.panels.isEmpty)
        XCTAssertFalse(active.isVisible); XCTAssertFalse(inactive.isVisible)
    }

    @MainActor func testAddingAndRemovingDisplayRetainsPrimaryDesktopSurfaces() throws {
        let (display,current,other) = try desktops()
        guard let added = DisplayState.read().first(where: { $0.geometry.id != display.geometry.id }) else {
            throw XCTSkip("Requires at least two displays")
        }
        let (c,active,inactive,cleanup) = try preparedController(display: display,current: current,other: other)
        defer { cleanup() }
        XCTAssertTrue(c.screenParametersDidChange([display,added]))
        let addedPanel = try XCTUnwrap(c.panels[added.geometry.id])
        XCTAssertTrue(c.panels[display.geometry.id] === active)
        XCTAssertTrue(active.hasPersistentDesktopSurface); XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        XCTAssertTrue(c.screenParametersDidChange([display]))
        XCTAssertNil(c.panels[added.geometry.id]); XCTAssertFalse(addedPanel.isVisible)
        XCTAssertTrue(active.hasPersistentDesktopSurface); XCTAssertTrue(inactive.hasPersistentDesktopSurface)
    }

}
