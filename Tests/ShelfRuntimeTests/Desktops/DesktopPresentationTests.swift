import XCTest
import AppKit
@testable import MacTaskbar

final class DesktopPresentationTests: XCTestCase {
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

}
