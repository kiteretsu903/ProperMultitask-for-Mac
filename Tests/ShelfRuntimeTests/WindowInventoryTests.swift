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
    func testFailedEnumerationDoesNotProbeEveryCachedWindowForClosure() {
        let element = AXUIElementCreateApplication(getpid())
        let elements = Dictionary(uniqueKeysWithValues:(1...80).map { (window(UInt32($0)).identity,element) })
        var calls = 0
        let closed = WindowClosureValidation.confirmedClosed(elements:elements,present:[],runningPIDs:[42],
            successfulPIDs:[],requestedPIDs:nil) { _ in calls += 1; return .cannotComplete }
        XCTAssertTrue(closed.isEmpty)
        XCTAssertEqual(calls,0,"An inconclusive app scan must not amplify its timeout by the number of cached windows")
    }
    func testClosureProbeRequiresSuccessfulScopedEnumerationAndInvalidElement() {
        let missing = window(1).identity, present = window(2).identity
        let foreign = WindowIdentity(pid:43,launched:1,windowID:3)
        let element = AXUIElementCreateApplication(getpid())
        let elements = [missing:element,present:element,foreign:element]
        var calls = 0
        let closed = WindowClosureValidation.confirmedClosed(elements:elements,present:[present],runningPIDs:[42,43],
            successfulPIDs:[42,43],requestedPIDs:[42]) { _ in calls += 1; return .invalidUIElement }
        XCTAssertEqual(closed,[missing])
        XCTAssertEqual(calls,1)
        let unknown = WindowClosureValidation.confirmedClosed(elements:elements,present:[present],runningPIDs:[42,43],
            successfulPIDs:[42,43],requestedPIDs:[42]) { _ in .cannotComplete }
        XCTAssertTrue(unknown.isEmpty,"A timeout is never proof of closure")
    }
    func testLateLaunchDateAndTemporaryMetadataFailureNeverChangeIdentity() {
        var cache = ProcessIdentityCache()
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: nil,kernel: 10),10)
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: 9.7,kernel: 10),10)
        XCTAssertNil(cache.resolve(pid: 42,launchDate: 9.7,kernel: nil))
        XCTAssertEqual(cache.resolve(pid: 42,launchDate: nil,kernel: 10),10)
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
    func testRepeatedEnumerationDeduplicatesWithoutMergingSameTitleWindows() {
        var updated = window(1); updated.title = "New title"
        let result = scan([window(1),window(2),updated]).normalized()
        XCTAssertEqual(result.windows.map(\.identity.windowID),[1,2])
        XCTAssertEqual(result.windows.first?.title,"New title")
        XCTAssertEqual(scan([window(1),window(2)]).normalized().windows.count,2)
    }
    func testUnverifiedAndConflictingGenerationsAreNotPublished() {
        let provisional = scan([window(1,launched: 0),window(1)]).normalized()
        XCTAssertEqual(provisional.windows,[window(1)])
        let conflict = scan([window(1),window(1,launched: 2),window(2)]).normalized()
        XCTAssertEqual(conflict.windows,[window(2)])
        XCTAssertFalse(conflict.successfulPIDs.contains(42))
    }
    func testTransparentNewWindowWaitsForVisibleEvidenceAndRetriesAreBounded() {
        var gate = WindowAdmission(); let id = window(1).identity
        XCTAssertFalse(gate.includes(id,evidence: zero,minimized: false,appHidden: false,now: 0))
        XCTAssertTrue(gate.needsFollowup)
        gate.beginScan()
        XCTAssertFalse(gate.includes(id,evidence: nil,minimized: false,appHidden: false,now: 0.3))
        XCTAssertTrue(gate.needsFollowup)
        gate.beginScan()
        XCTAssertFalse(gate.includes(id,evidence: zero,minimized: false,appHidden: false,now: 2))
        XCTAssertFalse(gate.needsFollowup)
        XCTAssertFalse(gate.includes(id,evidence: .init(alpha: 0,onScreen: false),minimized: false,appHidden: true,now: 2.1))
        XCTAssertTrue(gate.includes(id,evidence: visible,minimized: false,appHidden: false,now: 3))
    }
    func testExistingWindowRemainsThroughTransparencyAndQueryFailure() {
        var gate = WindowAdmission(); let id = window(1).identity
        XCTAssertTrue(gate.includes(id,evidence: visible,minimized: false,appHidden: false,now: 0))
        XCTAssertTrue(gate.includes(id,evidence: zero,minimized: false,appHidden: false,now: 1))
        XCTAssertTrue(gate.includes(id,evidence: nil,minimized: false,appHidden: false,now: 2))
        gate.retain([])
        XCTAssertFalse(gate.includes(id,evidence: zero,minimized: false,appHidden: false,now: 3))
    }
    func testMinimizedHiddenAndOtherSpaceWindowsRemainDiscoverable() {
        for (minimized,hidden,evidence) in [(true,false,zero),(false,true,zero),
                                          (false,false,WindowServerEvidence(alpha: 0,onScreen: false))] {
            var gate = WindowAdmission()
            XCTAssertTrue(gate.includes(window(1).identity,evidence: evidence,minimized: minimized,appHidden: hidden,now: 0))
        }
        var gate = WindowAdmission()
        XCTAssertTrue(gate.includes(window(1).identity,evidence: nil,minimized: false,appHidden: false,now: 0))
        let pending = window(2).identity
        XCTAssertFalse(gate.includes(pending,evidence: zero,minimized: false,appHidden: false,now: 1))
        XCTAssertTrue(gate.includes(pending,evidence: zero,minimized: true,appHidden: false,now: 2))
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
            c.windows = [window(1,launched: 0)] // Legacy in-memory entry is retired, never aliased for actions.
            XCTAssertTrue(c.acceptScan(scan([window(1)]),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows,[window(1)])
            XCTAssertTrue(c.acceptScan(scan([window(1),window(2)]),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows.count,2)
        }
    }
    @MainActor func testNewGenerationRetiresOldNativeIDWithoutTransferringParkedState() throws {
        try withController { c in
            let old = window(1), new = window(1,launched: 2)
            XCTAssertTrue(c.acceptScan(scan([old]),spaceRevision: c.spaceRevision))
            c.parked[old.identity] = ParkedWindow(identity: old.identity,original: old.frame,parked: old.frame,
                                               displayID: 1,spaces: old.spaces,title: old.title)
            XCTAssertTrue(c.acceptScan(scan([new]),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows,[new])
            XCTAssertTrue(c.parked.isEmpty)
        }
    }
    @MainActor func testPIDReuseRetiresOldOtherIDsEvenIfServerStillListsThem() throws {
        try withController { c in
            XCTAssertTrue(c.acceptScan(scan([window(1)]),spaceRevision: c.spaceRevision))
            var result = scan([window(2,launched: 2)])
            result.processLaunches = [42:2]
            XCTAssertTrue(c.acceptScan(result,spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows,[window(2,launched: 2)])
        }
    }
    @MainActor func testExitFastPathCannotBeUndoneByOlderScan() throws {
        try withController { c in
            let oldRevision = c.inventoryRevision
            let old = window(1)
            XCTAssertTrue(c.acceptScan(scan([old]),spaceRevision: c.spaceRevision))
            c.retireApplication(42)
            XCTAssertTrue(c.windows.isEmpty)
            XCTAssertFalse(c.acceptScan(scan([old]),spaceRevision: c.spaceRevision,inventoryRevision: oldRevision))
            XCTAssertTrue(c.windows.isEmpty)
            XCTAssertTrue(c.acceptScan(scan([window(2,launched: 2)]),spaceRevision: c.spaceRevision,inventoryRevision: c.inventoryRevision))
            XCTAssertEqual(c.windows.map(\.identity.windowID),[2])
        }
    }
    @MainActor func testExitDuringRecoveryInvalidatesOldScanWithoutBypassingAction() throws {
        try withController { c in
            let oldRevision = c.inventoryRevision
            XCTAssertTrue(c.acceptScan(scan([window(1)]),spaceRevision: c.spaceRevision))
            c.busy = true
            c.retireApplication(42)
            XCTAssertEqual(c.windows.count,1)
            XCTAssertFalse(c.acceptScan(scan([window(1)]),spaceRevision: c.spaceRevision,inventoryRevision: oldRevision))
            c.busy = false
            c.retireApplication(42)
            XCTAssertTrue(c.windows.isEmpty)
        }
    }
    @MainActor func testInconclusiveScanAndSpaceOmissionPreserveTrackedWindows() throws {
        try withController { c in
            XCTAssertTrue(c.acceptScan(scan([window(1)]),spaceRevision: c.spaceRevision))
            var failed = scan([],server: nil); failed.successfulPIDs = []
            XCTAssertTrue(c.acceptScan(failed,spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows,[window(1)])
            XCTAssertTrue(c.acceptScan(scan([]),spaceRevision: c.spaceRevision))
            XCTAssertEqual(c.windows,[window(1)])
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
    func testKernelIdentityIsAvailableAndMatchesOwnProcess() throws {
        let pid = getpid(), stamp = try XCTUnwrap(ProcessLaunch.kernelTime(pid))
        let app = try XCTUnwrap(NSRunningApplication(processIdentifier: pid))
        XCTAssertGreaterThan(stamp,0)
        XCTAssertTrue(ProcessLaunch.matches(.init(pid: pid,launched: stamp,windowID: 1),app: app))
        XCTAssertFalse(ProcessLaunch.matches(.init(pid: pid,launched: 0,windowID: 1),app: app))
        XCTAssertFalse(ProcessLaunch.matches(.init(pid: pid,launched: stamp-10,windowID: 1),app: app))
    }
    func testLegacyProvisionalRecoveryIsRetainedWithoutGuessingTheProcess() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("recovery.json")
        let id = WindowIdentity(pid: getpid(),launched: 0,windowID: 1)
        let record = ParkedWindow(identity: id,original: .zero,parked: .zero,displayID: 1,spaces: [],title: "Fixture")
        try RecoveryJournal(ownerPID: getpid(),windows: [record]).write(url)
        XCTAssertFalse(Recovery.run(journalURL: url))
        XCTAssertEqual(RecoveryJournal.read(url)?.windows,[record])
    }
    @MainActor func testSemanticExclusionOverridesServerRetentionWithoutClaimingClosure() throws {
        try withController { c in
            let first = window(1), second = window(2)
            c.windows = [first,second]
            var result = scan([second],server:[1,2])
            result.excludedCandidates[first.identity] = "auxiliary"
            XCTAssertTrue(c.acceptScan(result,spaceRevision:c.spaceRevision))
            XCTAssertEqual(c.windows.map(\.identity.windowID),[2])
            XCTAssertTrue(result.confirmedClosed.isEmpty)
            XCTAssertTrue(c.acceptScan(scan([first,second]),spaceRevision:c.spaceRevision))
            XCTAssertEqual(Set(c.windows.map(\.identity.windowID)),[1,2])
        }
    }
    @MainActor func testSemanticExclusionPreservesRecoveryJournal() throws {
        try withController { c in
            let item = window(1)
            c.windows = [item]
            let record = ParkedWindow(identity:item.identity,original:item.frame,parked:item.frame,
                                      displayID:1,spaces:item.spaces,title:item.title)
            c.parked[item.identity] = record
            var result = scan([],server:[1])
            result.excludedCandidates[item.identity] = "attached-window"
            XCTAssertTrue(c.acceptScan(result,spaceRevision:c.spaceRevision))
            XCTAssertTrue(c.windows.isEmpty)
            XCTAssertEqual(c.parked[item.identity],record)
        }
    }
    @MainActor func testStaleSemanticExclusionCannotRemoveCurrentWindows() throws {
        try withController { c in
            c.windows = [window(1)]
            var result = scan([]); result.excludedCandidates[window(1).identity] = "auxiliary"
            XCTAssertFalse(c.acceptScan(result,spaceRevision:c.spaceRevision+1))
            XCTAssertEqual(c.windows.count,1)
            result.scannedPIDs = [99]
            XCTAssertTrue(c.acceptScan(result,spaceRevision:c.spaceRevision))
            XCTAssertEqual(c.windows.count,1)
        }
    }
    func testContradictoryAndWrongGenerationExclusionsAreNotAuthoritative() {
        var result = scan([window(1)])
        result.excludedCandidates[window(1).identity] = "auxiliary"
        XCTAssertTrue(result.normalized().excludedCandidates.isEmpty)
        result.windows = []; result.processLaunches = [42:2]
        XCTAssertTrue(result.normalized().excludedCandidates.isEmpty)
    }

}
