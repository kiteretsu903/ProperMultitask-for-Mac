import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class ShelfAppearanceTests: XCTestCase {
    @MainActor func testPreferenceDefaultsToDarkAndPersistsIndependently() {
        let suite = "app.mactaskbar.test.appearance."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        settings.theme = "white"
        XCTAssertEqual(settings.shelfAppearance,.dark)
        for mode in ShelfAppearance.allCases {
            settings.shelfAppearance = mode
            XCTAssertEqual(Settings(suite: suite).shelfAppearance,mode)
            XCTAssertEqual(settings.theme,"white")
        }
        settings.defaults.set("unknown",forKey: "shelfAppearance")
        XCTAssertEqual(settings.shelfAppearance,.dark)
    }
    @MainActor func testExplicitThemesAndLiveSystemInheritance() {
        let parent = NSView(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        let canvas = ShelfCanvas(frame: parent.bounds); parent.addSubview(canvas)
        for inherited in [NSAppearance.Name.aqua,.darkAqua] {
            parent.appearance = NSAppearance(named: inherited)
            canvas.style(.init(dark: false),appearance: .dark)
            XCTAssertEqual(canvas.effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]),.darkAqua)
            canvas.style(.init(dark: true),appearance: .light)
            XCTAssertEqual(canvas.effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]),.aqua)
            canvas.style(.init(),appearance: .system)
            XCTAssertNil(canvas.appearance)
            XCTAssertEqual(canvas.effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]),inherited)
        }
        parent.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(canvas.effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]),.aqua)
        parent.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(canvas.effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]),.darkAqua)
    }
    @MainActor func testSettingsPopupChangesPreferenceWithoutChangingSizeOrTaskbar() throws {
        let suite = "app.mactaskbar.test.appearance-control."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let controller = ShelfSettingsWindow(settings: settings)
        let content = try XCTUnwrap(controller.window.contentView)
        let popup = try XCTUnwrap(content.subviews.compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertTrue(content.bounds.contains(popup.frame))
        XCTAssertEqual(popup.itemTitles,["Dark","Light","Follow System"])
        XCTAssertEqual(popup.titleOfSelectedItem,"Dark")
        let size = settings.shelfConfiguration, theme = settings.theme
        for (index,mode) in ShelfAppearance.allCases.enumerated() {
            popup.selectItem(at: index)
            NSApp.sendAction(try XCTUnwrap(popup.action),to: popup.target,from: popup)
            XCTAssertEqual(settings.shelfAppearance,mode)
            XCTAssertEqual(settings.shelfConfiguration,size); XCTAssertEqual(settings.theme,theme)
        }
    }
}
