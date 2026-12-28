import Foundation

/// Shared pointer-dwell state for fullscreen and optional desktop auto-hide.
public struct FullscreenReveal {
    public static let defaultDelay: TimeInterval = 0
    public static let delayRange = 0.0...3.0
    public private(set) var revealed = false
    // Hidden bars wait to reveal. Visible bars wait for departure.
    public private(set) var nextDeadline: TimeInterval?
    private var wasAutoHiding = false
    public init() {}
    public static func boundedDelay(_ value: TimeInterval) -> TimeInterval {
        value.isFinite ? min(delayRange.upperBound, max(delayRange.lowerBound, value)) : defaultDelay
    }
    public mutating func resetDwell() { if !revealed { nextDeadline = nil } }
    @discardableResult public mutating func update(autoHide: Bool, atEdge: Bool, interacting: Bool,
                                                   keepVisibleOnActivation: Bool = false,
                                                   now: TimeInterval, delay: TimeInterval) -> Bool {
        guard autoHide else { self = Self(); return false }
        if !wasAutoHiding {
            wasAutoHiding = true
            revealed = keepVisibleOnActivation && interacting
        }
        let waiting = revealed ? !atEdge && !interacting : atEdge
        guard waiting else { nextDeadline = nil; return revealed }
        let deadline = nextDeadline ?? (now + (revealed ? 0.3 : delay))
        if now >= deadline {
            revealed.toggle()
            nextDeadline = nil
        } else {
            nextDeadline = deadline
        }
        return revealed
    }
}

public enum FullscreenSwipe {
    /// Reveal responds immediately and settles gently; hiding accelerates beyond the edge.
    public static func eased(_ progress: Double, revealing: Bool = true) -> Double {
        let t = min(1, max(0, progress))
        if revealing { let remaining = 1-t; return 1-remaining*remaining*remaining }
        return t*t*t
    }
}
