import Foundation

/// Packs rectangular items into pages in reading order.
public struct ShelfGrid: Sendable {
    public struct Footprint: Equatable, Hashable, Sendable {
        public let columns: Int
        public let rows: Int
        public init(columns:Int,rows:Int) { self.columns = columns; self.rows = rows }
        public static let unit = Footprint(columns:1,rows:1)
        public var isUnit: Bool { columns == 1 && rows == 1 }
        public var area: Int { columns*rows }
        public func fits(columns:Int,rows:Int) -> Bool {
            self.columns > 0 && self.rows > 0 && self.columns <= columns && self.rows <= rows
        }
    }
    public struct Position: Codable, Equatable, Sendable {
        public let page: Int
        public let column: Int
        public let row: Int
        public init(page: Int, column: Int, row: Int) { self.page = page; self.column = column; self.row = row }
    }
    public struct Placement: Equatable, Sendable {
        public let page: Int
        public let column: Int
        public let row: Int
        public let footprint: Footprint
        public var position: Position { Position(page: page,column: column,row: row) }
    }
    public let placements: [Placement]
    public var pageCount: Int { (placements.map(\.page).max() ?? 0)+1 }
    public func indices(on page: Int) -> [Int] { placements.indices.filter { placements[$0].page == page }.sorted {
        let a = placements[$0], b = placements[$1]; return a.row == b.row ? a.column < b.column : a.row < b.row
    } }
    private init(resolved: [Placement]) { placements = resolved }
    public init(footprints: [Footprint], columns: Int, rows: Int) {
        let columns = max(1,columns), rows = max(1,rows)
        precondition(footprints.allSatisfy { $0.fits(columns:columns,rows:rows) })
        var placements: [Placement] = []
        var occupied = Array(repeating: false,count: columns*rows), page = 0
        for size in footprints {
            func nextSlot() -> Int? {
                for slot in occupied.indices {
                    let x = slot%columns, y = slot/columns
                    if x+size.columns <= columns && y+size.rows <= rows && (y..<y+size.rows).allSatisfy({ row in
                        (x..<x+size.columns).allSatisfy { !occupied[row*columns+$0] }
                    }) { return slot }
                }
                return nil
            }
            var slot = nextSlot()
            if slot == nil {
                page += 1
                occupied = Array(repeating: false,count: columns*rows); slot = 0
            }
            let x = slot!%columns, y = slot!/columns
            placements.append(Placement(page: page,column: x,row: y,footprint: size))
            for row in y..<y+size.rows { for col in x..<x+size.columns { occupied[row*columns+col] = true } }
        }
        self.placements = placements
    }
}


extension ShelfGrid {
    /// Reserve saved cells before placing new entries, so catalogue additions cannot
    /// compact existing pages. Invalid anchors (e.g. after changing grid size) reflow.
    public init(footprints: [Footprint], columns: Int, rows: Int, anchors: [Position?]) {
        guard anchors.contains(where: { $0 != nil }) else { self.init(footprints: footprints,columns: columns,rows: rows); return }
        let columns = max(1,columns), rows = max(1,rows)
        precondition(footprints.allSatisfy { $0.fits(columns:columns,rows:rows) })
        var result = Array<Placement?>(repeating: nil,count: footprints.count), occupied = Set<Int>()
        func cells(_ p: Position, _ size: Footprint) -> [Int] {
            (p.row..<p.row+size.rows).flatMap { y in (p.column..<p.column+size.columns).map { p.page*columns*rows+y*columns+$0 } }
        }
        func fits(_ p: Position, _ size: Footprint) -> Bool {
            // A surviving page can exceed the remaining item count after deletion.
            // Keep a bounded allowance for sparse saved pages.
            p.page >= 0 && p.page <= max(1024,footprints.count) && p.column >= 0 && p.row >= 0 && p.column <= columns-size.columns && p.row <= rows-size.rows && cells(p,size).allSatisfy { !occupied.contains($0) }
        }
        func place(_ index: Int, _ p: Position, _ size: Footprint) {
            result[index] = Placement(page:p.page,column:p.column,row:p.row,footprint:size); occupied.formUnion(cells(p,size))
        }
        for index in footprints.indices {
            let size = footprints[index]
            if anchors.indices.contains(index), let p = anchors[index], fits(p,size) { place(index,p,size) }
        }
        for index in footprints.indices where result[index] == nil {
            let size = footprints[index]
            search: for page in 0...footprints.count { for row in 0..<rows { for column in 0..<columns {
                let p = Position(page:page,column:column,row:row)
                if fits(p,size) { place(index,p,size); break search }
            } } }
        }
        self.init(resolved:result.compactMap { $0 })
    }

