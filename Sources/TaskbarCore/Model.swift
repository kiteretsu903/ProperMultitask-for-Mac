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

public struct LayoutItem: Equatable, Codable {
    public var app: String
    public var windows: [String]
    public init(app: String, windows: [String]) { self.app = app; self.windows = windows }
}
public struct BarLayout {
    public var items: [LayoutItem]
    public var overflow: [LayoutItem]
    public var widths: [CGFloat]
    public var collapsedApps: Set<String>
    public var compact: Bool = false
}
public enum AppMergeMode: String, CaseIterable {
    case always, whenFull, never
    public var title: String {
        switch self {
        case .always: return "Always merge"
        case .whenFull: return "Merge when full"
        case .never: return "Never merge"
        }
    }
}
public enum LayoutEngine {
    public static func layout(_ input: [LayoutItem], available: CGFloat, previousGroups: Set<String> = [], spacing: CGFloat = 3, buttonWidth: CGFloat = 164, groupByApp: Bool = true, mergeMode: AppMergeMode = .whenFull,
                              preferredWidths: [String:CGFloat]? = nil, groupWidths: [String:CGFloat] = [:]) -> BarLayout {
        let width = buttonWidth.isFinite ? max(1,buttonWidth) : 164
        let gap = max(0,spacing), room = max(0,available)
        let mode: AppMergeMode = groupByApp ? mergeMode : .never
        var groups = mode == .always ? Set(input.map(\.app)) :
            (mode == .whenFull ? previousGroups.intersection(Set(input.map(\.app))) : [])
        func make(_ groups: Set<String>) -> [LayoutItem] {
            var result: [LayoutItem] = []
            for item in input {
                if groups.contains(item.app), let i = result.firstIndex(where: { $0.app == item.app }) {
                    result[i].windows += item.windows
                } else { result.append(item) }
            }
            return result
        }
        func itemWidth(_ item: LayoutItem, grouped: Bool) -> CGFloat {
            guard let preferredWidths else { return width }
            let natural = grouped ? groupWidths[item.app] : item.windows.first.flatMap { preferredWidths[$0] }
            guard let natural, natural.isFinite else { return width }
            return min(width,max(1,natural))
        }
        func required(_ items: [LayoutItem], groups: Set<String>) -> CGFloat {
            items.reduce(0) { $0+itemWidth($1,grouped:groups.contains($1.app))+gap }
        }
        // Keep a spare slot before expanding existing groups, avoiding churn.
        if mode == .whenFull && required(input,groups:[])+width+gap <= room { groups.removeAll() }
        let candidates = Dictionary(grouping: input,by: \.app).filter { $0.value.count > 1 }
            .sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        for candidate in candidates where mode == .whenFull && required(make(groups),groups:groups) > room { groups.insert(candidate.key) }
        let items = make(groups)
        let widths = items.map { itemWidth($0,grouped:groups.contains($0.app)) }
        var count = items.count
        if required(items,groups:groups) > room {
            count = 0; var used: CGFloat = 0
            for natural in widths {
                guard used+natural+gap <= max(0,room-36) else { break }
                used += natural+gap; count += 1
            }
        }
        return BarLayout(items: Array(items.prefix(count)),overflow: Array(items.dropFirst(count)),
                         widths: Array(widths.prefix(count)),collapsedApps: groups)
    }
}

public enum SpaceFilter {
    public static func includes(windowSpaces: [UInt64], activeSpace: UInt64?, allSpaces: Bool) -> Bool {
        // Missing evidence is not membership in every desktop. Explicit all-Spaces
        // mode and the separate recovery controls remain available.
        allSpaces || activeSpace.map { windowSpaces.contains($0) } == true
    }
}
