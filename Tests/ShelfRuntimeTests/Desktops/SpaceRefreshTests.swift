import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class SpaceRefreshTests: XCTestCase {
    private final class SpaceSnapshot {
        var value: [String:UInt64]
        var kind = ActiveSpace.Kind.desktop
        init(_ value: [String:UInt64]) { self.value = value }
    }
    @MainActor private func withController(_ body: (TaskbarController,DisplayState,SpaceSnapshot) throws -> Void) throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Native controller tests require display access") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.space-refresh-test."+UUID().uuidString
        let latest = SpaceSnapshot([display.uuid: UInt64(2)])
        let controller = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
                                          readActiveSpaces: { latest.value.mapValues { ActiveSpace(id: $0,kind: latest.kind) } })
        defer {
            controller.debounce?.cancel(); controller.fullscreenFollowup?.cancel()
            controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.desktopPanelCache.removeAll(); controller.panels.values.forEach { $0.stopPresentation() }
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        controller.displays = [display]
        controller.settings.allSpaces = false
        controller.settings.keepTaskbarSpaceClear = false
        controller.settings.autoHideTaskbar = false
        controller.activeSpaces = [display.uuid: 1,"peer": 99]
        controller.desktopPanelCache.desktops[display.geometry.id] = [1,2]
        try body(controller,display,latest)
    }

    private func window(_ id: UInt32, space: UInt64, display: DisplayState) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: id),appName: "Fixture",bundleID: "test.fixture",
                      title: "Window \(id)",frame: display.geometry.frame.insetBy(dx: 100,dy: 100),spaces: [space],
                      minimized: false,fullScreen: false,appHidden: false,focused: false)
    }

    @MainActor func testOldScanCannotRestorePreviousSpaceOrRemoveCachedWindows() throws {
        try withController { c,display,_ in
            let first = window(1,space: 1,display: display), second = window(2,space: 2,display: display)
            c.windows = [first,second]
            let oldRevision = c.spaceRevision
            c.activeSpaceDidChange()
            var result = WindowScan(windows: [],successfulPIDs: [42],runningPIDs: [42],
                                    activeSpaces: [display.uuid: 1],confirmedClosed: [second.identity],
                                    serverWindowIDs: [],fullscreenSurfaces: [],frontPID: nil,presentingPID: nil)
            XCTAssertFalse(c.acceptScan(result,spaceRevision: oldRevision))
            XCTAssertEqual(c.activeSpace(for: display),2)
            XCTAssertEqual(c.windows.map(\.identity),[first.identity,second.identity])
            result.windows = [first,second]; result.windows[1].title = "Fresh title"
            result.activeSpaces = [display.uuid: 2]; result.confirmedClosed = []; result.serverWindowIDs = [1,2]
            XCTAssertTrue(c.acceptScan(result,spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows(on: display).first?.title,"Fresh title")
            XCTAssertEqual(c.activeSpaces["peer"],99,"Partial queries retain other displays' mappings")
        }
    }

}
