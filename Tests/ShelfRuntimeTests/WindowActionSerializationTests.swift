import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowActionSerializationTests: XCTestCase {
    @MainActor func testRestoreCannotReleaseAnotherWindowOperationsBusyState() async throws {
        try await withController { controller, window in
            let record = ParkedWindow(identity: window.identity,original: window.frame,
                                      parked: window.frame.offsetBy(dx: 1000,dy: 1000),displayID: 1,spaces: [],title: window.title)
            controller.parked[window.identity] = record
            controller.busy = true
            await controller.restore(window.identity)
            XCTAssertTrue(controller.busy,"A refused restore must not release the active operation's guard")
            XCTAssertEqual(controller.parked[window.identity]?.original,record.original)
            XCTAssertTrue(controller.notice.isEmpty)
        }
    }
    @MainActor func testNativeMinimizeMenuRespectsActiveWindowOperation() async throws {
        try await withController { controller, window in
            controller.busy = true
            let menu = controller.contextMenu(window)
            let index = try XCTUnwrap(menu.items.firstIndex { $0.title == "Minimize using macOS" })
            menu.performActionForItem(at: index)
            try await Task.sleep(nanoseconds: 30_000_000)
            XCTAssertNil(controller.focusFeedback,"The menu must not start minimizing while parking/restoring owns the window")
        }
    }
    @MainActor private func withController(_ body: (TaskbarController,TrackedWindow) async throws -> Void) async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.action-serialization."+UUID().uuidString
        let controller = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,readActiveSpaces: { [:] })
        let window = TrackedWindow(identity: .init(pid: -1,launched: 1,windowID: 1),appName: "Fixture",bundleID: "test.fixture",
            title: "Fixture",frame: CGRect(x: 100,y: 100,width: 440,height: 260),spaces: [],minimized: false,
            fullScreen: false,appHidden: false,focused: false)
        defer {
            controller.stopInventoryRefresh(); controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try await body(controller,window)
    }
}
