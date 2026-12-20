import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class DesktopTransitionTests: XCTestCase {
    private final class Spaces {
        var states: [String:ActiveSpace]
        init(_ states: [String:ActiveSpace]) { self.states = states }
    }

    @MainActor private func cancelWork(_ c: TaskbarController) {
        c.debounce?.cancel(); c.fullscreenFollowup?.cancel()
        c.fullscreenPointerTimer?.invalidate(); c.fullscreenPointerTimer = nil
        c.desktopPanelCache.cancelPreparation()
    }

    @MainActor private func withController(_ body: (TaskbarController,[DisplayState],Spaces) throws -> Void) throws {
        _ = NSApplication.shared
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        let displays = DisplayState.read().filter { states[$0.uuid]?.kind == .desktop }
        guard !displays.isEmpty else { throw XCTSkip("Requires an ordinary native desktop") }
        let spaces = Spaces(states)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.desktop-review-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
            readActiveSpaces: { spaces.states })
        defer {
            cancelWork(c); c.desktopPanelCache.removeAll()
            c.panels.values.forEach { $0.stopPresentation() }; c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        c.displays = displays; c.activeSpaces = spaces.states.mapValues(\.id)
        c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false
        c.settings.allSpaces = false; c.settings.groupItemsByApp = false
        for display in displays {
            c.desktopPanelCache.desktops[display.geometry.id] = [states[display.uuid]!.id]
            c.panels[display.geometry.id] = c.makePanel(display: display)
        }
        try body(c,displays,spaces)
    }

    private func window(_ id: UInt32, on display: DisplayState, space: UInt64, custom: Bool = false) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: id),appName: "Fixture",bundleID: "test.fixture",
            title: "Window \(id)",frame: custom ? display.geometry.frame : display.geometry.frame.insetBy(dx: 100,dy: 100),
            spaces: [space],minimized: false,appHidden: false,focused: false,
            nativeFullscreen: false,customFullscreenStructure: custom)
    }

    private func scan(_ windows: [TrackedWindow], spaces: Spaces, surfaces: [FullscreenSurface]?) -> WindowScan {
        WindowScan(windows: windows,successfulPIDs: [42],runningPIDs: [42],activeSpaces: spaces.states.mapValues(\.id),
            confirmedClosed: [],serverWindowIDs: Set(windows.map(\.identity.windowID)),fullscreenSurfaces: surfaces,
            frontPID: 42,presentingPID: 42,spaceStates: spaces.states)
    }

    @MainActor private func confirmCustom(_ c: TaskbarController, window: TrackedWindow, display: DisplayState) {
        let w = FullscreenWindow(identity: window.identity,frame: window.frame,native: false,customStructure: true,eligible: true)
        let surface = FullscreenSurface(id: window.identity.windowID,pid: 42,frame: window.frame,ordinary: true)
        let now = ProcessInfo.processInfo.systemUptime
        for time in [now-0.4,now] {
            c.fullscreenDetector.observe(windows: [w],surfaces: [surface],displays: c.displays.map(\.geometry),
                runningPIDs: [42],successfulPIDs: [42],presentingPID: 42,frontPID: 42,now: time)
        }
        XCTAssertTrue(c.fullscreenDetector.hiddenDisplays.contains(display.geometry.id))
    }

    @MainActor func testKnownCustomFullscreenWaitsForConclusiveClassificationAfterReturn() throws {
        try withController { c,displays,spaces in
            let display = displays[0], original = spaces.states[display.uuid]!.id, other = original+100_000
            let custom = window(1,on: display,space: original,custom: true)
            let surface = FullscreenSurface(id: 1,pid: 42,frame: custom.frame,ordinary: true)
            c.windows = [custom]; c.render(); cancelWork(c)
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            confirmCustom(c,window: custom,display: display)
            panel.setPresented(false,animated: false); panel.fullscreenActive = true
            spaces.states[display.uuid] = .init(id: other,kind: .desktop)
            c.activeSpaceDidChange(); cancelWork(c)
            XCTAssertTrue(c.acceptScan(scan([custom],spaces: spaces,surfaces: []),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(c.fullscreenDetector.hiddenDisplays.isEmpty)
            spaces.states[display.uuid] = .init(id: original,kind: .desktop)
            c.activeSpaceDidChange(); cancelWork(c)
            XCTAssertTrue(c.panels[display.geometry.id] === panel)
            XCTAssertFalse(panel.targetPresented)
            XCTAssertTrue(c.acceptScan(scan([custom],spaces: spaces,surfaces: nil),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.fullscreenFollowup?.isCancelled,false,"Missing classification must schedule a fresh attempt")
            cancelWork(c)
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.desktop)
            XCTAssertFalse(panel.targetPresented); XCTAssertFalse(panel.isVisible)

            var missingAX = scan([],spaces: spaces,surfaces: [surface])
            missingAX.successfulPIDs = []; missingAX.serverWindowIDs = [1]
            XCTAssertTrue(c.acceptScan(missingAX,spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.desktop)
            XCTAssertFalse(panel.targetPresented,"Server presence alone cannot classify a failed AX read")
            var missingStructure = custom; missingStructure.customFullscreenStructure = nil
            XCTAssertTrue(c.acceptScan(scan([missingStructure],spaces: spaces,surfaces: [surface]),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.windows.first?.customFullscreenStructure,true,"Uncertain metadata must not overwrite known structure")
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.desktop)
            XCTAssertFalse(panel.targetPresented,"A failed subrole/close-button read cannot prove custom fullscreen ended")
            var missingMembership = custom; missingMembership.spaces = []
            XCTAssertTrue(c.acceptScan(scan([missingMembership],spaces: spaces,surfaces: [surface]),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.desktop)
            XCTAssertFalse(panel.targetPresented)

            let fresh = scan([custom],spaces: spaces,surfaces: [surface])
            XCTAssertTrue(c.acceptScan(fresh,spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(c.fullscreenDetector.unconfirmedDisplays.contains(display.geometry.id))
            XCTAssertFalse(panel.targetPresented,"A fresh candidate still needs the detector's confirmation interval")
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.36))
            XCTAssertTrue(c.acceptScan(fresh,spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertNil(c.pendingSpaceTransitions[display.geometry.id])
            XCTAssertTrue(c.fullscreenHiddenDisplays.contains(display.geometry.id))
            XCTAssertFalse(panel.targetPresented)

            let ordinary = window(1,on: display,space: original)
            let ordinarySurface = FullscreenSurface(id: 1,pid: 42,frame: ordinary.frame,ordinary: true)
            XCTAssertTrue(c.acceptScan(scan([ordinary],spaces: spaces,surfaces: [ordinarySurface]),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(panel.targetPresented,"Conclusive ordinary content releases the cached bar")
        }
    }

    @MainActor func testUnchangedScanRecoversOrderedOutActiveDesktopBar() throws {
        try withController { c, displays, spaces in
            let display = displays[0], space = spaces.states[display.uuid]!.id
            let item = window(1, on: display, space: space)
            let surface = FullscreenSurface(id: 1, pid: 42, frame: item.frame, ordinary: true)
            let stable = scan([item], spaces: spaces, surfaces: [surface])
            XCTAssertTrue(c.acceptScan(stable, spaceRevision: c.spaceRevision)); cancelWork(c)
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertTrue(panel.isVisible)
            panel.orderOut(nil)
            XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(panel.targetPresented)
            XCTAssertFalse(panel.desktopArrivalPending)
            XCTAssertTrue(c.acceptScan(stable, spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(panel.isVisible, "Unchanged scan must recover an ordered-out active desktop bar")
        }
    }

}
