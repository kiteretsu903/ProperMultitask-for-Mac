import Foundation

public enum ShelfCategoryGrouping: String, Codable, CaseIterable, Sendable {
    case automatic, custom
    public var title: String { self == .automatic ? L10n.tr("Automatic") : L10n.tr("Custom") }
}

public enum ShelfNewApplicationGrouping: String, Codable, CaseIterable, Sendable {
    case appleIntelligence, metadata, other
    public var title: String {
        switch self {
        case .appleIntelligence: return L10n.tr("Apple Intelligence")
        case .metadata: return L10n.tr("App metadata")
        case .other: return L10n.tr("Put in Other")
        }
    }
}

public struct ShelfCategoryApplication: Equatable, Sendable {
    public let id: String
    public let categoryID: String
    public let categoryName: String
    public init(id: String, categoryID: String, categoryName: String) {
        self.id = id; self.categoryID = categoryID; self.categoryName = categoryName
    }
}

public enum ShelfCategoryAppSort: String, Codable, CaseIterable, Sendable {
    case name, custom
    public var title: String { self == .name ? L10n.tr("Name") : L10n.tr("Manual") }
}

public struct ShelfCategoryGroup: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public let sourceCategoryID: String?
    public var appSort: ShelfCategoryAppSort = .name
    public var appOrder: [String] = []
    public init(id: String, name: String, sourceCategoryID: String? = nil) {
        self.id = id; self.name = name; self.sourceCategoryID = sourceCategoryID
    }
    public var displayName: String {
        id == ShelfCategoryLayout.otherID ? L10n.tr("Other") : name
    }
}

public struct ShelfCategoryGridMetrics: Equatable, Sendable {
    public let squareColumns: Int
    public let squareRows: Int
    public init(squareColumns: Int, squareRows: Int) {
        self.squareColumns = max(1,squareColumns)
        self.squareRows = max(1,squareRows)
    }
    public static let adaptiveEighteenThreshold = 9
    public var gridColumns: Int { 2*squareColumns }
    public var gridRows: Int { 2*squareRows }
    public var supportsEighteen: Bool { squareColumns >= 2 }
    public func effectiveSize(for requested: ShelfFolderSize) -> ShelfFolderSize {
        requested == .eighteen && !supportsEighteen ? .nine : requested
    }
    /// Uses Nine-grid for categories with at most 9 visible apps and Eighteen-grid
    /// above that across every width that fits a wide card, promoting one Eighteen-grid
    /// card per row to 27-grid (3 columns) when `squareColumns >= 3` and first-fit
    /// packing leaves strictly 1 square column open at row end.
    public func sizes(forAppCounts counts: [Int], requested: ShelfFolderSize) -> [ShelfFolderSize] {
        let effective = effectiveSize(for:requested)
        guard effective == .eighteen else {
            return Array(repeating:effective,count:counts.count)
        }
        var resolved: [ShelfFolderSize] = counts.map { $0 > Self.adaptiveEighteenThreshold ? .eighteen : .nine }
        guard squareColumns >= 3, !resolved.isEmpty else { return resolved }
        let packed = ShelfGrid(footprints:resolved.map(\.footprint),columns:gridColumns,rows:gridRows)
        let rows = Dictionary(grouping:packed.placements.indices) {
            let p = packed.placements[$0]
            return p.page*gridRows+p.row
        }
        for indices in rows.values {
            let used = indices.reduce(0) { $0 + packed.placements[$1].footprint.columns }
            guard used == gridColumns - 2 else { continue }
            let candidates = indices.filter { resolved[$0] == .eighteen }
            guard let chosen = candidates.max(by: { a,b in
                counts[a] != counts[b] ? counts[a] < counts[b] : packed.placements[a].column < packed.placements[b].column
            }) else { continue }
            resolved[chosen] = .twentySeven
        }
        return resolved
    }
}

public struct ShelfCategoryGridPlacement: Codable, Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    public let size: ShelfFolderSize
    public let positions: [String:ShelfGrid.Position]
    public init(columns:Int,rows:Int,size:ShelfFolderSize,positions:[String:ShelfGrid.Position]) {
        self.columns = columns; self.rows = rows; self.size = size; self.positions = positions
    }
    public func positions(for ids:[String],columns:Int,rows:Int,size:ShelfFolderSize) -> [String:ShelfGrid.Position]? {
        guard self.columns == columns, self.rows == rows, self.size.footprint == size.footprint else { return nil }
        let available = Set(ids)
        return positions.filter { available.contains($0.key) }
    }
}

