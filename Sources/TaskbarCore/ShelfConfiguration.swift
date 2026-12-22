import Foundation

public struct ShelfConfiguration: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var width: Double
    public var height: Double
    public init(columns: Int = 8, rows: Int = 5, width: Double = 1000, height: Double = 720) {
        self.columns = min(12,max(6,columns)); self.rows = min(7,max(4,rows))
        self.width = width.isFinite ? min(1440,max(760,width)) : 1000
        self.height = height.isFinite ? min(1000,max(570,height)) : 720
    }
}

/// Analytic critically damped motion: preserves velocity when the target changes.
public struct ShelfPageMotion: Sendable {
    public static let defaultOmega = 22.0
    public static let pagingBaseOmega = 16.5
    public static let pagingMinimumOmega = 10.0
    public static func pagingOmega(forSpan span: Double) -> Double {
        let distance = span.isFinite ? max(1.0, abs(span)) : 1.0
        return max(pagingMinimumOmega, pagingBaseOmega / pow(distance, 0.35))
    }
    public var position: Double
    public var velocity: Double
    public var target: Double
    public var bounds: ClosedRange<Double>?
    public let omega: Double
    public init(position: Double, velocity: Double = 0, target: Double, bounds: ClosedRange<Double>? = nil, omega: Double = ShelfPageMotion.defaultOmega) {
        self.position = position; self.velocity = velocity; self.target = target; self.bounds = bounds
        self.omega = omega.isFinite && omega > 0 ? omega : Self.defaultOmega
    }
    public mutating func advance(seconds: Double) {
        let time = seconds
        var omega = self.omega
        // At a hard destination boundary, choose enough critical damping to
        // approach asymptotically with the incoming velocity, without a hard stop.
        let remaining = target-position
        if let bounds, (target == bounds.lowerBound || target == bounds.upperBound),
           remaining*velocity > 0, abs(remaining) > 1e-12 {
            omega = max(omega,abs(velocity/remaining))
        }
        let displacement = position-target, coefficient = velocity+omega*displacement
        let decay = exp(-omega*time)
        position = target+(displacement+coefficient*time)*decay
        velocity = (velocity-omega*coefficient*time)*decay
        if let bounds, !bounds.contains(position) {
            position = min(bounds.upperBound,max(bounds.lowerBound,position)); velocity = 0
        }
    }
    public var settled: Bool { abs(position-target) < 0.0005 && abs(velocity) < 0.01 }
}

/// Independent of taskbar appearance; absence of a saved preference means dark.
public enum ShelfAppearance: String, CaseIterable, Sendable {
    case dark, light, system
    public var title: String {
        switch self { case .dark: return "Dark"; case .light: return "Light"; case .system: return "Follow System" }
    }
}

/// Existing explicit choices remain available; settings default to Soft Focus Fast.
public enum ShelfAnimation: String, CaseIterable, Sendable {
    case genie, genieFast, scale, scaleFast, softFocus, softFocusFast
    public var usesGenie: Bool { self == .genie || self == .genieFast }
    public var usesSoftFocus: Bool { self == .softFocus || self == .softFocusFast }
    public var playbackRate: Double {
        switch self {
        case .genieFast: return 1.25
        case .softFocusFast, .scaleFast: return 1.3
        default: return 1
        }
    }
    public var title: String {
        switch self { case .genie: return "Genie"; case .genieFast: return "Genie Fast"; case .scale: return "Scale"; case .scaleFast: return "Scale Fast"; case .softFocus: return "Soft Focus"; case .softFocusFast: return "Soft Focus Fast" }
    }
}
