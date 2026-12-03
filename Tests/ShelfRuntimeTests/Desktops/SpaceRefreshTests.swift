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
                                          readActiveSpaces: { latest.value.mapValues { ActiveSpace(id: $0,kind: latest.kind) } },
                                          persistentDesktopBars: true)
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

    @MainActor func testSpaceChangeBypassesQueuedMaintenanceRender() throws {
        try withController { c,display,latest in
            c.windows = [window(2,space:2,display:display)]
            let panel = outgoingPanel(c,display:display)
            defer { c.motionWork.stop(); panel.stopPresentation() }
            c.motionWork.shouldDefer = { true }
            c.render()
            XCTAssertEqual(c.motionWork.pendingCount,1)
            XCTAssertEqual(panel.renderedSpace,1)
            c.activeSpaceDidChange()
            let destination = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertFalse(destination === panel)
            XCTAssertEqual(destination.renderedSpace,2,"Space changes must not wait behind a queued maintenance render")
            XCTAssertEqual(destination.buttons.first?.accessibilityIdentifier(),"window-2")
        }
    }

    func testSpaceMetadataUsesOuterDisplayAndKeepsUnknownTypesUnknown() {
        let result = PrivateWindowAPI.decodeActiveSpaces([
            ["Display Identifier":"external","Current Space":["Display Identifier":"different","id64":12,"type":4]],
            ["Display Identifier":"desktop","Current Space":["id64":13,"type":0]],
            ["Display Identifier":"unknown","Current Space":["id64":14,"type":99]],
            ["Display Identifier":"missing","Current Space":["id64":15]]
        ])
        XCTAssertEqual(result["external"],ActiveSpace(id: 12,kind: .fullscreen))
        XCTAssertNil(result["different"])
        XCTAssertEqual(result["desktop"]?.kind,.desktop)
        XCTAssertEqual(result["unknown"]?.kind,.unknown)
        XCTAssertEqual(result["missing"]?.kind,.unknown)
    }

    @MainActor private func outgoingPanel(_ c: TaskbarController, display: DisplayState) -> BarPanel {
        // Never ordered front: exercises the production render path without a
        // second visible taskbar or any changes to the user's windows.
        let panel = BarPanel(display: display)
        panel.shelfButton.frame = NSRect(x: 200,y: 3,width: 32,height: 32)
        let button = TaskButton(); button.setAccessibilityIdentifier("window-1")
        button.frame = NSRect(x: 240,y: 3,width: 120,height: 32)
        panel.background.controls.addSubview(button); panel.buttons = [button]
        panel.renderedSpace = 1; c.panels[display.geometry.id] = panel
        return panel
    }

    @MainActor func testNativeFullscreenHidesOutgoingTreeBeforeEmptyCachedProjection() throws {
        try withController { c,display,latest in
            c.windows = [window(1,space: 1,display: display)]
            let panel = outgoingPanel(c,display: display), oldButton = panel.buttons[0]
            defer { panel.stopPresentation() }
            let oldFrame = oldButton.frame, oldAnchor = panel.shelfButton.frame
            latest.kind = .fullscreen
            c.activeSpaceDidChange()
            XCTAssertTrue(c.windows(on: display).isEmpty,"The destination is not yet in the app cache")
            XCTAssertTrue(c.fullscreenDetector.hiddenDisplays.isEmpty,"The AX scan has not classified fullscreen yet")
            XCTAssertTrue(c.fullscreenHiddenDisplays.contains(display.geometry.id))
            let overlay = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertFalse(overlay === panel)
            XCTAssertFalse(overlay.targetPresented)
            XCTAssertEqual(panel.buttons.count,1)
            XCTAssertTrue(panel.buttons[0] === oldButton)
            XCTAssertEqual(oldButton.frame,oldFrame)
            XCTAssertEqual(panel.shelfButton.frame,oldAnchor)
            c.panels.removeAll()
            latest.value[display.uuid] = 1; latest.kind = .desktop
            c.activeSpaceDidChange()
            XCTAssertFalse(c.fullscreenHiddenDisplays.contains(display.geometry.id),"Leaving fullscreen clears the Space override")
        }
    }

    @MainActor func testUnknownDestinationRetainsTreeUntilFullscreenClassificationArrives() throws {
        try withController { c,display,latest in
            c.windows = [window(1,space: 1,display: display)]
            let panel = outgoingPanel(c,display: display), oldButton = panel.buttons[0]
            defer { panel.stopPresentation() }
            let oldFrame = oldButton.frame
            latest.kind = .unknown
            c.activeSpaceDidChange()
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.unknown)
            XCTAssertTrue(panel.targetPresented)
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertTrue(panel.buttons[0] === oldButton)
            c.render()
            XCTAssertEqual(oldButton.frame,oldFrame)
            // A subsequent notification can classify the same Space without a new ID.
            latest.kind = .fullscreen
            c.activeSpaceDidChange()
            let overlay = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertFalse(overlay === panel)
            XCTAssertFalse(overlay.targetPresented)
            XCTAssertTrue(panel.buttons[0] === oldButton)
            XCTAssertEqual(oldButton.frame,oldFrame)
        }
    }

    @MainActor func testUnknownEmptyDesktopIsReleasedByFreshServerEvidence() throws {
        try withController { c,display,latest in
            c.windows = [window(1,space: 1,display: display)]
            latest.kind = .unknown
            c.activeSpaceDidChange()
            var result = WindowScan(windows: [],successfulPIDs: [],runningPIDs: [42],activeSpaces: [display.uuid: 2],
                                    confirmedClosed: [],serverWindowIDs: [1],fullscreenSurfaces: nil,frontPID: nil,presentingPID: nil)
            XCTAssertTrue(c.acceptScan(result,spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.unknown)
            result.fullscreenSurfaces = []
            XCTAssertTrue(c.acceptScan(result,spaceRevision: c.spaceRevision))
            XCTAssertNil(c.pendingSpaceTransitions[display.geometry.id])
            XCTAssertFalse(c.shouldHideBar(on: display.geometry.id))
            XCTAssertTrue(c.windows(on: display).isEmpty)
        }
    }

    @MainActor func testCachedDesktopChangesBeforeAnInFlightScanCompletes() throws {
        try withController { c,display,_ in
            c.windows = [window(1,space: 1,display: display),window(2,space: 2,display: display),window(3,space: 2,display: display)]
            c.scanInFlight = true
            XCTAssertEqual(c.windows(on: display).map(\.identity.windowID),[1])
            c.activeSpaceDidChange()
            XCTAssertEqual(c.windows(on: display).map(\.identity.windowID),[2,3])
            XCTAssertEqual(c.windows.count,3,"Cached projection must not drop other desktops' windows")
            XCTAssertTrue(c.scanInFlight,"The old scan has not completed")
            XCTAssertEqual(c.scanCount,0)
            XCTAssertEqual(c.spaceRevision,1)
            XCTAssertNotNil(c.refreshSchedule.deadline,"Fresh reconciliation remains pending while the old scan runs")
            XCTAssertNil(c.debounce,"Busy scans retain a deadline rather than waking a timer that cannot execute")
        }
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

    @MainActor func testRapidReversalRejectsIntermediateScanAndMissingQueryPreservesMapping() throws {
        try withController { c,display,latest in
            c.windows = [window(1,space: 1,display: display),window(2,space: 2,display: display)]
            c.activeSpaceDidChange()
            let middleRevision = c.spaceRevision
            latest.value = [display.uuid: 1]
            c.activeSpaceDidChange()
            XCTAssertEqual(c.windows(on: display).map(\.identity.windowID),[1])
            let late = WindowScan(windows: [],successfulPIDs: [],runningPIDs: [],activeSpaces: [display.uuid: 2],
                                  confirmedClosed: [],serverWindowIDs: [],fullscreenSurfaces: [],frontPID: nil,presentingPID: nil)
            XCTAssertFalse(c.acceptScan(late,spaceRevision: middleRevision))
            latest.value = [:]
            c.activeSpaceDidChange()
            XCTAssertEqual(c.activeSpace(for: display),1)
            XCTAssertEqual(c.activeSpaces["peer"],99)
            XCTAssertEqual(c.windows(on: display).map(\.identity.windowID),[1])
            XCTAssertEqual(c.lastSpaceTransition["changed"] as? Bool,false)
        }
    }
}