/// Categories have their own membership, independent of Home folders. Saved
/// app identities survive temporary absence and reinstalling the same app.
public struct ShelfCategoryLayout: Codable, Equatable, Sendable {
    public static let otherID = "category:Other"
    public var groups: [ShelfCategoryGroup]
    public var assignments: [String:String]
    public var deletedSources: Set<String>
    public var placement: ShelfCategoryGridPlacement?

    public init(groups: [ShelfCategoryGroup], assignments: [String:String] = [:],
                deletedSources: Set<String> = [], placement: ShelfCategoryGridPlacement? = nil) {
        self.groups = groups; self.assignments = assignments
        self.deletedSources = deletedSources; self.placement = placement
    }

    public static func baseline(_ apps: [ShelfCategoryApplication], order: [String] = [],
                                placement: ShelfCategoryGridPlacement? = nil) -> Self {
        var definitions: [String:String] = [otherID:"Other"]
        for app in apps { definitions[app.categoryID] = app.categoryName }
        let sorted = definitions.keys.sorted { a,b in
            if a == otherID { return false }; if b == otherID { return true }
            return definitions[a]!.localizedStandardCompare(definitions[b]!) == .orderedAscending
        }
        var seen = Set<String>()
        let ids = (order+sorted).filter { definitions[$0] != nil && seen.insert($0).inserted }
        return Self(groups:ids.map { .init(id:$0,name:definitions[$0]!,sourceCategoryID:$0) },
                    assignments:Dictionary(apps.map { ($0.id,$0.categoryID) },uniquingKeysWith:{ first,_ in first }),
                    placement:placement.map { .init(columns:$0.columns,rows:$0.rows,size:$0.size,
                        positions:$0.positions.filter { definitions[$0.key] != nil }) })
    }

    public func validate() throws {
        let ids = Set(groups.map(\.id)), sources = groups.compactMap(\.sourceCategoryID)
        guard ids.count == groups.count, groups.allSatisfy({ $0.id.hasPrefix("category:") }),
              Set(sources).count == sources.count,
              groups.filter({ $0.id == Self.otherID && $0.name == "Other" && $0.sourceCategoryID == Self.otherID }).count == 1,
              !deletedSources.contains(Self.otherID), Set(sources).isDisjoint(with:deletedSources),
              assignments.allSatisfy({ !$0.key.isEmpty && ids.contains($0.value) }) else {
            throw ShelfDataError.invalid(L10n.tr("Invalid category membership. The original file was kept."))
        }
        var names = Set<String>()
        for group in groups {
            let name = try Self.checkedName(group.name)
            guard names.insert(Self.nameKey(name)).inserted else {
                throw ShelfDataError.invalid(L10n.tr("A category with that name already exists."))
            }
            guard Set(group.appOrder).count == group.appOrder.count,
                  group.appOrder.allSatisfy({ assignments[$0] == group.id }) else {
                throw ShelfDataError.invalid(L10n.tr("Invalid application order. The original file was kept."))
            }
        }
        if let placement {
            guard placement.size == .four || placement.size == .nine || placement.size == .eighteen,
                  (placement.size.footprint.columns...256).contains(placement.columns), (placement.size.footprint.rows...256).contains(placement.rows),
                  Set(placement.positions.keys).isSubset(of:ids),
                  placement.positions.values.allSatisfy({ $0.page >= 0 && $0.page <= max(1024,groups.count) &&
                      $0.column >= 0 && $0.row >= 0 &&
                      $0.column <= placement.columns-placement.size.footprint.columns && $0.row <= placement.rows-placement.size.footprint.rows }) else {
                throw ShelfDataError.invalid(L10n.tr("Invalid category positions. The original file was kept."))
            }
            var occupied = Set<String>()
            for position in placement.positions.values {
                for row in position.row..<(position.row+placement.size.footprint.rows) {
                    for column in position.column..<(position.column+placement.size.footprint.columns) {
                        guard occupied.insert("\(position.page):\(column):\(row)").inserted else {
                            throw ShelfDataError.invalid(L10n.tr("Overlapping category positions. The original file was kept."))
                        }
                    }
                }
            }
        }
    }

