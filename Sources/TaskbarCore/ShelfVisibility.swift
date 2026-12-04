import Foundation

extension ShelfArrangement {
    /// Visibility is a projection only. Hidden membership and positions remain
    /// in the canonical arrangement, including folders with no visible members.
    public func visibleItems(in folder: String?, hiding hidden: Set<String>) -> [String] {
        items(in:folder).filter { id in
            guard !hidden.contains(id) else { return false }
            guard folder == nil, let definition = folders[id], !definition.apps.isEmpty else { return true }
            return definition.apps.contains { !hidden.contains($0) }
        }
    }
    public func insertionIndex(_ visibleIndex: Int, in folder: String?, hiding hidden: Set<String>) -> Int {
        let visible = visibleItems(in:folder,hiding:hidden), canonical = items(in:folder)
        let index = max(0,visibleIndex)
        if index < visible.count {
            return canonical.firstIndex(of:visible[index]) ?? canonical.count
        }
        return canonical.count
    }
    /// A visible drag cannot erase hidden root items. Visible anchors take
    /// priority; hidden items keep their old anchors wherever they still fit.
    public func includingHiddenPositions(_ visible: [String:ShelfGrid.Position], hiding hidden: Set<String>,
                                         columns: Int, rows: Int) throws -> [String:ShelfGrid.Position] {
        if Set(visible.keys) == Set(root) { return visible }
        let displayed = visibleItems(in:nil,hiding:hidden)
        guard columns > 0, rows > 0, Set(visible.keys) == Set(displayed),
              root.allSatisfy({ (folders[$0]?.size.footprint ?? .unit).fits(columns:columns,rows:rows) }) else {
            throw ShelfDataError.invalid("The visible application grid changed during the drag.")
        }
        let displayedIDs = Set(displayed)
        let order = displayed+root.filter { !displayedIDs.contains($0) }
        let grid = ShelfGrid(footprints:order.map { folders[$0]?.size.footprint ?? .unit },columns:columns,rows:rows,
                             anchors:order.map { visible[$0] ?? positions?[$0] })
        let resolved = Dictionary(uniqueKeysWithValues:zip(order,grid.placements).map { ($0.0,$0.1.position) })
        guard visible.allSatisfy({ resolved[$0.key] == $0.value }) else {
            throw ShelfDataError.invalid("The destination is occupied.")
        }
        return resolved
    }
}
