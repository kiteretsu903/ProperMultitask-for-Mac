import Foundation

public enum ShelfFolderSize: Int, Codable, CaseIterable, Sendable {
    case small = 1, four = 2, nine = 3, eighteen = 6, twentySeven = 9
    public static let homeSizes: [ShelfFolderSize] = [.small, .four, .nine, .eighteen]
    public var squareColumnSpan: Int {
        switch self {
        case .small, .four, .nine: return 1
        case .eighteen: return 2
        case .twentySeven: return 3
        }
    }
    public var footprint: ShelfGrid.Footprint {
        self == .small ? .unit : .init(columns:2*squareColumnSpan,rows:2)
    }
    public var previewColumns: Int { self == .small ? 3 : rawValue }
    public var previewRows: Int { self == .four ? 2 : 3 }
    public var previewCapacity: Int { previewColumns*previewRows }
    public var title: String {
        switch self {
        case .small: return "Small folder"
        case .four: return "Four-grid"
        case .nine: return "Nine-grid"
        case .eighteen: return "Eighteen-grid"
        case .twentySeven: return "Twenty-seven-grid"
        }
    }
}

public struct ShelfFolder: Codable, Equatable, Sendable {
    public var name: String
    public var apps: [String]
    public var size: ShelfFolderSize
    public init(name: String, apps: [String], size: ShelfFolderSize = .small) { self.name = name; self.apps = apps; self.size = size }
}

public enum ShelfDataError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}

/// The grid and folder footprints in which root anchors were recorded.
public struct ShelfPlacementContext: Codable, Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    public var folderSizes: [String:ShelfFolderSize]
    public init(columns:Int,rows:Int,folderSizes:[String:ShelfFolderSize]) {
        self.columns = columns; self.rows = rows; self.folderSizes = folderSizes
    }
}

