import Foundation

/// AppKit values are captured on the main actor; the worker never reads a screen or process object.
public struct RectangleGapContext: Equatable, Sendable {
    public var barHeight: Double?
    public var bottomInsets: [Double]
    public var mainScreenBottomInsets: [Double]
    public var processToken: String?
    public init(barHeight: Double?, bottomInsets: [Double], mainScreenBottomInsets: [Double], processToken: String?) {
        self.barHeight = barHeight; self.bottomInsets = bottomInsets
        self.mainScreenBottomInsets = mainScreenBottomInsets; self.processToken = processToken
    }
    fileprivate func validatedRequiredGap(mainScreenOnly: Bool) throws -> Double? {
        guard let barHeight else { return nil }
        guard barHeight.isFinite, barHeight >= 0, barHeight <= Double(Int.max / 2) else { throw RectangleGapError.invalidGap }
        let insets = mainScreenOnly ? mainScreenBottomInsets : bottomInsets
        for inset in insets {
            guard inset.isFinite, inset >= 0, inset <= Double(Int.max / 2) else { throw RectangleGapError.invalidGap }
        }
        return RectangleGapCoordinator.requiredGap(barHeight: barHeight, bottomInsets: insets)
    }
}

public struct RectangleGapSnapshot: Equatable, Sendable {
    public var ready = false
    public var state: RectangleGapState?
    public var currentGap: RectangleGapValue?
    public var mainScreenOnly = false
    public var preservedEdit = false
    public var externalChange = false
    public var error = ""
    public init() {}
    public func restartSettlement(isRunning: Bool, autoRestart: Bool, deferred: RectangleGapDeferredRestart?) -> RectangleRestartSettlement {
        guard error.isEmpty, let state, state.restartToken != nil, isRunning else { return .none }
        if autoRestart { return .restartAutomatically }
        if deferred?.matches(state) == true { return .none }
        return .prompt
    }
}

/// Owns all preference/journal access on one serial queue, including initial journal recovery.
/// Explicit commands are FIFO barriers. Only adjacent periodic refreshes may replace one another.
@MainActor public final class RectangleGapWorker {
    private enum Command {
        case load, refresh(RectangleGapContext), setEnabled(Bool, RectangleGapContext), reapply(RectangleGapContext)
        case observeProcess(String?), drain
    }
    private struct Request {
        var command: Command
        var periodic: Bool
        var completion: ((RectangleGapSnapshot) -> Void)?
    }
    // The storage and its injected dependencies are accessed only by `queue` after construction.
    private final class Storage: @unchecked Sendable {
        let preferences: RectangleGapPreferences
        let journal: RectangleGapJournal
        var coordinator: RectangleGapCoordinator?
        var snapshot = RectangleGapSnapshot()
        init(preferences: RectangleGapPreferences, journal: RectangleGapJournal) {
            self.preferences = preferences; self.journal = journal
        }
        func execute(_ command: Command, periodic: Bool) -> RectangleGapSnapshot {
            if case .load = command {
                do {
                    coordinator = try RectangleGapCoordinator(preferences: preferences,journal: journal)
                    snapshot.ready = true
                } catch {
                    snapshot.error = L10n.fmt("Rectangle backup could not be read. %@", error.localizedDescription)
                    return snapshot
                }
            }
            if case .drain = command { return snapshot }
            guard let coordinator else { return snapshot }
            // Disabled compatibility has no gap to reconcile. Periodic inventory refreshes only
            // observe process changes; explicit snapshots below still synchronize the real value.
            if periodic, case .refresh(let context) = command, coordinator.state?.enabled != true {
                do { try coordinator.observeProcess(context.processToken) }
                catch { snapshot.error = error.localizedDescription }
                snapshot.state = coordinator.state
                return snapshot
            }
            do {
                // Synchronize before reading Rectangle's display-scope preference as well.
                snapshot.currentGap = try preferences.read()
                snapshot.mainScreenOnly = preferences.mainScreenOnly
                var wrote = false
                switch command {
                case .load: break
                case .refresh(let context):
                    try coordinator.reconcile(requiredGap: try context.validatedRequiredGap(mainScreenOnly: snapshot.mainScreenOnly),processToken: context.processToken)
                    wrote = true
                case .setEnabled(let enabled, let context):
                    if enabled {
                        try coordinator.enable(requiredGap: try context.validatedRequiredGap(mainScreenOnly: snapshot.mainScreenOnly),processToken: context.processToken)
                        snapshot.preservedEdit = false
                    } else { snapshot.preservedEdit = try coordinator.disable(processToken: context.processToken) }
                    wrote = true
                case .reapply(let context):
                    try coordinator.reapply(requiredGap: try context.validatedRequiredGap(mainScreenOnly: snapshot.mainScreenOnly),processToken: context.processToken)
                    snapshot.preservedEdit = false
                    wrote = true
                case .observeProcess(let token): try coordinator.observeProcess(token)
                case .drain: break
                }
                // Confirmation gets the actual external preference after the transaction, not lastApplied.
                if wrote { snapshot.currentGap = try preferences.read() }
                snapshot.error = ""
                snapshot.externalChange = false
            } catch {
                snapshot.currentGap = nil
                snapshot.externalChange = (error as? RectangleGapError) == .externalChange
                snapshot.error = error.localizedDescription
            }
            snapshot.state = coordinator.state
            return snapshot
        }
    }
    private let queue = DispatchQueue(label: "app.mactaskbar.rectangle-preferences",qos: .utility)
    private let storage: Storage
    private var pending: [Request] = []
    private var active = false
    private var delayedRefresh: Task<Void, Never>?
    private var nextPeriodicRefresh = ProcessInfo.processInfo.systemUptime
    private static let defaultRefreshInterval: TimeInterval = 1
    public private(set) var snapshot = RectangleGapSnapshot()
    public var changed: ((RectangleGapSnapshot) -> Void)?

