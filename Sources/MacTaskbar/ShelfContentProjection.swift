import AppKit
import TaskbarCore

struct ShelfTileContent: Equatable {
    let id: String
    let name: String
    let detail: String
    let folder: Bool
    let available: Bool
    var artwork: [CGImage] = []
    var size: ShelfFolderSize = .small
    var previewIDs: [String] = []
    var miniatureCount = 0
    var previewRowWidth: Int?
    var presentation: ShelfTilePresentation = .grid
    var category = false
    var notificationBadge: String? = nil
    static func == (a:Self,b:Self) -> Bool {
        a.id == b.id && a.name == b.name && a.detail == b.detail && a.folder == b.folder && a.available == b.available &&
        a.size == b.size && a.previewIDs == b.previewIDs && a.presentation == b.presentation && a.category == b.category &&
        a.notificationBadge == b.notificationBadge && a.miniatureCount == b.miniatureCount && a.previewRowWidth == b.previewRowWidth &&
        a.artwork.count == b.artwork.count && zip(a.artwork,b.artwork).allSatisfy { $0 === $1 }
    }
    var directPreviewCount: Int { size == .small ? 0 : previewIDs.count-miniatureCount }

    func folderColumns(count:Int,limits:(columns:Int,rows:Int,wideColumns:Int)) -> Int {
        let limit = size == .twentySeven ? limits.wideColumns : limits.columns
        // A complete preview already fits. Larger folders expand while keeping the preview grid populated.
        let capacity = size.previewCapacity - (category || size == .small ? 0 : 1)
        if count <= capacity {
            let columns = ShelfTileGeometry.previewColumns(size:size,count:count)
            return min(limit,columns,max(3,count))
        }
        let width = min(limit,size.previewColumns)
        let rows = min(limits.rows,size.previewRows)
        let maximum = rows > 1 ? max(width,(count-width)/(rows-1)) : count
        return min(limit,max(width,maximum))
    }

    mutating func projectPreview(members:[String],limits:(columns:Int,rows:Int,wideColumns:Int)) {
        let columns = folderColumns(count:members.count,limits:limits)
        let width = min(columns,size.previewColumns)
        let rows = min(limits.rows,size.previewRows)
        previewRowWidth = size == .small || (width < size.previewColumns && members.count > width) ? width : nil
        let cells = width*rows
        let entrance = size != .small && (!category || members.count > cells)
        let reserved = entrance && rows == size.previewRows ? 1 : 0
        // Sample the same rows and columns the expanded page will show.
        let indices = (0..<(cells-reserved)).map { ($0/width)*columns + $0%width }.prefix { $0 < members.count }
        previewIDs = indices.map { members[$0] }
        miniatureCount = 0
        if entrance {
            // The entrance is a miniature of the adjacent first-page cells.
            var slots = (0..<4).map { slot -> Int? in
                let row = rows-1 + slot/2, column = width-1 + slot%2
                let index = row*columns+column
                guard reserved == 1, row < limits.rows, column < columns, index < members.count else { return nil }
                return index
            }
            let used = Set(indices).union(slots.compactMap { $0 })
            var extras = members.indices.lazy.filter { !used.contains($0) }.makeIterator()
            for slot in slots.indices where slots[slot] == nil { slots[slot] = extras.next() }
            previewIDs.append(contentsOf:slots.compactMap { $0.map { members[$0] } })
            miniatureCount = previewIDs.count-indices.count
        }
    }
    // Preserve artwork positions even before decoding or when an app is unavailable.
    static let placeholder: CGImage = CGContext(data: nil,width: 1,height: 1,bitsPerComponent: 8,bytesPerRow: 4,space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
}

/// The catalogue/arrangement projection shared by UI renderers. Portal owns
/// interaction state, persistence, asynchronous artwork and projection timing.
struct ShelfContentProjection {
    var items: [ShelfTileContent] = []
    var artworkIDs: [[String]] = []
    var positions: [String:ShelfGrid.Position] = [:]
    var scope: String?
    var title = ""
    var query = ""
    var mode: ShelfBrowseMode = .custom
    var alphabet = false
    var selection: String?
    var verticalList: Bool { mode == .list && query.isEmpty && !alphabet }

