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
    init(_ s: Settings) {
        mode = s.itemWidthMode; stable = s.keepItemWidthsStable; maximum = s.buttonWidth
        size = s.barSize; edgeIcons = s.edgeToEdgeAppIcons
        groupByApp = s.groupItemsByApp; mergeMode = s.mergeMode; showAppNames = s.showMergedAppName
    }
}

extension TaskButton {
    /// Match ControlSurface's text cell, icon inset, selection dot and count allocation.
    static func naturalCapsuleWidth(_ text: String, count: Int = 1, style: TaskbarStyle) -> CGFloat {
        let height = style.metrics.controlHeight/style.size.scale
        let icon = style.edgeToEdgeAppIcons ? height : height*0.9
        let countWidth = count > 1 ? WindowCountView.width(for:count,fontScale:style.size.textCompensation) : 0
        // Compact merged items still draw the foreground dot between their
        // icon and badge, including when a singleton has no count badge.
        if text.isEmpty { return max(height,icon+(count > 1 ? 32+countWidth : 28)) }
        let label = NSTextField(labelWithString:text)
        label.font = .systemFont(ofSize:12*style.size.textCompensation,weight:.medium)
        return ceil(label.cell!.cellSize.width)+icon+6+(count > 1 ? 32+countWidth : 28)
    }
}

extension TaskbarController {
    func adaptiveWidths(for current: [TrackedWindow]) -> (windows: [String:CGFloat]?, groups: [String:CGFloat]) {
        let configuration = TaskbarWidthConfiguration(settings)
        if widthConfiguration != configuration {
            widthConfiguration = configuration; itemWidths.reset(); widthUpdate?.cancel(); widthUpdate = nil
        }
        guard configuration.mode == .adaptive else { return (nil,[:]) }
        let now = itemWidthClock()
        var widths: [String:CGFloat] = [:]
        for window in current {
            let title = window.title.isEmpty ? window.appName : window.title
            widths[window.token] = itemWidths.width(identity:window.token,title:title,
                measured:TaskButton.naturalCapsuleWidth(title,style:settings.style),stable:configuration.stable,now:now)
        }
        let groups = Dictionary(grouping:current,by:\.bundleID).mapValues { members -> CGFloat in
            let title = configuration.showAppNames ? members[0].appName : ""
            return TaskButton.naturalCapsuleWidth(title,count:members.count,style:settings.style)
        }
        armWidthUpdate()
        return (widths,groups)
    }
    func armWidthUpdate() {
        widthUpdate?.cancel(); widthUpdate = nil
        guard settings.itemWidthMode == .adaptive, !settings.keepItemWidthsStable, let deadline = itemWidths.nextDeadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.widthUpdate = nil
            // Evaluate hidden-desktop entries too, so an overdue unseen title cannot spin the timer.
            _ = self.adaptiveWidths(for:self.windows)
            self.render(); self.writeStatus()
        }
        widthUpdate = work
        DispatchQueue.main.asyncAfter(deadline:.now()+max(0.01,deadline-itemWidthClock()),execute:work)
    }
}
