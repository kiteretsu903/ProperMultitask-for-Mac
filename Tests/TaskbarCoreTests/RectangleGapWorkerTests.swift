import XCTest
@testable import TaskbarCore

final class RectangleGapWorkerTests: XCTestCase {
    private final class Preferences: RectangleGapPreferences {
        private let lock = NSLock()
        private var stored: RectangleGapValue
        private var storedWrites: [RectangleGapValue] = []
        private var storedReads = 0
        private var readHook: (() -> Void)?
        var beforeWrite: ((RectangleGapValue) -> Void)?
        let mainScreenOnly: Bool
        init(_ value: RectangleGapValue, mainScreenOnly: Bool = false) {
            stored = value; self.mainScreenOnly = mainScreenOnly
        }
        var value: RectangleGapValue { lock.withLock { stored } }
        var writes: [RectangleGapValue] { lock.withLock { storedWrites } }
        var reads: Int { lock.withLock { storedReads } }
        func externalEdit(_ value: RectangleGapValue) { lock.withLock { stored = value } }
        func onNextRead(_ hook: @escaping () -> Void) { lock.withLock { readHook = hook } }
        func read() throws -> RectangleGapValue {
            XCTAssertFalse(Thread.isMainThread,"Preference synchronization must not occupy the main thread")
            let hook = lock.withLock { storedReads += 1; let hook = readHook; readHook = nil; return hook }
            hook?()
            return value
        }
        func write(_ value: RectangleGapValue) throws {
            XCTAssertFalse(Thread.isMainThread)
            beforeWrite?(value)
            lock.withLock { stored = value; storedWrites.append(value) }
        }
    }
    private final class Journal: RectangleGapJournal {
        private let lock = NSLock()
        private var stored: RectangleGapState?
        private var saves = 0
        var beforeLoad: (() -> Void)?
        var failLoad = false
        var failSaveAt: Int?
        var state: RectangleGapState? { lock.withLock { stored } }
        func load() throws -> RectangleGapState? {
            XCTAssertFalse(Thread.isMainThread,"Initial journal loading must not occupy the main thread")
            beforeLoad?()
            if failLoad { throw CocoaError(.fileReadCorruptFile) }
            return state
        }
        func save(_ state: RectangleGapState) throws {
            XCTAssertFalse(Thread.isMainThread,"Atomic backup writes must not occupy the main thread")
            try lock.withLock {
                saves += 1
                if saves == failSaveAt { throw CocoaError(.fileWriteUnknown) }
                stored = state
            }
        }
    }
    private func context(_ height: Double? = 48, token: String? = "process-1") -> RectangleGapContext {
        RectangleGapContext(barHeight: height,bottomInsets: [0,20],mainScreenBottomInsets: [20],processToken: token)
    }

    @MainActor func testSlowJournalLoadLeavesMainResponsiveAndCommandsAwaitLoad() async throws {
        let entered = expectation(description: "journal load entered"), pulse = expectation(description: "main pulse")
        let release = DispatchSemaphore(value: 0)
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        journal.beforeLoad = { entered.fulfill(); _ = release.wait(timeout: .now() + 3) }
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        defer { release.signal() }
        worker.setEnabled(true,context: context())
        await fulfillment(of: [entered],timeout: 1)
        DispatchQueue.main.async { pulse.fulfill() }
        await fulfillment(of: [pulse],timeout: 0.3)
        XCTAssertFalse(worker.snapshot.ready)
        XCTAssertTrue(preferences.writes.isEmpty)
        release.signal()
        let result = await worker.flush(context())
        XCTAssertTrue(result.ready); XCTAssertEqual(result.error,"")
        XCTAssertEqual(result.currentGap?.number,48)
        XCTAssertEqual(result.state?.original.number,8)
    }

    @MainActor func testRefreshesCoalesceWithoutCrossingExplicitEnableDisableCommands() async throws {
        let entered = expectation(description: "load gate"), release = DispatchSemaphore(value: 0)
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        journal.beforeLoad = { entered.fulfill(); _ = release.wait(timeout: .now() + 3) }
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        defer { release.signal() }
        await fulfillment(of: [entered],timeout: 1)
        worker.setEnabled(true,context: context(46))
        worker.refresh(context(50)); worker.refresh(context(60))
        worker.setEnabled(false,context: context())
        worker.refresh(context(70)); worker.refresh(context(80))
        worker.setEnabled(true,context: context(90))
        let finished = expectation(description: "flush follows all commands")
        worker.flush(context(90)) { result in
            XCTAssertEqual(result.currentGap?.number,90)
            XCTAssertTrue(result.state?.enabled == true)
            finished.fulfill()
        }
        release.signal()
        await fulfillment(of: [finished],timeout: 2)
        XCTAssertEqual(preferences.writes.compactMap(\.number),[46,60,8,90])
        XCTAssertEqual(journal.state?.original.number,8)
    }

