import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class TitleLayoutTests: XCTestCase {
    @MainActor private struct Harness {
        let c: TaskbarController
        let display: DisplayState
        let space: ActiveSpace
        let directory: URL
        let suite: String
        var panel: BarPanel { c.panels[display.geometry.id]! }
        init() throws {
            _ = NSApplication.shared
            try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,"Requires layout animation")
            let states = PrivateWindowAPI.shared.activeSpaceStates()
            guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .desktop }),
                  let space = states[display.uuid] else { throw XCTSkip("Requires an ordinary native desktop") }
            self.display = display; self.space = space
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            suite = "app.mactaskbar.title-test."+UUID().uuidString
            c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
                readActiveSpaces: { [display.uuid:space] },persistentDesktopBars: true)
            c.displays = [display]; c.activeSpaces = [display.uuid:space.id]
            c.desktopPanelCache.desktops[display.geometry.id] = [space.id]
            c.settings.keepTaskbarSpaceClear = false; c.settings.autoHideTaskbar = false
            c.settings.allSpaces = false; c.settings.groupItemsByApp = false; c.settings.alignment = .center
            c.panels[display.geometry.id] = c.makePanel(display: display)
        }
        func close() {
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.fullscreenPointerTimer?.invalidate()
            c.desktopPanelCache.removeAll(); c.panels.values.forEach { $0.stopPresentation() }
            c.workArea.stop(); c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        func apply(_ titles: [String]) {
            let windows = titles.enumerated().map { index,title in
                TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: UInt32(index+1)),appName: "Fixture",bundleID: "test.fixture",
                    title: title,frame: display.geometry.frame.insetBy(dx: 100,dy: 100),spaces: [space.id],
                    minimized: false,fullScreen: false,appHidden: false,focused: false,nativeFullscreen: false)
            }
            let result = WindowScan(windows: windows,successfulPIDs: [42],runningPIDs: [42],
                activeSpaces: [display.uuid:space.id],confirmedClosed: [],serverWindowIDs: Set(windows.map { $0.identity.windowID }),
                fullscreenSurfaces: [],frontPID: nil,presentingPID: nil,spaceStates: [display.uuid:space])
            XCTAssertTrue(c.acceptScan(result,spaceRevision: c.spaceRevision))
        }
    }
    @MainActor func testSmallTitleChangeUpdatesTextWithoutMovingBar() throws {
        let h = try Harness(); defer { h.close() }
        h.apply(["Page 1","Other"])
        let frames = ([h.panel.shelfButton]+h.panel.buttons).map(\.frame)
        let delta = TaskButton.titleWidth("Page 11")-TaskButton.titleWidth("Page 1")
        XCTAssertGreaterThan(delta,0); XCTAssertLessThanOrEqual(delta,8)
        h.apply(["Page 11","Other"])
        XCTAssertEqual(h.panel.buttons[0].text,"Page 11")
        XCTAssertEqual(([h.panel.shelfButton]+h.panel.buttons).map(\.frame),frames)
        XCTAssertNil(h.panel.shelfButton.layer?.animation(forKey: "reorder-settle"))
        XCTAssertNil(h.panel.background.controls.layer?.animation(forKey: kCATransition))
    }
    @MainActor func testSettledTitleResizesWithoutAnotherScanAndUsesShortMotion() async throws {
        let h = try Harness(); defer { h.close() }
        h.apply(["Page","Other"])
        let old = h.panel.shelfButton.frame
        h.apply(["A much longer page title","Other"])
        XCTAssertEqual(h.panel.shelfButton.frame,old)
        XCTAssertEqual(h.panel.buttons[0].text,"A much longer page title")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(h.panel.shelfButton.frame,old)
        for _ in 0..<100 {
            if h.panel.shelfButton.frame != old { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotEqual(h.panel.shelfButton.frame,old)
        let motion = try XCTUnwrap(h.panel.shelfButton.layer?.animation(forKey: "reorder-settle") as? CABasicAnimation)
        XCTAssertEqual(motion.duration,0.12)
        XCTAssertNil(h.panel.background.controls.layer?.animation(forKey: kCATransition))
    }
    @MainActor func testInsertionAppliesPendingWidthImmediatelyAndKeepsExistingMotion() throws {
        let h = try Harness(); defer { h.close() }
        h.apply(["Page"])
        let oldWidth = h.panel.buttons[0].frame.width
        h.apply(["A much longer page title"])
        XCTAssertEqual(h.panel.buttons[0].frame.width,oldWidth)
        h.apply(["A much longer page title","New window"])
        XCTAssertGreaterThan(h.panel.buttons[0].frame.width,oldWidth)
        XCTAssertEqual(h.panel.shelfButton.layer?.animation(forKey: "reorder-settle")?.duration,0.25)
    }
}
