import Foundation
import TaskbarCore

struct ShelfCategorySnapshot: Sendable {
    let state: ShelfCategoryState
    let revision: UInt64
    let loadError: String?
}

enum ShelfCategoryCommand: Sendable {
    case grouping(ShelfCategoryGrouping)
    case newApplications(ShelfNewApplicationGrouping)
    case edit(ShelfCategoryLayout.Change)
    case visibility([String], hidden: Bool)
    case reset
    case reconcile
}

/// Own both settings and membership in a single atomic transaction. Scans and
/// user edits always operate on the latest durable state, not a captured copy.
actor ShelfCategoryStore {
    typealias Read = @Sendable (URL) throws -> Data?
    typealias Write = @Sendable (URL, Data) throws -> Void
    private let url: URL
    private let read: Read
    private let write: Write
    private var state = ShelfCategoryState()
    private var revision: UInt64 = 0
    private var loaded = false
    private var loadError: String?
    init(url: URL, read: @escaping Read = { url in
        do { return try Data(contentsOf:url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }, write: @escaping Write = { url,data in
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:url,options:.atomic)
    }) {
        self.url = url; self.read = read; self.write = write
    }
    func load(retry: Bool = false) -> ShelfCategorySnapshot {
        if !loaded || retry && loadError != nil {
            do {
                let next = try read(url).map { try JSONDecoder().decode(ShelfCategoryState.self,from:$0) } ?? .init()
                try next.validate(); state = next; loadError = nil
            } catch {
                loadError = "Could not read category groups. The original file was kept. \(error.localizedDescription)"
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
        guard Set(apps.map(\.id)).count == apps.count, apps.allSatisfy({ !$0.id.isEmpty }) else {
            throw ShelfDataError.invalid("The application catalogue is not ready.")
        }
        var next = state
        // Keep a saved custom scheme current even while Automatic is selected.
        // Returning to Custom resumes it, including newly installed apps.
        next.custom?.reconcile(apps,policy:next.newApplications)
        switch command {
        case let .grouping(value):
            if value == .custom && next.custom == nil {
                next.custom = .baseline(apps,order:order,placement:placement)
            }
            next.grouping = value
        case let .newApplications(value):
            // Reconcile already-known apps under the previous policy before
            // changing it. The new choice only affects future installations.
            guard next.grouping == .custom else { throw ShelfDataError.invalid("Enable Custom grouping first.") }
            next.newApplications = value
        case let .edit(change):
            guard next.grouping == .custom, next.custom != nil else {
                throw ShelfDataError.invalid("Automatic grouping cannot be edited.")
            }
            _ = try next.custom?.apply(change,installed:apps)
        case let .visibility(ids, hidden):
            let available = Set(apps.map(\.id))
            guard !ids.isEmpty, ids.allSatisfy({ available.contains($0) }) else {
                throw ShelfDataError.invalid("The selected apps changed. Refresh the application list and try again.")
            }
            if hidden { next.hiddenApplications.formUnion(ids) }
            else { next.hiddenApplications.subtract(ids) }
        case .reset:
            guard next.grouping == .custom else { throw ShelfDataError.invalid("Enable Custom grouping first.") }
            next.custom = .baseline(apps)
        case .reconcile: break
        }
        try next.validate()
        if next != state {
            let data = try JSONEncoder().encode(next)
            try write(url,data)
            state = next; revision &+= 1
        }
        return snapshot
    }
}
