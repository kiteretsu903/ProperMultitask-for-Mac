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

public enum Geometry {
    public static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
    public static func owner(of window: CGRect, displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.max { area(window.intersection($0.frame)) < area(window.intersection($1.frame)) }
            .flatMap { area(window.intersection($0.frame)) > 0 ? $0 : nil }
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
}
public enum AppMergeMode: String, CaseIterable {
    case always, whenFull, never
    public var title: String {
        switch self {
        case .always: return "Always"
        case .whenFull: return "When Full"
        case .never: return "Never"
        }
    }
}
public enum TaskbarAppDisplayOverride: String, Codable, CaseIterable, Sendable {
    case alwaysMerge, iconOnly
    public var title: String { self == .alwaysMerge ? "Always Merge" : "Icon Only" }
}
public enum LayoutEngine {
    public static func layout(_ input: [LayoutItem], available: CGFloat, previousGroups: Set<String> = [], spacing: CGFloat = 3, buttonWidth: CGFloat = 164, groupByApp: Bool = true, mergeMode: AppMergeMode = .whenFull,
                              preferredWidths: [String:CGFloat]? = nil, groupWidths: [String:CGFloat] = [:], forcedMergedApps: Set<String> = []) -> BarLayout {
        let width = max(1, buttonWidth)
        let gap = spacing, room = available
        let mode: AppMergeMode = groupByApp ? mergeMode : .never
        let forced = forcedMergedApps.intersection(Set(input.map(\.app)))
        var groups = forced.union(mode == .always ? Set(input.map(\.app)) :
            (mode == .whenFull ? previousGroups.intersection(Set(input.map(\.app))) : []))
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
            guard let natural else { return width }
            return min(width, max(1, natural))
        }
        func required(_ items: [LayoutItem], groups: Set<String>) -> CGFloat {
            items.reduce(0) { $0+itemWidth($1,grouped:groups.contains($1.app))+gap }
        }
        // Keep a spare slot before expanding existing groups, avoiding churn.
        if mode == .whenFull && required(make(forced),groups:forced)+width+gap <= room { groups = forced }
        let candidates = Dictionary(grouping: input,by: \.app).filter { $0.value.count > 1 && !forced.contains($0.key) }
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
        // Unknown membership requires explicitly enabling all-Spaces mode.
        allSpaces || activeSpace.map { windowSpaces.contains($0) } == true
    }
}
