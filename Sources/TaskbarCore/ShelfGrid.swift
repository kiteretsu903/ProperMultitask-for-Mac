import Foundation

/// Packs each page in reading order, retaining contiguous item ranges for paging and dragging.
public struct ShelfGrid: Sendable {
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
        public let span: Int
        public var position: Position { Position(page: page,column: column,row: row) }
    }
    public let placements: [Placement]
    public let ranges: [Range<Int>]
    public var pageCount: Int { (placements.map(\.page).max() ?? 0)+1 }
    public func indices(on page: Int) -> [Int] { placements.indices.filter { placements[$0].page == page }.sorted {
        let a = placements[$0], b = placements[$1]; return a.row == b.row ? a.column < b.column : a.row < b.row
    } }
    private init(resolved: [Placement], ranges: [Range<Int>]) { self.placements = resolved; self.ranges = ranges }
    public init(spans: [Int], columns: Int, rows: Int) {
        let columns = max(1,columns), rows = max(1,rows)
        var placements: [Placement] = [], ranges: [Range<Int>] = []
        var occupied = Array(repeating: false,count: columns*rows), page = 0, start = 0
        for (index,requested) in spans.enumerated() {
            let span = max(1,min(requested,columns,rows))
            func nextSlot() -> Int? {
                for slot in occupied.indices {
                    let x = slot%columns, y = slot/columns
                    if x+span <= columns && y+span <= rows && (y..<y+span).allSatisfy({ row in
                        (x..<x+span).allSatisfy { !occupied[row*columns+$0] }
                    }) { return slot }
                }
                return nil
            }
            var slot = nextSlot()
            if slot == nil {
                ranges.append(start..<index); start = index; page += 1
                occupied = Array(repeating: false,count: columns*rows); slot = 0
            }
            let x = slot!%columns, y = slot!/columns
            placements.append(Placement(page: page,column: x,row: y,span: span))
            for row in y..<y+span { for col in x..<x+span { occupied[row*columns+col] = true } }
        }
        ranges.append(start..<spans.count)
        self.placements = placements; self.ranges = ranges
    }
}


extension ShelfGrid {
    /// Reserve saved cells before placing new entries, so catalogue additions cannot
    /// compact existing pages. Invalid anchors (e.g. after changing grid size) reflow.
    public init(spans: [Int], columns: Int, rows: Int, anchors: [Position?]) {
        guard anchors.contains(where: { $0 != nil }) else { self.init(spans: spans,columns: columns,rows: rows); return }
        let columns = max(1,columns), rows = max(1,rows)
        var result = Array<Placement?>(repeating: nil,count: spans.count), occupied = Set<Int>()
        func cells(_ p: Position, _ span: Int) -> [Int] {
            (p.row..<p.row+span).flatMap { y in (p.column..<p.column+span).map { p.page*columns*rows+y*columns+$0 } }
        }
        func fits(_ p: Position, _ span: Int) -> Bool {
            // A surviving page can exceed the remaining item count after deletion.
            // Keep a bounded allowance for sparse saved pages.
            p.page >= 0 && p.page <= max(1024,spans.count) && p.column >= 0 && p.row >= 0 && p.column <= columns-span && p.row <= rows-span && cells(p,span).allSatisfy { !occupied.contains($0) }
        }
        func place(_ index: Int, _ p: Position, _ span: Int) {
            result[index] = Placement(page:p.page,column:p.column,row:p.row,span:span); occupied.formUnion(cells(p,span))
        }
        for index in spans.indices {
            let span = max(1,min(spans[index],columns,rows))
            if anchors.indices.contains(index), let p = anchors[index], fits(p,span) { place(index,p,span) }
        }
        for index in spans.indices where result[index] == nil {
            let span = max(1,min(spans[index],columns,rows))
            search: for page in 0...spans.count { for row in 0..<rows { for column in 0..<columns {
                let p = Position(page:page,column:column,row:row)
                if fits(p,span) { place(index,p,span); break search }
            } } }
        }
        let placements = result.compactMap { $0 }
        // Compatibility for legacy consumers; spatial consumers use indices(on:).
        let ranges = (0..<((placements.map(\.page).max() ?? 0)+1)).map { page in
            let indices = placements.indices.filter { placements[$0].page == page }
            return (indices.min() ?? spans.count)..<((indices.max().map { $0+1 }) ?? spans.count)
        }
        self.init(resolved:placements,ranges:ranges)
    }

