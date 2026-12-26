import Foundation

/// Groups keep their positions while they have tracked windows. A returning
/// group appends at the end; new windows stay within an existing group.
/// Window positions use full process/window identities.
public struct TaskbarOrder: Codable, Equatable {
    public private(set) var apps: [String] = []
    public private(set) var windows: [String: [String]] = [:]
    private var independentWindows: [String] = []
    public init() {}

    public mutating func reconcile(_ items: [LayoutItem]) {
        let live = Dictionary(grouping: items,by: \.app)
        var seen = Set<String>()
        // Retire groups absent from the reconciled global inventory.
        // The controller supplies its reconciled global inventory here, so a
        // Space filter or an inconclusive AX scan cannot retire a live group.
        apps = apps.filter { live[$0] != nil && seen.insert($0).inserted }
        for item in items where seen.insert(item.app).inserted { apps.append(item.app) }
        windows = windows.filter { live[$0.key] != nil }
        for (app,items) in live {
            let tokens = items.flatMap(\.windows), active = Set(tokens)
            var used = Set<String>()
            var ordered = (windows[app] ?? []).filter { active.contains($0) && used.insert($0).inserted }
            ordered += tokens.filter { used.insert($0).inserted }
            windows[app] = ordered
        }
        let tokens = items.flatMap(\.windows), active = Set(tokens)
        var used = Set<String>()
        independentWindows = independentWindows.filter { active.contains($0) && used.insert($0).inserted }
        independentWindows += tokens.filter { used.insert($0).inserted }
    }

    /// Filtering for a display/Space never changes the underlying global order.
    public func arranged(_ items: [LayoutItem], groupByApp: Bool = true) -> [LayoutItem] {
        var order = self
        order.reconcile(items)
        let live = Dictionary(grouping: items,by: \.app)
        if !groupByApp {
            let owners = Dictionary(uniqueKeysWithValues: items.flatMap { item in item.windows.map { ($0,item.app) } })
            return order.independentWindows.compactMap { token in
                owners[token].map { LayoutItem(app: $0,windows: [token]) }
            }
        }
        return order.apps.flatMap { app -> [LayoutItem] in
            guard let members = live[app] else { return [] }
            let tokens = Set(members.flatMap(\.windows))
            return (order.windows[app] ?? []).filter { tokens.contains($0) }.map { LayoutItem(app: app,windows: [$0]) }
        }
    }

    public mutating func setGrouping(_ enabled: Bool, items: [LayoutItem]) {
        let current = arranged(items,groupByApp: !enabled)
        if enabled {
            var seen = Set<String>()
            apps = (current.map(\.app)+apps).filter { seen.insert($0).inserted }
            windows = Dictionary(grouping: current,by: \.app).mapValues { $0.flatMap(\.windows) }
        } else { independentWindows = current.flatMap(\.windows) }
        reconcile(items)
    }

    @discardableResult
    public mutating func move(_ source: LayoutItem, to target: TaskbarOrderTarget, groupByApp: Bool = true) -> Bool {
        guard apps.contains(source.app), apps.contains(target.app),
              !source.windows.isEmpty,
              source.windows.allSatisfy({ windows[source.app]?.contains($0) == true }) else { return false }
        let before = self
        if !groupByApp {
            guard let token = target.window, !source.windows.contains(token),
                  independentWindows.contains(token) else { return false }
            var order = independentWindows
            let moving = order.filter { source.windows.contains($0) }
            order.removeAll { source.windows.contains($0) }
            let index = order.firstIndex(of: token)!
            order.insert(contentsOf: moving,at: index + (target.after ? 1 : 0))
            independentWindows = order
            return self != before
        }
        if source.app == target.app {
            guard let token = target.window, !source.windows.contains(token),
                  var members = windows[source.app], members.contains(token) else { return false }
            let moving = members.filter { source.windows.contains($0) }
            members.removeAll { source.windows.contains($0) }
            let index = members.firstIndex(of: token)!
            members.insert(contentsOf: moving,at: index + (target.after ? 1 : 0))
            windows[source.app] = members
        } else {
            // Crossing app boundaries moves the whole block, including windows
            // currently filtered out on another display or Space.
            apps.removeAll { $0 == source.app }
            let index = apps.firstIndex(of: target.app)!
            apps.insert(source.app,at: index + (target.after ? 1 : 0))
        }
        return self != before
    }
}

public struct TaskbarOrderTarget: Equatable {
    public var app: String
    public var window: String?
    public var after: Bool
    public init(app: String, window: String? = nil, after: Bool) {
        self.app = app; self.window = window; self.after = after
    }
}

public struct TaskbarOrderSlot {
    public var item: LayoutItem
    public var minX: Double
    public var maxX: Double
    public init(item: LayoutItem, minX: Double, maxX: Double) {
        self.item = item; self.minX = minX; self.maxX = maxX
    }
}

public enum TaskbarReorder {
    /// Snap across-app drops to a whole app boundary; allow per-window slots
    /// inside the source app. Use the original slot edges throughout the drag.
    public static func destination(source: LayoutItem, x: Double, slots: [TaskbarOrderSlot], groupByApp: Bool = true) -> (target: TaskbarOrderTarget, boundaryX: Double)? {
        guard !slots.isEmpty else { return nil }
        var regions: [TaskbarOrderSlot] = []
        for slot in slots {
            if groupByApp, slot.item.app != source.app, let last = regions.last, last.item.app == slot.item.app {
                regions[regions.count-1].maxX = slot.maxX
                regions[regions.count-1].item.windows += slot.item.windows
            } else { regions.append(slot) }
        }
        let region = regions.first { x <= $0.maxX } ?? regions[regions.count-1]
        let after = x >= (region.minX+region.maxX)/2
        let token: String?
        if !groupByApp {
            // Forced-merged items anchor at their first window in independent mode.
            token = region.item.windows.first
        } else if region.item.app == source.app {
            token = after ? region.item.windows.last : region.item.windows.first
        } else {
            token = nil
        }
        return (TaskbarOrderTarget(app: region.item.app,window: token,after: after),after ? region.maxX : region.minX)
    }
}
