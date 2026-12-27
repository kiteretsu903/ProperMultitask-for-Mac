import AppKit
import SwiftUI
import XCTest
@testable import MacTaskbar
import TaskbarCore

@MainActor final class SettingsSampleTests: XCTestCase {
    func testAppPanelUsesFullGridWithoutExpandingSettingsRow() throws {
        func panel(_ configuration: ShelfConfiguration) -> PanelSample {
            PanelSample(configuration: configuration, appearance: .system, motion: .scale, style: TaskbarStyle())
        }
        let host = NSHostingView(rootView: panel(ShelfConfiguration()))
        let height = host.fittingSize.height
        let large = ShelfConfiguration(density: .compact, width: 1440, height: 1000)
        host.rootView = panel(large)
        XCTAssertEqual(host.fittingSize.height, height, accuracy: 0.5)
        host.frame.size = CGSize(width: 500, height: height)
        host.layoutSubtreeIfNeeded()
        func canvas(in view: NSView) -> ShelfCanvas? {
            if let result = view as? ShelfCanvas { return result }
            return view.subviews.lazy.compactMap(canvas).first
        }
        let sample = try XCTUnwrap(canvas(in: host))
        XCTAssertEqual(sample.bounds.size, CGSize(width: large.width, height: large.height))
        XCTAssertLessThan(sample.convert(sample.bounds, to: host).height, height)
    }
}
