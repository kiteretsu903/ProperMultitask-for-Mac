import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class DesktopReviewRegressionTests: XCTestCase {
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
            readActiveSpaces: { spaces.states },persistentDesktopBars: true)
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
            spaces: [space],minimized: false,fullScreen: false,appHidden: false,focused: false,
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

    @MainActor func testRapidAutoHideReversalRetainsOpaquePublishedBar() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,"Requires the animated hide path")
        try withController { c,displays,spaces in
            let display = displays[0]
            c.windows = [window(1,on: display,space: spaces.states[display.uuid]!.id)]
            c.render(); cancelWork(c)
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertTrue(panel.hasPersistentDesktopSurface)
            c.settings.autoHideTaskbar = true; c.render(); cancelWork(c)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
            XCTAssertTrue(panel.isSliding)
            c.settings.autoHideTaskbar = false; c.render(); cancelWork(c)
            CATransaction.flush(); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            XCTAssertTrue(panel.hasPersistentDesktopSurface)
            XCTAssertFalse(panel.desktopArrivalPending)
            XCTAssertEqual(panel.hiddenProgress,0)
        }
    }

    @MainActor func testHidingAnAlreadyHiddenPreparingPanelCancelsArrival() throws {
        try withController { c,displays,_ in
            let panel = try XCTUnwrap(c.panels[displays[0].geometry.id])
            panel.setPresented(false,animated: false)
            panel.prepareDesktopChange()
            XCTAssertTrue(panel.desktopArrivalPending)
            panel.setPresented(false)
            XCTAssertFalse(panel.desktopArrivalPending)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.targetPresented)
        }
    }

    @MainActor func testHiddenCustomFullscreenDoesNotBlockOtherMonitorAfterAutoHideToggle() throws {
        try withController { c,displays,spaces in
            guard displays.count > 1 else { throw XCTSkip("Requires two ordinary native displays") }
            let display = displays[0], peer = displays[1]
            let custom = window(1,on: display,space: spaces.states[display.uuid]!.id,custom: true)
            c.windows = [custom]; c.render(); cancelWork(c)
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            confirmCustom(c,window: custom,display: display)
            panel.setPresented(false,animated: false); panel.fullscreenActive = true
            c.settings.autoHideTaskbar = true; c.render(); cancelWork(c)
            c.settings.autoHideTaskbar = false; c.render(); cancelWork(c)
            CATransaction.flush(); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            XCTAssertFalse(panel.targetPresented); XCTAssertFalse(panel.desktopArrivalPending)
            XCTAssertTrue(c.panels[peer.geometry.id]?.hasPersistentDesktopSurface == true)
            XCTAssertTrue(c.canPrepareDesktopPanels(),"Hidden custom fullscreen must not block another monitor's preparation")
            guard let other = PrivateWindowAPI.shared.desktopSpaceIDs()?[peer.uuid]?.first(where: { $0 != spaces.states[peer.uuid]?.id }) else {
                throw XCTSkip("Requires an inactive peer desktop for publication")
            }
            c.desktopPanelCache.desktops[peer.geometry.id]?.insert(other)
            XCTAssertTrue(c.prepareNextDesktopPanel())
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            let prepared = try XCTUnwrap(c.desktopPanelCache.panels[.init(display: peer.geometry.id,space: other)])
            XCTAssertTrue(prepared.hasPersistentDesktopSurface)
        }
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

    @MainActor func testCustomFullscreenRevealKeepsNativeSingletonDesktopMembership() throws {
        try withController { c,displays,spaces in
            let display = displays[0], space = spaces.states[display.uuid]!.id
            let custom = window(1,on: display,space: space,custom: true)
            c.windows = [custom]; c.render(); cancelWork(c)
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            confirmCustom(c,window: custom,display: display)
            panel.setPresented(false,animated: false); panel.fullscreenActive = true
            var reveal = FullscreenReveal()
            reveal.update(autoHide: true,atEdge: true,interacting: true,now: 1,delay: 0)
            c.fullscreenReveal[display.geometry.id] = reveal
            c.render(); cancelWork(c); CATransaction.flush()
            XCTAssertTrue(panel.targetPresented); XCTAssertTrue(panel.fullscreenActive)
            XCTAssertFalse(panel.allowsFullscreenPresentation)
            XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertEqual(Set(try XCTUnwrap(PrivateWindowAPI.shared.spaces(UInt32(panel.windowNumber)))),[space])
            XCTAssertEqual(PrivateWindowAPI.shared.activeSpaceStates()[display.uuid]?.id,space)
        }
    }

    @MainActor func testFreshScanBeforeSpaceNotificationKeepsKnownCustomFullscreenWithheld() throws {
        try withController { c,displays,spaces in
            let display = displays[0], original = spaces.states[display.uuid]!.id
            let custom = window(1,on: display,space: original,custom: true)
            c.windows = [custom]; c.render(); cancelWork(c)
            let destination = try XCTUnwrap(c.panels[display.geometry.id])
            confirmCustom(c,window: custom,display: display)
            destination.setPresented(false,animated: false); destination.fullscreenActive = true
            spaces.states[display.uuid] = .init(id: original+100_000,kind: .desktop)
            c.activeSpaceDidChange(); cancelWork(c)
            XCTAssertTrue(c.acceptScan(scan([custom],spaces: spaces,surfaces: []),spaceRevision: c.spaceRevision)); cancelWork(c)

            // The accepted scan is first to report the return; no Space callback
            // has selected the cached destination or withheld it yet.
            spaces.states[display.uuid] = .init(id: original,kind: .desktop)
            let surface = FullscreenSurface(id: 1,pid: 42,frame: custom.frame,ordinary: true)
            XCTAssertTrue(c.acceptScan(scan([custom],spaces: spaces,surfaces: [surface]),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertTrue(c.panels[display.geometry.id] === destination)
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.desktop)
            XCTAssertFalse(destination.targetPresented); XCTAssertFalse(destination.isVisible)
        }
    }

    @MainActor func testNativeFullscreenReturnDoesNotReleaseKnownCustomFullscreenDesktop() throws {
        try withController { c,displays,spaces in
            let display = displays[0], original = spaces.states[display.uuid]!.id
            let custom = window(1,on: display,space: original,custom: true)
            c.windows = [custom]; c.render(); cancelWork(c)
            let destination = try XCTUnwrap(c.panels[display.geometry.id])
            confirmCustom(c,window: custom,display: display)
            destination.setPresented(false,animated: false); destination.fullscreenActive = true
            spaces.states[display.uuid] = .init(id: original+100_000,kind: .fullscreen)
            c.activeSpaceDidChange(); cancelWork(c)
            XCTAssertTrue(c.acceptScan(scan([custom],spaces: spaces,surfaces: []),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertFalse(c.panels[display.geometry.id] === destination)
            spaces.states[display.uuid] = .init(id: original,kind: .desktop)
            c.activeSpaceDidChange(); cancelWork(c)
            XCTAssertTrue(c.panels[display.geometry.id] === destination)
            XCTAssertFalse(destination.targetPresented); XCTAssertTrue(destination.fullscreenActive)
            XCTAssertTrue(c.acceptScan(scan([custom],spaces: spaces,surfaces: nil),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertFalse(destination.targetPresented); XCTAssertFalse(destination.isVisible)
            XCTAssertEqual(c.pendingSpaceTransitions[display.geometry.id],.desktop)
        }
    }

    @MainActor func testEstablishedCustomFullscreenSurvivesTransientMembershipFailure() throws {
        try withController { c,displays,spaces in
            let display = displays[0], space = spaces.states[display.uuid]!.id
            let custom = window(1,on: display,space: space,custom: true)
            c.windows = [custom]; c.render(); cancelWork(c)
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            confirmCustom(c,window: custom,display: display)
            panel.setPresented(false,animated: false); panel.fullscreenActive = true
            XCTAssertTrue(c.pendingSpaceTransitions.isEmpty)
            var unknown = custom; unknown.spaces = []
            let surface = FullscreenSurface(id: 1,pid: 42,frame: custom.frame,ordinary: true)
            XCTAssertTrue(c.acceptScan(scan([unknown],spaces: spaces,surfaces: [surface]),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.windows.first?.spaces,[space])
            XCTAssertTrue(c.fullscreenHiddenDisplays.contains(display.geometry.id))
            XCTAssertFalse(panel.targetPresented); XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(c.pendingSpaceTransitions.isEmpty,"This is not a pending-return scenario")
        }
    }

    @MainActor func testUnknownWindowMembershipDoesNotPopulateEveryDesktop() throws {
        try withController { c,displays,spaces in
            let display = displays[0], space = spaces.states[display.uuid]!.id, other = space+100_000
            let known = window(1,on: display,space: space)
            var unknown = window(2,on: display,space: space); unknown.spaces = []
            c.windows = [known]
            var knownAgain = known; knownAgain.spaces = []
            XCTAssertTrue(c.acceptScan(scan([knownAgain,unknown],spaces: spaces,surfaces: []),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.windows.count,2,"Keep unresolved inventory available for later discovery")
            XCTAssertEqual(c.windows(on: display,space: space).map(\.identity),[known.identity])
            XCTAssertTrue(c.windows(on: display,space: other).isEmpty)
            c.settings.allSpaces = true
            XCTAssertEqual(Set(c.windows(on: display,space: other).map(\.identity)),[known.identity,unknown.identity])
            c.settings.allSpaces = false; unknown.spaces = [other]
            XCTAssertTrue(c.acceptScan(scan([known,unknown],spaces: spaces,surfaces: []),spaceRevision: c.spaceRevision)); cancelWork(c)
            XCTAssertEqual(c.windows(on: display,space: other).map(\.identity),[unknown.identity])
        }
    }

    @MainActor func testRestoreAnchorUsesOwningMonitorBeforeMatchingAppGroup() throws {
        try withController { c,displays,spaces in
            guard displays.count > 1 else { throw XCTSkip("Requires two native displays") }
            // Put the competing group in whichever panel the old unordered search
            // would visit first, making this regression independent of hash order.
            let foreign = try XCTUnwrap(c.panels.values.first)
            let owner = try XCTUnwrap(displays.first { $0.geometry.id != foreign.displayID })
            let panel = try XCTUnwrap(c.panels[owner.geometry.id])
            let tracked = window(1,on: owner,space: spaces.states[owner.uuid]!.id)
            let group = TaskButton(); group.setAccessibilityIdentifier("group-test.fixture")
            group.frame = NSRect(x: 20,y: 2,width: 100,height: 30)
            foreign.background.controls.addSubview(group); foreign.buttons = [group]
            let correct = TaskButton(); correct.setAccessibilityIdentifier("window-1")
            correct.frame = NSRect(x: 80,y: 2,width: 100,height: 30)
            panel.background.controls.addSubview(correct); panel.buttons = [correct]
            XCTAssertEqual(c.anchor(for: tracked),c.screenRect(correct))
            var parked = tracked; parked.frame = CGRect(x: -100_000,y: -100_000,width: 100,height: 100)
            c.parked[tracked.identity] = ParkedWindow(identity: tracked.identity,original: tracked.frame,parked: parked.frame,
                displayID: owner.geometry.id,spaces: tracked.spaces,title: tracked.title)
            XCTAssertEqual(c.anchor(for: parked),c.screenRect(correct),"Parked geometry must not select another monitor")
            panel.buttons = []
            XCTAssertEqual(c.anchor(for: parked),c.screenRect(panel.shelfButton),"Fallback also remains on the owning monitor")
        }
    }
}
