import Foundation
import CoreFoundation

/// Exact property-list value, including an absent key. Backups retain the user's type.
public struct RectangleGapValue: Codable, Equatable, Sendable {
    public var data: Data?
    public init(data: Data? = nil) { self.data = data }
    public init(number: Double) throws {
        data = try PropertyListSerialization.data(fromPropertyList: ["value": NSNumber(value: number)],format: .binary,options: 0)
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.data == rhs.data { return true }
        // CFPreferences/Rectangle can normalize 44.0 to 44 without changing the gap.
        if let a = lhs.number, let b = rhs.number { return a == b }
        return false
    }
    public var number: Double? {
        guard let data, let dict = try? PropertyListSerialization.propertyList(from: data,format: nil) as? [String: Any],
              let number = dict["value"] as? NSNumber else { return nil }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }
}

public struct RectangleGapState: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var original: RectangleGapValue
    public var lastApplied: RectangleGapValue
    public var pending: RectangleGapValue?
    /// Identity of the Rectangle process that still has the previous configuration cached.
    public var restartToken: String?
    /// Gap cached by restartToken's process before our first write; nil when no restart is pending.
    public var restartBaseline: RectangleGapValue? = nil
}

public protocol RectangleGapPreferences {
    func read() throws -> RectangleGapValue
    func write(_ value: RectangleGapValue) throws
    var mainScreenOnly: Bool { get }
}
public protocol RectangleGapJournal {
    func load() throws -> RectangleGapState?
    func save(_ state: RectangleGapState) throws
}

public enum RectangleGapError: Error, LocalizedError {
    case externalChange, invalidGap
    public var errorDescription: String? {
        switch self {
        case .externalChange: return L10n.tr("Rectangle’s gap was changed externally. Compatibility paused.")
        case .invalidGap: return L10n.tr("Rectangle’s gap setting is invalid.")
        }
    }
}

