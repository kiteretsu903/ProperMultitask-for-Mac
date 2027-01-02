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

public struct DisplayGeometry: Equatable, Codable, Sendable {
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
    public var collapsedToIcons: Bool
    public init(items: [LayoutItem], overflow: [LayoutItem], widths: [CGFloat], collapsedApps: Set<String>, collapsedToIcons: Bool) {
        self.items = items
        self.overflow = overflow
        self.widths = widths
        self.collapsedApps = collapsedApps
        self.collapsedToIcons = collapsedToIcons
    }
}
public enum AppMergeMode: String, CaseIterable {
    case always, whenFull, never
    public var title: String {
        switch self {
        case .always: return L10n.tr("Always")
        case .whenFull: return L10n.tr("When Full")
        case .never: return L10n.tr("Never")
        }
    }
}
public enum TaskbarAppDisplayOverride: String, Codable, CaseIterable, Sendable {
    case alwaysMerge, iconOnly
    public var title: String { self == .alwaysMerge ? L10n.tr("Always Merge") : L10n.tr("Icon Only") }
}
public enum LayoutEngine {
    public static let minimumLabeledWidth: CGFloat = 100

    public static func layout(
        _ input: [LayoutItem],
        available: CGFloat,
        previousGroups: Set<String> = [],
        spacing: CGFloat = 3,
        buttonWidth: CGFloat = 164,
        groupByApp: Bool = true,
        mergeMode: AppMergeMode = .whenFull,
        showMergedAppName: Bool = true,
        compactWidths: [String: CGFloat] = [:],
        defaultCompactWidth: CGFloat = 32,
        forcedMergedApps: Set<String> = [],
        iconOnlyApps: Set<String> = [],
        pinnedApps: Set<String> = [],
        dividerReserve: CGFloat = 0
    ) -> BarLayout {
        let width = buttonWidth.isFinite ? max(1, buttonWidth) : 164
        let minLabeled = min(width, Self.minimumLabeledWidth)
        let gap = spacing.isFinite ? max(0, spacing) : 0
        let room = available.isFinite ? available : 0
        let reserve = dividerReserve.isFinite ? max(0, dividerReserve) : 0
        let fallbackCompact = defaultCompactWidth.isFinite ? max(1, defaultCompactWidth) : 32
        let mode: AppMergeMode = groupByApp ? mergeMode : .never
        // An unpinned app-only button still follows the running app’s display preferences.
        let runningApps = Set(input.filter { !$0.windows.isEmpty || !pinnedApps.contains($0.app) }.map(\.app))
        let forced = forcedMergedApps.intersection(runningApps)
        var groups = forced.union(mode == .always ? runningApps :
            (mode == .whenFull ? previousGroups.intersection(runningApps) : []))
        func make(_ groups: Set<String>) -> [LayoutItem] {
            var result: [LayoutItem] = []
            for item in input {
                if !item.windows.isEmpty, groups.contains(item.app), let i = result.firstIndex(where: { $0.app == item.app && !$0.windows.isEmpty }) {
                    result[i].windows += item.windows
                } else { result.append(item) }
            }
            return result
        }
        func compactWidth(for item: LayoutItem) -> CGFloat {
            let raw = compactWidths[item.app].flatMap { $0.isFinite ? $0 : nil } ?? fallbackCompact
            return min(width, max(1, raw))
        }
        func isInherentlyCompact(_ item: LayoutItem, groups: Set<String>) -> Bool {
            (item.windows.isEmpty && pinnedApps.contains(item.app)) || iconOnlyApps.contains(item.app) || (groups.contains(item.app) && !showMergedAppName)
        }
        func hasDivider(for items: [LayoutItem]) -> Bool {
            reserve > 0 && items.contains { pinnedApps.contains($0.app) } && items.contains { !pinnedApps.contains($0.app) }
        }
        func overhead(for items: [LayoutItem]) -> CGFloat {
            max(0, CGFloat(items.count - 1)) * gap + (hasDivider(for: items) ? reserve : 0)
        }
        func minimumRequiredWidth(_ items: [LayoutItem], groups: Set<String>) -> CGFloat {
            items.reduce(0) { $0 + (isInherentlyCompact($1, groups: groups) ? compactWidth(for: $1) : minLabeled) } + overhead(for: items)
        }

        let epsilon: CGFloat = 1e-6

        // Stage 1: Under When Full, compress labeled items down to minLabeled before merging multi-window apps
        // (keeping a spare slot at minLabeled before unmerging to avoid churn).
        let forcedItems = make(forced)
        if mode == .whenFull && minimumRequiredWidth(forcedItems, groups: forced) + (forcedItems.isEmpty ? 0 : gap) + minLabeled <= room + epsilon {
            groups = forced
        }
        let candidates = Dictionary(grouping: input.filter { !$0.windows.isEmpty }, by: \.app)
            .filter { $0.value.count > 1 && !forced.contains($0.key) }
            .sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        for candidate in candidates where mode == .whenFull && minimumRequiredWidth(make(groups), groups: groups) > room + epsilon {
            groups.insert(candidate.key)
        }

        let items = make(groups)
        let compactFlags = items.map { isInherentlyCompact($0, groups: groups) }
        let fullWidths = zip(items, compactFlags).map { $1 ? compactWidth(for: $0) : width }

        // Stage 2: Fit at full width, or compress labeled items uniformly down to minLabeled.
        if fullWidths.reduce(0, +) + overhead(for: items) <= room + epsilon {
            return BarLayout(items: items, overflow: [], widths: fullWidths, collapsedApps: groups, collapsedToIcons: false)
        }

        let labeledCount = compactFlags.filter { !$0 }.count
        var widths = fullWidths
        var collapsedToIcons = false
        if labeledCount > 0 {
            let compactSum = zip(items, compactFlags).reduce(CGFloat(0)) { $1.1 ? $0 + compactWidth(for: $1.0) : $0 }
            let fixedSum = compactSum + overhead(for: items)
            let compressed = (room - fixedSum) / CGFloat(labeledCount)
            if compressed + epsilon >= minLabeled {
                let target = max(minLabeled, min(width, compressed))
                widths = zip(items, compactFlags).map { $1 ? compactWidth(for: $0) : target }
                return BarLayout(items: items, overflow: [], widths: widths, collapsedApps: groups, collapsedToIcons: false)
            }
            // Stage 3: Collapse uniformly to icon-only below the labeled floor unless merging is disabled.
            if mode != .never {
                collapsedToIcons = true
                widths = items.map { compactWidth(for: $0) }
            } else {
                widths = zip(items, compactFlags).map { $1 ? compactWidth(for: $0) : minLabeled }
            }
        }

        // Stage 4: Overflow fallback when resolved widths still exceed available space.
        var count = items.count
        if widths.reduce(0, +) + overhead(for: items) > room + epsilon {
            count = 0; var used: CGFloat = 0; var sawPinned = false; var addedDivider = false
            for (item, resolvedWidth) in zip(items, widths) {
                let isPinned = pinnedApps.contains(item.app)
                let extra = (!isPinned && sawPinned && !addedDivider) ? reserve : 0
                guard used + extra + resolvedWidth + gap <= max(0, room - 36) + epsilon else { break }
                used += extra + resolvedWidth + gap
                if isPinned { sawPinned = true }
                if extra > 0 { addedDivider = true }
                count += 1
            }
        }
        return BarLayout(
            items: Array(items.prefix(count)),
            overflow: Array(items.dropFirst(count)),
            widths: Array(widths.prefix(count)),
            collapsedApps: groups,
            collapsedToIcons: collapsedToIcons
        )
    }
}

public enum SpaceFilter {
    public static func includes(windowSpaces: [UInt64], activeSpace: UInt64?, allSpaces: Bool) -> Bool {
        // Unknown membership requires explicitly enabling all-Spaces mode.
        allSpaces || activeSpace.map { windowSpaces.contains($0) } == true
    }
}
