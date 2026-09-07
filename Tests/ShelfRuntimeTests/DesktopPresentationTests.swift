import XCTest
import AppKit
@testable import MacTaskbar

final class DesktopPresentationTests: XCTestCase {
    @MainActor func testPanelHasOnlyItsPreparedDesktopMembership() throws {
        _ = NSApplication.shared
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let space = states[display.uuid] else { throw XCTSkip("Requires an ordinary desktop") }
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = space.id
        panel.setPresented(true,animated: false)
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertEqual(Set(try XCTUnwrap(PrivateWindowAPI.shared.spaces(UInt32(panel.windowNumber)))),[space.id],
                       "The old contents must not also belong to any destination desktop")
        panel.prepareDesktopChange()
        XCTAssertFalse(panel.isVisible,"Destination layout is prepared while ordered out")
        XCTAssertEqual(panel.desktopPresentationSpace,space.id,"Hiding must not move the outgoing tree")
    }

    @MainActor func testRapidSwitchCannotPresentPreparedIntermediateDesktop() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires a native display") }
        var current = ActiveSpace(id: 101,kind: .desktop)
        var attached: [UInt64?] = []
        let panel = BarPanel(display: display,readPresentationSpace: { current },
                             attachDesktopSpace: { _, space in attached.append(space) })
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = 101
        panel.setPresented(true,animated: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(attached.compactMap { $0 },[101])
        panel.prepareDesktopChange()
        panel.desktopPresentationSpace = 102
        current = ActiveSpace(id: 103,kind: .desktop)
        panel.setPresented(true,animated: false)
        XCTAssertFalse(panel.isVisible,"The destination changed again before the prepared bar could appear")
        XCTAssertEqual(attached.compactMap { $0 },[101])
        current = ActiveSpace(id: 102,kind: .unknown)
        panel.setPresented(true,animated: false)
        XCTAssertFalse(panel.isVisible,"An unclassified destination must not admit stale controls")
        current = ActiveSpace(id: 102,kind: .desktop)
        panel.setPresented(true,animated: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(attached.compactMap { $0 },[101,102])
    }

    @MainActor func testWindowStaysTransparentUntilOrderedDrawingCompletes() throws {
        _ = NSApplication.shared
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let space = states[display.uuid] else { throw XCTSkip("Requires an ordinary desktop") }
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = space.id
        panel.setPresented(true,animated: false)
        panel.prepareDesktopChange()
        let shown = expectation(description: "Drawing transaction releases the transparent window")
        panel.presentationSettled = {
            if !panel.desktopArrivalPending {
                panel.presentationSettled = nil
                shown.fulfill()
            }
        }
        panel.setPresented(true,animated: false)
        XCTAssertTrue(panel.desktopArrivalPending)
        XCTAssertEqual(panel.alphaValue,0,"The entire window must be transparent during ordering, not only its uncommitted layers")
        let rows = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] ?? []
        let row = try XCTUnwrap(rows.first { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber })
        XCTAssertEqual(row[kCGWindowAlpha as String] as? Double,0)
        CATransaction.flush()
        wait(for: [shown],timeout: 2)
        XCTAssertFalse(panel.desktopArrivalPending)
        XCTAssertEqual(panel.alphaValue,1)
        XCTAssertEqual(panel.background.layer?.opacity,1)
        XCTAssertNil(panel.background.layer?.animation(forKey: "desktop-arrival"))
    }

