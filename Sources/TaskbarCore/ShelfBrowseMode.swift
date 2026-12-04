import Foundation

public enum ShelfBrowseMode: String, Codable, CaseIterable, Sendable { case custom, categories, list
    public var title: String { switch self { case .custom: return "Home"; case .categories: return "Categories"; case .list: return "List" } }
}