/// One owned preference; write-ahead journal survives interruption between persistence and CFPreferences.
/// The journal is retained when disabled to track a still-needed Rectangle restart.
public final class RectangleGapCoordinator {
    private let preferences: RectangleGapPreferences
    private let journal: RectangleGapJournal
    public private(set) var state: RectangleGapState?
    public init(preferences: RectangleGapPreferences, journal: RectangleGapJournal) throws {
        self.preferences = preferences; self.journal = journal; state = try journal.load()
    }
    private static func isValidGap(_ value: Double) -> Bool {
        value.isFinite && value >= 0 && value <= Double(Int.max / 2)
    }
    private func save(_ next: RectangleGapState) throws { try journal.save(next); state = next }
    private func recover() throws {
        guard var s = state, let pending = s.pending else { return }
        let current = try preferences.read()
        if current == pending { s.lastApplied = pending }
        else if current != s.lastApplied { throw RectangleGapError.externalChange }
        s.pending = nil
        if s.lastApplied == s.restartBaseline { s.restartToken = nil; s.restartBaseline = nil }
        try save(s)
    }
    private func apply(_ value: RectangleGapValue, processToken: String?) throws {
        var s = state!
        guard value != s.lastApplied else { return }
        if s.restartToken != processToken || s.restartToken == nil || s.restartBaseline == nil {
            s.restartBaseline = processToken == nil ? nil : s.lastApplied
        }
        s.pending = value; s.restartToken = processToken
        try save(s) // Never change the external preference without a durable backup and intent.
        try preferences.write(value)
        guard try preferences.read() == value else { throw RectangleGapError.externalChange }
        s.lastApplied = value; s.pending = nil
        if value == s.restartBaseline { s.restartToken = nil; s.restartBaseline = nil }
        try save(s)
    }
    public func observeProcess(_ token: String?) throws {
        guard var s = state, s.restartToken != nil, s.restartToken != token else { return }
        s.restartToken = nil; s.restartBaseline = nil; try save(s)
    }
    public func enable(requiredGap: Double?, processToken: String?) throws {
        if let gap = requiredGap { guard Self.isValidGap(gap) else { throw RectangleGapError.invalidGap } }
        try recover()
        if state?.enabled != true {
            let original = try preferences.read()
            if original.data != nil {
                guard let value = original.number, Self.isValidGap(value) else { throw RectangleGapError.invalidGap }
            }
            let pendingRestart = state?.restartToken
            let restartBaseline = state?.restartBaseline
            try save(RectangleGapState(enabled: true,original: original,lastApplied: original,pending: nil,restartToken: pendingRestart,restartBaseline: restartBaseline))
        }
        try reconcile(requiredGap: requiredGap,processToken: processToken)
    }
    /// nil restores the baseline temporarily (auto-hide); enabled spacing matches the bar exactly.
    public func reconcile(requiredGap: Double?, processToken: String?) throws {
        if let gap = requiredGap { guard Self.isValidGap(gap) else { throw RectangleGapError.invalidGap } }
        try recover(); try observeProcess(processToken)
        guard var s = state else { return }
        if !s.enabled {
            if s.restartToken != nil, try preferences.read() != s.lastApplied {
                s.restartToken = nil; s.restartBaseline = nil; try save(s)
            }
            return
        }
        guard try preferences.read() == s.lastApplied else { throw RectangleGapError.externalChange }
        let target: RectangleGapValue
        if let gap = requiredGap {
            target = s.original.number == gap ? s.original : try RectangleGapValue(number: gap)
        } else { target = s.original }
        try apply(target,processToken: processToken)
        s = state!
        if s.restartToken != nil, s.restartBaseline == nil || s.lastApplied == s.restartBaseline {
            s.restartToken = nil; s.restartBaseline = nil; try save(s)
        }
    }
    /// Adopt a user's external Rectangle gap edit as the new backup baseline and re-apply taskbar spacing.
    public func reapply(requiredGap: Double?, processToken: String?) throws {
        if let gap = requiredGap { guard Self.isValidGap(gap) else { throw RectangleGapError.invalidGap } }
        try observeProcess(processToken)
        var recovered = false
        do {
            try recover()
            recovered = true
        } catch RectangleGapError.externalChange { /* adopting current external value */ }
        let current = try preferences.read()
        if recovered, let s = state, s.enabled, current == s.lastApplied {
            try reconcile(requiredGap: requiredGap,processToken: processToken)
            return
        }
        if current.data != nil {
            guard let value = current.number, Self.isValidGap(value) else { throw RectangleGapError.invalidGap }
        }
        let previous = state
        let preservedToken = (processToken != nil && previous?.restartToken == processToken && previous?.restartBaseline != nil) ? processToken : nil
        let preservedBaseline = preservedToken == nil ? nil : previous?.restartBaseline
        try save(RectangleGapState(enabled: true,original: current,lastApplied: current,pending: nil,restartToken: preservedToken,restartBaseline: preservedBaseline))
        try reconcile(requiredGap: requiredGap,processToken: processToken)
    }
    /// A conflicting user edit is retained, including when turning compatibility off.
    @discardableResult public func disable(processToken: String?) throws -> Bool {
        do { try recover() } catch RectangleGapError.externalChange { /* relinquish without writing */ }
        try observeProcess(processToken)
        guard var s = state, s.enabled else { return false }
        let current = try preferences.read()
        let owned = current == s.lastApplied && s.pending == nil
        if owned {
            try apply(s.original,processToken: processToken)
            s = state!
        } else {
            s.restartToken = nil; s.restartBaseline = nil
        }
        s.enabled = false; s.pending = nil
        try save(s)
        return !owned
    }
    /// Rectangle exposes a single gap. Choose the largest additional inset needed by covered displays.
    public static func requiredGap(barHeight: Double, bottomInsets: [Double]) -> Double {
        bottomInsets.map { ceil(max(0, barHeight - $0)) }.max() ?? ceil(barHeight)
    }
}

public struct RectangleGapDeferredRestart: Equatable, Sendable {
    public let restartToken: String
    public let targetGap: RectangleGapValue
    public init(restartToken: String, targetGap: RectangleGapValue) {
        self.restartToken = restartToken
        self.targetGap = targetGap
    }
    public func matches(_ state: RectangleGapState?) -> Bool {
        guard let state, state.restartToken == restartToken, state.lastApplied == targetGap else { return false }
        return true
    }
}

public enum RectangleRestartSettlement: Equatable, Sendable {
    case none, restartAutomatically, prompt
}

public enum RectangleRestartChoice: Int, Equatable, Sendable {
    case alwaysRestart = 0, restartOnce = 1, later = 2
}
