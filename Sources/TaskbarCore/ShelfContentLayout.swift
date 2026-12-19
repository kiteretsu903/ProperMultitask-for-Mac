import Foundation

/// Geometry shared by the product's native adapter and hosted scene. Prepared
/// view ranges and collection-view attributes belong to the rendering adapter.
@MainActor public final class ShelfContentLayout {
    public var verticalList = false
    public var verticalGrid = false
    public var verticalRowHeight: CGFloat = 0
    public var verticalScroll: Bool { verticalList || verticalGrid }
    public var rowHeight: CGFloat {
        if verticalGrid {
            let raw = verticalRowHeight.isFinite && verticalRowHeight > 0 ? verticalRowHeight : gridHeight/CGFloat(rows)
            return max(1,raw)
        }
        return gridHeight/CGFloat(rows)
    }
    public var width: CGFloat = 712 { didSet { if oldValue != width { listFrames = nil } } }
    public var height: CGFloat = 404
    public var horizontalInset: CGFloat = 0
    public var verticalInset: CGFloat = 0
    public var gridWidth: CGFloat { max(1,width-2*horizontalInset) }
    public var gridHeight: CGFloat { max(1,height-2*verticalInset) }
    public var columns = 7 { didSet { precondition(columns >= 1); if oldValue != columns { packing = nil } } }
    public var rows = 4 { didSet { precondition(rows >= 1); if oldValue != rows { packing = nil } } }
    public var count = 0 { didSet { if oldValue != count { packing = nil; listFrames = nil } } }
    public var reservedSlots = 0
    public var footprints: [ShelfGrid.Footprint] = [] { didSet { if oldValue != footprints { packing = nil } } }
    public var listHeaders: [Int] = [] { didSet { if oldValue != listHeaders { listFrames = nil } } }
    public var listColumns: Int { width >= 900 ? 2 : 1 }
    public static func listBodyWidth(_ width: CGFloat) -> CGFloat { max(1,min(width >= 900 ? 960 : 680,width-144)) }
    public var listBodyWidth: CGFloat { Self.listBodyWidth(width) }
    private var listFrames: [CGRect]?
    private var listContentHeight: CGFloat = 0
    private var packing: ShelfGrid?
    public var anchors: [ShelfGrid.Position?] = [] { didSet { if oldValue != anchors { packing = nil } } }
    public init() {}
    private func prepareList() -> [CGRect] {
        if let listFrames { return listFrames }
        let headers = Set(listHeaders), columns = listColumns
        let body = listBodyWidth, x = (width-body)/2, gap: CGFloat = 36
        let cell = (body-CGFloat(columns-1)*gap)/CGFloat(columns)
        var frames: [CGRect] = []; var y: CGFloat = 12; var column = 0
        for index in 0..<count {
            if headers.contains(index) {
                if column != 0 { y += 50; column = 0 }
                if index > 0 { y += 12 }
                frames.append(CGRect(x:x,y:y,width:body,height:34)); y += 34
            } else {
                frames.append(CGRect(x:x+CGFloat(column)*(cell+gap),y:y,width:cell,height:50))
                column += 1
                if column == columns { column = 0; y += 50 }
            }
        }
        if column != 0 { y += 50 }
        listContentHeight = count == 0 ? 0 : y+16; listFrames = frames; return frames
    }
    public func listHeader(at y: CGFloat) -> Int? {
        let frames = prepareList()
        return listHeaders.last { frames.indices.contains($0) && frames[$0].minY <= max(12,y+1) }
    }
    public var grid: ShelfGrid {
        if let packing { return packing }
        let value = ShelfGrid(footprints:(0..<count).map { footprints.indices.contains($0) ? footprints[$0] : .unit },columns:columns,rows:rows,anchors:anchors)
        packing = value; return value
    }
    public func slot(for index: Int) -> Int {
        if verticalGrid { return index }
        precondition(grid.placements.indices.contains(index))
        let p = grid.placements[index]; return p.page*capacity+p.row*columns+p.column
    }
    public func page(for index: Int) -> Int {
        if verticalScroll { return 0 }
        precondition(grid.placements.indices.contains(index))
        return grid.placements[index].page
    }
    public func indices(on page: Int) -> [Int] { verticalScroll ? (page == 0 ? Array(0..<count) : []) : grid.indices(on:page) }
    public func closestItem(on page: Int, to index: Int) -> Int? {
        let slot = slot(for:index)%capacity
        return indices(on:page).min { abs(self.slot(for:$0)%capacity-slot) < abs(self.slot(for:$1)%capacity-slot) }
    }
    public var capacity: Int { columns*rows }
    public var pageCount: Int { verticalScroll ? 1 : grid.pageCount }
    public var contentSize: CGSize {
        if verticalList { _ = prepareList(); return CGSize(width:width,height:max(height,listContentHeight)) }
        if verticalGrid {
            let occupied = count+max(0,reservedSlots)
            let totalRows = occupied == 0 ? rows : max(rows,(occupied+columns-1)/columns)
            return CGSize(width:width,height:max(height,verticalInset*2+CGFloat(totalRows)*rowHeight))
        }
        return CGSize(width:width*CGFloat(pageCount),height:height)
    }
    public func frame(at index: Int) -> CGRect? {
        if verticalList {
            guard (0..<count).contains(index) else { return nil }
            return prepareList()[index]
        }
        if verticalGrid {
            guard (0..<count).contains(index) else { return nil }
            let cellWidth = gridWidth/CGFloat(columns)
            let cellHeight = rowHeight
            return CGRect(x:horizontalInset+CGFloat(index%columns)*cellWidth,
                          y:verticalInset+CGFloat(index/columns)*cellHeight,
                          width:cellWidth,height:cellHeight)
        }
        guard grid.placements.indices.contains(index) else { return nil }
        let p = grid.placements[index]
        return CGRect(x:CGFloat(p.page)*width+horizontalInset+CGFloat(p.column)*gridWidth/CGFloat(columns),
                      y:verticalInset+CGFloat(p.row)*gridHeight/CGFloat(rows),
                      width:CGFloat(p.footprint.columns)*gridWidth/CGFloat(columns),height:CGFloat(p.footprint.rows)*gridHeight/CGFloat(rows))
    }
    public func neighbor(of index: Int, key: UInt16) -> Int {
        guard let frame = frame(at:index) else { return index }
        let horizontal = key == 123 || key == 124, forward = key == 124 || key == 125
        let candidates = indices(on:page(for:index)).filter { $0 != index && (!verticalList || !listHeaders.contains($0)) }
        return candidates.compactMap { other -> (Int,CGFloat)? in
            guard let rect = self.frame(at:other) else { return nil }
            let delta = horizontal ? rect.midX-frame.midX : rect.midY-frame.midY
            guard forward ? delta > 1 : delta < -1 else { return nil }
            let cross = horizontal ? abs(rect.midY-frame.midY) : abs(rect.midX-frame.midX)
            return (other,abs(delta)+cross*3)
        }.min { $0.1 < $1.1 }?.0 ?? max(0,min(count-1,index+(forward ? 1 : -1)))
    }
    public func listIndices(in visible: CGRect) -> [Int] {
        guard count > 0, width > 0 else { return [] }
        let frames = prepareList(), lower = visible.minY-50, upper = visible.maxY+50
        var low = 0, high = frames.count
        while low < high {
            let middle = (low+high)/2
            if frames[middle].maxY < lower { low = middle+1 } else { high = middle }
        }
        var end = low
        while end < frames.count && frames[end].minY <= upper { end += 1 }
        return Array(low..<end)
    }
    public func verticalGridIndices(in visible: CGRect) -> [Int] {
        guard count > 0, width > 0, !visible.isNull, !visible.isEmpty,
              visible.minY.isFinite, visible.maxY.isFinite else { return [] }
        let cellHeight = rowHeight
        guard cellHeight.isFinite, cellHeight > 0 else { return [] }
        let totalRows = (count+columns-1)/columns
        let maxRow = CGFloat(totalRows-1)
        let rawFirst = floor((visible.minY-verticalInset-cellHeight)/cellHeight)
        let rawLast = floor((visible.maxY-verticalInset+cellHeight)/cellHeight)
        guard rawFirst <= maxRow, rawLast >= 0 else { return [] }
        let firstRow = Int(min(maxRow,max(0,rawFirst)))
        let lastRow = Int(min(maxRow,max(0,rawLast)))
        guard firstRow <= lastRow else { return [] }
        return Array((firstRow*columns)...min(count-1,(lastRow+1)*columns-1))
    }
}
