import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowInventoryTests: XCTestCase {
    private let zero = WindowServerEvidence(alpha: 0,onScreen: true)
    private let visible = WindowServerEvidence(alpha: 1,onScreen: true)
    private func window(_ id: UInt32, launched: Double = 1) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: 42,launched: launched,windowID: id),appName: "Fixture",bundleID: "proof.fixture",
            title: "Same title",frame: CGRect(x: 100,y: 100,width: 440,height: 260),spaces: [1],minimized: false,
            fullScreen: false,appHidden: false,focused: false)
    }
    private func scan(_ windows: [TrackedWindow], server: Set<UInt32>? = [1,2]) -> WindowScan {
        WindowScan(windows: windows,successfulPIDs: [42],runningPIDs: [42],activeSpaces: [:],confirmedClosed: [],
                   serverWindowIDs: server,fullscreenSurfaces: [],frontPID: nil,presentingPID: nil)
    }
    func testKnownLaunchDatesStayCompatibleButPIDReuseGetsNewIdentity() {
        var cache = ProcessIdentityCache()
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: 9.7,kernel: 10),9.7)
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: nil,kernel: 10),9.7)
        XCTAssertEqual(cache.matches(.init(pid: 42,launched: 9.7,windowID: 1),kernel: 10),true)
        XCTAssertEqual(cache.matches(.init(pid: 42,launched: 9.7,windowID: 1),kernel: 20),false)
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: 9.7,kernel: 20),20,"Stale launch metadata cannot revive the old PID generation")
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: 19.7,kernel: 20),20)
        XCTAssertEqual(cache.matches(.init(pid: 42,launched: 9.7,windowID: 1),kernel: 20),false)
        cache.retain([])
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: nil,kernel: 20),20)
    }
    @MainActor private func withController(_ body: (TaskbarController) -> Void) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.inventory-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite)
        defer {
            c.debounce?.cancel(); c.fullscreenFollowup?.cancel(); c.admissionFollowup?.cancel()
            c.fullscreenPointerTimer?.invalidate(); c.workArea.stop()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        body(c)
    }
    @MainActor func testDuplicateInputAndLateMetadataCannotCreateTwoControllerEntries() throws {
        try withController { c in
            XCTAssertTrue(c.acceptScan(scan([window(1,launched: 0)]),spaceRevision: c.spaceRevision))
            XCTAssertTrue(c.windows.isEmpty)
            XCTAssertTrue(c.acceptScan(scan([window(1),window(1)]),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows,[window(1)])
            var updated = window(1); updated.title = "New title"
            XCTAssertTrue(c.acceptScan(scan([window(1),window(2),updated]),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows.map(\.identity.windowID),[1,2])
            XCTAssertEqual(c.windows.first?.title,"New title")
        }
    }
    @MainActor func testScopedResultCannotRemoveUnscannedAppEvenIfServerOmitsIt() throws {
        try withController { c in
            let first = window(1)
            var peer = window(2); peer.identity = .init(pid: 43,launched: 1,windowID: 2)
            var initial = scan([first,peer]); initial.runningPIDs = [42,43]
            XCTAssertTrue(c.acceptScan(initial,spaceRevision: c.spaceRevision))
            var local = scan([],server: []); local.runningPIDs = [42,43]; local.scannedPIDs = [42]
            for _ in 0..<3 { XCTAssertTrue(c.acceptScan(local,spaceRevision: c.spaceRevision)) }
            XCTAssertEqual(c.windows,[peer])
            local.runningPIDs = [42]
            XCTAssertTrue(c.acceptScan(local,spaceRevision: c.spaceRevision))
            XCTAssertTrue(c.windows.isEmpty)
        }
    }

}
