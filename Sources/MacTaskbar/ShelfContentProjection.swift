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
    var presentation: ShelfTilePresentation = .grid
    var category = false
    var notificationBadge: String? = nil
    static func == (a:Self,b:Self) -> Bool {
        a.id == b.id && a.name == b.name && a.detail == b.detail && a.folder == b.folder && a.available == b.available &&
        a.size == b.size && a.previewIDs == b.previewIDs && a.presentation == b.presentation && a.category == b.category &&
        a.notificationBadge == b.notificationBadge &&
        a.artwork.count == b.artwork.count && zip(a.artwork,b.artwork).allSatisfy { $0 === $1 }
    }
    // Categories use the last full-size slot too, until there are more apps
    // than fit. Custom folders keep their dedicated entrance unchanged.
    var directPreviewCount: Int {
        if size == .small { return 0 }
        let capacity = size.previewCapacity
        return category && previewIDs.count <= capacity ? previewIDs.count : capacity-1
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
         selection: String?, hidden: Set<String>, sections: [(letter:String,apps:[ShelfApplication])], alphabet: Bool,
         badges: [String:String] = [:]) {
        scope = folder; title = folder.flatMap { tree.folders[$0]?.name } ?? ""
        self.query = query; self.mode = mode; self.alphabet = alphabet; positions = tree.positions ?? [:]
        let list = mode == .list && query.isEmpty
        var ids = tree.visibleItems(in:folder,hiding:hidden)
        if list {
            ids = alphabet ? ShelfLibrary.letters.map { "letter:"+$0 } : sections.flatMap { ["section:"+$0.letter] + $0.apps.map(\.id) }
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
            if list, id.hasPrefix("section:") || id.hasPrefix("letter:") {
                let letter = String(id.split(separator:":").last!)
                items.append(ShelfTileContent(id:id,name:letter,detail:alphabet ? "Jump to letter" : "Choose another letter",folder:false,
                                              available:sections.contains(where:{$0.letter == letter}),presentation:alphabet ? .letterChoice : .letterHeader))
                artworkIDs.append([])
            } else if let folder = tree.folders[id] {
                let members = tree.visibleItems(in:id,hiding:hidden)
                let previews = Array(members.prefix(folder.size == .small ? 9 : folder.size.previewCapacity+3))
                let badge = AppBadgeAggregation.aggregate(members.compactMap { badges[$0] })
                items.append(ShelfTileContent(id:id,name:folder.name,detail:"Folder, \(members.count) applications",folder:true,available:true,
                                              size:folder.size,previewIDs:previews,category:mode == .categories,notificationBadge:badge))
                artworkIDs.append(previews)
            } else {
                let app = applications[id], parent = parents[id].flatMap { tree.folders[$0]?.name }
                items.append(ShelfTileContent(id:id,name:app?.name ?? id,detail:app == nil ? "Application unavailable" : parent.map { "In folder \($0)" } ?? "Application",
                                              folder:false,available:app != nil,presentation:list ? .list : .grid,notificationBadge:badges[id]))
                artworkIDs.append([id])
            }
        }
    }
}
