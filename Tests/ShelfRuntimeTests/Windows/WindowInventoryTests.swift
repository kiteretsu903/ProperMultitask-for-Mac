import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowInventoryTests: XCTestCase {
    private func window(_ id: UInt32, launched: Double = 1) -> TrackedWindow {
        TrackedWindow(identity: .init(pid: 42,launched: launched,windowID: id),appName: "Fixture",bundleID: "proof.fixture",
            title: "Same title",frame: CGRect(x: 100,y: 100,width: 440,height: 260),spaces: [1],minimized: false,
            appHidden: false,focused: false)
    }
    private func scan(_ windows: [TrackedWindow], server: Set<UInt32>? = [1,2]) -> WindowScan {
        WindowScan(windows: windows,successfulPIDs: [42],runningPIDs: [42],activeSpaces: [:],confirmedClosed: [],
                   serverWindowIDs: server,fullscreenSurfaces: [],frontPID: nil,presentingPID: nil)
    }
    func testPIDReuseGetsNewIdentity() throws {
        let current = NSRunningApplication.current
        let started = try XCTUnwrap(ProcessLaunch.kernelTime(current.processIdentifier))
        XCTAssertTrue(ProcessLaunch.matches(.init(pid: current.processIdentifier,launched: started,windowID: 1),app: current))
        XCTAssertFalse(ProcessLaunch.matches(.init(pid: current.processIdentifier,launched: started+10,windowID: 1),app: current))
    }
    @MainActor private func withController(_ body: (TaskbarController) throws -> Void) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.inventory-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite)
        defer {
            c.stopInventoryRefresh()
            c.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try body(c)
    }
    @MainActor func testDuplicateInputAndLateMetadataCannotCreateTwoControllerEntries() throws {
        try withController { c in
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
    @MainActor func testScopedScanMergesAppIconsAndPrunesExitedOrRelaunchedApps() throws {
        try withController { c in
            let icon42 = NSImage(size: NSSize(width: 16, height: 16))
            let icon42Updated = NSImage(size: NSSize(width: 16, height: 16))
            let icon43 = NSImage(size: NSSize(width: 16, height: 16))
            let icon44 = NSImage(size: NSSize(width: 16, height: 16))
            let key42 = TaskbarAppIdentity(pid: 42, launched: 1)
            let key43 = TaskbarAppIdentity(pid: 43, launched: 1)
            let key44 = TaskbarAppIdentity(pid: 44, launched: 1)
            var initial = scan([window(1)])
            initial.runningPIDs = [42, 43, 44]
            initial.processLaunches = [42: 1, 43: 1, 44: 1]
            initial.appIcons = [key42: icon42, key43: icon43, key44: icon44]
            XCTAssertTrue(c.acceptScan(initial, spaceRevision: c.spaceRevision))
            XCTAssertTrue(c.appIcons[key42] === icon42)
            XCTAssertTrue(c.appIcons[key43] === icon43)
            XCTAssertTrue(c.appIcons[key44] === icon44)

            var scoped = scan([window(1)])
            scoped.scannedPIDs = [42]
            scoped.runningPIDs = [42, 43]
            scoped.processLaunches = [42: 1, 43: 1]
            scoped.appIcons = [key42: icon42Updated]
            XCTAssertTrue(c.acceptScan(scoped, spaceRevision: c.spaceRevision))
            XCTAssertTrue(c.appIcons[key42] === icon42Updated)
            XCTAssertTrue(c.appIcons[key43] === icon43)
            XCTAssertNil(c.appIcons[key44])

            scoped.processLaunches = [42: 1, 43: 2]
            XCTAssertTrue(c.acceptScan(scoped, spaceRevision: c.spaceRevision))
            XCTAssertNil(c.appIcons[key43])
        }
    }
    @MainActor func testPendingAXRetriesBoundAttemptsAndClearOnResolutionOrExit() throws {
        try withController { c in
            var pending = scan([])
            pending.runningPIDs = [42, 43]
            pending.scannedPIDs = [42]
            pending.processLaunches = [42: 1, 43: 1]
            pending.pendingAXPIDs = [42]
            XCTAssertTrue(c.acceptScan(pending, spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.pendingAXRetries[42]?.attempts, 1)
            XCTAssertNotNil(c.pendingAXRetries[42]?.work)

            // An unrelated scoped scan must not clear or double-count another PID's pending retry.
            var unrelated = scan([])
            unrelated.runningPIDs = [42, 43]
            unrelated.scannedPIDs = [43]
            unrelated.processLaunches = [42: 1, 43: 1]
            unrelated.pendingAXPIDs = []
            XCTAssertTrue(c.acceptScan(unrelated, spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.pendingAXRetries[42]?.attempts, 1)
            XCTAssertNotNil(c.pendingAXRetries[42]?.work)

            // Transient WindowServer failure (fullscreenSurfaces == nil) must not wipe pending retry state.
            var serverFailure = scan([])
            serverFailure.runningPIDs = [42, 43]
            serverFailure.scannedPIDs = nil
            serverFailure.fullscreenSurfaces = nil
            serverFailure.pendingAXPIDs = []
            XCTAssertTrue(c.acceptScan(serverFailure, spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.pendingAXRetries[42]?.attempts, 1)
            XCTAssertNotNil(c.pendingAXRetries[42]?.work)

            // Exhaust the per-PID cap and confirm retries stop scheduling indefinitely.
            for _ in 0..<30 {
                XCTAssertTrue(c.acceptScan(pending, spaceRevision: c.spaceRevision))
            }
            XCTAssertNil(c.pendingAXRetries[42]?.work)
            let cappedAttempts = c.pendingAXRetries[42]?.attempts
            XCTAssertTrue(c.acceptScan(pending, spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.pendingAXRetries[42]?.attempts, cappedAttempts)
            XCTAssertNil(c.pendingAXRetries[42]?.work)

            // Transient WindowServer failure also preserves capped state rather than resetting the counter.
            XCTAssertTrue(c.acceptScan(serverFailure, spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.pendingAXRetries[42]?.attempts, cappedAttempts)
            XCTAssertNil(c.pendingAXRetries[42]?.work)

            // Resolution clears the state; process exit clears another pending PID even if WindowServer failed.
            var resolved = scan([window(1)])
            resolved.runningPIDs = [42, 43]
            resolved.scannedPIDs = [42]
            resolved.pendingAXPIDs = [43]
            XCTAssertTrue(c.acceptScan(resolved, spaceRevision: c.spaceRevision))
            XCTAssertNil(c.pendingAXRetries[42])
            XCTAssertEqual(c.pendingAXRetries[43]?.attempts, 1)

            resolved.runningPIDs = [42]
            resolved.fullscreenSurfaces = nil
            resolved.pendingAXPIDs = []
            XCTAssertTrue(c.acceptScan(resolved, spaceRevision: c.spaceRevision))
            XCTAssertNil(c.pendingAXRetries[43])
        }
    }
    @MainActor func testScheduleRefreshIdleImmediateAndScanInFlightPreservesScopedBatch() throws {
        try withController { c in
            let before = ProcessInfo.processInfo.systemUptime
            c.scheduleRefresh(.init(.created, pid: 42))
            let immediateDeadline = try XCTUnwrap(c.refreshSchedule.deadline)
            XCTAssertLessThanOrEqual(immediateDeadline - before, 0.005)

            _ = c.refreshSchedule.begin()
            c.debounce?.cancel(); c.debounce = nil

            c.scanInFlight = true
            let queuedAt = ProcessInfo.processInfo.systemUptime
            c.scheduleRefresh(.init(.created, pid: 42))
            let coalescedDeadline = try XCTUnwrap(c.refreshSchedule.deadline)
            XCTAssertGreaterThan(coalescedDeadline, queuedAt)
            XCTAssertNil(c.debounce, "armRefresh must not arm a timer while scanInFlight")

            // Explicit unscoped refresh() during scanInFlight preserves the calibration request alongside pending scoped events.
            c.refresh()
            let mixedBatch = try XCTUnwrap(c.refreshSchedule.begin())
            XCTAssertEqual(mixedBatch.events, [InventoryEvent(.created, pid: 42), InventoryEvent(.calibration)])

            // Purely scoped interactive events during scanInFlight remain scoped without .calibration.
            c.scheduleRefresh(.init(.created, pid: 42))
            let scopedBatch = try XCTUnwrap(c.refreshSchedule.begin())
            XCTAssertEqual(scopedBatch.events, [InventoryEvent(.created, pid: 42)])

            // When refreshSchedule is empty during scanInFlight, refresh() still records a calibration followup.
            c.refresh(fullscreenCheck: true)
            let calibrationBatch = try XCTUnwrap(c.refreshSchedule.begin())
            XCTAssertEqual(calibrationBatch.events, [InventoryEvent(.calibration)])
        }
    }
    @MainActor func testRetireApplicationAndWorkspaceUnhideFastPath() throws {
        try withController { c in
            var initial = scan([window(1)])
            initial.runningPIDs = [42, 43]
            initial.pendingAXPIDs = [42, 43]
            XCTAssertTrue(c.acceptScan(initial, spaceRevision: c.spaceRevision))
            XCTAssertFalse(c.retireApplication(999))
            XCTAssertTrue(c.retireApplication(42))
            XCTAssertTrue(c.windows.isEmpty)
            XCTAssertNil(c.pendingAXRetries[42])
            XCTAssertNotNil(c.pendingAXRetries[43])

            let current = NSRunningApplication.current
            let launched = try XCTUnwrap(ProcessLaunch.kernelTime(current.processIdentifier))
            let hiddenWindow = TrackedWindow(
                identity: .init(pid: current.processIdentifier, launched: launched, windowID: 77),
                appName: "Self",
                bundleID: current.bundleIdentifier ?? "test.self",
                title: "Main",
                frame: CGRect(x: 100, y: 100, width: 440, height: 260),
                spaces: [1],
                minimized: false,
                appHidden: !current.isHidden,
                focused: true
            )
            c.windows = [hiddenWindow]
            let revisionBefore = c.inventoryRevision
            let noteName = current.isHidden ? NSWorkspace.didHideApplicationNotification : NSWorkspace.didUnhideApplicationNotification
            let note = Notification(name: noteName, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: current])
            c.workspaceInventoryEvent(note)
            XCTAssertEqual(c.windows.first?.appHidden, current.isHidden)
            XCTAssertGreaterThan(c.inventoryRevision, revisionBefore)
            // An already-in-flight scan started before the hide/unhide must be rejected and cannot revert appHidden.
            var staleScan = scan([hiddenWindow], server: [77])
            staleScan.successfulPIDs = [current.processIdentifier]
            staleScan.runningPIDs = [current.processIdentifier]
            XCTAssertFalse(c.acceptScan(staleScan, spaceRevision: c.spaceRevision, inventoryRevision: revisionBefore))
            XCTAssertEqual(c.windows.first?.appHidden, current.isHidden)
            let batch = try XCTUnwrap(c.refreshSchedule.begin())
            XCTAssertEqual(batch.events, [InventoryEvent(.state, pid: current.processIdentifier)])

            // A duplicate notification with no state change must not needlessly advance inventoryRevision.
            let revisionAfter = c.inventoryRevision
            c.workspaceInventoryEvent(note)
            XCTAssertEqual(c.inventoryRevision, revisionAfter)
        }
    }

}