/// Preserves opaque identities, unavailable apps and orphan folder definitions.
public struct ShelfArrangement: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var root: [String]
    public var folders: [String: ShelfFolder]
    public var applePresetVersion: Int?
    public var positions: [String: ShelfGrid.Position]?
    public var placementContext: ShelfPlacementContext
    /// Discovered before a Home grid exists; keep their arrival order in root
    /// while waiting to place them into that grid's earliest free cells.
    public var pendingApplications: [String]?
    public init(root:[String] = [],folders:[String:ShelfFolder] = [:],columns:Int = 8,rows:Int = 5) {
        self.root = root; self.folders = folders
        let rootIDs = Set(root)
        placementContext = .init(columns:columns,rows:rows,folderSizes:folders.filter { rootIDs.contains($0.key) }.mapValues(\.size))
    }
    var rootFolderSizes: [String:ShelfFolderSize] {
        let rootIDs = Set(root)
        return folders.filter { rootIDs.contains($0.key) }.mapValues(\.size)
    }
    public mutating func recordPlacement(_ positions:[String:ShelfGrid.Position],columns:Int,rows:Int) {
        self.positions = positions
        placementContext = .init(columns:columns,rows:rows,folderSizes:rootFolderSizes)
    }
    mutating func refreshPlacementMembership() {
        let previous = placementContext.folderSizes
        placementContext.folderSizes = Dictionary(uniqueKeysWithValues:rootFolderSizes.map { id,size in (id,previous[id] ?? size) })
    }
    public func canonicalFootprint(for id:String) -> ShelfGrid.Footprint {
        let size = positions == nil ? folders[id]?.size : placementContext.folderSizes[id] ?? folders[id]?.size
        return size?.footprint ?? .unit
    }
    public func validate() throws {
        guard version == 1 else { throw ShelfDataError.invalid("Unsupported App Shelf layout version. Original file preserved; organization is disabled.") }
        let rootFolders = Set(root.filter { folders[$0] != nil })
        guard (1...256).contains(placementContext.columns), (1...256).contains(placementContext.rows),
              Set(placementContext.folderSizes.keys) == rootFolders,
              placementContext.folderSizes.values.allSatisfy({
                  ShelfFolderSize.homeSizes.contains($0) && $0.footprint.fits(columns:placementContext.columns,rows:placementContext.rows)
              }) else {
            throw ShelfDataError.invalid("Saved grid information is invalid. Original layout preserved.")
        }
        if let pendingApplications {
            guard Set(pendingApplications).count == pendingApplications.count,
                  pendingApplications.allSatisfy({ root.contains($0) && folders[$0] == nil }) else {
                throw ShelfDataError.invalid("Invalid pending application placement. Original layout preserved.")
            }
        }
        var active = Set<String>()
        for id in root {
            guard !id.isEmpty, active.insert(id).inserted else { throw ShelfDataError.invalid("Duplicate or empty root identity. Original layout preserved.") }
            if id.hasPrefix("folder:"), folders[id] == nil { throw ShelfDataError.invalid("Missing folder definition. Original layout preserved.") }
        }
        for (id, folder) in folders {
            guard id.hasPrefix("folder:"), ShelfFolderSize.homeSizes.contains(folder.size),
                  !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Set(folder.apps).count == folder.apps.count,
                  folder.apps.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("folder:") && folders[$0] == nil }) else {
                throw ShelfDataError.invalid("Invalid folder definition. Original layout preserved.")
            }
            if root.contains(id) {
                for child in folder.apps where !active.insert(child).inserted {
                    throw ShelfDataError.invalid("Conflicting membership for \(child). Original layout preserved.")
                }
            }
        }
    }
    public func items(in folder: String?) -> [String] { folder.flatMap { folders[$0]?.apps } ?? root }
    public func parent(of id: String) -> String? { root.first { folders[$0]?.apps.contains(id) == true } }
    public func browsing(appending ids: [String]) -> Self {
        var copy = self
        var used = Set(root + root.flatMap { folders[$0]?.apps ?? [] })
        copy.root += ids.filter { used.insert($0).inserted && copy.folders[$0] == nil }
        return copy
    }
    /// Use only after a complete application scan. A partial scan must never
    /// erase saved membership or positions on the strength of missing results.
    public func removingUninstalled(keeping installed: Set<String>) -> Self {
        var next = self
        for (id,folder) in folders {
            next.folders[id]?.apps = folder.apps.filter { installed.contains($0) }
            if !folder.apps.isEmpty && next.folders[id]?.apps.isEmpty == true {
                next.folders.removeValue(forKey:id)
            }
        }
        next.root = root.filter { folders[$0] != nil ? next.folders[$0] != nil : installed.contains($0) }
        next.positions = positions.map { saved in saved.filter { next.root.contains($0.key) } }
        next.pendingApplications = pendingApplications.map { $0.filter { next.root.contains($0) } }
        next.refreshPlacementMembership()
        return next
    }
    public enum Change: Equatable, Sendable {
        /// Index is measured in the destination before removing the source.
        case move(String, folder: String?, index: Int)
        case combine(String, String, folderID: String, name: String)
        case extractToRoot(String, ShelfGrid.Position, columns: Int, rows: Int)
        case rename(String, String)
        case dissolve(String)
        case resize(String, ShelfFolderSize)
        case placeRoot([String: ShelfGrid.Position], columns: Int, rows: Int)
    }
    @discardableResult public mutating func apply(_ change: Change) throws -> Bool {
        try validate()
        let before = self
        var next = self
        switch change {
        case let .placeRoot(positions, columns, rows):
            guard columns > 0, rows > 0, Set(positions.keys) == Set(root),
                  root.allSatisfy({ (folders[$0]?.size.footprint ?? .unit).fits(columns:columns,rows:rows) }) else { throw ShelfDataError.invalid("The grid changed during the drag.") }
            let grid = ShelfGrid(footprints: root.map { folders[$0]?.size.footprint ?? .unit },columns: columns,rows: rows,anchors: root.map { positions[$0] })
            guard zip(root,grid.placements).allSatisfy({ positions[$0.0] == $0.1.position }) else { throw ShelfDataError.invalid("The destination is occupied.") }
            next.recordPlacement(positions,columns:columns,rows:rows)
        case let .move(id, folder, index):
            guard root.contains(id) || parent(of: id) != nil else { throw ShelfDataError.invalid("The source no longer exists.") }
            if let folder {
                guard root.contains(folder), folders[folder] != nil, folders[id] == nil else { throw ShelfDataError.invalid("Folders cannot be nested.") }
            }
            let destination = items(in: folder)
            guard (0...destination.count).contains(index) else { throw ShelfDataError.invalid("The destination changed.") }
            let oldIndex = destination.firstIndex(of: id)
            let adjusted = index - ((oldIndex != nil && oldIndex! < index) ? 1 : 0)
            next.positions?.removeValue(forKey: id)
            // Remove without destroying the destination when reordering its final child.
            next.root.removeAll { $0 == id }
            if let old = parent(of: id) { next.folders[old]?.apps.removeAll { $0 == id } }
            if let folder { next.folders[folder]!.apps.insert(id,at: adjusted) }
            else { next.root.insert(id,at: adjusted) }
            if let old = parent(of: id), old != folder, next.folders[old]?.apps.isEmpty == true {
                next.root.removeAll { $0 == old }; next.folders.removeValue(forKey: old)
            }
        case let .extractToRoot(id, destination, columns, rows):
            guard parent(of:id) != nil else { throw ShelfDataError.invalid("The source folder changed.") }
            guard columns > 0, rows > 0, root.allSatisfy({ (folders[$0]?.size.footprint ?? .unit).fits(columns:columns,rows:rows) }) else {
                throw ShelfDataError.invalid("The grid cannot fit its folder sizes.")
            }
            _ = try next.apply(.move(id,folder:nil,index:root.count))
            let grid = ShelfGrid(footprints:next.root.map{next.folders[$0]?.size.footprint ?? .unit},columns:columns,rows:rows,anchors:next.root.map{next.positions?[$0]})
            let target = grid.indices(on:destination.page).first { next.root[$0] != id && grid.placements[$0].row*columns+grid.placements[$0].column >= destination.row*columns+destination.column }
            guard let source = next.root.firstIndex(of:id), let positions = grid.inserting(source,relativeTo:target,after:false,onPage:destination.page,columns:columns,rows:rows) else {
                throw ShelfDataError.invalid("The destination cannot fit this application.")
            }
            next.recordPlacement(Dictionary(uniqueKeysWithValues:zip(next.root,positions)),columns:columns,rows:rows)
        case let .combine(source, target, folderID, name):
            guard source != target, folders[source] == nil, folders[target] == nil,
                  root.contains(source) || parent(of: source) != nil, root.contains(target),
                  folderID.hasPrefix("folder:"), folders[folderID] == nil, !root.contains(folderID),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShelfDataError.invalid("Cannot create this folder.") }
            next.root.removeAll { $0 == source }
            if let old = parent(of: source) {
                next.folders[old]?.apps.removeAll { $0 == source }
                if next.folders[old]?.apps.isEmpty == true { next.folders.removeValue(forKey: old); next.root.removeAll { $0 == old } }
            }
            let slot = next.root.firstIndex(of: target)!
            let targetPosition = next.positions?[target]
            next.positions?[folderID] = targetPosition
            next.root[slot] = folderID
            next.folders[folderID] = ShelfFolder(name: name,apps: [target,source])
        case let .rename(id, name):
            guard next.folders[id] != nil, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShelfDataError.invalid("Enter a nonempty folder name.") }
            next.folders[id]!.name = name
        case let .resize(id, size):
            guard next.folders[id] != nil else { throw ShelfDataError.invalid("The folder no longer exists.") }
            guard ShelfFolderSize.homeSizes.contains(size) else { throw ShelfDataError.invalid("Unsupported folder size.") }
            next.folders[id]!.size = size
        case let .dissolve(id):
            guard let folder = folders[id], let index = root.firstIndex(of: id) else { throw ShelfDataError.invalid("The folder no longer exists.") }
            next.root.replaceSubrange(index...index,with: folder.apps); next.folders.removeValue(forKey: id)
        }
        next.positions = next.positions.map { $0.filter { next.root.contains($0.key) } }
        next.pendingApplications = next.pendingApplications.map { $0.filter { next.root.contains($0) && next.positions?[$0] == nil } }
        next.refreshPlacementMembership()
        try next.validate()
        func applications(_ tree: Self) -> Set<String> {
            Set(tree.root.flatMap { tree.folders[$0]?.apps ?? [$0] })
        }
        guard applications(next) == applications(before) else {
            throw ShelfDataError.invalid("The edit would change application membership. Nothing was saved.")
        }
        self = next; return before != next
    }
}

public enum ShelfSearch {
    public static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale: Locale(identifier: "en_US_POSIX"))
    }
    public static func rank(query: String, keys: [String]) -> Int? {
        rank(normalizedQuery: normalize(query),keys: keys)
    }
    public static func rank(normalizedQuery query: String, keys: [String]) -> Int? {
        if query.isEmpty { return 0 }
        if keys.contains(query) { return 0 }
        if keys.contains(where: { $0.hasPrefix(query) }) { return 1 }
        if keys.contains(where: { $0.contains(query) }) { return 2 }
        return nil
    }
}

/// A transient index of active membership. Orphan folder definitions do not own apps.
/// Build once per browsing snapshot; never encode it into the version-one layout.
public struct ShelfArrangementIndex: Sendable {
    public private(set) var parents: [String:String] = [:]
    public private(set) var rootPositions: [String:Int] = [:]
    public init(_ layout: ShelfArrangement) {
        for (position,id) in layout.root.enumerated() {
            if rootPositions[id] == nil { rootPositions[id] = position }
            for child in layout.folders[id]?.apps ?? [] where parents[child] == nil { parents[child] = id }
        }
    }
}