    @MainActor func testOpeningAndClosingBarriersCaptureTheirOwnCommittedGapAndRevertClearsRestart() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        let opening = expectation(description: "opening baseline")
        worker.flush(context()) { snapshot in
            XCTAssertEqual(snapshot.currentGap?.number,8)
            opening.fulfill()
        }
        worker.setEnabled(true,context: context())
        let changed = await worker.flush(context())
        await fulfillment(of: [opening],timeout: 1)
        XCTAssertEqual(changed.currentGap?.number,48)
        XCTAssertEqual(changed.state?.restartToken,"process-1")
        worker.setEnabled(false,context: context())
        let reverted = await worker.flush(context())
        XCTAssertEqual(reverted.currentGap?.number,8)
        XCTAssertNil(reverted.state?.restartToken)
        XCTAssertFalse(reverted.state?.enabled == true)
    }

    @MainActor func testSlowPreferenceReadLeavesMainResponsiveAndDisableKeepsExternalEdit() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8),mainScreenOnly: true), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        worker.setEnabled(true,context: context())
        let enabled = await worker.flush(context())
        XCTAssertEqual(enabled.currentGap?.number,28,"Main-display scope is read on the worker")
        let entered = expectation(description: "preferences blocked"), pulse = expectation(description: "main pulse")
        let release = DispatchSemaphore(value: 0)
        preferences.onNextRead { entered.fulfill(); _ = release.wait(timeout: .now() + 3) }
        worker.flush(context(60)) { snapshot in XCTAssertFalse(snapshot.error.isEmpty) }
        defer { release.signal() }
        await fulfillment(of: [entered],timeout: 1)
        preferences.externalEdit(try RectangleGapValue(number: 99))
        worker.setEnabled(false,context: context())
        DispatchQueue.main.async { pulse.fulfill() }
        await fulfillment(of: [pulse],timeout: 0.3)
        release.signal()
        let disabled = await worker.flush(context())
        XCTAssertEqual(disabled.error,"")
        XCTAssertEqual(disabled.currentGap?.number,99)
        XCTAssertTrue(disabled.preservedEdit)
        XCTAssertEqual(preferences.writes.compactMap(\.number),[28])
    }

    @MainActor func testDisableQueuedDuringWriteWaitsForDurableIntentAndRestoresOriginal() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let entered = expectation(description: "external write entered"), release = DispatchSemaphore(value: 0)
        preferences.beforeWrite = { value in
            XCTAssertEqual(journal.state?.pending,value,"Backup and intent must be saved before external writes")
            if value.number == 48 { entered.fulfill(); _ = release.wait(timeout: .now() + 3) }
        }
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        defer { release.signal() }
        worker.setEnabled(true,context: context())
        await fulfillment(of: [entered],timeout: 1)
        worker.setEnabled(false,context: context())
        release.signal()
        await worker.drain()
        XCTAssertEqual(preferences.writes.compactMap(\.number),[48,8])
        XCTAssertEqual(worker.snapshot.currentGap?.number,8)
        XCTAssertNil(worker.snapshot.state?.restartToken)
    }

    @MainActor func testFlushBypassesPeriodicDelayAndUsesLatestCoalescedGeometry() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal,refreshInterval: 60)
        worker.setEnabled(true,context: context())
        await worker.drain()
        for gap in 49...100 { worker.refresh(context(Double(gap))) }
        let finished = expectation(description: "explicit barrier bypasses sixty-second refresh delay")
        worker.flush(context(100)) { snapshot in
            XCTAssertEqual(snapshot.currentGap?.number,100)
            finished.fulfill()
        }
        await fulfillment(of: [finished],timeout: 1)
        XCTAssertEqual(preferences.writes.compactMap(\.number),[48,100])
    }

    @MainActor func testConfirmationRetriesForToggleAndGeometryChangesDuringItsRead() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        var latestContext = context(), revision = 0
        worker.setEnabled(true,context: latestContext)
        await worker.drain()
        // Same geometry but a newer toggle: comparing context alone would return the old enabled gap.
        let toggleEntered = expectation(description: "toggle confirmation reading"), toggleRelease = DispatchSemaphore(value: 0)
        preferences.onNextRead { toggleEntered.fulfill(); _ = toggleRelease.wait(timeout: .now() + 3) }
        defer { toggleRelease.signal() }
        let toggleConfirmation = Task { await worker.flushLatest(context: { latestContext },revision: { revision }) }
        await fulfillment(of: [toggleEntered],timeout: 1)
        revision += 1; worker.setEnabled(false,context: latestContext)
        toggleRelease.signal()
        let disabled = await toggleConfirmation.value
        XCTAssertEqual(disabled.currentGap?.number,8)
        XCTAssertFalse(disabled.state?.enabled == true)
        XCTAssertNil(disabled.state?.restartToken)

        worker.setEnabled(true,context: latestContext)
        await worker.drain()
        // Geometry can change without a toggle revision (style, auto-hide, or screen changes).
        let geometryEntered = expectation(description: "geometry confirmation reading"), geometryRelease = DispatchSemaphore(value: 0)
        preferences.onNextRead { geometryEntered.fulfill(); _ = geometryRelease.wait(timeout: .now() + 3) }
        defer { geometryRelease.signal() }
        let geometryConfirmation = Task { await worker.flushLatest(context: { latestContext },revision: { revision }) }
        await fulfillment(of: [geometryEntered],timeout: 1)
        latestContext = context(60); worker.refresh(latestContext)
        geometryRelease.signal()
        let changed = await geometryConfirmation.value
        XCTAssertEqual(changed.currentGap?.number,60)
        XCTAssertEqual(changed.state?.restartToken,"process-1")
        XCTAssertEqual(changed.error,"")
    }

    @MainActor func testContinuousChangesFinishConfirmationWithAnErrorInsteadOfRetryingForever() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        worker.setEnabled(true,context: context())
        await worker.drain()
        var contextReads = 0
        let result = await worker.flushLatest(context: {
            contextReads += 1
            return self.context(48 + Double(contextReads))
        },revision: { 0 },maximumPasses: 3)
        XCTAssertEqual(contextReads,6)
        XCTAssertFalse(result.error.isEmpty,"A moving target must not authorize Rectangle restart")
        XCTAssertEqual(result.currentGap?.number,53)
        XCTAssertEqual(preferences.writes.compactMap(\.number),[48,49,51,53])
        // A later settled confirmation still succeeds; the synthetic error did not poison storage.
        let settled = await worker.flushLatest(context: { self.context(60) },revision: { 0 })
        XCTAssertEqual(settled.error,"")
        XCTAssertEqual(settled.currentGap?.number,60)
    }

    @MainActor func testFailedBackupNeverWritesExternalPreference() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        journal.failSaveAt = 2
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        worker.setEnabled(true,context: context())
        await worker.drain()
        XCTAssertFalse(worker.snapshot.error.isEmpty)
        XCTAssertEqual(preferences.value.number,8)
        XCTAssertTrue(preferences.writes.isEmpty)
    }

    @MainActor func testDisabledPeriodicRefreshSkipsPreferencesButObservesProcessAndExplicitFlushReadsFreshGap() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        await worker.drain()
        let initialReads = preferences.reads
        worker.refresh(context())
        await worker.drain()
        XCTAssertEqual(preferences.reads,initialReads,"An absent compatibility state must not poll external preferences")

        worker.setEnabled(true,context: context())
        _ = await worker.observeProcess("process-2")
        worker.setEnabled(false,context: context(token: "process-2"))
        await worker.drain()
        XCTAssertEqual(worker.snapshot.state?.restartToken,"process-2")
        let disabledReads = preferences.reads
        preferences.externalEdit(try RectangleGapValue(number: 99))
        worker.refresh(context(token: "process-3"))
        await worker.drain()
        XCTAssertEqual(preferences.reads,disabledReads,"Disabled periodic reconciliation must not synchronize preferences")
        XCTAssertNil(worker.snapshot.state?.restartToken)
        XCTAssertNil(journal.state?.restartToken,"Process observation still reaches the durable journal")

        let explicit = await worker.flush(context(token: "process-3"))
        XCTAssertGreaterThan(preferences.reads,disabledReads)
        XCTAssertEqual(explicit.currentGap?.number,99,"Opening and closing snapshots must read the actual external gap")
        XCTAssertEqual(explicit.error,"")
        XCTAssertEqual(preferences.writes.compactMap(\.number),[48,8])
    }

    @MainActor func testCorruptJournalStaysUnavailableAndFlushCompletesWithoutWriting() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        journal.failLoad = true
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        worker.setEnabled(true,context: context())
        let snapshot = await worker.flush(context())
        XCTAssertFalse(snapshot.ready)
        XCTAssertTrue(snapshot.error.hasPrefix("Rectangle backup could not be read."))
        XCTAssertTrue(preferences.writes.isEmpty)
    }

    @MainActor func testProcessObservationPersistsAfterPendingGapWrites() async throws {
        let preferences = Preferences(try RectangleGapValue(number: 8)), journal = Journal()
        let worker = RectangleGapWorker(preferences: preferences,journal: journal)
        worker.setEnabled(true,context: context())
        let observed = await worker.observeProcess("process-2")
        XCTAssertEqual(observed.currentGap?.number,48)
        XCTAssertNil(observed.state?.restartToken)
        XCTAssertNil(journal.state?.restartToken)
        worker.setEnabled(false,context: context(token: "process-2"))
        let restored = await worker.flush(context(token: "process-2"))
        XCTAssertEqual(restored.currentGap?.number,8)
        XCTAssertEqual(restored.state?.restartToken,"process-2")
    }
}
