import XCTest
import CoreFoundation
@testable import TaskbarCore

final class RectangleGapTests: XCTestCase {
    final class Preferences: RectangleGapPreferences {
        var value = RectangleGapValue()
        var writes = 0
        var failWrite = false
        func read() throws -> RectangleGapValue { value }
        func write(_ value: RectangleGapValue) throws {
            if failWrite { throw CocoaError(.fileWriteUnknown) }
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
    func testAbsentPreferenceRestoredAndRestartTracked() throws {
        let p = Preferences(), j = Journal()
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 46,processToken: "process-1")
        XCTAssertEqual(p.value.number,46)
        XCTAssertEqual(c.state?.restartToken,"process-1")
        try c.observeProcess("process-2")
        XCTAssertNil(c.state?.restartToken)
        XCTAssertFalse(try c.disable(processToken: "process-2"))
        XCTAssertNil(p.value.data)
        XCTAssertEqual(c.state?.restartToken,"process-2")
        XCTAssertFalse(c.state!.enabled)
    }
    func testExactManagedGapAndOriginalTypeRestoration() throws {
        let p = Preferences(), j = Journal()
        p.value = RectangleGapValue(data: try PropertyListSerialization.data(fromPropertyList: ["value": 80],format: .binary,options: 0))
        let original = p.value
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 46,processToken: "p")
        XCTAssertEqual(p.value.number,46)
        try c.reconcile(requiredGap: 90,processToken: "p")
        XCTAssertEqual(p.value.number,90)
        try c.reconcile(requiredGap: 30,processToken: "p")
        XCTAssertEqual(p.value.number,30)
        try c.disable(processToken: "p")
        XCTAssertEqual(p.value.data,original.data)
    }
    func testAutoHideRestoresBaselineThenResumes() throws {
        let p = Preferences(), j = Journal()
        p.value = try RectangleGapValue(number: 8)
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 46,processToken: "p")
        try c.reconcile(requiredGap: nil,processToken: "p")
        XCTAssertEqual(p.value.number,8)
        XCTAssertTrue(c.state!.enabled)
        try c.reconcile(requiredGap: 52,processToken: "p")
        XCTAssertEqual(p.value.number,52)
        XCTAssertEqual(c.state?.original.number,8)
    }
    func testNumericStorageNormalizationIsNotAnExternalEdit() throws {
        let p = Preferences(), j = Journal()
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 44,processToken: "p")
        p.value = RectangleGapValue(data: try PropertyListSerialization.data(fromPropertyList: ["value": 44],format: .binary,options: 0))
        let writes = p.writes
        try c.reconcile(requiredGap: 44,processToken: "p")
        XCTAssertEqual(p.writes,writes)
        try c.reconcile(requiredGap: 48,processToken: "p")
        XCTAssertEqual(p.value.number,48)
        try c.disable(processToken: "p")
        XCTAssertNil(p.value.data)
    }
    func testExternalEditSurvivesSyncAndDisable() throws {
        let p = Preferences(), j = Journal()
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 46,processToken: "p")
        p.value = try RectangleGapValue(number: 60)
        XCTAssertThrowsError(try c.reconcile(requiredGap: 70,processToken: "p"))
        XCTAssertEqual(p.value.number,60)
        XCTAssertTrue(try c.disable(processToken: "p"))
        XCTAssertEqual(p.value.number,60)
        try c.enable(requiredGap: 70,processToken: "p")
        try c.disable(processToken: "p")
        XCTAssertEqual(p.value.number,60)
    }
    func testFailedBackupNeverWritesExternalPreference() throws {
        for failAt in [1,2] {
            let p = Preferences(), j = Journal(); j.failAt = failAt
            let c = try RectangleGapCoordinator(preferences: p,journal: j)
            XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
            XCTAssertEqual(p.writes,0)
            XCTAssertNil(p.value.data)
        }
    }
    func testInterruptedCommitRecoversAndCanRestore() throws {
        let p = Preferences(), j = Journal(); j.failAt = 3
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
        XCTAssertEqual(p.value.number,46)
        XCTAssertNotNil(j.state?.pending)
        let relaunched = try RectangleGapCoordinator(preferences: p,journal: j)
        try relaunched.disable(processToken: "p")
        XCTAssertNil(p.value.data)
        XCTAssertFalse(relaunched.state!.enabled)
    }
    func testFailedExternalWriteRecoversOnNextLaunch() throws {
        let p = Preferences(), j = Journal(); p.failWrite = true
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
        XCTAssertNil(p.value.data)
        p.failWrite = false
        let relaunched = try RectangleGapCoordinator(preferences: p,journal: j)
        try relaunched.reconcile(requiredGap: 52,processToken: "p")
        XCTAssertEqual(p.value.number,52)
        try relaunched.disable(processToken: "p")
        XCTAssertNil(p.value.data)
    }
    func testInterruptedWriteThenExternalEditIsKept() throws {
        let p = Preferences(), j = Journal(); j.failAt = 3
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
        p.value = try RectangleGapValue(number: 99)
        let relaunched = try RectangleGapCoordinator(preferences: p,journal: j)
        XCTAssertTrue(try relaunched.disable(processToken: "p"))
        XCTAssertEqual(p.value.number,99)
    }
    func testNoOpRefreshDoesNotWriteAndProcessQuitClearsPendingRestart() throws {
        let p = Preferences(), j = Journal()
        let c = try RectangleGapCoordinator(preferences: p,journal: j)
        try c.enable(requiredGap: 46,processToken: "p")
        let writes = p.writes, saves = j.saves
        for _ in 0..<10 { try c.reconcile(requiredGap: 46,processToken: "p") }
        XCTAssertEqual(p.writes,writes); XCTAssertEqual(j.saves,saves)
        try c.observeProcess(nil)
        XCTAssertNil(c.state?.restartToken)
    }
    func testInvalidExistingPreferenceIsNeverOverwritten() throws {
        for object in ["invalid",true,-5] as [Any] {
            let p = Preferences(), j = Journal()
            p.value = RectangleGapValue(data: try PropertyListSerialization.data(fromPropertyList: ["value": object],format: .binary,options: 0))
            let original = p.value
            let c = try RectangleGapCoordinator(preferences: p,journal: j)
            XCTAssertThrowsError(try c.enable(requiredGap: 46,processToken: "p"))
            XCTAssertEqual(p.value.data,original.data); XCTAssertEqual(p.writes,0)
            XCTAssertNil(c.state)
        }
    }
    func testReturningToCachedGapClearsRestartIncludingAfterTaskbarRelaunch() throws {
        let p = Preferences(), j = Journal()
        p.value = try RectangleGapValue(number:32)
        let c = try RectangleGapCoordinator(preferences:p,journal:j)
        try c.enable(requiredGap:32,processToken:"p")
        XCTAssertNil(c.state?.restartToken)
        try c.reconcile(requiredGap:48,processToken:"p")
        XCTAssertEqual(c.state?.restartBaseline?.number,32)
        // Persist through a taskbar relaunch while Rectangle itself keeps running.
        j.state = try JSONDecoder().decode(RectangleGapState.self,from:JSONEncoder().encode(try XCTUnwrap(j.state)))
        let relaunched = try RectangleGapCoordinator(preferences:p,journal:j)
        try relaunched.reconcile(requiredGap:32,processToken:"p")
        XCTAssertEqual(p.value.number,32)
        XCTAssertNil(relaunched.state?.restartToken)
        XCTAssertNil(relaunched.state?.restartBaseline)
        try relaunched.reconcile(requiredGap:40,processToken:"p")
        XCTAssertEqual(relaunched.state?.restartToken,"p")
        XCTAssertEqual(relaunched.state?.restartBaseline?.number,32)
    }
    func testRectangleRestartRebasesGapRatherThanUsingCompatibilityOriginal() throws {
        let p = Preferences(), j = Journal()
        p.value = try RectangleGapValue(number:8)
        let c = try RectangleGapCoordinator(preferences:p,journal:j)
        try c.enable(requiredGap:32,processToken:"p1")
        try c.observeProcess("p2")
        try c.reconcile(requiredGap:48,processToken:"p2")
        try c.reconcile(requiredGap:32,processToken:"p2")
        XCTAssertNil(c.state?.restartToken)
        try c.disable(processToken:"p2")
        XCTAssertEqual(p.value.number,8)
        XCTAssertEqual(c.state?.restartToken,"p2","Restoring the original gap still changes the restarted process's cache")
        XCTAssertEqual(c.state?.restartBaseline?.number,32)
    }
    func testInterruptedRevertAndFailedWriteRecoverRestartRequirement() throws {
        for failure in [false,true] {
            let p = Preferences(), j = Journal()
            p.value = try RectangleGapValue(number:32)
            let c = try RectangleGapCoordinator(preferences:p,journal:j)
            try c.enable(requiredGap:48,processToken:"p")
            if failure { p.failWrite = true } else { j.failAt = j.saves+2 }
            XCTAssertThrowsError(try c.reconcile(requiredGap:32,processToken:"p"))
            p.failWrite = false; j.failAt = nil
            let relaunched = try RectangleGapCoordinator(preferences:p,journal:j)
            try relaunched.reconcile(requiredGap: failure ? 48 : 32,processToken:"p")
            XCTAssertEqual(relaunched.state?.restartToken,failure ? "p" : nil)
        }
    }
    func testLegacyJournalWithPendingRestartStillDecodes() throws {
        let p = Preferences(), j = Journal()
        p.value = try RectangleGapValue(number:48)
        let legacy = RectangleGapState(enabled:true,original:try RectangleGapValue(number:8),lastApplied:p.value,restartToken:"p")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(legacy)) as? [String:Any])
        object.removeValue(forKey:"restartBaseline")
        j.state = try JSONDecoder().decode(RectangleGapState.self,from:JSONSerialization.data(withJSONObject:object))
        let c = try RectangleGapCoordinator(preferences:p,journal:j)
        try c.reconcile(requiredGap:48,processToken:"p")
        XCTAssertEqual(c.state?.restartToken,"p","An old journal has no evidence of the running process's cached gap")
        try c.observeProcess("new")
        XCTAssertNil(c.state?.restartToken)
    }
    func testDisplayInsetsAndFractionalBarHeight() {
        XCTAssertEqual(RectangleGapCoordinator.requiredGap(barHeight: 42,bottomInsets: [0,80]),42)
        XCTAssertEqual(RectangleGapCoordinator.requiredGap(barHeight: 42,bottomInsets: [80]),0)
        XCTAssertEqual(RectangleGapCoordinator.requiredGap(barHeight: 35.5,bottomInsets: [3]),33)
    }
    func testRealPreferencesAndDurableJournalUseIsolatedDomain() throws {
        let domain = "app.mactaskbar.rectangle-test.\(UUID().uuidString)"
        let prefs = RectanglePreferences(domain: domain)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories: true)
        defer {
            try? prefs.write(RectangleGapValue())
            CFPreferencesSetValue("unrelated" as CFString,nil,domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
            CFPreferencesSynchronize(domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
            try? FileManager.default.removeItem(at: dir)
        }
        CFPreferencesSetValue("unrelated" as CFString,"keep" as CFString,domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        let journal = RectangleJournal(url: dir.appendingPathComponent("backup.json"))
        let c = try RectangleGapCoordinator(preferences: prefs,journal: journal)
        try c.enable(requiredGap: 46,processToken: "p")
        XCTAssertEqual(try prefs.read().number,46)
        let relaunched = try RectangleGapCoordinator(preferences: prefs,journal: journal)
        try relaunched.disable(processToken: "p")
        XCTAssertNil(try prefs.read().data)
        XCTAssertEqual(CFPreferencesCopyValue("unrelated" as CFString,domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) as? String,"keep")
    }
}
