import AppKit
import ApplicationServices
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowServiceLifecycleTests: XCTestCase {
    func testPendingAXPIDsFiltersOrdinaryVisibleUntrackedSurfaces() {
        let large = CGRect(x: 0, y: 0, width: 640, height: 480)
        let small = CGRect(x: 0, y: 0, width: 79, height: 50)
        let surfaces = [
            FullscreenSurface(id: 10, pid: 42, frame: large, ordinary: true),  // tracked
            FullscreenSurface(id: 11, pid: 43, frame: large, ordinary: true),  // untracked ordinary -> pending
            FullscreenSurface(id: 12, pid: 44, frame: large, ordinary: false), // non-ordinary -> ignored
            FullscreenSurface(id: 13, pid: 45, frame: small, ordinary: true),  // below minimum size -> ignored
            FullscreenSurface(id: 14, pid: 46, frame: large, ordinary: true),  // not in runningPIDs -> ignored
            FullscreenSurface(id: 15, pid: 42, frame: large, ordinary: true),  // second untracked surface for 42 -> pending
        ]
        let known: Set<NativeWindowKey> = [NativeWindowKey(.init(pid: 42, launched: 0, windowID: 10))]
        let running: Set<Int32> = [42, 43, 44, 45]

        XCTAssertEqual(
            WindowService.pendingAXPIDs(surfaces: surfaces, runningPIDs: running, knownWindows: known),
            [42, 43]
        )
        XCTAssertEqual(
            WindowService.pendingAXPIDs(
                surfaces: surfaces,
                runningPIDs: running,
                knownWindows: known.union([
                    NativeWindowKey(.init(pid: 42, launched: 0, windowID: 15)),
                    NativeWindowKey(.init(pid: 43, launched: 0, windowID: 11)),
                ])
            ),
            []
        )
        XCTAssertEqual(WindowService.pendingAXPIDs(surfaces: nil, runningPIDs: running, knownWindows: []), [])
    }

    func testLaunchWatchIntervalEscalatesAndBoundsAtEightSeconds() {
        XCTAssertEqual(WindowService.launchWatchInterval(elapsed: 0), 0.04)
        XCTAssertEqual(WindowService.launchWatchInterval(elapsed: 0.39), 0.04)
        XCTAssertEqual(WindowService.launchWatchInterval(elapsed: 0.4), 0.06)
        XCTAssertEqual(WindowService.launchWatchInterval(elapsed: 1.2), 0.10)
        XCTAssertEqual(WindowService.launchWatchInterval(elapsed: 3.0), 0.20)
        XCTAssertEqual(WindowService.launchWatchInterval(elapsed: 7.99), 0.20)
        XCTAssertNil(WindowService.launchWatchInterval(elapsed: 8.0))
    }

    func testMinimizeIfFocusedReturnsNotFocusedForUnresolvableWindowAndRespectsCancellation() {
        let service = WindowService()
        let activeDone = expectation(description: "minimizeIfFocused completes on main queue")
        var activeOutcome: WindowService.CapsuleMinimizeOutcome?
        service.minimizeIfFocused(WindowIdentity(pid: -1, launched: 1, windowID: 1), permit: .init()) { result in
            XCTAssertTrue(Thread.isMainThread)
            activeOutcome = result
            activeDone.fulfill()
        }
        wait(for: [activeDone], timeout: 2.0)
        XCTAssertEqual(activeOutcome, .notFocused)

        let cancelledPermit = WindowService.ActionPermit()
        cancelledPermit.cancel()
        let cancelledDone = expectation(description: "cancelled minimizeIfFocused completes on main queue")
        var cancelledOutcome: WindowService.CapsuleMinimizeOutcome?
        service.minimizeIfFocused(WindowIdentity(pid: -1, launched: 1, windowID: 1), permit: cancelledPermit) { result in
            XCTAssertTrue(Thread.isMainThread)
            cancelledOutcome = result
            cancelledDone.fulfill()
        }
        wait(for: [cancelledDone], timeout: 2.0)
        XCTAssertEqual(cancelledOutcome, .cancelled)
    }

    func testRetainAXFilteredSuppressesPendingAXAcrossScopedScansAndPrunesOnChange() {
        let filtered42 = WindowIdentity(pid: 42, launched: 100, windowID: 10)
        let newWindow42 = WindowIdentity(pid: 42, launched: 100, windowID: 11)
        let large = CGRect(x: 0, y: 0, width: 640, height: 480)
        let filteredSurface = FullscreenSurface(id: 10, pid: 42, frame: large, ordinary: true)

        // Full scan reads and filters window 10 on PID 42 -> suppressed from pendingAXPIDs.
        let afterFull = WindowService.retainAXFiltered(
            [],
            scanned: [filtered42],
            runningPIDs: [42, 43],
            successfulPIDs: [42, 43],
            tracked: [],
            closed: [],
            launches: [42: 100, 43: 200],
            serverWindowIDs: [10]
        )
        XCTAssertEqual(afterFull, [filtered42])
        XCTAssertEqual(
            WindowService.pendingAXPIDs(
                surfaces: [filteredSurface],
                runningPIDs: [42, 43],
                knownWindows: Set(afterFull.map(NativeWindowKey.init))
            ),
            []
        )

        // Scoped scan of unrelated PID 43 retains PID 42's filtered window so it does not re-trigger retries.
        let afterScoped = WindowService.retainAXFiltered(
            afterFull,
            scanned: [],
            runningPIDs: [42, 43],
            successfulPIDs: [43],
            tracked: [],
            closed: [],
            launches: [43: 200],
            serverWindowIDs: [10]
        )
        XCTAssertEqual(afterScoped, [filtered42])
        XCTAssertEqual(
            WindowService.pendingAXPIDs(
                surfaces: [filteredSurface],
                runningPIDs: [42, 43],
                knownWindows: Set(afterScoped.map(NativeWindowKey.init))
            ),
            []
        )

        // A second genuinely untracked window on PID 42 still triggers pendingAXPIDs.
        let secondSurface = FullscreenSurface(id: newWindow42.windowID, pid: 42, frame: large, ordinary: true)
        XCTAssertEqual(
            WindowService.pendingAXPIDs(
                surfaces: [filteredSurface, secondSurface],
                runningPIDs: [42, 43],
                knownWindows: Set(afterScoped.map(NativeWindowKey.init))
            ),
            [42]
        )

        // Clean re-scan without filtering, server disappearance, tracking promotion, or PID relaunch prunes it.
        XCTAssertTrue(WindowService.retainAXFiltered(afterScoped, scanned: [], runningPIDs: [42], successfulPIDs: [42], tracked: [], closed: [], launches: [42: 100], serverWindowIDs: [10]).isEmpty)
        XCTAssertTrue(WindowService.retainAXFiltered(afterScoped, scanned: [], runningPIDs: [42], successfulPIDs: [], tracked: [], closed: [], launches: [:], serverWindowIDs: []).isEmpty)
        XCTAssertTrue(WindowService.retainAXFiltered(afterScoped, scanned: [filtered42], runningPIDs: [42], successfulPIDs: [], tracked: [filtered42], closed: [], launches: [:], serverWindowIDs: [10]).isEmpty)
        XCTAssertTrue(WindowService.retainAXFiltered(afterScoped, scanned: [], runningPIDs: [42], successfulPIDs: [], tracked: [], closed: [], launches: [42: 101], serverWindowIDs: [10]).isEmpty)
    }

    @MainActor func testStartupWatchStopsOnlyAfterAdmittedWindow() throws {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              !finder.isTerminated else {
            throw XCTSkip("Requires running Finder process")
        }
        let pid = finder.processIdentifier
        let launched = ProcessLaunch.kernelTime(pid) ?? 1
        let service = WindowService()
        defer { service.resetObservers() }

        service.observeApplicationEarly(pid)
        XCTAssertNotNil(service.startupTickets[pid])

        let element = AXUIElementCreateApplication(pid)
        let helperID = WindowIdentity(pid: pid, launched: launched, windowID: 900_001)
        service.updateObservers([pid], windows: [(helperID, element)], admitted: [], excluded: [helperID])
        XCTAssertNotNil(service.startupTickets[pid], "Excluded helper windows must not cancel the startup watch")

        let pendingID = WindowIdentity(pid: pid, launched: launched, windowID: 900_002)
        service.updateObservers([pid], windows: [(pendingID, element)], admitted: [], excluded: [])
        XCTAssertNotNil(service.startupTickets[pid], "Pending-admission windows must not cancel the startup watch")

        let admittedID = WindowIdentity(pid: pid, launched: launched, windowID: 900_003)
        service.updateObservers([pid], windows: [(admittedID, element)], admitted: [admittedID], excluded: [])
        XCTAssertNil(service.startupTickets[pid], "First admitted window must cancel the startup watch")

        service.observeApplicationEarly(pid)
        XCTAssertNil(service.startupTickets[pid], "Startup watch must not restart while an admitted window is tracked")
    }
}
