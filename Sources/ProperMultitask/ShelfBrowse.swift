import Foundation
import TaskbarCore

// These are projections of the catalogue. They never become the user's arrangement.
struct ShelfBrowsePreferences: Codable {
    var mode: ShelfBrowseMode = .custom
    var categorySize: ShelfFolderSize = .nine
    var categoryOrder: [String] = []
    var categoryPlacement: ShelfCategoryGridPlacement?
    init() {}
    static func load(from url: URL) -> Self {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init() }
        catch {
            NSLog("Failed to read %@: %@", url.path, error.localizedDescription)
            return .init()
        }
        do {
            let value = try JSONDecoder().decode(Self.self, from: data)
            guard value.categorySize != .small, value.categorySize != .twentySeven else {
                NSLog("Invalid categorySize %@ in %@; using defaults", String(describing: value.categorySize), url.path)
                return .init()
            }
            return value
        } catch {
            NSLog("Failed to decode %@: %@", url.path, error.localizedDescription)
            return .init()
        }
    }
}
enum ShelfTilePresentation { case grid, list, letterHeader }
enum ShelfLibrary {
    static func categoryApplications(_ apps: [ShelfApplication]) -> [ShelfCategoryApplication] {
        sorted(apps).map { app in
            if let canonical = ShelfFolderNaming.canonicalCategory(categories:[app.category]) {
                return .init(id:app.id,categoryID:"category:"+canonical,
                             categoryName:ShelfFolderNaming.localizedName(forCanonicalCategory:canonical))
            }
            return .init(id:app.id,categoryID:ShelfCategoryLayout.otherID,categoryName:"Other")
        }
    }
    static let mostUsedSectionKey = "most-used"
    static var mostUsedHeaderTitle: String { L10n.tr("Most used") }
    static let mostUsedSectionID = "section:" + mostUsedSectionKey
    static let mostUsedRowPrefix = "frequent:"
    static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init) + ["#"]
    static let indexKeys = [mostUsedSectionKey] + letters
    static func mostUsedRowID(for appID: String) -> String {
        mostUsedRowPrefix + appID
    }
    static func isMostUsedRow(_ id: String) -> Bool {
        id.hasPrefix(mostUsedRowPrefix)
    }
    static func appID(forRowID id: String) -> String {
        isMostUsedRow(id) ? String(id.dropFirst(mostUsedRowPrefix.count)) : id
    }
    static func sectionKey(forHeaderID id: String) -> String? {
        guard id.hasPrefix("section:") else { return nil }
        let key = String(id.dropFirst("section:".count))
        return key.isEmpty ? nil : key
    }
    static func letter(_ name: String) -> String {
        let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let latin = clean.applyingTransform(.toLatin,reverse:false) ?? clean
        let normalized = latin.folding(options:[.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX")).uppercased()
        guard let first = normalized.first, first.isASCII, first >= "A", first <= "Z" else { return "#" }
        return String(first)
    }
    static func sorted(_ apps: [ShelfApplication]) -> [ShelfApplication] {
        apps.sorted { a,b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    static func sections(_ apps: [ShelfApplication]) -> [(letter:String,apps:[ShelfApplication])] {
        let groups = Dictionary(grouping:sorted(apps)) { letter($0.name) }
        return letters.compactMap { key in groups[key].map { (key,$0) } }
    }
    static func categories(_ apps: [ShelfApplication], size: ShelfFolderSize, order: [String] = []) -> ShelfArrangement {
        let groups = Dictionary(grouping:sorted(apps)) { app in
            ShelfFolderNaming.canonicalCategory(categories:[app.category]) ?? "Other"
        }
        let names = groups.keys.sorted { a,b in
            if a == "Other" { return false }; if b == "Other" { return true }
            return ShelfFolderNaming.localizedName(forCanonicalCategory:a)
                .localizedStandardCompare(ShelfFolderNaming.localizedName(forCanonicalCategory:b)) == .orderedAscending
        }
        var tree = ShelfArrangement()
        for name in names {
            let id = "category:" + name
            tree.root.append(id)
            tree.folders[id] = ShelfFolder(name:ShelfFolderNaming.localizedName(forCanonicalCategory:name),
                                           apps:groups[name]!.map(\.id),size:size)
        }
        var seen = Set<String>()
        tree.root = (order+tree.root).filter { tree.folders[$0] != nil && seen.insert($0).inserted }
        return ShelfArrangement(root:tree.root,folders:tree.folders)
    }
}
