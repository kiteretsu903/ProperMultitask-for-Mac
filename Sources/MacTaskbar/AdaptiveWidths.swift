import AppKit
import TaskbarCore

extension Settings {
    var itemWidthMode: TaskbarWidthMode {
        get { defaults.string(forKey:"itemWidthMode").flatMap(TaskbarWidthMode.init(rawValue:)) ?? .fixed }
        set { defaults.set(newValue.rawValue,forKey:"itemWidthMode"); changed?() }
    }
    var keepItemWidthsStable: Bool {
        get { defaults.object(forKey:"keepItemWidthsStable") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"keepItemWidthsStable"); changed?() }
    }
}

struct TaskbarWidthConfiguration: Equatable {
    let mode: TaskbarWidthMode
    let stable: Bool
    let maximum: Double
    let size: TaskbarSize
    let edgeIcons: Bool
    let groupByApp: Bool
    let mergeMode: AppMergeMode
    let showAppNames: Bool
    let overrides: [String:TaskbarAppDisplayOverride]
    init(_ s: Settings) {
        mode = s.itemWidthMode; stable = s.keepItemWidthsStable; maximum = s.buttonWidth
        size = s.barSize; edgeIcons = s.barStyle.edgeToEdgeAppIcons
        groupByApp = s.groupItemsByApp; mergeMode = s.mergeMode; showAppNames = s.showMergedAppName
        overrides = s.taskbarAppDisplayOverrides
    }
}

extension TaskButton {
    /// Match the SwiftUI control's measured title, icon inset and count allocation.
    static func naturalCapsuleWidth(_ text: String, count: Int = 1, notificationBadge: String? = nil, style: TaskbarStyle) -> CGFloat {
        let height = style.metrics.controlHeight/style.size.scale
        let icon = style.edgeToEdgeAppIcons ? height : height*0.9
        let countWidth = count > 1 ? TaskbarControlGeometry.countWidth(count,fontScale:style.size.textCompensation) : 0
        let notifWidth = (notificationBadge?.isEmpty == false) ? TaskbarControlGeometry.notificationWidth(notificationBadge!) : 0
        let trailingWidth: CGFloat
        if countWidth > 0 && notifWidth > 0 { trailingWidth = 18+countWidth+4+notifWidth }
        else if countWidth > 0 { trailingWidth = 18+countWidth }
        else if notifWidth > 0 { trailingWidth = 18+notifWidth }
        else { trailingWidth = 10 }
        if text.isEmpty {
            if countWidth == 0 && notifWidth == 0 { return height }
            return max(height,icon+trailingWidth)
        }
        let title = TaskbarControlGeometry.textSize(text,font:.systemFont(ofSize:12*style.size.textCompensation*style.size.scale,weight:.medium)).width
        return ceil(title/style.size.scale+4)+icon+6+trailingWidth
    }
}

extension TaskbarController {
    func adaptiveWidths(for current: [TrackedWindow]) -> (windows: [String:CGFloat]?, groups: [String:CGFloat]) {
        let activeBadges = settings.taskbarNotificationBadges ? badgeReader.badges : [:]
        let configuration = TaskbarWidthConfiguration(settings)
        if widthConfiguration != configuration {
            widthConfiguration = configuration; itemWidths.reset(); widthUpdate?.cancel(); widthUpdate = nil
        }
        let groups = Dictionary(grouping:current,by:\.bundleID).compactMapValues { members -> CGFloat? in
            let bundleID = members[0].bundleID
            let override = configuration.overrides[bundleID]
            let showName = override == .iconOnly ? false : configuration.showAppNames
            if configuration.mode == .fixed && showName { return nil }
            let title = showName ? members[0].appName : ""
            return TaskButton.naturalCapsuleWidth(title,count:members.count,notificationBadge:activeBadges[bundleID],style:settings.barStyle)
        }
        guard configuration.mode == .adaptive else { return (nil,groups) }
        let now = ProcessInfo.processInfo.systemUptime
        var widths: [String:CGFloat] = [:]
        var badgedApps: Set<String> = []
        for window in current {
            let override = configuration.overrides[window.bundleID]
            let title = override == .iconOnly ? "" : (window.title.isEmpty ? window.appName : window.title)
            let base = itemWidths.width(identity:window.token,title:title,
                measured:TaskButton.naturalCapsuleWidth(title,style:settings.barStyle),stable:configuration.stable,now:now)
            if let badge = activeBadges[window.bundleID], !badge.isEmpty, badgedApps.insert(window.bundleID).inserted {
                let badgeDelta = TaskbarControlGeometry.notificationWidth(badge)+8
                widths[window.token] = title.isEmpty
                    ? max(base,TaskButton.naturalCapsuleWidth("",notificationBadge:badge,style:settings.barStyle))
                    : base+badgeDelta
            } else {
                widths[window.token] = base
            }
        }
        armWidthUpdate(configuration: configuration)
        return (widths,groups)
    }
    private func armWidthUpdate(configuration: TaskbarWidthConfiguration) {
        widthUpdate?.cancel(); widthUpdate = nil
        guard !configuration.stable, let deadline = itemWidths.nextDeadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.widthUpdate = nil
            // Evaluate hidden-desktop entries too, so an overdue unseen title cannot spin the timer.
            _ = self.adaptiveWidths(for:self.windows)
            self.render(); self.writeStatus()
        }
        widthUpdate = work
        DispatchQueue.main.asyncAfter(deadline:.now()+max(0.01,deadline-ProcessInfo.processInfo.systemUptime),execute:work)
    }
}
