import Foundation
import TaskbarCore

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
    static func canonicalCategory(categories: [String?]) -> String? {
        for raw in categories {
            guard let raw = raw?.trimmingCharacters(in:.whitespacesAndNewlines),
                  raw.hasPrefix("public.app-category.") else { continue }
            let key = String(raw.dropFirst("public.app-category.".count))
            if let name = names[key] { return name }
            if key.hasSuffix("-games") { return "Games" }
        }
        return nil
    }
    static func localizedName(forCanonicalCategory canonical: String) -> String {
        switch canonical {
        case "Business": return L10n.tr("Business")
        case "Developer Tools": return L10n.tr("Developer Tools")
        case "Education": return L10n.tr("Education")
        case "Entertainment": return L10n.tr("Entertainment")
        case "Finance": return L10n.tr("Finance")
        case "Games": return L10n.tr("Games")
        case "Graphics & Design": return L10n.tr("Graphics & Design")
        case "Health & Fitness": return L10n.tr("Health & Fitness")
        case "Lifestyle": return L10n.tr("Lifestyle")
        case "Medical": return L10n.tr("Medical")
        case "Music": return L10n.tr("Music")
        case "News": return L10n.tr("News")
        case "Photography": return L10n.tr("Photography")
        case "Productivity": return L10n.tr("Productivity")
        case "Reference": return L10n.tr("Reference")
        case "Social Networking": return L10n.tr("Social Networking")
        case "Sports": return L10n.tr("Sports")
        case "Travel": return L10n.tr("Travel")
        case "Utilities": return L10n.tr("Utilities")
        case "Video": return L10n.tr("Video")
        case "Weather": return L10n.tr("Weather")
        case "Other": return L10n.tr("Other")
        default: return canonical
        }
    }
    static func name(categories: [String?]) -> String {
        canonicalCategory(categories:categories).map(localizedName(forCanonicalCategory:)) ?? L10n.tr("New Folder")
    }
}
