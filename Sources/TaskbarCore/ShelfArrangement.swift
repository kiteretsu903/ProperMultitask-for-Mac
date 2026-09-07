import Foundation

public struct ShelfFolder: Codable, Equatable, Sendable {
    public var name: String
    public var apps: [String]
    public init(name: String, apps: [String]) { self.name = name; self.apps = apps }
}

public enum ShelfDataError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}

/// Version one deliberately preserves opaque identifiers, unavailable apps, and orphan folders.
public struct ShelfArrangement: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var root: [String]
    public var folders: [String: ShelfFolder]
    public var applePresetVersion: Int?
    /// Legacy metadata retained for JSON compatibility; pages now flow continuously.
    public var pageBreakBefore: String?
    public init(root: [String] = [], folders: [String: ShelfFolder] = [:]) { self.root = root; self.folders = folders }
    public func validate() throws {
        guard version == 1 else { throw ShelfDataError.invalid("Unsupported App Shelf layout version. Original file preserved; organization is disabled.") }
        var active = Set<String>()
        for id in root {
            guard !id.isEmpty, active.insert(id).inserted else { throw ShelfDataError.invalid("Duplicate or empty root identity. Original layout preserved.") }
            if id.hasPrefix("folder:"), folders[id] == nil { throw ShelfDataError.invalid("Missing folder definition. Original layout preserved.") }
        }
        for (id, folder) in folders {
            guard id.hasPrefix("folder:"), !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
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
    public enum Change: Equatable, Sendable {
        /// Index is measured in the destination before removing the source.
        case move(String, folder: String?, index: Int)
        case combine(String, String, folderID: String, name: String)
        case rename(String, String)
        case dissolve(String)
    }
    @discardableResult public mutating func apply(_ change: Change) throws -> Bool {
        try validate()
        let before = self
        var next = self
        switch change {
        case let .move(id, folder, index):
            guard root.contains(id) || parent(of: id) != nil else { throw ShelfDataError.invalid("The source no longer exists.") }
            if let folder {
                guard root.contains(folder), folders[folder] != nil, folders[id] == nil else { throw ShelfDataError.invalid("Folders cannot be nested.") }
            }
            let destination = items(in: folder)
            guard (0...destination.count).contains(index) else { throw ShelfDataError.invalid("The destination changed.") }
            let oldIndex = destination.firstIndex(of: id)
            let adjusted = index - ((oldIndex != nil && oldIndex! < index) ? 1 : 0)
            // Remove without destroying the destination when reordering its final child.
            next.root.removeAll { $0 == id }
            if let old = parent(of: id) { next.folders[old]?.apps.removeAll { $0 == id } }
            if let folder { next.folders[folder]!.apps.insert(id,at: adjusted) }
            else { next.root.insert(id,at: adjusted) }
            if let old = parent(of: id), old != folder, next.folders[old]?.apps.isEmpty == true {
                next.root.removeAll { $0 == old }; next.folders.removeValue(forKey: old)
            }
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
            next.root[slot] = folderID
            next.folders[folderID] = ShelfFolder(name: name,apps: [target,source])
        case let .rename(id, name):
            guard next.folders[id] != nil, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShelfDataError.invalid("Enter a nonempty folder name.") }
            next.folders[id]!.name = name
        case let .dissolve(id):
            guard let folder = folders[id], let index = root.firstIndex(of: id) else { throw ShelfDataError.invalid("The folder no longer exists.") }
            next.root.replaceSubrange(index...index,with: folder.apps); next.folders.removeValue(forKey: id)
        }
        // A manual root edit takes over page placement; renaming and in-folder edits keep the preset break.
        if next.root != root { next.pageBreakBefore = nil }
        try next.validate(); self = next; return before != next
    }
}

public enum ShelfSearch {
    public static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale: Locale(identifier: "en_US_POSIX"))
    }
    public static func rank(query: String, keys: [String]) -> Int? {
        let query = normalize(query)
        if query.isEmpty { return 0 }
        if keys.contains(query) { return 0 }
        if keys.contains(where: { $0.hasPrefix(query) }) { return 1 }
        if keys.contains(where: { $0.contains(query) }) { return 2 }
        return nil
    }
}