    /// Move one rectangle; only intersecting items may relocate. Other pages and
    /// unaffected cells stay fixed. Failure is an invalid drop, never silent overflow.
    public func moving(_ source: Int, to destination: Position, columns: Int, rows: Int) -> [Position]? {
        guard placements.indices.contains(source), columns > 0, rows > 0,
              placements.allSatisfy({ $0.footprint.fits(columns:columns,rows:rows) }) else { return nil }
        let original = placements[source], size = original.footprint
        guard destination.page >= 0, destination.page < pageCount, destination.column >= 0, destination.row >= 0,
              destination.column <= columns-size.columns, destination.row <= rows-size.rows else { return nil }
        func cells(_ p: Position, _ size: Footprint) -> Set<Int> {
            Set((p.row..<p.row+size.rows).flatMap { y in (p.column..<p.column+size.columns).map { p.page*columns*rows+y*columns+$0 } })
        }
        let targetCells = cells(destination,size)
        let displaced = placements.indices.filter { $0 != source && !cells(placements[$0].position,placements[$0].footprint).isDisjoint(with: targetCells) }
            .sorted { placements[$0].footprint == placements[$1].footprint ? $0 < $1 : placements[$0].footprint.area > placements[$1].footprint.area }
        var positions = placements.map(\.position), occupied = targetCells
        positions[source] = destination
        for i in placements.indices where i != source && !displaced.contains(i) { occupied.formUnion(cells(positions[i],placements[i].footprint)) }
        let pages = Array(Set([original.page,destination.page])).sorted()
        var budget = 4096
        func assign(_ offset: Int) -> Bool {
            if offset == displaced.count { return true }
            guard budget > 0 else { return false }; budget -= 1
            let i = displaced[offset], size = placements[i].footprint, old = placements[i].position
            var candidates: [Position] = []
            for page in pages { for row in 0...rows-size.rows { for column in 0...columns-size.columns {
                let p = Position(page:page,column:column,row:row)
                if cells(p,size).isDisjoint(with: occupied) { candidates.append(p) }
            } } }
            func distance(_ p: Position) -> Int { abs(p.page-old.page)*columns*rows+abs(p.row-old.row)+abs(p.column-old.column) }
            candidates.sort { a,b in
                if distance(a) != distance(b) { return distance(a) < distance(b) }
                if a.page != b.page { return a.page < b.page }
                return a.row == b.row ? a.column < b.column : a.row < b.row
            }
            for p in candidates {
                let used = cells(p,size); occupied.formUnion(used); positions[i] = p
                if assign(offset+1) { return true }
                occupied.subtract(used)
            }
            return false
        }
        return assign(0) ? positions : nil
    }
}

/// One page per edge visit. Dwell must restart after leaving the edge.
public struct ShelfDragEdge: Sendable {
    private var edge = 0
    private var enteredAt = 0.0
    private var fired = false
    public init() {}
    public mutating func update(direction: Int, time: Double) -> Int? {
        if direction != edge { edge = direction; enteredAt = time; fired = false }
        guard edge != 0, !fired, time-enteredAt >= 0.8 else { return nil }
        fired = true; return edge
    }
}


extension ShelfGrid {
    /// Keep the resized folder on this page. Overflow gets newly inserted pages;
    /// existing later pages retain every relative position.
    public func resizing(_ source: Int, to size: Footprint, columns: Int, rows: Int) -> [Position]? {
        guard placements.indices.contains(source), size.fits(columns:columns,rows:rows) else { return nil }
        let old = placements[source], page = old.page
        let anchor = Position(page:page,column:min(old.column,columns-size.columns),row:min(old.row,rows-size.rows))
        var result = placements.map(\.position), used = Set<Int>()
        result[source] = anchor
        func reserve(_ p: Position, _ size: Footprint) {
            for y in p.row..<p.row+size.rows { for x in p.column..<p.column+size.columns { used.insert(y*columns+x) } }
        }
        reserve(anchor,size)
        var overflow: [Int] = [], cursor = 0
        for i in indices(on:page) where i != source {
            let size = placements[i].footprint
            var found: Position?
            if overflow.isEmpty {
                for slot in cursor..<columns*rows {
                    let x = slot%columns, y = slot/columns
                    if x+size.columns <= columns && y+size.rows <= rows && (y..<y+size.rows).allSatisfy({ r in (x..<x+size.columns).allSatisfy { !used.contains(r*columns+$0) } }) {
                        found = Position(page:page,column:x,row:y); cursor = slot+1; break
                    }
                }
            }
            if let found { result[i] = found; reserve(found,size) }
            else { overflow.append(i) }
        }
        return insertingOverflow(overflow,after:page,into:result,columns:columns,rows:rows)
    }
    private func insertingOverflow(_ overflow: [Int], after page: Int, into positions: [Position], columns: Int, rows: Int) -> [Position] {
        guard !overflow.isEmpty else { return positions }
        let spill = ShelfGrid(footprints:overflow.map { placements[$0].footprint },columns:columns,rows:rows)
        var result = positions.map { p in
            Position(page:p.page > page ? p.page+spill.pageCount : p.page,column:p.column,row:p.row)
        }
        for (i,p) in zip(overflow,spill.placements) { result[i] = Position(page:page+1+p.page,column:p.column,row:p.row) }
        return result
    }
}


