import AppKit
import TaskbarCore

struct DesktopPanelKey: Hashable {
    let display: UInt32
    let space: UInt64
}

struct DesktopPanelContent: Equatable {
    let windows: [TrackedWindow]
    let fallbackApps: [String:WindowServerApp]
    let icons: [ObjectIdentifier?]
    let style: TaskbarStyle
    let alignment: TaskbarAlignment
    let buttonWidth: Double
    let appPanelEnabled: Bool
    let showAppsLabel: Bool
    let runningAppsEnabled: Bool
    let runningAppsShowCountBadge: Bool
    let runningAppsBadgeCount: Int
    let clipboardButton: Bool
    let stickiesEnabled: Bool
    let groupByApp: Bool
    let mergeMode: AppMergeMode
    let showAppNames: Bool
    let notificationBadgesEnabled: Bool
    let badges: [String:String]
    let pinnedApps: [String]
    let displayOverrides: [String:TaskbarAppDisplayOverride]
    let autoHide: Bool
    let contrast: Bool
    let accent: CGColor
}

/// Publish verified surfaces on their own ordinary desktops before the user visits them.
@MainActor final class DesktopPanelCache {
    var panels: [DesktopPanelKey:BarPanel] = [:]
    var fullscreen: [UInt32:BarPanel] = [:]
    var contents: [DesktopPanelKey:DesktopPanelContent] = [:]
    var publicationAttempts: [DesktopPanelKey:Int] = [:]
    var desktops: [UInt32:Set<UInt64>] = [:]
    var retiring: [BarPanel] = []
    var preparation: DispatchWorkItem?
    var needsDeferredPreparation = false

    func cancelPreparation() {
        preparation?.cancel(); preparation = nil
    }
    func retire(_ panel: BarPanel) {
        if !retiring.contains(where: { $0 === panel }) { retiring.append(panel) }
    }
    func owns(_ panel: BarPanel) -> Bool {
        panels.values.contains { $0 === panel } || fullscreen.values.contains { $0 === panel }
    }
    func removeAll() {
        cancelPreparation()
        (Array(panels.values)+Array(fullscreen.values)+retiring).forEach { $0.stopPresentation() }
        panels.removeAll(); fullscreen.removeAll(); contents.removeAll()
        publicationAttempts.removeAll()
        desktops.removeAll(); retiring.removeAll()
    }
    func status() -> [[String:Any]] {
        panels.sorted { ($0.key.display,$0.key.space) < ($1.key.display,$1.key.space) }.map { key,panel in
            ["display":key.display,"space":key.space,"window":panel.windowNumber,
             "visible":panel.isVisible,"alpha":panel.alphaValue,"pending":panel.desktopArrivalPending,
             "persistent":panel.keepsDesktopSurfaceVisible,
             "targetPresented":panel.targetPresented,"fullscreen":panel.fullscreenActive,
             "ignoresMouseEvents":panel.ignoresMouseEvents,
             "buttons":panel.buttons.map { $0.accessibilityIdentifier() }]
        }
    }
}

extension TaskbarController {
    /// Keep `panels` as the active bar per display for input, preview and settings.
    /// Ordinary desktops and the explicit native-fullscreen overlay have separate
    /// windows; an overlay must never lend its all-Spaces membership to the cache.
    @discardableResult
    func selectDesktopPanel(on display: DisplayState) -> Bool {
        guard pendingSpaceTransitions[display.geometry.id] != .unknown,
              let space = activeSpace(for: display), let previous = panels[display.geometry.id] else { return false }
        let cache = desktopPanelCache
        let nativeFullscreen = nativeFullscreenSpaces[display.geometry.id] == space
        let panel: BarPanel
        if nativeFullscreen {
            if let existing = cache.fullscreen[display.geometry.id] { panel = existing }
            else {
                panel = !cache.owns(previous) && previous.renderedSpace == nil ? previous : makePanel(display: display)
                cache.fullscreen[display.geometry.id] = panel
            }
        } else {
            let key = DesktopPanelKey(display: display.geometry.id,space: space)
            if let existing = cache.panels[key] { panel = existing }
            else {
                if !cache.owns(previous) && (previous.renderedSpace == nil || previous.renderedSpace == space) {
                    panel = previous
                } else {
                    panel = makePanel(display: display)
                    panel.desktopPresentationSpace = space
                    panel.prepareDesktopChange()
                }
                cache.panels[key] = panel
            }
            panel.keepsDesktopSurfaceVisible = !settings.autoHideTaskbar
        }
        guard panel !== previous else { return false }
        let leavingFullscreen = previous.fullscreenActive && !nativeFullscreen
        previous.ignoresMouseEvents = true
        // An intentionally revealed fullscreen overlay has broad membership;
        // revoke that immediately. Ordinary bars already belong to their old
        // desktops, so their expensive retirement can follow destination drawing.
        if previous.allowsFullscreenPresentation { previous.setPresented(false,animated: false) }
        cache.retire(previous)
        panels[display.geometry.id] = panel
        // An already visible desktop bar arrives with its desktop. Replaying an
        // exit slide would hide it after it has already appeared in the swipe.
        return leavingFullscreen && !panel.hasPersistentDesktopSurface
    }

