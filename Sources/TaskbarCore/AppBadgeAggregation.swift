import Foundation

public enum AppBadgeAggregation {
    public static func aggregate(_ labels: [String]) -> String? {
        let nonEmpty = labels.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        let total = nonEmpty.reduce(0) { sum, label in
            guard let count = Int(label), count > 0 else { return sum }
            return sum + count
        }
        return total > 0 ? String(total) : "•"
    }
}
