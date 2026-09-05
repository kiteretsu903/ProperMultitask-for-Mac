import Foundation
import CoreGraphics

public struct WindowIdentity: Hashable, Codable {
    public let pid: Int32
    public let launched: TimeInterval
    public let windowID: UInt32
    public init(pid: Int32, launched: TimeInterval, windowID: UInt32) {
        self.pid = pid; self.launched = launched; self.windowID = windowID
    }
    public var token: String { "\(pid):\(launched):\(windowID)" }
}

public struct DisplayGeometry: Equatable, Codable {
    public var id: UInt32
    public var frame: CGRect // Global top-left coordinates, in points.
    public var scale: CGFloat
    public init(id: UInt32, frame: CGRect, scale: CGFloat = 1) {
        self.id = id; self.frame = frame; self.scale = scale
    }
}

public struct ParkedWindow: Codable, Equatable {
    public var identity: WindowIdentity
    public var original: CGRect
    public var parked: CGRect
    public var displayID: UInt32
    public var spaces: [UInt64]
    public var title: String
    public init(identity: WindowIdentity, original: CGRect, parked: CGRect,
                displayID: UInt32, spaces: [UInt64], title: String) {
        self.identity = identity; self.original = original; self.parked = parked
        self.displayID = displayID; self.spaces = spaces; self.title = title
    }
}

public enum Geometry {
    public static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : max(0, r.width) * max(0, r.height) }
    public static func owner(of window: CGRect, displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.max { area(window.intersection($0.frame)) < area(window.intersection($1.frame)) }
            .flatMap { area(window.intersection($0.frame)) > 0 ? $0 : nil }
    }

    // Preserve size; park at a lower corner with a narrow recoverable edge.
    public static func cornerFrame(size: CGSize, display: DisplayGeometry, left: Bool) -> CGRect {
        let edge: CGFloat = 1 // macOS AX coordinates use points; allow one point for reliable recovery.
        return CGRect(x: left ? display.frame.minX - size.width + edge : display.frame.maxX - edge,
                      y: display.frame.maxY - edge, width: size.width, height: size.height)
    }

    public static func safeCorner(size: CGSize, display: DisplayGeometry, all: [DisplayGeometry]) -> CGRect? {
        for left in [false, true] {
            let candidate = cornerFrame(size: size, display: display, left: left)
            if all.filter({ $0.id != display.id }).allSatisfy({ area(candidate.intersection($0.frame)) == 0 }) {
                return candidate
            }
        }
        return nil
    }

    public static func isSafelyParked(_ actual: CGRect, owner: UInt32, displays: [DisplayGeometry]) -> Bool {
        guard let display = displays.first(where: { $0.id == owner }) else { return false }
        let visible = actual.intersection(display.frame)
        let narrow = visible.isNull || visible.width <= 2 || visible.height <= 2
        return narrow && displays.filter { $0.id != owner }.allSatisfy { area(actual.intersection($0.frame)) == 0 }
    }

    public static func restoredFrame(_ original: CGRect, preferredID: UInt32, displays: [DisplayGeometry]) -> CGRect {
        guard let display = displays.first(where: { $0.id == preferredID }) ?? owner(of: original, displays: displays) ?? displays.first else { return original }
        // Preserve exact geometry if it still has a usable title bar; clamp only after topology changes.
        if display.frame.contains(CGPoint(x: original.midX, y: original.minY + 12)) { return original }
        return CGRect(x: min(max(original.minX, display.frame.minX), max(display.frame.minX, display.frame.maxX - original.width)),
                      y: min(max(original.minY, display.frame.minY + 28), max(display.frame.minY + 28, display.frame.maxY - original.height - 32)),
                      width: original.width, height: original.height)
    }

    public static func appKitRect(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    public static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(a.minX-b.minX) <= tolerance && abs(a.minY-b.minY) <= tolerance && abs(a.width-b.width) <= tolerance && abs(a.height-b.height) <= tolerance
    }
}

public struct LayoutItem: Equatable {
    public var app: String
    public var windows: [String]
    public init(app: String, windows: [String]) { self.app = app; self.windows = windows }
}
public struct BarLayout {
    public var items: [LayoutItem]
    public var overflow: [LayoutItem]
    public var widths: [CGFloat]
    public var collapsedApps: Set<String>
}
public enum LayoutEngine {
    public static func layout(_ input: [LayoutItem], available: CGFloat, previousGroups: Set<String> = [], compactWidth: CGFloat = 42, spacing: CGFloat = 3) -> BarLayout {
        let minimum: CGFloat = 100, ideal: CGFloat = 164, compact = compactWidth, gap = spacing
        var groups = previousGroups.intersection(Set(input.map(\.app)))
        func make(_ groups: Set<String>) -> [LayoutItem] {
            var result: [LayoutItem] = []
            for item in input {
                if groups.contains(item.app), let i = result.firstIndex(where: { $0.app == item.app }) {
                    result[i].windows += item.windows
                } else { result.append(item) }
            }
            return result
        }
        func minWidth(_ items: [LayoutItem]) -> CGFloat { items.reduce(0) { $0 + ($1.windows.count > 1 ? compact : minimum) + gap } }
        // Hysteresis: expand only when the entire ungrouped list fits with a spare button.
        if minWidth(input) + minimum <= available { groups.removeAll() }
        let candidates = Dictionary(grouping: input, by: \.app).filter { $0.value.count > 1 }
            .sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        for c in candidates where minWidth(make(groups)) > available { groups.insert(c.key) }
        let items = make(groups)
        var shown = items, overflow: [LayoutItem] = []
        if minWidth(items) > available {
            let capacity = max(0, Int(max(0, available - compact) / (compact + gap)))
            shown = Array(items.prefix(capacity)); overflow = Array(items.dropFirst(capacity))
            return BarLayout(items: shown, overflow: overflow, widths: shown.map { _ in compact }, collapsedApps: groups)
        }
        let groupedCount = shown.filter { $0.windows.count > 1 }.count
        let singleCount = shown.count - groupedCount
        let singleWidth = min(ideal, max(minimum, (available - CGFloat(groupedCount)*compact - CGFloat(shown.count)*gap) / CGFloat(max(1, singleCount))))
        return BarLayout(items: shown, overflow: [], widths: shown.map { $0.windows.count > 1 ? compact : singleWidth }, collapsedApps: groups)
    }
}

public enum SpaceFilter {
    public static func includes(windowSpaces: [UInt64], activeSpace: UInt64?, allSpaces: Bool) -> Bool {
        // Unknown membership must never strand a recoverable window.
        allSpaces || windowSpaces.isEmpty || activeSpace == nil || windowSpaces.contains(activeSpace!)
    }
}
