import AppKit
import XCTest
@testable import MacTaskbar

final class TerminationTests: XCTestCase {
    @MainActor func testRepeatedQuitKeepsWaitingForSaveAndWindowRestoration() {
        let delegate = ApplicationDelegate()
        delegate.terminating = true
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared),.terminateLater)
    }
}
