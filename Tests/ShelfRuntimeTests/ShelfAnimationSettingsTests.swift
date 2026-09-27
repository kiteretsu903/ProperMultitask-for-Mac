import AppKit
import XCTest
@testable import MacTaskbar
import TaskbarCore

final class ShelfAnimationSettingsTests: XCTestCase {
    @MainActor func testExistingAndInvalidPreferencesKeepGenieAndSelectionPersists() {
        let suite = "app.mactaskbar.test.animation."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(settings.shelfAnimation,.genie)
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
        XCTAssertEqual(settings.shelfAnimation,.genie)
    }

    @MainActor func testNativeAnimationControlUpdatesSettingsAndFitsBesideOtherControls() throws {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.test.animation-control."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let controller = ShelfSettingsWindow(settings: settings)
        defer { controller.window.close() }
        let content = try XCTUnwrap(controller.window.contentView)
        let popup = try XCTUnwrap(content.subviews.compactMap { $0 as? NSPopUpButton }.first {
            $0.accessibilityIdentifier() == "shelf-animation"
        })
        XCTAssertEqual(popup.accessibilityLabel(),"Launchpad animation")
        XCTAssertEqual(popup.itemTitles,["Genie","Scale"])
        XCTAssertEqual(popup.titleOfSelectedItem,"Genie")
        XCTAssertTrue(content.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Animation" })
        let controls = content.subviews.filter { $0 is NSSlider || $0 is NSPopUpButton }
        for control in controls {
            XCTAssertTrue(content.bounds.contains(control.frame),"Settings must fit without window clipping")
        }
        for left in controls.indices {
            for right in controls.indices where right > left {
                XCTAssertFalse(controls[left].frame.intersects(controls[right].frame),"Settings controls must not overlap")
            }
        }
        let size = settings.shelfConfiguration, appearance = settings.shelfAppearance
        for (index,mode) in ShelfAnimation.allCases.enumerated() {
            popup.selectItem(at: index)
            NSApp.sendAction(try XCTUnwrap(popup.action),to: popup.target,from: popup)
            XCTAssertEqual(settings.shelfAnimation,mode)
            XCTAssertEqual(settings.shelfConfiguration,size)
            XCTAssertEqual(settings.shelfAppearance,appearance)
        }
    }

    @MainActor func testSizeAndGridResetKeepsAnimationAndAppearance() throws {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.test.animation-reset."+UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        settings.shelfAnimation = .scale
        settings.shelfAppearance = .system
        settings.shelfConfiguration = .init(columns: 12,rows: 7,width: 1440,height: 1000)
        let controller = ShelfSettingsWindow(settings: settings)
        defer { controller.window.close() }
        let content = try XCTUnwrap(controller.window.contentView)
        let reset = try XCTUnwrap(content.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Reset Size & Grid" })
        reset.performClick(nil)
        XCTAssertEqual(settings.shelfConfiguration,.init())
        XCTAssertEqual(settings.shelfAnimation,.scale)
        XCTAssertEqual(settings.shelfAppearance,.system)
        let popup = try XCTUnwrap(content.subviews.compactMap { $0 as? NSPopUpButton }.first {
            $0.accessibilityIdentifier() == "shelf-animation"
        })
        XCTAssertEqual(popup.titleOfSelectedItem,"Scale")
    }
}
