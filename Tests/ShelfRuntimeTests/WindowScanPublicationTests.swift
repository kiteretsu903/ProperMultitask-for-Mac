import AppKit
import XCTest
@testable import MacTaskbar

final class WindowScanPublicationTests: XCTestCase {
    @MainActor func testIdlePublicationIsImmediateAndRunsOnce() {
        let gate = WindowScanPublicationGate()
        var commits = 0
        gate.submit { commits += 1 }
        XCTAssertEqual(commits,1)
        XCTAssertFalse(gate.hasPending)
        XCTAssertEqual(gate.deferredCount,0)
        gate.drainIfReady()
        XCTAssertEqual(commits,1)
    }

    @MainActor func testMotionDefersObserverWorkAndCompletionUntilItEnds() async throws {
        let gate = WindowScanPublicationGate()
        var animating = true, scanInFlight = true
        var work: [String] = []
        gate.shouldDefer = { animating }
        gate.submit {
            work.append("observers")
            scanInFlight = false
            work.append("completion")
        }
        try await Task.sleep(nanoseconds:120_000_000)
        XCTAssertTrue(gate.hasPending); XCTAssertTrue(scanInFlight); XCTAssertTrue(work.isEmpty)
        XCTAssertEqual(gate.deferredCount,1)
        // A reversal keeps the same hold: only the actual end releases it.
        gate.drainIfReady()
        XCTAssertTrue(work.isEmpty)
        animating = false
        try await Task.sleep(nanoseconds:120_000_000)
        XCTAssertEqual(work,["observers","completion"])
        XCTAssertFalse(scanInFlight); XCTAssertFalse(gate.hasPending)
        gate.drainIfReady()
        XCTAssertEqual(work.count,2)
        XCTAssertEqual(gate.deferredCount,1)
    }

    @MainActor func testStopDropsRetainedWorkAndRejectsLateWorkerDelivery() async throws {
        final class Lifetime {}
        let gate = WindowScanPublicationGate()
        gate.shouldDefer = { true }
        var lifetime: Lifetime? = Lifetime()
        weak var retained = lifetime
        var commits = 0
        gate.submit { [lifetime] in _ = lifetime; commits += 1 }
        lifetime = nil
        XCTAssertNotNil(retained)
        gate.stop()
        XCTAssertNil(retained); XCTAssertFalse(gate.hasPending)
        gate.shouldDefer = { false }
        gate.submit { commits += 1 }
        try await Task.sleep(nanoseconds:80_000_000)
        XCTAssertEqual(commits,0)
    }

    @MainActor func testDeferredResultKeepsOriginalInventoryRevisionAfterExit() throws {
        try withController { controller, window in
            let gate = controller.service.scanPublication
            var animating = true
            gate.shouldDefer = { animating }
            let revision = controller.inventoryRevision, space = controller.spaceRevision
            let result = scan(window)
            var accepted: Bool?
            controller.scanInFlight = true
            gate.submit {
                controller.scanInFlight = false
                accepted = controller.acceptScan(result,spaceRevision:space,inventoryRevision:revision)
            }
            controller.retireApplication(window.identity.pid)
            XCTAssertTrue(controller.windows.isEmpty)
            XCTAssertTrue(controller.scanInFlight)
            animating = false; gate.drainIfReady()
            XCTAssertEqual(accepted,false)
            XCTAssertTrue(controller.windows.isEmpty)
            XCTAssertFalse(controller.scanInFlight)
        }
    }

    @MainActor func testDeferredResultKeepsOriginalSpaceRevision() throws {
        try withController { controller, window in
            let gate = controller.service.scanPublication
            var animating = true
            gate.shouldDefer = { animating }
            let revision = controller.inventoryRevision, space = controller.spaceRevision
            let result = scan(window)
            var accepted: Bool?
            controller.scanInFlight = true
            gate.submit {
                controller.scanInFlight = false
                accepted = controller.acceptScan(result,spaceRevision:space,inventoryRevision:revision)
            }
            controller.activeSpaceDidChange()
            XCTAssertTrue(controller.scanInFlight)
            XCTAssertGreaterThan(controller.spaceRevision,space)
            animating = false; gate.drainIfReady()
            XCTAssertEqual(accepted,false)
            XCTAssertEqual(controller.windows.map(\.identity),[window.identity])
        }
    }

    @MainActor func testScopedActivationClearsPreviousAppsFocus() throws {
        try withController { controller, old in
            var old = old
            old.focused = true
            var next = old
            next.identity = .init(pid:43,launched:2,windowID:2)
            next.bundleID = "proof.next"
            next.focused = true
            controller.windows = [old]
            var result = WindowScan(windows:[next],successfulPIDs:[43],runningPIDs:[42,43],
                                    activeSpaces:[:],confirmedClosed:[],serverWindowIDs:[1,2],
                                    fullscreenSurfaces:[],frontPID:43,presentingPID:nil)
            result.scannedPIDs = [43]
            XCTAssertTrue(controller.acceptScan(result,spaceRevision:controller.spaceRevision))
            XCTAssertEqual(controller.windows.filter(\.focused).map(\.identity),[next.identity])
        }
    }

    private func scan(_ window: TrackedWindow) -> WindowScan {
        WindowScan(windows:[window],successfulPIDs:[window.identity.pid],runningPIDs:[window.identity.pid],
                   activeSpaces:[:],confirmedClosed:[],serverWindowIDs:[window.identity.windowID],
                   fullscreenSurfaces:[],frontPID:nil,presentingPID:nil)
    }
    @MainActor private func withController(_ body: (TaskbarController,TrackedWindow) -> Void) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.scan-publication-test."+UUID().uuidString
        let controller = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,readActiveSpaces:{ [:] })
        let window = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"proof.fixture",
            title:"Fixture",frame:CGRect(x:100,y:100,width:440,height:260),spaces:[1],minimized:false,
            fullScreen:false,appHidden:false,focused:false)
        controller.windows = [window]
        defer {
            controller.stopInventoryRefresh(); controller.fullscreenPointerTimer?.invalidate(); controller.workArea.stop()
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        body(controller,window)
    }
}
