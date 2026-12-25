import Foundation

public enum ShelfBrowseMode: String, Codable, CaseIterable, Sendable { case custom, categories, list
    public var title: String { switch self { case .custom: return L10n.tr("Home"); case .categories: return L10n.tr("Categories"); case .list: return L10n.tr("List") } }
    public func neighbor(step: Int) -> ShelfBrowseMode? {
        guard step != 0 else { return nil }
        let modes = Self.allCases, index = modes.firstIndex(of: self)! + (step > 0 ? 1 : -1)
        return modes.indices.contains(index) ? modes[index] : nil
    }
    public static func edgeEntryPage(entering target: ShelfBrowseMode, from source: ShelfBrowseMode, pages: Int) -> Int {
        let modes = Self.allCases
        let forward = modes.firstIndex(of: target)! > modes.firstIndex(of: source)!
        return forward ? 0 : max(0, pages - 1)
    }
}
