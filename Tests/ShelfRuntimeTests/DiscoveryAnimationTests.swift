import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class DiscoveryAnimationTests: XCTestCase {
    @MainActor private func withController(_ body: (TaskbarController,DisplayState,ActiveSpace) throws -> Void) throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,"System Reduce Motion disables animations")
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let current = states[display.uuid] else { throw XCTSkip("Requires an ordinary native desktop") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.discovery-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
            readActiveSpaces: { [display.uuid:current] },persistentDesktopBars: true)
        defer {
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.fullscreenPointerTimer?.invalidate()
            c.desktopPanelCache.removeAll(); c.panels.values.forEach { $0.stopPresentation() }
            c.workArea.stop(); c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        c.displays = [display]; c.activeSpaces = [display.uuid:current.id]
        c.desktopPanelCache.desktops[display.geometry.id] = [current.id]
        c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false
        c.settings.allSpaces = false; c.settings.groupItemsByApp = false; c.settings.alignment = .center
        c.panels[display.geometry.id] = c.makePanel(display: display)
        try body(c,display,current)
    }

    private func scan(_ ids: [UInt32], display: DisplayState, space: ActiveSpace, icon: NSImage? = nil) -> WindowScan {
        let windows = ids.map { id in
            TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: id),appName: "Fixture",bundleID: "test.fixture",
                title: "Window \(id)",frame: display.geometry.frame.insetBy(dx: 100,dy: 100),spaces: [space.id],
                minimized: false,fullScreen: false,appHidden: false,focused: false,nativeFullscreen: false)
        }
        var result = WindowScan(windows: windows,successfulPIDs: [42],runningPIDs: [42],
            activeSpaces: [display.uuid:space.id],confirmedClosed: [],serverWindowIDs: Set(ids),fullscreenSurfaces: [],
            frontPID: nil,presentingPID: nil,spaceStates: [display.uuid:space])
        if let icon, let first = windows.first { result.appIcons[TaskbarAppIdentity(first.identity)] = icon }
        return result
    }

    @MainActor private func assertFade(_ panel: BarPanel, file: StaticString = #filePath, line: UInt = #line) throws {
        let fade = try XCTUnwrap(panel.background.controls.layer?.animation(forKey: kCATransition) as? CATransition,
            "visible=\(panel.isVisible) alpha=\(panel.alphaValue) pending=\(panel.desktopArrivalPending) target=\(panel.targetPresented) sliding=\(panel.isSliding) fullscreen=\(panel.fullscreenActive) keys=\(panel.background.controls.layer?.animationKeys() ?? [])",file: file,line: line)
        XCTAssertEqual(fade.type,.fade,file: file,line: line)
        XCTAssertEqual(fade.duration,0.16,file: file,line: line)
        XCTAssertEqual(panel.alphaValue,1,file: file,line: line)
        XCTAssertFalse(panel.desktopArrivalPending,file: file,line: line)
        for button in [panel.shelfButton]+panel.buttons {
            XCTAssertNil(button.layer?.animation(forKey: "reorder-settle"),file: file,line: line)
        }
    }

    @MainActor func testDiscoveryScanFadesThenLaterLocalInsertionKeepsMotion() throws {
        try withController { c,display,space in
            XCTAssertTrue(c.acceptScan(scan([1],display: display,space: space),spaceRevision: c.spaceRevision))
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            // Simulate receiving the callback for the already active native
            // desktop. This exercises context without switching the user's UI.
            c.activeSpaces[display.uuid] = space.id+100_000
            c.activeSpaceDidChange(); c.debounce?.cancel()
            XCTAssertEqual(c.desktopDiscoveryPending,[display.geometry.id])
            let discovered = scan([1,2],display: display,space: space)
            XCTAssertFalse(c.acceptScan(discovered,spaceRevision: c.spaceRevision-1))
            XCTAssertTrue(c.desktopDiscoveryPending.contains(display.geometry.id))
            XCTAssertTrue(c.acceptScan(discovered,spaceRevision: c.spaceRevision))
            try assertFade(panel)
            XCTAssertFalse(c.desktopDiscoveryPending.contains(display.geometry.id))
            XCTAssertTrue(c.acceptScan(scan([1,2,3],display: display,space: space),spaceRevision: c.spaceRevision))
            XCTAssertNotNil(panel.shelfButton.layer?.animation(forKey: "reorder-settle"),"A later local insertion retains the existing motion")
            XCTAssertNil(panel.background.controls.layer?.animation(forKey: kCATransition))
        }
    }

    @MainActor func testArtworkReplacementFadesButUnchangedRefreshDoesNotRestartIt() throws {
        try withController { c,display,space in
            let old = NSImage(size: NSSize(width: 32,height: 32)), new = NSImage(size: NSSize(width: 32,height: 32))
            XCTAssertTrue(c.acceptScan(scan([1],display: display,space: space,icon: old),spaceRevision: c.spaceRevision))
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertTrue(c.acceptScan(scan([1],display: display,space: space,icon: new),spaceRevision: c.spaceRevision))
            try assertFade(panel)
            let marker = CATransition(); marker.type = .fade; marker.duration = 0.7
            panel.background.controls.layer?.add(marker,forKey: kCATransition)
            c.render()
            XCTAssertEqual(panel.background.controls.layer?.animation(forKey: kCATransition)?.duration,0.7,
                           "An unchanged refresh preserves the in-flight fade")
        }
    }

    @MainActor func testFailedAppDiscoveryFadesLaterWithoutChangingUnrelatedLocalMotion() throws {
        try withController { c,display,space in
            XCTAssertTrue(c.acceptScan(scan([1],display: display,space: space),spaceRevision: c.spaceRevision))
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            c.activeSpaces[display.uuid] = space.id+100_000
            c.activeSpaceDidChange(); c.debounce?.cancel()
            var partial = scan([1],display: display,space: space)
            partial.runningPIDs = [42,43]; partial.serverWindowIDs = [1,2]
            XCTAssertTrue(c.acceptScan(partial,spaceRevision: c.spaceRevision))
            XCTAssertFalse(c.desktopDiscoveryPending.contains(display.geometry.id))

            // App 42 opens a local window while app 43's discovery is unresolved.
            var local = scan([1,3],display: display,space: space)
            local.runningPIDs = [42,43]; local.serverWindowIDs = [1,2,3]
            XCTAssertTrue(c.acceptScan(local,spaceRevision: c.spaceRevision))
            XCTAssertNotNil(panel.shelfButton.layer?.animation(forKey: "reorder-settle"))
            XCTAssertNil(panel.background.controls.layer?.animation(forKey: kCATransition))

            var delayed = local
            var found = try XCTUnwrap(scan([2],display: display,space: space).windows.first)
            found.identity = .init(pid: 43,launched: 1,windowID: 2)
            delayed.windows.append(found); delayed.successfulPIDs = [42,43]
            XCTAssertTrue(c.acceptScan(delayed,spaceRevision: c.spaceRevision))
            try assertFade(panel)

            // Once app 43 succeeds, its genuinely new windows use local motion.
            found.identity = .init(pid: 43,launched: 1,windowID: 4); found.title = "New local window"
            delayed.windows.append(found); delayed.serverWindowIDs = [1,2,3,4]
            XCTAssertTrue(c.acceptScan(delayed,spaceRevision: c.spaceRevision))
            XCTAssertNotNil(panel.shelfButton.layer?.animation(forKey: "reorder-settle"))
            XCTAssertNil(panel.background.controls.layer?.animation(forKey: kCATransition))
        }
    }

    @MainActor func testMembershipDelayedDiscoveryFadesAfterSuccessfulAXScan() throws {
        try withController { c,display,space in
            XCTAssertTrue(c.acceptScan(scan([1],display: display,space: space),spaceRevision: c.spaceRevision))
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            c.activeSpaces[display.uuid] = space.id+100_000
            c.activeSpaceDidChange(); c.debounce?.cancel()
            var unknown = scan([1,2],display: display,space: space)
            unknown.windows[1].spaces = []
            XCTAssertTrue(c.acceptScan(unknown,spaceRevision: c.spaceRevision))
            XCTAssertFalse(c.desktopDiscoveryPending.contains(display.geometry.id))
            XCTAssertEqual(panel.buttons.map { $0.accessibilityIdentifier() },["window-1"])
            XCTAssertTrue(c.acceptScan(scan([1,2],display: display,space: space),spaceRevision: c.spaceRevision))
            try assertFade(panel)
            XCTAssertTrue(c.acceptScan(scan([1,2,3],display: display,space: space),spaceRevision: c.spaceRevision))
            XCTAssertNotNil(panel.shelfButton.layer?.animation(forKey: "reorder-settle"))
            XCTAssertNil(panel.background.controls.layer?.animation(forKey: kCATransition))
        }
    }

    @MainActor func testBackgroundRemovalCrossfadesWithoutHidingPersistentBar() throws {
        try withController { c,display,space in
            XCTAssertTrue(c.acceptScan(scan([1,2],display: display,space: space),spaceRevision: c.spaceRevision))
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            c.windows.removeLast()
            c.renderPanel(panel,on: display,space: space.id,preparing: true)
            try assertFade(panel)
            XCTAssertEqual(panel.buttons.count,1)
            XCTAssertTrue(panel.isVisible)
            panel.prepareDesktopChange()
            XCTAssertNil(panel.background.controls.layer?.animation(forKey: kCATransition),"Cancelled preparation cannot retain an old content transition")
        }
    }
}
