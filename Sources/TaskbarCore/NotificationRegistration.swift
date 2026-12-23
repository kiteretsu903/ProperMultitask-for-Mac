import Foundation

public struct NotificationRegistration {
    public static let fastRetryDelays: [TimeInterval] = [0.04, 0.08, 0.15, 0.3, 0.6, 1.0, 2.0, 4.0]
    public enum Outcome { case registered, unsupported, transientFailure }
    public private(set) var attempts = 0
    public private(set) var nextAttempt: TimeInterval? = 0
    public private(set) var fastRetry = false
    public init() {}
    public func shouldAttempt(now: TimeInterval) -> Bool { nextAttempt.map { now >= $0 } ?? false }
    public mutating func resetBackoff(now: TimeInterval) {
        guard nextAttempt != nil else { return }
        attempts = 0
        nextAttempt = now
        fastRetry = false
    }
    public mutating func completed(_ outcome: Outcome, now: TimeInterval) {
        attempts += 1; fastRetry = false
        switch outcome {
        case .registered,.unsupported: nextAttempt = nil
        case .transientFailure:
            if attempts <= Self.fastRetryDelays.count {
                nextAttempt = now + Self.fastRetryDelays[attempts-1]; fastRetry = true
            } else { nextAttempt = now + 30 } // Existing low-frequency scans retry later.
        }
    }
}
