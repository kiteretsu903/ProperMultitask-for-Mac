import CoreFoundation
import XCTest
@testable import TaskbarCore

final class RectangleGapTests: XCTestCase {
    final class Preferences: RectangleGapPreferences {
        let mainScreenOnly = false
        var value = RectangleGapValue()
        var writes = 0
        func read() throws -> RectangleGapValue { value }
        func write(_ value: RectangleGapValue) throws {
            self.value = value; writes += 1
        }
    }
    final class Journal: RectangleGapJournal {
        var state: RectangleGapState?
        var saves = 0
        var failAt: Int?
        func load() throws -> RectangleGapState? { state }
        func save(_ state: RectangleGapState) throws {
            saves += 1
            if saves == failAt { throw CocoaError(.fileWriteUnknown) }
            self.state = state
        }
    }
    func testFailedBackupNeverWritesExternalPreference() throws {
        for failAt in [1,2] {
            let p = Preferences(), j = Journal(); j.failAt = failAt
            let c = try RectangleGapCoordinator(preferences: p,journal: j)
            XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
            XCTAssertEqual(p.writes,0)
            XCTAssertNil(p.value.data)
        }
        let p = Preferences(), j = Journal()
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 46,processToken: "p")
        p.value = try RectangleGapValue(number: 12)
        p.writes = 0
        j.failAt = j.saves + 1
        XCTAssertThrowsError(try c.reapply(requiredGap: 46,processToken: "p"))
        XCTAssertEqual(p.writes,0)
        XCTAssertEqual(p.value.number,12)
    }

    func testReapplyAdoptsExternalEditAndRestoresAdoptedBaselineOnDisable() throws {
        let p = Preferences(), j = Journal()
        p.value = try RectangleGapValue(number: 8)
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 34,processToken: "p1")
        XCTAssertEqual(p.value.number,34)
        XCTAssertEqual(c.state?.restartToken,"p1")

        p.value = try RectangleGapValue(number: 16)
        XCTAssertThrowsError(try c.reconcile(requiredGap: 34,processToken: "p1")) { error in
            XCTAssertEqual(error as? RectangleGapError,.externalChange)
        }

        try c.reapply(requiredGap: 34,processToken: "p1")
        XCTAssertEqual(p.value.number,34)
        XCTAssertEqual(c.state?.original.number,16)
        XCTAssertEqual(c.state?.restartToken,"p1")
        XCTAssertEqual(c.state?.restartBaseline?.number,8)

        // Repeated reapply is idempotent and preserves the adopted 16 pt original backup.
        try c.reapply(requiredGap: 34,processToken: "p1")
        XCTAssertEqual(c.state?.original.number,16)
        XCTAssertEqual(c.state?.restartBaseline?.number,8)

        // Disabling before restarting restores 16 pt and keeps restartToken because p1 still caches 8 pt.
        let preservedBeforeRestart = try c.disable(processToken: "p1")
        XCTAssertFalse(preservedBeforeRestart)
        XCTAssertEqual(p.value.number,16)
        XCTAssertEqual(c.state?.restartToken,"p1")

        try c.observeProcess("p1b")
        XCTAssertNil(c.state?.restartToken)
        try c.enable(requiredGap: 34,processToken: "p1b")
        try c.observeProcess("p2")
        XCTAssertNil(c.state?.restartToken)

        p.value = try RectangleGapValue(number: 12)
        try c.reapply(requiredGap: 34,processToken: "p2")
        XCTAssertEqual(p.value.number,34)
        XCTAssertEqual(c.state?.original.number,12)
        XCTAssertEqual(c.state?.restartToken,"p2")

        // Disabling before restarting restores 12 pt and clears restartToken since p2's new baseline was 12 pt.
        let preservedBeforeRestartP2 = try c.disable(processToken: "p2")
        XCTAssertFalse(preservedBeforeRestartP2)
        XCTAssertEqual(p.value.number,12)
        XCTAssertNil(c.state?.restartToken)

        try c.observeProcess("p3")
        XCTAssertNil(c.state?.restartToken)
        try c.enable(requiredGap: 34,processToken: "p3")

        p.value = try RectangleGapValue(number: 14)
        try c.reapply(requiredGap: 40,processToken: "p3")
        XCTAssertEqual(p.value.number,40)
        XCTAssertEqual(c.state?.original.number,14)
        XCTAssertEqual(c.state?.restartToken,"p3")

        try c.observeProcess("p4")
        XCTAssertNil(c.state?.restartToken)

        let preserved = try c.disable(processToken: "p4")
        XCTAssertFalse(preserved)
        XCTAssertEqual(p.value.number,14)
        XCTAssertEqual(c.state?.enabled,false)
        XCTAssertEqual(c.state?.restartToken,"p4")
    }

    @MainActor func testValidationAndExternalDisableClearing() async throws {
        let p = Preferences(), j = Journal()
        p.value = try RectangleGapValue(number: 8)
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 34,processToken: "p1")

        for invalid in [Double.nan, -Double.infinity, -10, 1e20] {
            XCTAssertThrowsError(try c.reapply(requiredGap: invalid,processToken: "p1"))
            XCTAssertThrowsError(try c.reconcile(requiredGap: invalid,processToken: "p1"))
        }

        // Worker reapply also rejects invalid raw context barHeight instead of clamping to 0.
        let workerP = Preferences(), workerJ = Journal()
        workerP.value = try RectangleGapValue(number: 8)
        let worker = RectangleGapWorker(preferences: workerP,journal: workerJ)
        for invalid in [Double.nan, -Double.infinity, -10, 1e20] {
            let invalidCtx = RectangleGapContext(barHeight: invalid,bottomInsets: [0],mainScreenBottomInsets: [0],processToken: "p1")
            let snap = await withCheckedContinuation { continuation in
                worker.reapply(invalidCtx) { continuation.resume(returning: $0) }
            }
            XCTAssertFalse(snap.error.isEmpty)
            XCTAssertEqual(workerP.writes,0)
            XCTAssertEqual(workerP.value.number,8)
        }
        for invalidInset in [Double.infinity, -Double.infinity, -10, 1e20] {
            let invalidInsetCtx = RectangleGapContext(barHeight: 34,bottomInsets: [invalidInset],mainScreenBottomInsets: [invalidInset],processToken: "p1")
            let snap = await withCheckedContinuation { continuation in
                worker.reapply(invalidInsetCtx) { continuation.resume(returning: $0) }
            }
            XCTAssertFalse(snap.error.isEmpty)
            XCTAssertEqual(workerP.writes,0)
            XCTAssertEqual(workerP.value.number,8)
        }

        // Invalid enable never leaves enabled=true persisted in journal.
        let pInvalid = Preferences(), jInvalid = Journal()
        let cInvalid = try RectangleGapCoordinator(preferences: pInvalid,journal: jInvalid)
        XCTAssertThrowsError(try cInvalid.enable(requiredGap: 1e20,processToken: "p1"))
        XCTAssertNil(cInvalid.state)
        XCTAssertNil(jInvalid.state)

        // Oversized external preference is rejected by reapply.
        p.value = try RectangleGapValue(number: 1e20)
        XCTAssertThrowsError(try c.reapply(requiredGap: nil,processToken: "p1"))

        // Disabling after an external restore clears superseded restartToken.
        p.value = try RectangleGapValue(number: 8)
        let preserved = try c.disable(processToken: "p1")
        XCTAssertTrue(preserved)
        XCTAssertEqual(c.state?.enabled,false)
        XCTAssertNil(c.state?.restartToken)
        XCTAssertNil(c.state?.restartBaseline)

        // Explicit reconcile while disabled clears restartToken if external preference changed after disable.
        try c.enable(requiredGap: 34,processToken: "p1")
        try c.observeProcess("p2")
        XCTAssertFalse(try c.disable(processToken: "p2"))
        XCTAssertEqual(c.state?.restartToken,"p2")
        p.value = try RectangleGapValue(number: 34)
        try c.reconcile(requiredGap: 34,processToken: "p2")
        XCTAssertNil(c.state?.restartToken)
        XCTAssertNil(c.state?.restartBaseline)

        // No-write reapply during auto-hide clears token when external matches cached baseline.
        try c.observeProcess("p3")
        p.value = try RectangleGapValue(number: 8)
        try c.enable(requiredGap: 34,processToken: "p3")
        XCTAssertEqual(c.state?.restartToken,"p3")
        XCTAssertEqual(c.state?.restartBaseline?.number,8)
        p.value = try RectangleGapValue(number: 8)
        try c.reapply(requiredGap: nil,processToken: "p3")
        XCTAssertNil(c.state?.restartToken)
        XCTAssertNil(c.state?.restartBaseline)
    }

    @MainActor func testWorkerSnapshotAndSettlementLifecycle() async throws {
        let p = Preferences(), j = Journal()
        let worker = RectangleGapWorker(preferences: p,journal: j)
        let ctx1 = RectangleGapContext(barHeight: 34,bottomInsets: [0],mainScreenBottomInsets: [0],processToken: "p1")

        let enabledSnapshot = await withCheckedContinuation { continuation in
            worker.setEnabled(true,context: ctx1) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(enabledSnapshot.state?.restartToken,"p1")
        XCTAssertFalse(enabledSnapshot.externalChange)
        XCTAssertEqual(enabledSnapshot.restartSettlement(isRunning: true,autoRestart: false,deferred: nil),.prompt)
        XCTAssertEqual(enabledSnapshot.restartSettlement(isRunning: true,autoRestart: true,deferred: nil),.restartAutomatically)
        XCTAssertEqual(enabledSnapshot.restartSettlement(isRunning: false,autoRestart: true,deferred: nil),.none)

        let deferred = RectangleGapDeferredRestart(restartToken: "p1",targetGap: enabledSnapshot.state!.lastApplied)
        XCTAssertEqual(enabledSnapshot.restartSettlement(isRunning: true,autoRestart: false,deferred: deferred),.none)

        let ctx2 = RectangleGapContext(barHeight: 46,bottomInsets: [0],mainScreenBottomInsets: [0],processToken: "p1")
        let resizedSnapshot = await worker.flush(ctx2)
        XCTAssertFalse(deferred.matches(resizedSnapshot.state))
        XCTAssertEqual(resizedSnapshot.restartSettlement(isRunning: true,autoRestart: false,deferred: deferred),.prompt)

        p.value = try RectangleGapValue(number: 18)
        let externalSnapshot = await worker.flush(ctx2)
        XCTAssertTrue(externalSnapshot.externalChange)
        XCTAssertEqual(externalSnapshot.restartSettlement(isRunning: true,autoRestart: true,deferred: nil),.none)

        let reappliedSnapshot = await withCheckedContinuation { continuation in
            worker.reapply(ctx2) { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(reappliedSnapshot.externalChange)
        XCTAssertEqual(reappliedSnapshot.currentGap?.number,46)
        XCTAssertEqual(reappliedSnapshot.state?.original.number,18)
        XCTAssertEqual(reappliedSnapshot.restartSettlement(isRunning: true,autoRestart: true,deferred: nil),.restartAutomatically)

        _ = await worker.observeProcess("p2")
        let ctx3 = RectangleGapContext(barHeight: 46,bottomInsets: [0],mainScreenBottomInsets: [0],processToken: "p2")
        let disabledSnapshot = await withCheckedContinuation { continuation in
            worker.setEnabled(false,context: ctx3) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(disabledSnapshot.state?.enabled,false)
        XCTAssertEqual(disabledSnapshot.currentGap?.number,18)
        XCTAssertEqual(disabledSnapshot.state?.restartToken,"p2")
        XCTAssertEqual(disabledSnapshot.restartSettlement(isRunning: true,autoRestart: true,deferred: nil),.restartAutomatically)
    }

    func testLayoutHelperPreferencesReadWriteAndDelete() throws {
        let domain = "app.mactaskbar.tests.rectangle-layout-helper.\(UUID().uuidString)"
        let prefs = RectanglePreferences(domain: domain)
        defer {
            CFPreferencesSetValue(RectanglePreferences.layoutHelperKey as CFString, nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSetValue(RectanglePreferences.layoutHelperUrlKey as CFString, nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            _ = CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }

        XCTAssertEqual(try prefs.readLayoutHelperStatus(), RectangleLayoutHelperStatus(masterEnabled: false, urlEnabled: false))

        try prefs.writeLayoutHelperUrl(true)
        XCTAssertEqual(try prefs.readLayoutHelperStatus(), RectangleLayoutHelperStatus(masterEnabled: false, urlEnabled: true))
        XCTAssertNil(CFPreferencesCopyValue(RectanglePreferences.layoutHelperKey as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))

        CFPreferencesSetValue(RectanglePreferences.layoutHelperKey as CFString, NSNumber(value: 1), domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertTrue(try prefs.readLayoutHelperStatus().masterEnabled)

        CFPreferencesSetValue(RectanglePreferences.layoutHelperKey as CFString, NSNumber(value: 2), domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        XCTAssertFalse(try prefs.readLayoutHelperStatus().masterEnabled)

        try prefs.writeLayoutHelperUrl(false)
        XCTAssertEqual(try prefs.readLayoutHelperStatus(), RectangleLayoutHelperStatus(masterEnabled: false, urlEnabled: false))
        XCTAssertNil(CFPreferencesCopyValue(RectanglePreferences.layoutHelperUrlKey as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        XCTAssertEqual((CFPreferencesCopyValue(RectanglePreferences.layoutHelperKey as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber)?.intValue, 2)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rectangle-lh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = RectangleLayoutHelperJournal(url: directory.appendingPathComponent("rectangle-layout-helper.json"))
        XCTAssertNil(try journal.load())
        let state = RectangleLayoutHelperRestartState(token: "123:456", baseline: false)
        try journal.save(state)
        XCTAssertEqual(try journal.load(), state)
        try journal.save(nil)
        XCTAssertNil(try journal.load())
        try Data("not-json".utf8).write(to: directory.appendingPathComponent("rectangle-layout-helper.json"))
        XCTAssertThrowsError(try journal.load())
    }
}