    /// Move one rectangle; only intersecting items may relocate. Other pages and
    /// unaffected cells stay fixed. Failure is an invalid drop, never silent overflow.
    public func moving(_ source: Int, to destination: Position, columns: Int, rows: Int) -> [Position]? {
        guard placements.indices.contains(source), columns > 0, rows > 0 else { return nil }
        let original = placements[source], span = original.span
        guard destination.page >= 0, destination.page < pageCount, destination.column >= 0, destination.row >= 0,
              destination.column <= columns-span, destination.row <= rows-span else { return nil }
        func cells(_ p: Position, _ size: Int) -> Set<Int> {
            Set((p.row..<p.row+size).flatMap { y in (p.column..<p.column+size).map { p.page*columns*rows+y*columns+$0 } })
        }
        let targetCells = cells(destination,span)
        let displaced = placements.indices.filter { $0 != source && !cells(placements[$0].position,placements[$0].span).isDisjoint(with: targetCells) }
            .sorted { placements[$0].span == placements[$1].span ? $0 < $1 : placements[$0].span > placements[$1].span }
        var positions = placements.map(\.position), occupied = targetCells
        positions[source] = destination
        for i in placements.indices where i != source && !displaced.contains(i) { occupied.formUnion(cells(positions[i],placements[i].span)) }
        let pages = Array(Set([original.page,destination.page])).sorted()
        var budget = 4096
        func assign(_ offset: Int) -> Bool {
            if offset == displaced.count { return true }
            guard budget > 0 else { return false }; budget -= 1
            let i = displaced[offset], size = placements[i].span, old = placements[i].position
            var candidates: [Position] = []
            for page in pages { for row in 0...rows-size { for column in 0...columns-size {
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
    public func resizing(_ source: Int, to span: Int, columns: Int, rows: Int) -> [Position]? {
        guard placements.indices.contains(source), span > 0, span <= columns, span <= rows else { return nil }
        let old = placements[source], page = old.page
        let anchor = Position(page:page,column:min(old.column,columns-span),row:min(old.row,rows-span))
        var result = placements.map(\.position), used = Set<Int>()
        result[source] = anchor
        func reserve(_ p: Position, _ size: Int) {
            for y in p.row..<p.row+size { for x in p.column..<p.column+size { used.insert(y*columns+x) } }
        }
        reserve(anchor,span)
        var overflow: [Int] = [], cursor = 0
        for i in indices(on:page) where i != source {
            let size = placements[i].span
            var found: Position?
            if overflow.isEmpty {
                for slot in cursor..<columns*rows {
                    let x = slot%columns, y = slot/columns
                    if x+size <= columns && y+size <= rows && (y..<y+size).allSatisfy({ r in (x..<x+size).allSatisfy { !used.contains(r*columns+$0) } }) {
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
        let spill = ShelfGrid(spans:overflow.map { placements[$0].span },columns:columns,rows:rows)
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
            for i in indices where placements[i].span > 1 {
                let p = placements[i]
                for row in p.row..<p.row+p.span { for column in p.column..<p.column+p.span {
                    reserved.insert(row*columns+column)
                } }
            }
            let available = (0..<columns*rows).filter { !reserved.contains($0) }
            let singles = indices.filter { placements[$0].span == 1 }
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
        let existing = ShelfGrid(spans:existingIDs.map { folders[$0]?.size.span ?? 1 },columns:columns,rows:rows,anchors:existingIDs.map { positions?[$0] })
        next.positions = Dictionary(uniqueKeysWithValues:zip(existingIDs,existing.placements.map(\.position)))
        let admitted = ShelfGrid(spans:next.root.map { next.folders[$0]?.size.span ?? 1 },columns:columns,rows:rows,anchors:next.root.map { next.positions?[$0] })
        next.positions = Dictionary(uniqueKeysWithValues:zip(next.root,admitted.placements.map(\.position)))
        next.pendingApplications = nil
        return next
    }

    public func fillingRootGaps(columns: Int, rows: Int) -> Self {
        let grid = ShelfGrid(spans:root.map { folders[$0]?.size.span ?? 1 },columns:columns,rows:rows,anchors:root.map { positions?[$0] })
        let plan = grid.fillingGaps(columns:columns,rows:rows)
        guard plan != grid.placements.map(\.position) else { return self }
        var result = self
        result.positions = Dictionary(uniqueKeysWithValues:zip(root,plan))
        return result
    }
}


extension ShelfGrid {
    /// Insert in visual reading order. Single icons exchange trailing overflow
    /// with their source page. Large folders insert fresh overflow pages directly
    /// after the destination; later pages shift intact, never cascading reflow.
    public func inserting(_ source: Int, relativeTo target: Int?, after: Bool,
                          onPage page: Int, columns: Int, rows: Int) -> [Position]? {
        guard placements.indices.contains(source), page >= 0, page < pageCount else { return nil }
        let origin = placements[source].page
        var destination = indices(on:page).filter { $0 != source }
        let insertion = target.flatMap { destination.firstIndex(of:$0) }.map { $0 + (after ? 1 : 0) } ?? destination.count
        if target == source { return placements.map(\.position) }
        destination.insert(source,at:insertion)
        var result = placements.map(\.position)
        // Single icons flow around existing large folders, whose anchors stay fixed.
        let fixedLarge = placements[source].span == 1
        func pack(_ order: [Int], page: Int) -> [Int:Position]? {
            var occupied = Set<Int>(), output: [Int:Position] = [:]
            if fixedLarge {
                for i in order where placements[i].span > 1 {
                    let q = placements[i]
                    output[i] = q.position
                    for y in q.row..<q.row+q.span { for x in q.column..<q.column+q.span { occupied.insert(y*columns+x) } }
                }
            }
            var cursor = 0
            for i in order where !fixedLarge || placements[i].span == 1 {
                let size = placements[i].span
                var found: Position?
                search: for y in 0...rows-size { for x in 0...columns-size {
                    if !fixedLarge && y*columns+x < cursor { continue }
                    let cells = (y..<y+size).flatMap { r in (x..<x+size).map { r*columns+$0 } }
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
            if placements[source].span > 1 {
                guard let last = destination.lastIndex(where: { $0 != source }) else { return nil }
                overflow.insert(destination.remove(at:last),at:0)
            } else {
                guard origin != page, let last = destination.last,
                      last != source, placements[last].span == 1 else { return nil }
                overflow.insert(destination.removeLast(),at:0)
            }
        }
        for (i,q) in pack(destination,page:page)! { result[i] = q }
        if origin != page {
            var remaining = indices(on:origin)
            let slot = remaining.firstIndex(of:source)!
            remaining.remove(at:slot)
            if placements[source].span == 1 { remaining.insert(contentsOf:overflow,at:slot) }
            guard let packed = pack(remaining,page:origin) else { return nil }
            for (i,q) in packed { result[i] = q }
        }
        return placements[source].span > 1 ? insertingOverflow(overflow,after:page,into:result,columns:columns,rows:rows) : result
    }
}
