import Foundation
import TaskbarCore

struct ShelfCategorySnapshot: Sendable {
    let state: ShelfCategoryState
    let revision: UInt64
    let loadError: String?
    let newlyReconciledOtherIDs: [String]
    init(state: ShelfCategoryState, revision: UInt64, loadError: String?, newlyReconciledOtherIDs: [String] = []) {
        self.state = state
        self.revision = revision
        self.loadError = loadError
        self.newlyReconciledOtherIDs = newlyReconciledOtherIDs
    }
}

enum ShelfCategoryCommand: Sendable {
    case grouping(ShelfCategoryGrouping)
    case newApplications(ShelfNewApplicationGrouping)
    case edit(ShelfCategoryLayout.Change)
    case applyLayout(ShelfCategoryLayout, expectedRevision: UInt64, newApplications: ShelfNewApplicationGrouping?)
    case assignNewApplications([String: String])
    case visibility([String], hidden: Bool)
    case reset
    case reconcile
}

/// Own both settings and membership in a single atomic transaction. Scans and
/// user edits always operate on the latest durable state, not a captured copy.
actor ShelfCategoryStore {
    private let url: URL
    private var state = ShelfCategoryState()
    private var revision: UInt64 = 0
    private var loaded = false
    private var loadError: String?
    init(url: URL) {
        self.url = url
    }
    private func readFile() throws -> Data? {
        do { return try Data(contentsOf:url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    private func writeFile(_ data: Data) throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:url,options:.atomic)
    }
    func load(retry: Bool = false) -> ShelfCategorySnapshot {
        if !loaded || retry && loadError != nil {
            do {
                let next = try readFile().map { try JSONDecoder().decode(ShelfCategoryState.self,from:$0) } ?? .init()
                try next.validate(); state = next; loadError = nil
            } catch {
                loadError = L10n.fmt("Could not read category groups. The original file was kept. %@", error.localizedDescription)
            }
            loaded = true
        }
        return snapshot
    }
    private var snapshot: ShelfCategorySnapshot { .init(state:state,revision:revision,loadError:loadError) }

    func update(_ command: ShelfCategoryCommand, apps: [ShelfCategoryApplication],
                order: [String] = [], placement: ShelfCategoryGridPlacement? = nil) throws -> ShelfCategorySnapshot {
        _ = load()
        if let loadError { throw ShelfDataError.invalid(loadError) }
        var next = state
        // Keep a saved custom scheme current even while Automatic is selected.
        // Returning to Custom resumes it, including newly installed apps.
        let priorAssigned = Set(next.custom?.assignments.keys.map { $0 } ?? [])
        next.custom?.reconcile(apps,policy:next.newApplications)
        var newlyReconciledOtherIDs: [String] = []
        if case .reconcile = command,
           next.grouping == .custom,
           next.newApplications == .appleIntelligence,
           let custom = next.custom {
            newlyReconciledOtherIDs = apps.map(\.id).filter {
                !priorAssigned.contains($0) && custom.assignments[$0] == ShelfCategoryLayout.otherID
            }
        }
        switch command {
        case let .grouping(value):
            if value == .custom && next.custom == nil {
                next.custom = .baseline(apps,order:order,placement:placement)
            }
            next.grouping = value
        case let .newApplications(value):
            // Reconcile already-known apps under the previous policy before
            // changing it. The new choice only affects future installations.
            guard next.grouping == .custom else { throw ShelfDataError.invalid(L10n.tr("Enable Custom grouping first.")) }
            next.newApplications = value
        case let .edit(change):
            guard next.grouping == .custom, next.custom != nil else {
                throw ShelfDataError.invalid(L10n.tr("Automatic grouping cannot be edited."))
            }
            _ = try next.custom?.apply(change,installed:apps)
        case let .applyLayout(layout, expectedRevision, newApplications):
            guard revision == expectedRevision else {
                throw ShelfDataError.invalid(L10n.tr("Categories changed while organizing. Re-run organization to avoid overwriting newer changes."))
            }
            var adopted = layout
            try adopted.validate()
            let reconcilePolicy = newApplications ?? next.newApplications
            adopted.reconcile(apps, policy: reconcilePolicy == .metadata ? .metadata : .other)
            next.grouping = .custom
            if let newApplications { next.newApplications = newApplications }
            next.custom = adopted
        case let .assignNewApplications(mapping):
            guard next.grouping == .custom,
                  next.newApplications == .appleIntelligence,
                  next.custom != nil else { break }
            _ = next.custom?.assignNewApplicationsFromOther(mapping, installed: apps)
        case let .visibility(ids, hidden):
            let available = Set(apps.map(\.id))
            guard !ids.isEmpty, ids.allSatisfy({ hidden ? available.contains($0) : (available.contains($0) || next.hiddenApplications.contains($0)) }) else {
                throw ShelfDataError.invalid(L10n.tr("The selected apps changed. Refresh the application list and try again."))
            }
            if hidden { next.hiddenApplications.formUnion(ids) }
            else { next.hiddenApplications.subtract(ids) }
        case .reset:
            guard next.grouping == .custom else { throw ShelfDataError.invalid(L10n.tr("Enable Custom grouping first.")) }
            next.custom = .baseline(apps)
        case .reconcile: break
        }
        try next.validate()
        if next != state {
            let data = try JSONEncoder().encode(next)
            try writeFile(data)
            state = next; revision &+= 1
        }
        return .init(state: state, revision: revision, loadError: loadError, newlyReconciledOtherIDs: newlyReconciledOtherIDs)
    }
}
