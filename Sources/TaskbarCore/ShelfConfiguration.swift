import CoreGraphics
import Foundation

public enum ShelfDensity: String, Codable, CaseIterable, Sendable {
    case compact, standard, spacious
    public var title: String {
        switch self {
        case .compact: return L10n.tr("Compact")
        case .standard: return L10n.tr("Standard")
        case .spacious: return L10n.tr("Spacious")
        }
    }
    public var targetPitch: Double {
        switch self {
        case .compact: return 96
        case .standard: return 118
        case .spacious: return 148
        }
    }
}

public struct ShelfConfiguration: Equatable, Sendable {
    public var density: ShelfDensity
    public var width: Double
    public var height: Double
    public init(density: ShelfDensity = .standard, width: Double = 1000, height: Double = 720) {
        self.density = density
        self.width = width.isFinite ? min(1440, max(760, width)) : 1000
        self.height = height.isFinite ? min(1000, max(570, height)) : 720
    }
    public var defaultGridDimensions: (columns: Int, rows: Int) {
        gridDimensions(for: CGSize(width: width, height: height))
    }
    public func gridDimensions(for panelSize: CGSize) -> (columns: Int, rows: Int) {
        let panelWidth = panelSize.width.isFinite ? panelSize.width : CGFloat(width.isFinite ? width : 1000)
        let panelHeight = panelSize.height.isFinite ? panelSize.height : CGFloat(height.isFinite ? height : 720)
        let gw = max(88, panelWidth - 48)
        let gh = max(96, panelHeight - 132)
        let pitch = CGFloat(density.targetPitch)
        let rawCols = Int(max(4, min(14, (gw / pitch).rounded())))
        let rawRows = Int(max(2, min(10, (gh / pitch).rounded())))
        let cols = max(4, min(rawCols, Int(min(14, floor(gw / 76)))))
        let rows = max(2, min(rawRows, Int(min(10, floor(gh / 84)))))
        return (cols, rows)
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
        switch self { case .dark: return L10n.tr("Dark"); case .light: return L10n.tr("Light"); case .system: return L10n.tr("Follow System") }
    }
}

public enum ShelfAnimationType: String, CaseIterable, Sendable {
    case genie, scale, softFocus

    public var title: String {
        switch self {
        case .genie: return L10n.tr("Genie")
        case .scale: return L10n.tr("Scale")
        case .softFocus: return L10n.tr("Soft Focus")
        }
    }
}

public enum ShelfAnimationSpeed: String, CaseIterable, Sendable {
    case normal, fast

    public var title: String {
        switch self {
        case .normal: return L10n.tr("Normal")
        case .fast: return L10n.tr("Fast")
        }
    }

    public var centeredPlaybackRate: Double {
        self == .fast ? 1.3 : 1
    }
}

/// Existing explicit choices remain available; settings default to Soft Focus at Normal speed.
public enum ShelfAnimation: String, CaseIterable, Sendable {
    case genie, genieFast, scale, scaleFast, softFocus, softFocusFast

    public init(type: ShelfAnimationType, speed: ShelfAnimationSpeed) {
        switch (type, speed) {
        case (.genie, .normal): self = .genie
        case (.genie, .fast): self = .genieFast
        case (.scale, .normal): self = .scale
        case (.scale, .fast): self = .scaleFast
        case (.softFocus, .normal): self = .softFocus
        case (.softFocus, .fast): self = .softFocusFast
        }
    }

    public var type: ShelfAnimationType {
        switch self {
        case .genie, .genieFast: return .genie
        case .scale, .scaleFast: return .scale
        case .softFocus, .softFocusFast: return .softFocus
        }
    }

    public var speed: ShelfAnimationSpeed {
        switch self {
        case .genieFast, .scaleFast, .softFocusFast: return .fast
        case .genie, .scale, .softFocus: return .normal
        }
    }

    public func with(type: ShelfAnimationType) -> Self {
        Self(type: type, speed: speed)
    }

    public func with(speed: ShelfAnimationSpeed) -> Self {
        Self(type: type, speed: speed)
    }

    public var usesGenie: Bool { type == .genie }
    public var usesSoftFocus: Bool { type == .softFocus }
    public var playbackRate: Double {
        switch self {
        case .genieFast: return 1.25
        case .softFocusFast, .scaleFast: return 1.3
        default: return 1
        }
    }
}
