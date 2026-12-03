import AppKit
import XCTest
@testable import MacTaskbar
import TaskbarCore

final class ShelfAnimationSettingsTests: XCTestCase {
    @MainActor func testDefaultsAndInvalidPreferencesUseSoftFocusFastAndSelectionPersists() {
        let suite = "app.mactaskbar.test.animation."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(settings.shelfAnimation,.softFocusFast)
        settings.shelfAppearance = .light
        settings.shelfConfiguration = .init(columns: 10,rows: 6,width: 1200,height: 850)
        let size = settings.shelfConfiguration
        var changes = 0
        settings.changed = { changes += 1 }
        for mode in ShelfAnimation.allCases {
            settings.shelfAnimation = mode
            XCTAssertEqual(Settings(suite: suite).shelfAnimation,mode)
            XCTAssertEqual(settings.shelfAppearance,.light)
            XCTAssertEqual(settings.shelfConfiguration,size)
        }
        XCTAssertEqual(changes,ShelfAnimation.allCases.count)
        settings.defaults.set("unknown",forKey: "shelfAnimation")
        XCTAssertEqual(settings.shelfAnimation,.softFocusFast)
    }

    @MainActor func testAnimationBindingDoesNotChangeGridOrAppearance() {
        let suite = "app.mactaskbar.animation-control."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:Settings(suite:suite))
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        let size = settings.shelfConfiguration, appearance = settings.shelfAppearance
        for mode in ShelfAnimation.allCases {
            model.binding(\Settings.shelfAnimation).wrappedValue = mode
            XCTAssertEqual(settings.shelfAnimation,mode)
            XCTAssertEqual(settings.shelfConfiguration,size); XCTAssertEqual(settings.shelfAppearance,appearance)
        }
    }
    @MainActor func testSizeAndGridResetKeepsAnimationAndAppearance() {
        let suite = "app.mactaskbar.animation-reset."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:Settings(suite:suite))
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        settings.shelfAnimation = .scale; settings.shelfAppearance = .system
        settings.shelfConfiguration = .init(columns:12,rows:7,width:1440,height:1000)
        model.resetGrid()
        XCTAssertEqual(settings.shelfConfiguration,.init())
        XCTAssertEqual(settings.shelfAnimation,.scale); XCTAssertEqual(settings.shelfAppearance,.system)
    }
}
