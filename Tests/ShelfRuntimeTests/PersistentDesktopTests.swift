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

    @MainActor func testInactiveSurfacePublishesBeforeArrivalWithoutSwitchingDesktops() throws {
        let (display,current,other) = try desktops()
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = other
        panel.keepsDesktopSurfaceReady = true; panel.keepsDesktopSurfaceVisible = true
        let published = expectation(description: "Inactive desktop drawn and published")
        panel.presentationSettled = { panel.presentationSettled = nil; published.fulfill() }
        panel.prepareDesktopChange(); panel.warmDesktopSurface()
        XCTAssertEqual(panel.alphaValue,0,"First publication must still wait for drawing")
        wait(for: [published],timeout: 2)
        XCTAssertTrue(panel.hasPersistentDesktopSurface)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertEqual(PrivateWindowAPI.shared.activeSpaceStates()[display.uuid],current)
        XCTAssertEqual(Set(try XCTUnwrap(PrivateWindowAPI.shared.spaces(UInt32(panel.windowNumber)))),[other])
        let rows = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] ?? []
        let row = try XCTUnwrap(rows.first { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber })
        XCTAssertEqual(row[kCGWindowAlpha as String] as? Double,1)
        let onscreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []
        XCTAssertFalse(onscreen.contains { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber },
                       "An opaque inactive surface must not cover the current desktop")
        panel.parkDesktopSurface()
        XCTAssertTrue(panel.hasPersistentDesktopSurface,"Departure must retain the published surface")
        XCTAssertFalse(panel.desktopArrivalPending)
    }

    @MainActor func testPublicationRejectsForeignMembershipAndDeletedDesktop() throws {
        let (display,_,other) = try desktops()
        for deleted in [false,true] {
            var membership = [other], catalog: Set<UInt64> = [other]
            let panel = BarPanel(display: display,readDesktopMembership: { _ in membership },
                                 readOrdinaryDesktopSpaces: { catalog })
            panel.desktopPresentationSpace = other
            panel.keepsDesktopSurfaceReady = true; panel.keepsDesktopSurfaceVisible = true
            panel.prepareDesktopChange(); panel.warmDesktopSurface()
            if deleted { catalog = [] } else { membership.append(other+100_000) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            XCTAssertFalse(panel.isVisible,"Invalid membership must cancel inactive publication")
            XCTAssertFalse(panel.desktopArrivalPending)
            panel.stopPresentation()
        }
    }

    @MainActor func testAutoHideCancelsPublicationAndPersistenceCanResume() throws {
        let (display,_,other) = try desktops()
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = other
        panel.keepsDesktopSurfaceReady = true; panel.keepsDesktopSurfaceVisible = true
        panel.prepareDesktopChange(); panel.warmDesktopSurface()
        panel.keepsDesktopSurfaceVisible = false; panel.keepsDesktopSurfaceReady = false
        panel.prepareDesktopChange()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(panel.isVisible); XCTAssertEqual(panel.alphaValue,0)
        panel.setPresented(false,animated: false)
        panel.keepsDesktopSurfaceReady = true; panel.keepsDesktopSurfaceVisible = true
        let resumed = expectation(description: "Previously hidden desktop resumes persistence")
        panel.presentationSettled = { panel.presentationSettled = nil; resumed.fulfill() }
        panel.prepareDesktopChange(); panel.warmDesktopSurface()
        wait(for: [resumed],timeout: 2)
        XCTAssertTrue(panel.hasPersistentDesktopSurface)
        XCTAssertEqual(panel.hiddenProgress,0)
    }

    @MainActor func testEmptyDesktopsPersistAndReconcileWithoutAnArrivalBarrier() throws {
        let (display,current,other) = try desktops()
        var active = current
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.persistent-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
            readActiveSpaces: { [display.uuid:active] },persistentDesktopBars: true)
        defer {
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.fullscreenPointerTimer?.invalidate()
            c.desktopPanelCache.removeAll(); c.panels.values.forEach { $0.stopPresentation() }
            c.workArea.stop(); c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false
        c.settings.allSpaces = false; c.settings.groupItemsByApp = false
        c.displays = [display]; c.activeSpaces = [display.uuid:current.id]
        c.desktopPanelCache.desktops[display.geometry.id] = [current.id,other]
        c.panels[display.geometry.id] = c.makePanel(display: display)
        c.render(); c.prepareNextDesktopPanel()
        let inactive = try XCTUnwrap(c.desktopPanelCache.panels[.init(display: display.geometry.id,space: other)])
        let published = expectation(description: "Even an unvisited empty desktop gets its bar")
        inactive.presentationSettled = { inactive.presentationSettled = nil; published.fulfill() }
        wait(for: [published],timeout: 2)
        XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        XCTAssertTrue(inactive.buttons.isEmpty)
        // A rejected publication must retry even with an unchanged snapshot.
        inactive.orderOut(nil)
        let retried = expectation(description: "Unchanged inactive bar republished")
        inactive.presentationSettled = { inactive.presentationSettled = nil; retried.fulfill() }
        XCTAssertTrue(c.prepareNextDesktopPanel())
        wait(for: [retried],timeout: 2)
        XCTAssertTrue(inactive.hasPersistentDesktopSurface)
        c.windows = [TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 2),appName: "Fixture",
            bundleID: "test.fixture",title: "Created on inactive desktop",frame: display.geometry.frame.insetBy(dx: 100,dy: 100),
            spaces: [other],minimized: false,fullScreen: false,appHidden: false,focused: false,nativeFullscreen: false)]
        c.prepareNextDesktopPanel()
        XCTAssertEqual(inactive.buttons.first?.text,"Created on inactive desktop")
        XCTAssertTrue(inactive.hasPersistentDesktopSurface,"Background updates must not hide a published bar")
        let outgoing = try XCTUnwrap(c.panels[display.geometry.id])
        active = ActiveSpace(id: other,kind: .desktop); c.activeSpaceDidChange()
        XCTAssertTrue(c.panels[display.geometry.id] === inactive)
        XCTAssertFalse(inactive.desktopArrivalPending,"Arrival must use the already published surface")
        XCTAssertEqual(inactive.alphaValue,1)
        c.prepareNextDesktopPanel()
        XCTAssertTrue(outgoing.hasPersistentDesktopSurface)
        XCTAssertTrue(outgoing.ignoresMouseEvents)
        c.settings.autoHideTaskbar = true; c.render()
        XCTAssertFalse(outgoing.isVisible,"Auto-hide must also hide the inactive desktops")
        XCTAssertFalse(outgoing.keepsDesktopSurfaceVisible)
    }
}