    init() {}

    init(tree: ShelfArrangement, applications: [String:ShelfApplication], visibleCatalogue: [ShelfApplication],
         parents: [String:String], mode: ShelfBrowseMode, folder: String?, query: String,
         selection: String?, hidden: Set<String>, sections: [(letter:String,apps:[ShelfApplication])],
         mostUsed: [ShelfApplication], alphabet: Bool,
         folderLimits:(columns:Int,rows:Int,wideColumns:Int), badges: [String:String]) {
        scope = folder; title = folder.flatMap { tree.folders[$0]?.name } ?? ""
        self.query = query; self.mode = mode; self.alphabet = alphabet; positions = tree.positions ?? [:]
        let list = mode == .list && query.isEmpty
        var ids = tree.visibleItems(in:folder,hiding:hidden)
        if list {
            if alphabet {
                ids = [ShelfLibrary.mostUsedLetterID] + ShelfLibrary.letters.map { "letter:"+$0 }
            } else {
                let frequent = mostUsed.isEmpty ? [] : [ShelfLibrary.mostUsedSectionID] + mostUsed.map { ShelfLibrary.mostUsedRowID(for: $0.id) }
                ids = frequent + sections.flatMap { ["section:"+$0.letter] + $0.apps.map(\.id) }
            }
        }
        if !query.isEmpty {
            let normalizedQuery = ShelfSearch.normalize(query)
            ids = visibleCatalogue.compactMap { app -> (String,Int)? in
                ShelfSearch.rank(normalizedQuery:normalizedQuery,keys:app.keys).map { (app.id,$0) }
            }.sorted { a,b in
                a.1 == b.1 ? (applications[a.0]?.name ?? a.0).localizedStandardCompare(applications[b.0]?.name ?? b.0) == .orderedAscending : a.1 < b.1
            }.map { $0.0 }
        }
        self.selection = selection.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        for id in ids {
            if list, id == ShelfLibrary.mostUsedLetterID {
                items.append(ShelfTileContent(id:id,name:ShelfLibrary.mostUsedHeaderTitle,detail:"Jump to Most used",folder:false,
                                              available:!mostUsed.isEmpty,presentation:.letterChoice))
                artworkIDs.append([])
            } else if list, id == ShelfLibrary.mostUsedSectionID {
                items.append(ShelfTileContent(id:id,name:ShelfLibrary.mostUsedHeaderTitle,detail:"Choose another section",folder:false,
                                              available:true,presentation:.letterHeader))
                artworkIDs.append([])
            } else if list, id.hasPrefix("section:") || id.hasPrefix("letter:") {
                let letter = String(id.split(separator:":").last!)
                items.append(ShelfTileContent(id:id,name:letter,detail:alphabet ? "Jump to letter" : "Choose another letter",folder:false,
                                              available:sections.contains(where:{$0.letter == letter}),presentation:alphabet ? .letterChoice : .letterHeader))
                artworkIDs.append([])
            } else if let folder = tree.folders[id] {
                let members = tree.visibleItems(in:id,hiding:hidden)
                let badge = AppBadgeAggregation.aggregate(members.compactMap { badges[$0] })
                var tile = ShelfTileContent(id:id,name:folder.name,detail:"Folder, \(members.count) applications",folder:true,available:true,
                                            size:folder.size,category:mode == .categories,notificationBadge:badge)
                tile.projectPreview(members:members,limits:folderLimits)
                items.append(tile)
                artworkIDs.append(tile.previewIDs)
            } else {
                let appID = list ? ShelfLibrary.appID(forRowID: id) : id
                let app = applications[appID], parent = parents[appID].flatMap { tree.folders[$0]?.name }
                items.append(ShelfTileContent(id:id,name:app?.name ?? appID,detail:app == nil ? "Application unavailable" : parent.map { "In folder \($0)" } ?? "Application",
                                              folder:false,available:app != nil,presentation:list ? .list : .grid,notificationBadge:badges[appID]))
                artworkIDs.append([appID])
            }
        }
    }
}
