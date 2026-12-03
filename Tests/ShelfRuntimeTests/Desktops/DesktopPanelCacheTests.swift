import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class DesktopPanelCacheTests: XCTestCase {
    private final class Snapshot {
        var state: ActiveSpace
        init(_ state: ActiveSpace) { self.state = state }
    }
    @MainActor private func withController(_ body: (TaskbarController,DisplayState,Snapshot,UInt64) throws -> Void) throws {
        _ = NSApplication.shared
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let current = states[display.uuid] else { throw XCTSkip("Requires an ordinary native desktop") }
        let snapshot = Snapshot(current)
        let other = current.id+100_000 // Never ordered: production destination guard rejects this fake Space.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.prepared-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
            readActiveSpaces: { [display.uuid:snapshot.state] },persistentDesktopBars: true)
        defer {
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.fullscreenPointerTimer?.invalidate()
            c.desktopPanelCache.removeAll(); c.panels.values.forEach { $0.stopPresentation() }
            c.workArea.stop(); c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        c.displays = [display]; c.activeSpaces = [display.uuid:current.id]
        c.desktopPanelCache.desktops[display.geometry.id] = [current.id,other]
        c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false
        c.settings.allSpaces = false; c.settings.groupItemsByApp = false
        c.panels[display.geometry.id] = c.makePanel(display: display)
        try body(c,display,snapshot,other)
    }
    private func window(_ id: UInt32, space: UInt64, display: DisplayState) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: id),appName: "Fixture",bundleID: "test.fixture",
            title: "Window \(id)",frame: display.geometry.frame.insetBy(dx: 100,dy: 100),spaces: [space],
            minimized: false,fullScreen: false,appHidden: false,focused: false,nativeFullscreen: false)
    }
    @MainActor private func drain(_ c: TaskbarController) {
        for _ in 0..<20 { if !c.prepareNextDesktopPanel() { break } }
        c.desktopPanelCache.cancelPreparation()
    }

    func testCatalogueOnlyAdmitsOrdinaryDesktopsAndPreservesMissingRows() {
        let catalog = PrivateWindowAPI.decodeDesktopSpaces([
            ["Display Identifier":"outer","Spaces":[["id64":1,"type":0],["id64":1,"type":0],
                ["id64":2,"type":4],["id64":3,"type":99],["id64":4]]],
            ["Display Identifier":"empty","Spaces":[]],
            ["Display Identifier":"unavailable"]
        ])
        XCTAssertEqual(catalog["outer"],[1]); XCTAssertEqual(catalog["empty"],[])
        XCTAssertNil(catalog["unavailable"],"An unavailable row must not delete cached desktop membership")
    }

    @MainActor func testPersistentBarsReuseTheirOwnControlsAndRejectUnverifiedDesktopPublication() throws {
        try withController { c,display,snapshot,other in
            let original = snapshot.state.id
            c.windows = [window(1,space: original,display: display),window(2,space: other,display: display)]
            c.render(); drain(c)
            let outgoing = try XCTUnwrap(c.panels[display.geometry.id])
            let oldButton = try XCTUnwrap(outgoing.buttons.first)
            let key = DesktopPanelKey(display: display.geometry.id,space: other)
            let prepared = try XCTUnwrap(c.desktopPanelCache.panels[key])
            let retained = try XCTUnwrap(prepared.buttons.first)
            XCTAssertTrue(prepared.keepsDesktopSurfaceReady)
            XCTAssertTrue(prepared.keepsDesktopSurfaceVisible)
            XCTAssertFalse(prepared.isVisible,"The fixture's unverified Space must not publish a native surface")
            XCTAssertEqual(prepared.alphaValue,0)
            XCTAssertTrue(prepared.desktopArrivalPending); XCTAssertEqual(prepared.renderedSpace,other)
            XCTAssertEqual(retained.text,"Window 2")
            snapshot.state = ActiveSpace(id: other,kind: .desktop)
            c.activeSpaceDidChange()
            XCTAssertTrue(c.panels[display.geometry.id] === prepared)
            XCTAssertTrue(prepared.buttons.first === retained)
            XCTAssertTrue(outgoing.buttons.first === oldButton); XCTAssertEqual(outgoing.renderedSpace,original)
            XCTAssertEqual(outgoing.desktopPresentationSpace,original)
            XCTAssertFalse(prepared.isVisible,"The actual Space never changed, so the final destination guard must reject ordering")
            drain(c)
            XCTAssertTrue(outgoing.ignoresMouseEvents,"An inactive desktop's controls must not accept input")
            snapshot.state = ActiveSpace(id: original,kind: .desktop)
            c.activeSpaceDidChange()
            XCTAssertTrue(c.panels[display.geometry.id] === outgoing)
            XCTAssertTrue(outgoing.buttons.first === oldButton)
            XCTAssertTrue(outgoing.keepsDesktopSurfaceVisible)
            XCTAssertEqual(outgoing.desktopPresentationSpace,original)
        }
    }

    @MainActor func testInactiveInventoryStyleAndClosureReconcileBeforeArrival() throws {
        try withController { c,display,snapshot,other in
            let original = snapshot.state.id
            let first = window(1,space: original,display: display)
            var second = window(2,space: other,display: display)
            c.windows = [first,second]; c.render(); drain(c)
            let key = DesktopPanelKey(display: display.geometry.id,space: other)
            let prepared = try XCTUnwrap(c.desktopPanelCache.panels[key])
            let button = try XCTUnwrap(prepared.buttons.first)
            second.title = "Renamed before arrival"; c.settings.barSize = .l
            var scan = WindowScan(windows: [first,second],successfulPIDs: [42],runningPIDs: [42],
                activeSpaces: [display.uuid:original],confirmedClosed: [],serverWindowIDs: [1,2],fullscreenSurfaces: [],
                frontPID: nil,presentingPID: nil,spaceStates: [display.uuid:snapshot.state],
                desktopSpaces: [display.uuid:[original,other]])
            XCTAssertTrue(c.acceptScan(scan,spaceRevision: c.spaceRevision)); drain(c)
            XCTAssertTrue(prepared.buttons.first === button)
            XCTAssertEqual(button.text,second.title); XCTAssertEqual(button.style.size,.l)
            XCTAssertFalse(prepared.isVisible,"This synthetic destination has no verified native membership")
            XCTAssertEqual(prepared.alphaValue,0)
            let labelledWidth = prepared.shelfButton.frame.width
            c.settings.showAppsLabel = false; drain(c)
            XCTAssertTrue(c.desktopPanelCache.panels[key] === prepared)
            XCTAssertEqual(prepared.shelfButton.text,"")
            XCTAssertLessThan(prepared.shelfButton.frame.width,labelledWidth)
            XCTAssertEqual(prepared.shelfButton.frame.width,prepared.shelfButton.frame.height)
            scan.windows = [first]; scan.confirmedClosed = [second.identity]; scan.serverWindowIDs = [1]
            XCTAssertTrue(c.acceptScan(scan,spaceRevision: c.spaceRevision)); drain(c)
            XCTAssertTrue(prepared.buttons.isEmpty,"A confirmed closure must clear the inactive control tree")
            XCTAssertEqual(c.panels[display.geometry.id]?.buttons.first?.text,"Window 1")
        }
    }

    @MainActor func testEmptyPersistentDesktopIsPreparedAndStaleScanCannotReplaceItsCatalogue() throws {
        try withController { c,display,snapshot,other in
            let original = snapshot.state.id
            let first = window(1,space: original,display: display)
            c.windows = [first]; c.render(); drain(c)
            let key = DesktopPanelKey(display: display.geometry.id,space: other)
            let empty = try XCTUnwrap(c.desktopPanelCache.panels[key])
            XCTAssertTrue(empty.buttons.isEmpty)
            XCTAssertTrue(empty.keepsDesktopSurfaceVisible,"Current production prepares empty desktops before arrival")
            let outgoing = c.panels[display.geometry.id]
            snapshot.state = ActiveSpace(id: other,kind: .unknown); c.activeSpaceDidChange()
            XCTAssertTrue(c.panels[display.geometry.id] === outgoing)
            snapshot.state = ActiveSpace(id: other,kind: .desktop); c.activeSpaceDidChange()
            let pending = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertTrue(pending === empty)
            XCTAssertFalse(pending.isVisible); XCTAssertEqual(pending.alphaValue,0)
            XCTAssertTrue(pending.desktopArrivalPending); XCTAssertEqual(c.inventoryRefreshDelay,0)
            let stale = WindowScan(windows: [],successfulPIDs: [42],runningPIDs: [42],activeSpaces: [display.uuid:original],
                confirmedClosed: [first.identity],serverWindowIDs: [],fullscreenSurfaces: [],frontPID: nil,presentingPID: nil,
                desktopSpaces: [display.uuid:[]])
            XCTAssertFalse(c.acceptScan(stale,spaceRevision: c.spaceRevision-1))
            XCTAssertTrue(c.desktopPanelCache.desktops[display.geometry.id]?.contains(original) == true)
            XCTAssertEqual(c.windows,[first]); XCTAssertTrue(pending.desktopArrivalPending)
        }
    }

    @MainActor func testNativeFullscreenUsesSeparateOverlayAndCustomFullscreenWaitsForFreshScan() throws {
        try withController { c,display,snapshot,other in
            let original = snapshot.state.id
            c.windows = [window(1,space: original,display: display),window(2,space: other,display: display)]
            c.render(); drain(c)
            let desktop = try XCTUnwrap(c.panels[display.geometry.id])
            CATransaction.flush()
            let publicationDeadline = Date(timeIntervalSinceNow: 2)
            while !desktop.hasPersistentDesktopSurface && Date() < publicationDeadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            XCTAssertTrue(desktop.hasPersistentDesktopSurface)
            snapshot.state = ActiveSpace(id: other+1,kind: .fullscreen); c.activeSpaceDidChange()
            let overlay = try XCTUnwrap(c.panels[display.geometry.id])
            XCTAssertFalse(overlay === desktop); XCTAssertTrue(overlay.fullscreenActive)
            XCTAssertFalse(overlay.targetPresented); XCTAssertFalse(overlay.allowsFullscreenPresentation)
            XCTAssertFalse(desktop.allowsFullscreenPresentation)
            snapshot.state = ActiveSpace(id: original,kind: .desktop); c.activeSpaceDidChange()
            XCTAssertTrue(c.panels[display.geometry.id] === desktop)
            XCTAssertTrue(desktop.hasPersistentDesktopSurface)
            XCTAssertFalse(desktop.isSliding,"A published desktop returns with its Space without replaying the old exit slide")
            // A custom fullscreen bar remains tied to an ordinary desktop and
            // must not be shown from a cached desktop-only classification.
            desktop.fullscreenActive = true; desktop.setPresented(false,animated: false)
            snapshot.state = ActiveSpace(id: other,kind: .desktop); c.activeSpaceDidChange(); drain(c)
            snapshot.state = ActiveSpace(id: original,kind: .desktop); c.activeSpaceDidChange()
            XCTAssertTrue(c.panels[display.geometry.id] === desktop)
            XCTAssertFalse(desktop.targetPresented); XCTAssertFalse(desktop.isVisible)
            XCTAssertTrue(desktop.fullscreenActive)
        }
    }

    @MainActor func testChangingOneDesktopPreservesTheOtherDisplaysActivePanel() throws {
        try withController { c,display,snapshot,other in
            let states = PrivateWindowAPI.shared.activeSpaceStates()
            guard let peer = DisplayState.read().first(where: { $0.geometry.id != display.geometry.id && states[$0.uuid]?.kind == .desktop }),
                  let peerSpace = states[peer.uuid]?.id else { throw XCTSkip("Requires a second ordinary native display") }
            c.displays.append(peer); c.activeSpaces[peer.uuid] = peerSpace
            c.desktopPanelCache.desktops[peer.geometry.id] = [peerSpace]
            c.panels[peer.geometry.id] = c.makePanel(display: peer)
            c.windows = [window(1,space: snapshot.state.id,display: display),window(2,space: other,display: display),
                         window(3,space: peerSpace,display: peer)]
            c.render(); drain(c)
            let unchanged = try XCTUnwrap(c.panels[peer.geometry.id])
            let control = try XCTUnwrap(unchanged.buttons.first), frame = control.frame
            let peerIndex = try XCTUnwrap(c.windows.firstIndex { $0.identity.windowID == 3 })
            c.windows[peerIndex].title = "Peer changed before refresh"
            snapshot.state = ActiveSpace(id: other,kind: .desktop); c.activeSpaceDidChange()
            XCTAssertTrue(c.panels[peer.geometry.id] === unchanged)
            XCTAssertTrue(unchanged.buttons.first === control); XCTAssertEqual(control.frame,frame)
            XCTAssertEqual(control.text,"Window 3","An unrelated Space change must not reconfigure the peer")
            XCTAssertEqual(unchanged.desktopPresentationSpace,peerSpace)
            XCTAssertFalse(unchanged.desktopArrivalPending)
            XCTAssertEqual(unchanged.alphaValue,1)
            c.render()
            XCTAssertEqual(control.text,"Peer changed before refresh","A full refresh still reconciles every display")
        }
    }

    @MainActor func testHiddenRetainedBarRetriesThroughTheTransparencyBarrier() throws {
        try withController { c,display,snapshot,_ in
            c.windows = [window(1,space: snapshot.state.id,display: display)]; c.render()
            let panel = try XCTUnwrap(c.panels[display.geometry.id])
            // A late destination/membership rejection uses this same stop state.
            panel.stopPresentation()
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(panel.desktopArrivalPending)
            XCTAssertTrue(panel.targetPresented)
            c.render()
            XCTAssertTrue(panel.isVisible); XCTAssertTrue(panel.desktopArrivalPending)
            XCTAssertEqual(panel.alphaValue,0,"A retry must not bypass ordered drawing")
            let rows = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] ?? []
            let row = try XCTUnwrap(rows.first { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber })
            XCTAssertEqual(row[kCGWindowAlpha as String] as? Double,0)
            CATransaction.flush(); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            XCTAssertTrue(panel.isVisible); XCTAssertFalse(panel.desktopArrivalPending)
            XCTAssertEqual(panel.alphaValue,1)
            XCTAssertNil(panel.background.layer?.animation(forKey:"desktop-arrival"))
        }
    }

    @MainActor func testRemovedDesktopIsReleasedButRebuildRetainsSurvivingPanels() throws {
        try withController { c,display,snapshot,other in
            let original = snapshot.state.id
            c.windows = [window(1,space: original,display: display),window(2,space: other,display: display)]
            c.render(); drain(c)
            let key = DesktopPanelKey(display: display.geometry.id,space: other)
            let removed = try XCTUnwrap(c.desktopPanelCache.panels[key])
            c.desktopPanelCache.desktops[display.geometry.id] = [original]
            drain(c)
            XCTAssertNil(c.desktopPanelCache.panels[key]); XCTAssertFalse(removed.isVisible)
            XCTAssertFalse(removed.desktopArrivalPending)
            let active = try XCTUnwrap(c.panels[display.geometry.id])
            c.rebuildPanels()
            XCTAssertTrue(c.panels[display.geometry.id] === active)
            XCTAssertFalse(c.desktopPanelCache.panels.isEmpty)
            XCTAssertFalse(active.desktopArrivalPending)
            c.displays = []
            c.rebuildPanels()
            XCTAssertTrue(c.panels.isEmpty); XCTAssertTrue(c.desktopPanelCache.panels.isEmpty)
            XCTAssertFalse(active.isVisible)
        }
    }
}
