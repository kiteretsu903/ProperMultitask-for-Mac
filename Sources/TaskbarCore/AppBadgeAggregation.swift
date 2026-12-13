import Foundation

public enum AppBadgeAggregation {
    public static func aggregate(_ labels: [String]) -> String? {
        let nonEmpty = labels.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        var total = 0
        var overflowed = false
        for label in nonEmpty {
            guard let count = Int(label), count > 0 else { continue }
            let (sum, didOverflow) = total.addingReportingOverflow(count)
            if didOverflow {
                overflowed = true
                break
            }
            total = sum
        }
        if overflowed { return "\(Int.max)+" }
        return total > 0 ? String(total) : "•"
    }
}