    /// Only previously unseen identities consult metadata. Updates and manual
    /// moves cannot be undone by a later scan or a policy change.
    @discardableResult public mutating func reconcile(_ apps: [ShelfCategoryApplication],
                                                      policy: ShelfNewApplicationGrouping) -> Bool {
        let before = self
        for app in apps where assignments[app.id] == nil {
            defer { appendToSavedOrder(app.id,to:assignments[app.id] ?? Self.otherID) }
            guard policy == .metadata, app.categoryID != Self.otherID,
                  !deletedSources.contains(app.categoryID) else {
                assignments[app.id] = Self.otherID; continue
            }
            if let group = groups.first(where:{ $0.sourceCategoryID == app.categoryID }) {
                assignments[app.id] = group.id
            } else {
                let id = groups.contains(where:{ $0.id == app.categoryID })
                    ? "category:custom:"+UUID().uuidString : app.categoryID
                groups.insert(.init(id:id,name:uniqueName(app.categoryName),sourceCategoryID:app.categoryID),
                              at:groups.firstIndex(where:{ $0.id == Self.otherID }) ?? groups.count)
                assignments[app.id] = id
            }
        }
        return self != before
    }

    /// Moves newly reconciled apps out of Other into existing custom groups.
    /// Skips any app that was already moved manually or targets a missing group.
    @discardableResult public mutating func assignNewApplicationsFromOther(
        _ mapping: [String: String],
        installed: [ShelfCategoryApplication]
    ) -> Bool {
        let available = Set(installed.map(\.id))
        let groupIDs = Set(groups.map(\.id))
        let before = self
        for appID in mapping.keys.sorted() {
            guard available.contains(appID),
                  assignments[appID] == Self.otherID,
                  let target = mapping[appID],
                  target != Self.otherID,
                  groupIDs.contains(target) else { continue }
            for index in groups.indices { groups[index].appOrder.removeAll { $0 == appID } }
            assignments[appID] = target
            appendToSavedOrder(appID, to: target)
        }
        return self != before
    }

    public func projection(_ apps: [ShelfCategoryApplication], size: ShelfFolderSize) -> ShelfArrangement {
        var members: [String:[String]] = [:]
        for app in apps { members[assignments[app.id] ?? Self.otherID,default:[]].append(app.id) }
        // Keep deliberately empty custom groups. An empty catch-all is still
        // available in the manager but doesn't add a card to the initial copy.
        let visible = groups.filter { $0.id != Self.otherID || !(members[$0.id] ?? []).isEmpty }
        return ShelfArrangement(root:visible.map(\.id),folders:Dictionary(uniqueKeysWithValues:visible.map {
            ($0.id,ShelfFolder(name:$0.displayName,apps:orderedApplications(members[$0.id] ?? [],in:$0.id),size:size))
        }))
    }

    /// Input follows current name order; only Custom uses the saved identity order.
    public func orderedApplications(_ ids: [String], in group: String) -> [String] {
        guard let definition = groups.first(where:{ $0.id == group }), definition.appSort == .custom else { return ids }
        let available = Set(ids), ranked = Set(definition.appOrder)
        return definition.appOrder.filter { available.contains($0) }+ids.filter { !ranked.contains($0) }
    }
    private mutating func appendToSavedOrder(_ id: String, to group: String) {
        guard let index = groups.firstIndex(where:{ $0.id == group }),
              groups[index].appSort == .custom || !groups[index].appOrder.isEmpty,
              !groups[index].appOrder.contains(id) else { return }
        groups[index].appOrder.append(id)
    }

    public enum Change: Equatable, Sendable {
        case create(String, id: String)
        case rename(String, String)
        case delete(String)
        case moveApps([String], to: String)
        case sortApps(String, ShelfCategoryAppSort)
        case reorderApps(String, [String])
        case insertApps([String], to: String, index: Int?)
        case moveGroup(String, offset: Int)
        case reorderGroups([String])
        case place(ShelfCategoryGridPlacement)
    }

