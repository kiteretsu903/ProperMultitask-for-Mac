import AppKit
import ApplicationServices

private let appBadgeDockCallback: AXObserverCallback = { _, _, _, context in
    guard let context else { return }
    Unmanaged<DockGenerationBox>.fromOpaque(context).takeUnretainedValue().bump()
}

private final class DockGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64 = 1

    func snapshot() -> UInt64 {
        lock.withLock { current }
    }

    func bump() {
        lock.withLock { current &+= 1 }
    }
}

private final class DockBadgeCacheBox: @unchecked Sendable {
    var dockPID: pid_t = 0
    var generation: UInt64 = 0
    var lists: [AXUIElement] = []
    var itemsByBundle: [String: [AXUIElement]] = [:]
}

@MainActor final class AppBadgeReader {
    private enum PendingRefresh {
        case none
        case filtered(Set<String>)
        case unfiltered

        mutating func add(_ bundleIDs: Set<String>?) {
            switch (self, bundleIDs) {
            case (.unfiltered, _), (_, nil):
                self = .unfiltered
            case (.none, .some(let ids)):
                self = .filtered(ids)
            case (.filtered(let existing), .some(let ids)):
                self = .filtered(existing.union(ids))
            }
        }
    }
    private let queue = DispatchQueue(label:"app.mactaskbar.dock-badges",qos:.utility)
    private let notificationTransport = WindowNotificationTransport()
    private var inFlight = false
    private var pendingRefresh: PendingRefresh = .none
    private var completions: [() -> Void] = []
    private let generationBox = DockGenerationBox()
    private let workerCache = DockBadgeCacheBox()
    private var observer: AXObserver?
    private var observerLifetime: WindowNotificationLifetime?
    private var observedPID: pid_t = 0
    private var observedKernelTime: TimeInterval?
    private var observedLists: [AXUIElement] = []
    private var registeredCount = 0
    private var pendingRegistrationCount = 0
    var badges: [String:String] = [:]
    var changed: (() -> Void)?

    deinit {
        observerLifetime?.cancel()
        let obs = observer
        let lists = observedLists
        let transport = notificationTransport
        let box = generationBox
        if let obs {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            for list in lists {
                transport.unregister(obs, element: list, name: kAXCreatedNotification)
                transport.unregister(obs, element: list, name: kAXUIElementDestroyedNotification)
            }
        }
        DispatchQueue.main.async { withExtendedLifetime(box) {} }
        transport.retainUntilDrained(box)
    }

    func invalidateDockCache() {
        generationBox.bump()
    }

    func clear() {
        guard !badges.isEmpty else { return }
        badges = [:]
        changed?()
    }