extension ShelfGrid {
    /// Fill single-cell gaps in each page's visual order. Large folders keep their
    /// rectangles, and no item crosses a page boundary during compaction.
    public func fillingGaps(columns: Int, rows: Int) -> [Position] {
        guard columns > 0, rows > 0 else { return placements.map(\.position) }
        var result = placements.map(\.position)
        for page in Set(placements.map(\.page)) {
            let indices = indices(on:page)
            var reserved = Set<Int>()
            for i in indices where !placements[i].footprint.isUnit {
                let p = placements[i]
                for row in p.row..<p.row+p.footprint.rows { for column in p.column..<p.column+p.footprint.columns {
                    reserved.insert(row*columns+column)
                } }
            }
            let available = (0..<columns*rows).filter { !reserved.contains($0) }
            let singles = indices.filter { placements[$0].footprint.isUnit }
            for (i,slot) in zip(singles,available) {
                result[i] = Position(page:page,column:slot%columns,row:slot/columns)
            }
        }
        return result
    }
}

extension ShelfArrangement {
    public func recordingApplications(_ ids: [String]) -> Self {
        var next = browsing(appending:ids)
        let known = Set(root)
        let added = next.root.filter { !known.contains($0) }
        if !added.isEmpty { next.pendingApplications = (pendingApplications ?? []) + added }
        return next
    }
    /// Freeze existing cells before admitting newly discovered apps. Later
    /// discoveries and catalogue name changes cannot reshuffle these positions.
    public func admittingApplications(_ ids: [String], columns: Int, rows: Int) -> Self {
        var next = recordingApplications(ids)
        guard next.root != root || !(next.pendingApplications ?? []).isEmpty else { return self }
        let pending = Set(next.pendingApplications ?? [])
        let existingIDs = next.root.filter { !pending.contains($0) }
        let gridColumns = positions == nil ? columns : placementContext.columns
        let gridRows = positions == nil ? rows : placementContext.rows
        let existing = ShelfGrid(footprints:existingIDs.map { canonicalFootprint(for:$0) },columns:gridColumns,rows:gridRows,anchors:existingIDs.map { positions?[$0] })
        next.positions = Dictionary(uniqueKeysWithValues:zip(existingIDs,existing.placements.map(\.position)))
        let admitted = ShelfGrid(footprints:next.root.map { canonicalFootprint(for:$0) },columns:gridColumns,rows:gridRows,anchors:next.root.map { next.positions?[$0] })
        next.positions = Dictionary(uniqueKeysWithValues:zip(next.root,admitted.placements.map(\.position)))
        let sizes = positions == nil
            ? next.rootFolderSizes
            : placementContext.folderSizes
        next.placementContext = .init(columns:gridColumns,rows:gridRows,folderSizes:sizes)
        next.refreshPlacementMembership(); next.pendingApplications = nil
        return next
    }

    public func fillingRootGaps(columns: Int, rows: Int) -> Self {
        let grid = ShelfGrid(footprints:root.map { folders[$0]?.size.footprint ?? .unit },columns:columns,rows:rows,anchors:root.map { positions?[$0] })
        let plan = grid.fillingGaps(columns:columns,rows:rows)
        guard plan != grid.placements.map(\.position) else { return self }
        var result = self
        result.recordPlacement(Dictionary(uniqueKeysWithValues:zip(root,plan)),columns:columns,rows:rows)
        return result
    }
}


