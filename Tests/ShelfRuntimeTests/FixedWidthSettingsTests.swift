import XCTest
@testable import MacTaskbar

final class FixedWidthSettingsTests: XCTestCase {
    @MainActor func testWidthReusesSavedPreferenceAndPersistsWithinSliderRange() {
        let suite = "app.mactaskbar.fixed-width-test."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        settings.defaults.set(220,forKey: "maximumButtonWidth")
        XCTAssertEqual(settings.buttonWidth,220)
        settings.buttonWidth = 280
        XCTAssertEqual(Settings(suite: suite).buttonWidth,280)
        settings.buttonWidth = 20
        XCTAssertEqual(settings.buttonWidth,Settings.buttonWidthRange.lowerBound)
        settings.buttonWidth = 900
        XCTAssertEqual(settings.buttonWidth,Settings.buttonWidthRange.upperBound)
    }
}
