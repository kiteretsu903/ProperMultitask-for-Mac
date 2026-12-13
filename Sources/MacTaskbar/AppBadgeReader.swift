import AppKit
import ApplicationServices

@MainActor final class AppBadgeReader {
    private let queue = DispatchQueue(label:"app.mactaskbar.dock-badges",qos:.utility)
    private var inFlight = false
    private var pendingRefresh = false
    private var completions: [() -> Void] = []
    private(set) var badges: [String:String] = [:]
    var changed: (() -> Void)?

    func clear() {
        guard !badges.isEmpty else { return }
        badges = [:]
        changed?()
    }

    func refresh(completion: (() -> Void)? = nil) {
        if let completion { completions.append(completion) }
        guard AXIsProcessTrusted() else {
            let hadBadges = !badges.isEmpty
            badges = [:]
            let callbacks = completions; completions.removeAll()
            if hadBadges { changed?() }
            callbacks.forEach { $0() }
            return
        }
        if inFlight {
            pendingRefresh = true
            return
        }
        inFlight = true
        let running = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first?.processIdentifier
        let runningBundles = NSWorkspace.shared.runningApplications.compactMap { app -> (url: String, name: String, id: String)? in
            guard let id = app.bundleIdentifier, let url = app.bundleURL?.standardizedFileURL.path else { return nil }
            return (url, app.localizedName ?? "", id)
        }
        queue.async { [weak self] in
            let next = Self.readDockBadges(dockPID:running,runningApps:runningBundles)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                let didChange = self.badges != next
                self.badges = next
                let callbacks = self.completions
                let shouldRunAgain = self.pendingRefresh
                self.completions.removeAll()
                self.pendingRefresh = false
                if didChange { self.changed?() }
                callbacks.forEach { $0() }
                if shouldRunAgain { self.refresh() }
            }
        }
    }

    nonisolated private static func readDockBadges(dockPID: pid_t?, runningApps: [(url: String, name: String, id: String)]) -> [String:String] {
        guard let dockPID else { return [:] }
        let dock = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(dock,0.15)
        var rawChildren: CFTypeRef?
        guard AXUIElementCopyAttributeValue(dock,kAXChildrenAttribute as CFString,&rawChildren) == .success,
              let lists = rawChildren as? [AXUIElement] else { return [:] }
        var urlToBundle: [String:String] = [:]
        for app in runningApps { urlToBundle[app.url] = app.id }
        var result: [String:String] = [:]
        for list in lists {
            var roleValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(list,kAXRoleAttribute as CFString,&roleValue) == .success,
                  (roleValue as? String) == kAXListRole else { continue }
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(list,kAXChildrenAttribute as CFString,&itemsRef) == .success,
                  let items = itemsRef as? [AXUIElement] else { continue }
            for item in items {
                var statusRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item,"AXStatusLabel" as CFString,&statusRef) == .success,
                      let rawLabel = statusRef as? String else { continue }
                let label = rawLabel.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !label.isEmpty else { continue }
                var urlRef: CFTypeRef?
                var bundleID: String?
                if AXUIElementCopyAttributeValue(item,kAXURLAttribute as CFString,&urlRef) == .success {
                    let url: URL? = (urlRef as? URL) ?? (urlRef as? String).flatMap(URL.init(string:))
                    if let path = url?.standardizedFileURL.path {
                        if let cached = urlToBundle[path] {
                            bundleID = cached
                        } else if let resolved = Bundle(path:path)?.bundleIdentifier {
                            urlToBundle[path] = resolved
                            bundleID = resolved
                        }
                    }
                }
                if bundleID == nil {
                    var titleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item,kAXTitleAttribute as CFString,&titleRef) == .success,
                       let title = titleRef as? String, !title.isEmpty {
                        bundleID = runningApps.first(where:{ $0.name == title })?.id
                    }
                }
                if let bundleID, !bundleID.isEmpty {
                    result[bundleID] = label
                }
            }
        }
        return result
    }
}