    private mutating func moveAppsUnchecked(_ ids: [String], to: String, installed: [ShelfCategoryApplication]) throws {
        let available = Set(installed.map(\.id))
        guard groups.contains(where:{ $0.id == to }), !ids.isEmpty,
              Set(ids).count == ids.count,
              ids.allSatisfy({ available.contains($0) && assignments[$0] != nil }) else {
            throw ShelfDataError.invalid(L10n.tr("The selected apps or destination category changed."))
        }
        for id in ids where assignments[id] != to {
            for index in groups.indices { groups[index].appOrder.removeAll { $0 == id } }
            assignments[id] = to; appendToSavedOrder(id,to:to)
        }
    }

    private mutating func reorderAppsUnchecked(_ id: String, _ order: [String], installed: [ShelfCategoryApplication]) throws {
        guard let index = groups.firstIndex(where:{ $0.id == id }), groups[index].appSort == .custom,
              Set(order).count == order.count,
              Set(order) == Set(installed.map(\.id).filter { assignments[$0] == id }) else {
            throw ShelfDataError.invalid(L10n.tr("The category or its applications changed. Nothing was reordered."))
        }
        // Absent identities keep their slots when present apps are rearranged.
        let present = Set(order)
        var cursor = 0
        groups[index].appOrder = groups[index].appOrder.map { old in
            guard present.contains(old) else { return old }
            defer { cursor += 1 }; return order[cursor]
        }
        groups[index].appOrder.append(contentsOf:order.dropFirst(cursor))
    }

    @discardableResult public mutating func apply(_ change: Change,
                                                  installed: [ShelfCategoryApplication]) throws -> Bool {
        var next = self
        switch change {
        case let .create(raw, id):
            let name = try checkedUniqueName(raw)
            guard id.hasPrefix("category:"), !groups.contains(where:{ $0.id == id }) else {
                throw ShelfDataError.invalid(L10n.tr("This category already exists."))
            }
            next.groups.insert(.init(id:id,name:name),at:groups.firstIndex(where:{ $0.id == Self.otherID }) ?? groups.count)
            next.placement = nil
        case let .rename(id, raw):
            guard id != Self.otherID, let index = groups.firstIndex(where:{ $0.id == id }) else {
                throw ShelfDataError.invalid(L10n.tr("Other is the catch-all category and cannot be renamed."))
            }
            next.groups[index].name = try checkedUniqueName(raw,excluding:id)
        case let .delete(id):
            guard id != Self.otherID, let group = groups.first(where:{ $0.id == id }) else {
                throw ShelfDataError.invalid(L10n.tr("Other is the catch-all category and cannot be deleted."))
            }
            next.groups.removeAll { $0.id == id }
            if let source = group.sourceCategoryID { next.deletedSources.insert(source) }
            let available = Set(installed.map(\.id))
            let moved = installed.map(\.id).filter { assignments[$0] == id }
                + assignments.keys.filter { assignments[$0] == id && !available.contains($0) }.sorted()
            for app in moved { next.assignments[app] = Self.otherID; next.appendToSavedOrder(app,to:Self.otherID) }
            if let placement { next.placement =  .init(columns:placement.columns,rows:placement.rows,size:placement.size,
                positions:placement.positions.filter { $0.key != id }) }
        case let .moveApps(ids, to):
            try next.moveAppsUnchecked(ids,to:to,installed:installed)
        case let .insertApps(ids, to, index):
            let sourceOrder = installed.map(\.id).filter { assignments[$0] == to }
            let displayed = orderedApplications(sourceOrder,in:to)
            guard let target = groups.first(where:{ $0.id == to }),
                  index == nil || target.appSort == .custom else {
                throw ShelfDataError.invalid(L10n.tr("Choose Manual app order before rearranging this category."))
            }
            try next.moveAppsUnchecked(ids,to:to,installed:installed)
            if let index {
                guard index >= 0, index <= displayed.count else {
                    throw ShelfDataError.invalid(L10n.tr("The insertion position changed."))
                }
                let moving = Set(ids)
                let insertion = displayed.prefix(index).filter { !moving.contains($0) }.count
                var order = displayed.filter { !moving.contains($0) }
                order.insert(contentsOf:ids,at:insertion)
                try next.reorderAppsUnchecked(to,order,installed:installed)
            }
        case let .sortApps(id, sort):
            guard let index = next.groups.firstIndex(where:{ $0.id == id }) else {
                throw ShelfDataError.invalid(L10n.tr("The category no longer exists."))
            }
            if sort == .custom && next.groups[index].appOrder.isEmpty {
                next.groups[index].appOrder = installed.map(\.id).filter { assignments[$0] == id }
            }
            next.groups[index].appSort = sort
        case let .reorderApps(id, order):
            try next.reorderAppsUnchecked(id,order,installed:installed)
        case let .moveGroup(id, offset):
            guard let index = groups.firstIndex(where:{ $0.id == id }), abs(offset) == 1,
                  groups.indices.contains(index+offset) else { return false }
            next.groups.swapAt(index,index+offset); next.placement = nil
        case let .reorderGroups(ordered):
            let visible = projection(installed,size:.nine).root
            guard ordered.count == visible.count, Set(ordered) == Set(visible) else {
                throw ShelfDataError.invalid(L10n.tr("The category grid changed during the drag."))
            }
            let definitions = Dictionary(uniqueKeysWithValues:groups.map { ($0.id,$0) })
            next.groups = (ordered+groups.map(\.id).filter { !ordered.contains($0) }).compactMap { definitions[$0] }
            next.placement = nil
        case let .place(placement):
            let root = projection(installed,size:placement.size).root
            guard Set(placement.positions.keys) == Set(root), placement.size != .small, placement.size.footprint.fits(columns:placement.columns,rows:placement.rows) else {
                throw ShelfDataError.invalid(L10n.tr("The category grid changed during the drag."))
            }
            let grid = ShelfGrid(footprints:root.map { _ in placement.size.footprint },columns:placement.columns,rows:placement.rows,
                                 anchors:root.map { placement.positions[$0] })
            guard zip(root,grid.placements).allSatisfy({ placement.positions[$0.0] == $0.1.position }) else {
                throw ShelfDataError.invalid(L10n.tr("The destination is occupied."))
            }
            let ordered = root.sorted { a,b in
                let x = placement.positions[a]!, y = placement.positions[b]!
                return x.page != y.page ? x.page < y.page : x.row != y.row ? x.row < y.row : x.column < y.column
            }
            let definitions = Dictionary(uniqueKeysWithValues:groups.map { ($0.id,$0) })
            next.groups = (ordered+groups.map(\.id).filter { !ordered.contains($0) }).compactMap { definitions[$0] }
            next.placement = placement
        }
        try next.validate()
        guard next != self else { return false }
        self = next; return true
    }