    @MainActor func testDestinationChangeWhileDrawingCannotReleaseTransparency() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires a native display") }
        var current = ActiveSpace(id: 101,kind: .desktop)
        let panel = BarPanel(display: display,readPresentationSpace: { current },attachDesktopSpace: { _,_ in })
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = 101
        panel.setPresented(true,animated: false)
        panel.prepareDesktopChange()
        panel.desktopPresentationSpace = 102
        current = ActiveSpace(id: 102,kind: .desktop)
        panel.setPresented(true,animated: false)
        XCTAssertEqual(panel.alphaValue,0)
        current = ActiveSpace(id: 103,kind: .desktop)
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(panel.isVisible,"A late drawing completion must not expose an intermediate desktop")
        XCTAssertFalse(panel.desktopArrivalPending)
    }

    @MainActor func testCancelledArrivalCannotReleaseHiddenContent() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires a native display") }
        let panel = BarPanel(display: display,readPresentationSpace: { ActiveSpace(id: 101,kind: .desktop) },
                             attachDesktopSpace: { _,_ in })
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = 101
        panel.prepareDesktopChange()
        panel.setPresented(true,animated: false)
        XCTAssertTrue(panel.desktopArrivalPending)
        panel.stopPresentation()
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.desktopArrivalPending)
        XCTAssertNil(panel.background.layer?.animation(forKey: "desktop-arrival"))
        XCTAssertNil(panel.background.controls.layer?.animation(forKey: kCATransition),"Arrival must never crossfade an outgoing snapshot")
    }

    @MainActor func testReadySurfaceIsTransparentAndBelongsOnlyToItsInactiveDesktop() throws {
        _ = NSApplication.shared
        let api = PrivateWindowAPI.shared, states = api.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let current = states[display.uuid],
              let other = api.desktopSpaceIDs()?[display.uuid]?.first(where: { $0 != current.id }) else {
            throw XCTSkip("Requires another ordinary desktop")
        }
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = other; panel.keepsDesktopSurfaceReady = true
        panel.prepareDesktopChange(); panel.warmDesktopSurface()
        CATransaction.flush()
        XCTAssertTrue(panel.isVisible,"The inactive surface is ordered before arrival")
        XCTAssertEqual(panel.alphaValue,0); XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.desktopArrivalPending)
        XCTAssertEqual(Set(try XCTUnwrap(api.spaces(UInt32(panel.windowNumber)))),[other])
        XCTAssertEqual(api.activeSpaceStates()[display.uuid],current,"Prewarming must not switch the user's desktop")
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []
        XCTAssertFalse(rows.contains { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber },
                       "An ordered inactive surface must not enter the current desktop")
    }

    @MainActor func testReadySurfaceArrivalUsesExistingMembershipAndWaitsForDrawing() throws {
        _ = NSApplication.shared
        let api = PrivateWindowAPI.shared, states = api.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let current = states[display.uuid] else { throw XCTSkip("Requires an ordinary desktop") }
        var attachmentCalls = 0
        let panel = BarPanel(display: display,attachDesktopSpace: { number,space in
            attachmentCalls += 1
            api.attachToDesktopSpace(windowNumber: number,space: space,display: display.uuid,
                                     main: display.geometry.id == CGMainDisplayID())
        })
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = current.id; panel.keepsDesktopSurfaceReady = true
        panel.prepareDesktopChange(); panel.warmDesktopSurface()
        XCTAssertTrue(panel.isVisible); XCTAssertEqual(panel.alphaValue,0)
        let before = attachmentCalls
        let shown = expectation(description: "Existing surface releases after ordered drawing")
        panel.presentationSettled = {
            if !panel.desktopArrivalPending { panel.presentationSettled = nil; shown.fulfill() }
        }
        panel.setPresented(true,animated: false)
        XCTAssertEqual(attachmentCalls,before,"An already prepared surface must not be reattached on arrival")
        XCTAssertEqual(panel.alphaValue,0); XCTAssertTrue(panel.desktopArrivalPending)
        CATransaction.flush(); wait(for: [shown],timeout: 2)
        XCTAssertEqual(panel.alphaValue,1); XCTAssertFalse(panel.desktopArrivalPending)
        XCTAssertEqual(attachmentCalls,before)
    }

    @MainActor func testMembershipChangeDuringReadyDrawingCannotReleaseSurface() throws {
        _ = NSApplication.shared
        let api = PrivateWindowAPI.shared, states = api.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
              let current = states[display.uuid] else { throw XCTSkip("Requires an ordinary desktop") }
        var membership = [current.id]
        let panel = BarPanel(display: display,readDesktopMembership: { _ in membership })
        defer { panel.stopPresentation() }
        panel.desktopPresentationSpace = current.id; panel.keepsDesktopSurfaceReady = true
        panel.prepareDesktopChange(); panel.warmDesktopSurface()
        panel.setPresented(true,animated: false)
        XCTAssertEqual(panel.alphaValue,0)
        membership = [current.id,current.id+100_000]
        CATransaction.flush(); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertFalse(panel.isVisible,"A surface that gained foreign membership must never release opacity")
        XCTAssertFalse(panel.desktopArrivalPending)
    }
}
