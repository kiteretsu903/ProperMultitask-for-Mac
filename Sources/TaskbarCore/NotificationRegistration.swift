import Foundation

public struct NotificationRegistration {
    public enum Outcome { case registered, unsupported, transientFailure }
    public private(set) var attempts = 0
    public private(set) var nextAttempt: TimeInterval? = 0
    public private(set) var fastRetry = false
    public init() {}
    public func shouldAttempt(now: TimeInterval) -> Bool { nextAttempt.map { now >= $0 } ?? false }
    public mutating func completed(_ outcome: Outcome, now: TimeInterval) {
        attempts += 1; fastRetry = false
        switch outcome {
        case .registered,.unsupported: nextAttempt = nil
        case .transientFailure:
            if attempts <= 3 {
                nextAttempt = now + [0.1,0.3,1][attempts-1]; fastRetry = true
            } else { nextAttempt = now + 30 } // Existing low-frequency scans retry later.
        }
    }
}