    public static func checkedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.contains(where:{ $0.isNewline }) else {
            throw ShelfDataError.invalid(L10n.tr("Enter a category name of 1 to 80 characters on one line."))
        }
        return name
    }
    private static func nameKey(_ name: String) -> String {
        name.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
    }
    private func checkedUniqueName(_ raw: String, excluding: String? = nil) throws -> String {
        let name = try Self.checkedName(raw)
        guard !groups.contains(where:{ $0.id != excluding && Self.nameKey($0.name) == Self.nameKey(name) }) else {
            throw ShelfDataError.invalid(L10n.tr("A category with that name already exists."))
        }
        return name
    }
    private func uniqueName(_ name: String) -> String {
        let used = Set(groups.map { Self.nameKey($0.name) })
        var candidate = name, suffix = 2
        while used.contains(Self.nameKey(candidate)) { candidate = "\(name) (\(suffix))"; suffix += 1 }
        return candidate
    }
}

public struct ShelfCategoryState: Codable, Equatable, Sendable {
    public var grouping: ShelfCategoryGrouping = .automatic
    public var newApplications: ShelfNewApplicationGrouping = .metadata
    public var custom: ShelfCategoryLayout?
    public var hiddenApplications: Set<String> = []
    public init() {}
    public func validate() throws {
        guard grouping != .custom || custom != nil, hiddenApplications.allSatisfy({ !$0.isEmpty }) else {
            throw ShelfDataError.invalid(L10n.tr("Unsupported category grouping data. The original file was kept."))
        }
        try custom?.validate()
    }
}
