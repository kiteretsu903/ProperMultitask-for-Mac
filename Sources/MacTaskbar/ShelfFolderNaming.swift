import Foundation

/// Used only when creating a folder; existing names are never inferred again.
enum ShelfFolderNaming {
    private static let names: [String:String] = [
        "business":"Business", "developer-tools":"Developer Tools", "education":"Education",
        "entertainment":"Entertainment", "finance":"Finance", "games":"Games",
        "graphics-design":"Graphics & Design", "healthcare-fitness":"Health & Fitness",
        "lifestyle":"Lifestyle", "medical":"Medical", "music":"Music", "news":"News",
        "photography":"Photography", "productivity":"Productivity", "reference":"Reference",
        "social-networking":"Social Networking", "sports":"Sports", "travel":"Travel",
        "utilities":"Utilities", "video":"Video", "weather":"Weather"
    ]
    static func name(categories: [String?]) -> String {
        for raw in categories {
            guard let raw = raw?.trimmingCharacters(in:.whitespacesAndNewlines),
                  raw.hasPrefix("public.app-category.") else { continue }
            let key = String(raw.dropFirst("public.app-category.".count))
            if let name = names[key] { return name }
            if key.hasSuffix("-games") { return "Games" }
        }
        return "New Folder"
    }
}
