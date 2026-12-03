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
        let model = SettingsPanelModel(settings:settings)
        let size = settings.shelfConfiguration, theme = settings.theme
        for mode in ShelfAppearance.allCases {
            model.binding(\Settings.shelfAppearance).wrappedValue = mode
            XCTAssertEqual(settings.shelfAppearance,mode)
            XCTAssertEqual(settings.shelfConfiguration,size); XCTAssertEqual(settings.theme,theme)
        }
    }
}