    public init(preferences: RectangleGapPreferences, journal: RectangleGapJournal) {
        storage = Storage(preferences: preferences,journal: journal)
        enqueue(.load)
    }
    public func refresh(_ context: RectangleGapContext) { enqueue(.refresh(context),periodic: true) }
    public func setEnabled(_ enabled: Bool, context: RectangleGapContext, completion: ((RectangleGapSnapshot) -> Void)? = nil) {
        enqueue(.setEnabled(enabled,context),completion: completion)
    }
    public func reapply(_ context: RectangleGapContext, completion: ((RectangleGapSnapshot) -> Void)? = nil) {
        enqueue(.reapply(context),completion: completion)
    }
    /// Enqueue synchronously so a settings-opening snapshot precedes the first user edit.
    public func flush(_ context: RectangleGapContext, completion: @escaping (RectangleGapSnapshot) -> Void) {
        enqueue(.refresh(context),completion: completion)
    }
    public func flush(_ context: RectangleGapContext) async -> RectangleGapSnapshot {
        await withCheckedContinuation { continuation in flush(context) { continuation.resume(returning: $0) } }
    }
    /// UI edits can arrive while a flush is in flight. Confirm only a snapshot whose input is still current.
    /// Bound retries so ongoing edits cannot indefinitely prevent the settings window from closing.
    public func flushLatest(context: () -> RectangleGapContext, revision: () -> Int) async -> RectangleGapSnapshot {
        var latest = snapshot
        for _ in 0..<8 {
            let requestedContext = context(), requestedRevision = revision()
            latest = await flush(requestedContext)
            if requestedRevision == revision(), requestedContext == context() { return latest }
        }
        latest.error = L10n.tr("Rectangle settings are still changing. Finish changing them before restarting.")
        return latest
    }
    public func observeProcess(_ token: String?) async -> RectangleGapSnapshot {
        await withCheckedContinuation { continuation in
            enqueue(.observeProcess(token),completion: { continuation.resume(returning: $0) })
        }
    }
    public func drain() async {
        await withCheckedContinuation { continuation in enqueue(.drain,completion: { _ in continuation.resume() }) }
    }
    private func enqueue(_ command: Command, periodic: Bool = false, completion: ((RectangleGapSnapshot) -> Void)? = nil) {
        let request = Request(command: command,periodic: periodic,completion: completion)
        if periodic, pending.last?.periodic == true { pending[pending.count - 1] = request }
        else { pending.append(request) }
        startNext()
    }
    private func startNext() {
        guard !active, !pending.isEmpty else { return }
        delayedRefresh?.cancel(); delayedRefresh = nil
        let delay = nextPeriodicRefresh - ProcessInfo.processInfo.systemUptime
        if pending.count == 1, pending[0].periodic, delay > 0 {
            delayedRefresh = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                self?.startNext()
            }
            return
        }
        let request = pending.removeFirst()
        active = true
        queue.async { [storage] in
            let result = storage.execute(request.command,periodic: request.periodic)
            Task { @MainActor [self] in
                self.active = false
                self.nextPeriodicRefresh = ProcessInfo.processInfo.systemUptime + Self.defaultRefreshInterval
                if self.snapshot != result { self.snapshot = result; self.changed?(result) }
                request.completion?(result)
                self.startNext()
            }
        }
    }
}