extension ShelfGrid {
    /// Insert in visual reading order. Single icons exchange trailing overflow
    /// with their source page. Large folders insert fresh overflow pages directly
    /// after the destination; later pages shift intact, never cascading reflow.
    public func inserting(_ source: Int, relativeTo target: Int?, after: Bool,
                          onPage page: Int, columns: Int, rows: Int) -> [Position]? {
        guard placements.indices.contains(source), page >= 0, page < pageCount,
              placements.allSatisfy({ $0.footprint.fits(columns:columns,rows:rows) }) else { return nil }
        let origin = placements[source].page
        var destination = indices(on:page).filter { $0 != source }
        let insertion = target.flatMap { destination.firstIndex(of:$0) }.map { $0 + (after ? 1 : 0) } ?? destination.count
        if target == source { return placements.map(\.position) }
        destination.insert(source,at:insertion)
        var result = placements.map(\.position)
        // Single icons flow around existing large folders, whose anchors stay fixed.
        let fixedLarge = placements[source].footprint.isUnit
        func pack(_ order: [Int], page: Int) -> [Int:Position]? {
            var occupied = Set<Int>(), output: [Int:Position] = [:]
            if fixedLarge {
                for i in order where !placements[i].footprint.isUnit {
                    let q = placements[i]
                    output[i] = q.position
                    for y in q.row..<q.row+q.footprint.rows { for x in q.column..<q.column+q.footprint.columns { occupied.insert(y*columns+x) } }
                }
            }
            var cursor = 0
            for i in order where !fixedLarge || placements[i].footprint.isUnit {
                let size = placements[i].footprint
                var found: Position?
                search: for y in 0...rows-size.rows { for x in 0...columns-size.columns {
                    if !fixedLarge && y*columns+x < cursor { continue }
                    let cells = (y..<y+size.rows).flatMap { r in (x..<x+size.columns).map { r*columns+$0 } }
                    if cells.allSatisfy({ !occupied.contains($0) }) {
                        occupied.formUnion(cells); cursor = y*columns+x+1; found = Position(page:page,column:x,row:y); break search
                    }
                } }
                guard let found else { return nil }; output[i] = found
            }
            return output
        }
        var overflow: [Int] = []
        while pack(destination,page:page) == nil {
            if !placements[source].footprint.isUnit {
                guard let last = destination.lastIndex(where: { $0 != source }) else { return nil }
                overflow.insert(destination.remove(at:last),at:0)
            } else {
                guard origin != page, let last = destination.last,
                      last != source, placements[last].footprint.isUnit else { return nil }
                overflow.insert(destination.removeLast(),at:0)
            }
        }
        for (i,q) in pack(destination,page:page)! { result[i] = q }
        if origin != page {
            var remaining = indices(on:origin)
            let slot = remaining.firstIndex(of:source)!
            remaining.remove(at:slot)
            if placements[source].footprint.isUnit { remaining.insert(contentsOf:overflow,at:slot) }
            guard let packed = pack(remaining,page:origin) else { return nil }
            for (i,q) in packed { result[i] = q }
        }
        return !placements[source].footprint.isUnit ? insertingOverflow(overflow,after:page,into:result,columns:columns,rows:rows) : result
    }
}


extension ShelfArrangement {
    /// Temporary viewport/density geometry never overwrites saved intent.
    public func projectedGrid(columns:Int,rows:Int) -> Self {
        var footprints = root.map { canonicalFootprint(for:$0) }
        let anchors: [ShelfGrid.Position?]
        if positions != nil, placementContext.columns != columns || placementContext.rows != rows {
            // Translate the canonical reading-order slot before resolving any
            // rectangular collisions. New later entries cannot reserve a cell
            // ahead of older items whose canonical row is outside this viewport.
            let context = placementContext
            let source = ShelfGrid(footprints:footprints,columns:context.columns,rows:context.rows,anchors:root.map { positions?[$0] })
            let capacity = columns*rows
            anchors = source.placements.map { p in
                let slot = p.page*context.columns*context.rows+p.row*context.columns+p.column
                return .init(page:slot/capacity,column:slot%capacity%columns,row:slot%capacity/columns)
            }
        } else { anchors = root.map { positions?[$0] } }
        var grid = ShelfGrid(footprints:footprints,columns:columns,rows:rows,anchors:anchors)
        for index in root.indices {
            let current = folders[root[index]]?.size.footprint ?? .unit
            if current != footprints[index] {
                let plan = grid.resizing(index,to:current,columns:columns,rows:rows)!
                footprints[index] = current
                grid = ShelfGrid(footprints:footprints,columns:columns,rows:rows,anchors:plan.map(Optional.some))
            }
        }
        var result = self
        result.recordPlacement(Dictionary(uniqueKeysWithValues:zip(root,grid.placements.map(\.position))),columns:columns,rows:rows)
        return result
    }
    /// Catalogue cleanup operates on the saved grid and its saved footprints.
    public func fillingCanonicalGaps() -> Self {
        let context = placementContext
        let grid = ShelfGrid(footprints:root.map { canonicalFootprint(for:$0) },columns:context.columns,rows:context.rows,anchors:root.map { positions?[$0] })
        var result = self
        result.positions = Dictionary(uniqueKeysWithValues:zip(root,grid.fillingGaps(columns:context.columns,rows:context.rows)))
        return result
    }
}