    func scheduleDesktopPreparation(delay: TimeInterval = 0.2) {
        let cache = desktopPanelCache
        cache.cancelPreparation()
        cache.needsDeferredPreparation = false
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.desktopPanelCache.preparation = nil
            guard self.canPrepareDesktopPanels() else {
                self.desktopPanelCache.needsDeferredPreparation = true
                return
            }
            if self.prepareNextDesktopPanel() { self.scheduleDesktopPreparation(delay: 0.05) }
            self.writeStatus()
        }
        cache.preparation = work
        DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: work)
    }
    func resumeDesktopPreparationIfNeeded(delay: TimeInterval = 0.05) {
        guard desktopPanelCache.needsDeferredPreparation, desktopPanelCache.preparation == nil,
              canPrepareDesktopPanels() else { return }
        desktopPanelCache.needsDeferredPreparation = false
        scheduleDesktopPreparation(delay: delay)
    }

    /// One panel per turn bounds background work and lets a new Space event
    /// cancel preparation. Existing controls are reconciled from the same live
    /// inventory/order/settings as the active bars; no second inventory is kept.
    @discardableResult
    func prepareNextDesktopPanel() -> Bool {
        let cache = desktopPanelCache
        while !cache.retiring.isEmpty {
            let panel = cache.retiring.removeFirst()
            guard !panels.values.contains(where: { $0 === panel }) else { continue }
            if cache.panels.values.contains(where: { $0 === panel }) {
                panel.parkDesktopSurface()
                panel.resetDesktopInteraction()
            } else { panel.setPresented(false,animated: false) }
            return true
        }
        // Deleted desktops and removed displays must not retain a panel that
        // WindowServer could later migrate onto another desktop.
        for (key,panel) in cache.panels where cache.desktops[key.display]?.contains(key.space) == false ||
            !displays.contains(where: { $0.geometry.id == key.display }) {
            guard !panels.values.contains(where: { $0 === panel }) else { continue }
            panel.stopPresentation(); cache.panels[key] = nil; cache.contents[key] = nil
            cache.publicationAttempts[key] = nil
            return true
        }
        for display in displays {
            for space in (cache.desktops[display.geometry.id] ?? []).sorted() {
                guard space != activeSpace(for: display) else { continue }
                let key = DesktopPanelKey(display: display.geometry.id,space: space)
                let current = taskbarWindows(on: display,space: space)
                // Empty desktops also own a persistent surface. Known custom fullscreen
                // desktops stay hidden until their next active scan classifies them.
                guard cache.panels[key]?.fullscreenActive != true else { continue }
                let fallbackApps = visibleFallbackApps(on: display,space: space)
                let pinnedApps = settings.pinnedTaskbarApps
                var badges: [String:String] = [:]
                if settings.taskbarNotificationBadges {
                    let ids = Set(current.map(\.bundleID) + pinnedApps).union(fallbackApps.keys)
                    for id in ids { badges[id] = badgeReader.badges[id] }
                }
                let snapshot = DesktopPanelContent(windows: current,
                    fallbackApps: fallbackApps,
                    icons: current.map { appIcons[TaskbarAppIdentity($0.identity)].map(ObjectIdentifier.init) },
                    style: settings.barStyle,alignment: settings.barAlignment,buttonWidth: settings.buttonWidth,
                    appPanelEnabled: settings.appPanelEnabled,
                    showAppsLabel:settings.showAppsLabel,
                    runningAppsEnabled:settings.runningAppsEnabled,
                    runningAppsShowCountBadge:settings.runningAppsShowCountBadge,
                    runningAppsBadgeCount:settings.runningAppsEnabled && settings.runningAppsShowCountBadge ? cachedRunningAppsSnapshot.badgeCount : 0,
                    clipboardButton:clipboard.options.button,
                    stickiesEnabled:settings.stickiesEnabled,
                    groupByApp: settings.groupItemsByApp,mergeMode: settings.mergeMode,showAppNames: settings.showMergedAppName,
                    notificationBadgesEnabled: settings.taskbarNotificationBadges,
                    badges: badges,
                    pinnedApps: pinnedApps,
                    displayOverrides: settings.taskbarAppDisplayOverrides,
                    autoHide: settings.autoHideTaskbar,
                    contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                    accent: NSColor.controlAccentColor.cgColor)
                let changed = cache.contents[key] != snapshot
                // AppKit can migrate a newly ordered window during its first
                // drawing transaction. A rejected publication needs another
                // attachment attempt even when its controls have not changed.
                // Bound retries for the same snapshot if the OS keeps refusing.
                let existing = cache.panels[key]
                let retry = !settings.autoHideTaskbar &&
                    existing?.targetPresented == true &&
                    (existing?.desktopArrivalPending == false || existing?.isVisible == false) &&
                    existing?.hasPersistentDesktopSurface == false &&
                    cache.publicationAttempts[key,default: 0] < 3
                guard changed || retry else { continue }
                if changed { cache.publicationAttempts[key] = 0 }
                let panel: BarPanel
                if let existing = cache.panels[key] { panel = existing }
                else {
                    // Native desktop counts bound normal use; also cap malformed
                    // or unexpectedly large private-API catalogues.
                    guard cache.panels.count < 64 else { continue }
                    panel = makePanel(display: display)
                    panel.desktopPresentationSpace = space
                    panel.prepareDesktopChange()
                    cache.panels[key] = panel
                }
                guard !panels.values.contains(where: { $0 === panel }) else { continue }
                panel.keepsDesktopSurfaceVisible = !settings.autoHideTaskbar
                if !panel.keepsDesktopSurfaceVisible && panel.isVisible { panel.prepareDesktopChange() }
                else if panel.alphaValue != 0 || !panel.desktopArrivalPending { panel.parkDesktopSurface() }
                panel.resetDesktopInteraction()
                renderPanel(panel,on: display,space: space,preparing: true)
                if panel.keepsDesktopSurfaceVisible && panel.desktopArrivalPending {
                    cache.publicationAttempts[key,default: 0] += 1
                }
                panel.warmDesktopSurface()
                cache.contents[key] = snapshot
                return true
            }
        }
        return false
    }
}
