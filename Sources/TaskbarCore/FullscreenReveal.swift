import Foundation

/// Shared pointer-dwell state for fullscreen and optional desktop auto-hide.
public struct FullscreenReveal {
    public static let defaultDelay: TimeInterval = 0
    public static let delayRange = 0.0...3.0
    public private(set) var revealed = false
    public private(set) var edgeSince: TimeInterval?
    private var leaveSince: TimeInterval?
    private var wasAutoHiding = false
    public init() {}
    public static func boundedDelay(_ value: TimeInterval) -> TimeInterval {
        value.isFinite ? min(delayRange.upperBound, max(delayRange.lowerBound, value)) : defaultDelay
    }
    public mutating func resetDwell() { edgeSince = nil }
    @discardableResult public mutating func update(autoHide: Bool, atEdge: Bool, interacting: Bool,
                                                   keepVisibleOnActivation: Bool = false,
                                                   now: TimeInterval, delay: TimeInterval) -> Bool {
        guard autoHide else { self = Self(); return false }
        if !wasAutoHiding {
            wasAutoHiding = true; leaveSince = nil
            revealed = (atEdge && Self.boundedDelay(delay) == 0) || (keepVisibleOnActivation && interacting)
            edgeSince = atEdge ? now : nil
            return revealed
        }
        if revealed {
            if atEdge || interacting { leaveSince = nil }
            else {
                let since = leaveSince ?? now; leaveSince = since
                if now-since >= 0.3 { revealed = false; edgeSince = nil; leaveSince = nil }
            }
        } else if atEdge {
            let since = edgeSince ?? now; edgeSince = since
            if now-since >= Self.boundedDelay(delay) { revealed = true; leaveSince = nil }
        } else { edgeSince = nil }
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