    func refresh(for bundleIDs: Set<String>? = nil, completion: (() -> Void)? = nil) {
        if let completion { completions.append(completion) }
        guard WindowControlPermission.granted else {
            detachObserver()
            let hadBadges = !badges.isEmpty
            badges = [:]
            let callbacks = completions; completions.removeAll()
            if hadBadges { changed?() }
            callbacks.forEach { $0() }
            return
        }
        if inFlight {
            pendingRefresh.add(bundleIDs)
            return
        }
        inFlight = true
        let running = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first?.processIdentifier
        let runningKernelTime = running.flatMap(ProcessLaunch.kernelTime)
        if running != observedPID || (observedPID != 0 && runningKernelTime != observedKernelTime) {
            invalidateDockCache()
        }
        let runningBundles = NSWorkspace.shared.runningApplications.compactMap { app -> (url: String, name: String, id: String)? in
            guard let id = app.bundleIdentifier, let url = app.bundleURL?.standardizedFileURL.path else { return nil }
            return (url, app.localizedName ?? "", id)
        }
        let targetIDs = bundleIDs
        let generationSnapshot = generationBox.snapshot()
        let workerCache = workerCache
        queue.async { [weak self] in
            let scan = Self.readDockBadges(dockPID: running, runningApps: runningBundles,
                                           targetBundleIDs: targetIDs, generation: generationSnapshot, cache: workerCache)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                let currentDock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
                if let dockPID = running, currentDock == dockPID {
                    self.reconcileObserver(dockPID: dockPID, lists: scan.lists)
                } else {
                    self.detachObserver()
                }
                let next: [String: String]
                if let targetIDs {
                    // A taskbar-only scan leaves hidden App Panel badges untouched.
                    var merged = self.badges
                    for id in targetIDs { merged[id] = scan.badges[id] }
                    next = merged
                } else {
                    next = scan.badges
                }
                let didChange = self.badges != next
                self.badges = next
                let callbacks = self.completions
                let nextPending = self.pendingRefresh
                self.completions.removeAll()
                self.pendingRefresh = .none
                if didChange { self.changed?() }
                callbacks.forEach { $0() }
                switch nextPending {
                case .none:
                    break
                case .filtered(let ids):
                    self.refresh(for: ids)
                case .unfiltered:
                    self.refresh(for: nil)
                }
            }
        }
    }

    private func detachObserver() {
        observerLifetime?.cancel()
        observerLifetime = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            for list in observedLists {
                notificationTransport.unregister(observer, element: list, name: kAXCreatedNotification)
                notificationTransport.unregister(observer, element: list, name: kAXUIElementDestroyedNotification)
            }
        }
        observer = nil
        observedPID = 0
        observedKernelTime = nil
        observedLists = []
        registeredCount = 0
        pendingRegistrationCount = 0
    }

    private func reconcileObserver(dockPID: pid_t, lists: [AXUIElement]) {
        guard !lists.isEmpty else {
            detachObserver()
            return
        }
        let kernelTime = ProcessLaunch.kernelTime(dockPID)
        let expectedCount = lists.count * 2
        let sameLists = observedPID == dockPID && observedKernelTime == kernelTime &&
            observedLists.count == lists.count && zip(observedLists, lists).allSatisfy { CFEqual($0, $1) }
        if sameLists && observer != nil && (registeredCount >= expectedCount || pendingRegistrationCount > 0) {
            return
        }
        detachObserver()
        var nextObserver: AXObserver?
        guard AXObserverCreate(dockPID, appBadgeDockCallback, &nextObserver) == .success, let nextObserver else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(nextObserver), .commonModes)
        let lifetime = WindowNotificationLifetime()
        self.observer = nextObserver
        self.observerLifetime = lifetime
        self.observedPID = dockPID
        self.observedKernelTime = kernelTime
        self.observedLists = lists
        self.registeredCount = 0
        self.pendingRegistrationCount = expectedCount
        let context = Unmanaged.passUnretained(generationBox).toOpaque()
        for list in lists {
            AXUIElementSetMessagingTimeout(list, 0.18)
            for name in [kAXCreatedNotification, kAXUIElementDestroyedNotification] {
                notificationTransport.register(nextObserver, element: list, name: name, context: context, lifetime: lifetime) { [weak self] error in
                    guard let self, self.observerLifetime === lifetime else { return }
                    self.pendingRegistrationCount = max(0, self.pendingRegistrationCount - 1)
                    switch error {
                    case .success, .notificationAlreadyRegistered, .notificationUnsupported:
                        self.registeredCount += 1
                    default:
                        self.invalidateDockCache()
                    }
                }
            }
        }
    }

    nonisolated private static func readDockBadges(
        dockPID: pid_t?,
        runningApps: [(url: String, name: String, id: String)],
        targetBundleIDs: Set<String>?,
        generation: UInt64,
        cache: DockBadgeCacheBox
    ) -> (badges: [String:String], lists: [AXUIElement]) {
        guard let dockPID else {
            cache.dockPID = 0; cache.lists = []; cache.itemsByBundle = [:]; cache.generation = generation
            return ([:], [])
        }
        if cache.dockPID != dockPID || cache.generation != generation || cache.lists.isEmpty {
            rebuildDockCache(dockPID: dockPID, runningApps: runningApps, generation: generation, cache: cache)
        }
        do {
            var result: [String: String] = [:]
            var needsRebuild = false
            for bundleID in targetBundleIDs ?? Set(cache.itemsByBundle.keys) {
                guard let items = cache.itemsByBundle[bundleID] else { continue }
                for item in items {
                    var statusRef: CFTypeRef?
                    let error = AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &statusRef)
                    if error == .invalidUIElement || error == .cannotComplete {
                        needsRebuild = true
                        break
                    }
                    if error == .success, let rawLabel = statusRef as? String {
                        let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !label.isEmpty { result[bundleID] = label; break }
                    }
                }
                if needsRebuild { break }
            }
            if !needsRebuild {
                return (result, cache.lists)
            }
            rebuildDockCache(dockPID: dockPID, runningApps: runningApps, generation: generation, cache: cache)
        }
        var result: [String: String] = [:]
        let keys = targetBundleIDs.map { Array($0) } ?? Array(cache.itemsByBundle.keys)
        for bundleID in keys {
            guard let items = cache.itemsByBundle[bundleID] else { continue }
            for item in items {
                var statusRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &statusRef) == .success,
                      let rawLabel = statusRef as? String else { continue }
                let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty { result[bundleID] = label; break }
            }
        }
        return (result, cache.lists)
    }

    nonisolated private static func rebuildDockCache(
        dockPID: pid_t,
        runningApps: [(url: String, name: String, id: String)],
        generation: UInt64,
        cache: DockBadgeCacheBox
    ) {
        let dock = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(dock, 0.15)
        var rawChildren: CFTypeRef?
        guard AXUIElementCopyAttributeValue(dock, kAXChildrenAttribute as CFString, &rawChildren) == .success,
              let children = rawChildren as? [AXUIElement] else {
            cache.dockPID = dockPID; cache.lists = []; cache.itemsByBundle = [:]; cache.generation = generation
            return
        }
        var urlToBundle: [String: String] = [:]
        for app in runningApps { urlToBundle[app.url] = app.id }
        var lists: [AXUIElement] = []
        var itemsByBundle: [String: [AXUIElement]] = [:]
        var complete = true
        for list in children {
            AXUIElementSetMessagingTimeout(list, 0.15)
            var roleValue: CFTypeRef?
            let roleError = AXUIElementCopyAttributeValue(list, kAXRoleAttribute as CFString, &roleValue)
            guard roleError == .success else { complete = false; continue }
            guard (roleValue as? String) == kAXListRole else { continue }
            lists.append(list)
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let items = itemsRef as? [AXUIElement] else {
                complete = false
                continue
            }
            for item in items {
                AXUIElementSetMessagingTimeout(item, 0.15)
                // Resolving a Dock folder as a Bundle can request access to Downloads.
                var subrole: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXSubroleAttribute as CFString, &subrole) == .success else {
                    complete = false
                    continue
                }
                guard subrole as? String == kAXApplicationDockItemSubrole else { continue }
                var urlRef: CFTypeRef?
                var bundleID: String?
                if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success {
                    let url: URL? = (urlRef as? URL) ?? (urlRef as? String).flatMap(URL.init(string:))
                    if let path = url?.standardizedFileURL.path {
                        if let cached = urlToBundle[path] {
                            bundleID = cached
                        } else if let resolved = Bundle(path: path)?.bundleIdentifier {
                            urlToBundle[path] = resolved
                            bundleID = resolved
                        }
                    }
                }
                if bundleID == nil {
                    var titleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
                       let title = titleRef as? String, !title.isEmpty {
                        bundleID = runningApps.first(where: { $0.name == title })?.id
                    }
                }
                if let bundleID, !bundleID.isEmpty {
                    itemsByBundle[bundleID, default: []].append(item)
                }
            }
        }
        cache.lists = lists
        if complete {
            cache.dockPID = dockPID
            cache.generation = generation
            cache.itemsByBundle = itemsByBundle
        } else {
            if cache.dockPID == dockPID {
                for (bundleID, items) in itemsByBundle {
                    cache.itemsByBundle[bundleID] = items
                }
            } else {
                cache.dockPID = dockPID
                cache.itemsByBundle = itemsByBundle
            }
            cache.generation = 0
        }
    }
}
