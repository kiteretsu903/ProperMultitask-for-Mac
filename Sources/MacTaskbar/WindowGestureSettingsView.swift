import AppKit
import SwiftUI
import TaskbarCore

@MainActor struct WindowGestureSettingsSection: View {
    @ObservedObject var model: SettingsPanelModel
    @State private var hoveredDirection: WindowGestureDirection?

    private var wg: WindowGlobalGesture { model.controller.windowGesture }
    private var config: WindowGestureSettings { model.settings.windowGestureSettings }
    private var supportsMacOSTiling: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { model.settings.windowGestureSettings.enabled },
            set: { enabled in
                var updated = model.settings.windowGestureSettings
                if enabled && !updated.enabled {
                    let occupied = ShelfGestureSystemSettings.read().occupiedSwipeFingers
                    updated.fingers = WindowGlobalGesture.smartDefaultFingers(occupied: occupied)
                }
                updated.enabled = enabled
                model.settings.windowGestureSettings = updated
                model.refresh()
            }
        )
    }

    private var snapModeBinding: Binding<WindowGestureSnapMode> {
        Binding(
            get: { model.settings.windowGestureSettings.snapMode },
            set: { mode in
                var updated = model.settings.windowGestureSettings
                updated.snapMode = mode
                model.settings.windowGestureSettings = updated
                model.refresh()
            }
        )
    }

    private var fingersBinding: Binding<Int> {
        Binding(
            get: { model.settings.windowGestureSettings.fingers },
            set: { fingers in
                var updated = model.settings.windowGestureSettings
                updated.fingers = fingers
                model.settings.windowGestureSettings = updated
                model.refresh()
            }
        )
    }

    private var sensitivityBinding: Binding<WindowGestureSensitivity> {
        Binding(
            get: { model.settings.windowGestureSettings.sensitivity },
            set: { sensitivity in
                var updated = model.settings.windowGestureSettings
                updated.sensitivity = sensitivity
                model.settings.windowGestureSettings = updated
                model.refresh()
            }
        )
    }

    private func actionBinding(for direction: WindowGestureDirection) -> Binding<WindowGestureAction> {
        Binding(
            get: { model.settings.windowGestureSettings[direction] },
            set: { action in
                var updated = model.settings.windowGestureSettings
                updated[direction] = action
                model.settings.windowGestureSettings = updated
                model.refresh()
            }
        )
    }

    var body: some View {
        Section {
            Toggle(L10n.tr("Window swipe gestures"), isOn: enabledBinding)
                .toggleStyle(.switch)
                .accessibilityIdentifier("window-gesture-enabled")

            switch model.windowGestureFeedback {
            case .none:
                EmptyView()
            case .note(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("window-gesture-status")
            case .warning(let message):
                warningBanner(message: message)
            }

            WindowGestureStageView(
                settings: config,
                resolvedEngine: wg.resolvedEngine,
                hoveredDirection: hoveredDirection
            )
            .opacity(config.enabled ? 1 : 0.78)
            .accessibilityIdentifier("window-gesture-example")

            Group {
                Picker(L10n.tr("Snap with"), selection: snapModeBinding) {
                    ForEach(WindowGestureSnapMode.availableModes(supportsMacOSTiling: supportsMacOSTiling), id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("window-gesture-snap-mode")

                VStack(alignment: .leading, spacing: 6) {
                    Text(wg.engineSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if wg.resolvedEngine == .rectangle,
                       !model.settings.appPanelOnlyMode,
                       model.settings.keepTaskbarSpaceClear,
                       !model.settings.autoHideTaskbar,
                       model.controller.rectangle.installed,
                       !model.controller.rectangle.enabled {
                        Button(L10n.tr("Match Taskbar Bottom Gap…")) {
                            model.owner?.navigation.select(.advanced)
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("window-gesture-rectangle-gap-shortcut")
                    }
                }

                if model.controller.rectangle.supportsLayoutHelper, wg.resolvedEngine == .rectangle || !model.rectangleLayoutHelperError.isEmpty || model.rectangleRestarting {
                    VStack(alignment: .leading, spacing: 6) {
                        if wg.resolvedEngine == .rectangle {
                            Toggle(L10n.tr("Trigger Rectangle's Layout Helper"), isOn: model.rectangleLayoutHelperUrl)
                                .toggleStyle(.switch)
                                .disabled(!model.rectangleLayoutHelperAvailable)
                                .accessibilityIdentifier("window-gesture-rectangle-layout-helper")
                        }

                        if !model.rectangleLayoutHelperError.isEmpty {
                            HStack(spacing: 8) {
                                Text(model.rectangleLayoutHelperError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("window-gesture-rectangle-layout-helper-error")
                                if model.controller.rectangle.installed && model.controller.rectangle.running == nil {
                                    Button(L10n.tr("Open Rectangle")) {
                                        model.controller.launchRectangleInBackground()
                                        model.refresh()
                                    }
                                    .controlSize(.small)
                                    .accessibilityIdentifier("window-gesture-rectangle-reopen")
                                }
                            }
                        } else if model.rectangleRestarting {
                            Text(L10n.tr("Restarting Rectangle…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if wg.resolvedEngine == .rectangle && model.rectangleLayoutHelperNeedsMaster {
                            Text(L10n.tr("Turn on Layout Helper in Rectangle Settings first."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("window-gesture-rectangle-layout-helper-hint")
                        }

                        if wg.resolvedEngine == .rectangle && model.rectangleLayoutHelperRestartAvailable {
                            HStack(spacing: 8) {
                                Text(L10n.tr("Restart Rectangle to apply."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button(L10n.tr("Restart Rectangle")) {
                                    model.restartRectangleNow()
                                }
                                .controlSize(.small)
                                .accessibilityIdentifier("window-gesture-rectangle-restart")
                            }
                        }
                    }
                }

                Picker(L10n.tr("Fingers"), selection: fingersBinding) {
                    Text(L10n.tr("Three fingers")).tag(3)
                    Text(L10n.tr("Four fingers")).tag(4)
                }
                .accessibilityIdentifier("window-gesture-fingers")

                Picker(L10n.tr("Sensitivity"), selection: sensitivityBinding) {
                    ForEach(WindowGestureSensitivity.allCases, id: \.self) { sensitivity in
                        Text(sensitivity.title).tag(sensitivity)
                    }
                }
                .accessibilityIdentifier("window-gesture-sensitivity")

                ForEach(WindowGestureDirection.allCases, id: \.self) { direction in
                    directionRow(direction)
                }
            }
            .disabled(!config.enabled)

            Text(L10n.tr("Applies to the window under the pointer when the gesture starts."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(L10n.tr("Window Swipes")).font(.headline)
        }
    }

    private func directionRow(_ direction: WindowGestureDirection) -> some View {
        let action = config[direction]
        let rectangleActive = wg.resolvedEngine == .rectangle
        let title = (action.requiresRectangle && !rectangleActive)
            ? L10n.fmt("%@ (Requires Rectangle)", action.title)
            : action.title
        let choice = WindowGestureChoiceButton(
            selection: actionBinding(for: direction),
            entries: actionEntries(rectangleActive: rectangleActive),
            title: title,
            label: direction.title
        )
        return HStack(spacing: 8) {
            Image(systemName: direction.symbol)
                .foregroundStyle(hoveredDirection == direction ? Color.accentColor : .secondary)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(direction.title)
            Spacer(minLength: 12)
            choice
                .frame(width: choice.preferredWidth, height: 24)
                .accessibilityIdentifier("window-gesture-action-" + direction.rawValue)
        }
        .frame(minHeight: 26)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredDirection = direction
            } else if hoveredDirection == direction {
                hoveredDirection = nil
            }
        }
    }

    private func warningBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                if wg.systemConflict {
                    Text(L10n.tr("Conflict with system gestures detected"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                Text(message)
                    .font(.caption)
                    .foregroundStyle(wg.systemConflict ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("window-gesture-status")

                HStack(spacing: 8) {
                    if wg.awaitingPermission {
                        Button(L10n.fmt("Open %@ Settings", WindowControlPermission.name)) {
                            model.controller.permissionGuide.begin(.windows)
                        }
                        .accessibilityIdentifier("window-gesture-permission")
                    }
                    if wg.systemConflict {
                        Button(L10n.tr("Open Trackpad Settings")) {
                            SettingsWindow.openTrackpadSettings()
                        }
                        .accessibilityIdentifier("window-gesture-trackpad-settings")
                    }
                    if wg.needsRectangleLaunch {
                        Button(L10n.tr("Open Rectangle")) {
                            model.controller.launchRectangleInBackground()
                        }
                        .accessibilityIdentifier("window-gesture-open-rectangle")
                    }
                    if model.controller.windowGestureNeedsRecovery || (model.controller.canRetryWindowGesture && wg.captureFailed) {
                        Button(L10n.tr("Reconnect Gestures")) {
                            model.controller.retryWindowGesture()
                            model.refresh()
                        }
                        .accessibilityIdentifier("window-gesture-retry")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func actionEntries(rectangleActive: Bool) -> [WindowGestureChoiceEntry] {
        var entries = WindowGestureAction.universal.map {
            WindowGestureChoiceEntry.option($0.title, $0, enabled: true)
        }
        entries += [.separator, .option(WindowGestureAction.none.title, .none, enabled: true)]

        var moreChildren: [WindowGestureChoiceEntry] = []
        if !rectangleActive {
            moreChildren.append(.header(L10n.tr("Start Rectangle to enable")))
            moreChildren.append(.separator)
        }
        for category in WindowGestureActionCategory.allCases {
            let actions = WindowGestureAction.rectangleActions(in: category)
            guard !actions.isEmpty else { continue }
            moreChildren.append(.submenu(
                category.title,
                actions.map { .option($0.title, $0, enabled: rectangleActive) }
            ))
        }
        entries.append(.separator)
        entries.append(.submenu(L10n.tr("More (Rectangle)"), moreChildren))
        return entries
    }
}

private enum WindowGestureChoiceEntry {
    case option(String, WindowGestureAction, enabled: Bool)
    case header(String)
    case separator
    case submenu(String, [WindowGestureChoiceEntry])
}

private struct WindowGestureChoiceButton: NSViewRepresentable {
    @Binding var selection: WindowGestureAction
    let entries: [WindowGestureChoiceEntry]
    let title: String
    let label: String
    @Environment(\.isEnabled) private var isEnabled

    var preferredWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return min(260, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 44)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.bezelStyle = .rounded
        button.alignment = .right
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (button.cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        let menu = NSMenu()
        menu.autoenablesItems = false
        let heading = WindowGestureChoiceMenuItem(title: title, action: nil, keyEquivalent: "")
        heading.isHidden = true
        menu.addItem(heading)
        populate(menu, entries: entries, coordinator: context.coordinator)
        button.menu = menu
        button.selectItem(at: 0)
        button.isEnabled = isEnabled
        button.toolTip = title
        button.setAccessibilityLabel(label)
    }

    private func populate(_ menu: NSMenu, entries: [WindowGestureChoiceEntry], coordinator: Coordinator) {
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .header(let text):
                let item = WindowGestureChoiceMenuItem(title: text, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            case let .option(title, actionValue, enabled):
                let item = WindowGestureChoiceMenuItem(title: title, action: #selector(Coordinator.choose(_:)), keyEquivalent: "")
                item.target = coordinator
                item.representedObject = actionValue.rawValue
                item.isEnabled = enabled
                item.state = actionValue == selection ? .on : .off
                menu.addItem(item)
            case let .submenu(title, children):
                let item = WindowGestureChoiceMenuItem(title: title, action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: title)
                submenu.autoenablesItems = false
                populate(submenu, entries: children, coordinator: coordinator)
                item.submenu = submenu
                menu.addItem(item)
            }
        }
    }

    final class Coordinator: NSObject {
        var parent: WindowGestureChoiceButton
        init(_ parent: WindowGestureChoiceButton) { self.parent = parent }
        @objc func choose(_ item: NSMenuItem) {
            guard let raw = item.representedObject as? String,
                  let action = WindowGestureAction(rawValue: raw) else { return }
            parent.selection = action
        }
    }
}

private final class WindowGestureChoiceMenuItem: NSMenuItem {
    override class var usesUserKeyEquivalents: Bool {
        get { false }
        set {}
    }
    override var keyEquivalent: String {
        get { "" }
        set {}
    }
    override var userKeyEquivalent: String { "" }
    override var keyEquivalentModifierMask: NSEvent.ModifierFlags {
        get { [] }
        set {}
    }
}

private struct WindowGestureStageKey: Equatable {
    let enabled: Bool
    let fingers: Int
    let engine: WindowSnapResolvedEngine
    let up: WindowGestureAction
    let down: WindowGestureAction
    let left: WindowGestureAction
    let right: WindowGestureAction
    let hovered: WindowGestureDirection?
    let reduceMotion: Bool
}

private struct WindowGestureStageView: View {
    let settings: WindowGestureSettings
    let resolvedEngine: WindowSnapResolvedEngine
    let hoveredDirection: WindowGestureDirection?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private static let restingFrame = CGRect(x: 0.24, y: 0.19, width: 0.52, height: 0.58)
    @State private var windowFrame = restingFrame
    @State private var windowOpacity = 1.0
    @State private var contactOffset = CGSize.zero
    @State private var contactOpacity = 0.0
    @State private var activeStep: (direction: WindowGestureDirection, action: WindowGestureAction)?

    private var animationKey: WindowGestureStageKey {
        WindowGestureStageKey(
            enabled: settings.enabled,
            fingers: settings.fingers,
            engine: resolvedEngine,
            up: settings.up,
            down: settings.down,
            left: settings.left,
            right: settings.right,
            hovered: hoveredDirection,
            reduceMotion: reduceMotion
        )
    }

    private var fingerContacts: [(CGFloat, CGFloat, CGFloat)] {
        if settings.fingers == 3 {
            return [(0, 8, 9.5), (18, 0, 10), (36, 5, 9.5)]
        }
        return [(0, 10, 9), (16, 1, 9.5), (33, 4, 9.5), (49, 17, 8.5)]
    }

    var body: some View {
        VStack(spacing: 8) {
            desktop
                .frame(width: 304, height: 190)

            stageCaption
                .frame(height: 18)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .task(id: animationKey) { await demonstrate() }
    }

    private var desktop: some View {
        GeometryReader { geometry in
            let dark = colorScheme == .dark
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(
                        colors: dark
                            ? [Color(red: 0.17, green: 0.21, blue: 0.30), Color(red: 0.16, green: 0.25, blue: 0.25)]
                            : [Color(red: 0.85, green: 0.89, blue: 0.96), Color(red: 0.79, green: 0.88, blue: 0.86)],
                        startPoint: .topTrailing, endPoint: .bottomLeading
                    ))

                menuBar

                exampleWindow
                    .frame(
                        width: max(0, geometry.size.width * windowFrame.width),
                        height: max(0, geometry.size.height * windowFrame.height)
                    )
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.primary.opacity(dark ? 0.22 : 0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(dark ? 0.35 : 0.14), radius: 6, y: 2)
                    .overlay(alignment: .center) {
                        pointerCursor
                            .opacity(windowOpacity > 0.2 ? 0.92 : 0)
                    }
                    .opacity(windowOpacity)
                    .offset(
                        x: geometry.size.width * windowFrame.minX,
                        y: geometry.size.height * windowFrame.minY
                    )

                touchOverlay
                    .position(
                        x: geometry.size.width * 0.50 + contactOffset.width,
                        y: geometry.size.height * 0.48 + contactOffset.height
                    )
                    .opacity(contactOpacity)

                miniTaskbar(dark: dark)
                    .position(x: geometry.size.width / 2, y: geometry.size.height - 13)
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(.primary.opacity(dark ? 0.18 : 0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(dark ? 0.25 : 0.08), radius: 5, y: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var menuBar: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(.primary.opacity(0.45))
                .frame(width: 4, height: 4)
            Capsule()
                .fill(.primary.opacity(0.32))
                .frame(width: 14, height: 3)
            Capsule()
                .fill(.primary.opacity(0.18))
                .frame(width: 11, height: 3)
            Capsule()
                .fill(.primary.opacity(0.18))
                .frame(width: 13, height: 3)
            Spacer()
            Capsule()
                .fill(.primary.opacity(0.25))
                .frame(width: 22, height: 3)
        }
        .padding(.horizontal, 8)
        .frame(height: 12)
        .background(.ultraThinMaterial)
    }

    private func miniTaskbar(dark: Bool) -> some View {
        let activeWindowHighlight = windowOpacity > 0.2
        return HStack(spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 6, weight: .semibold))
                    .foregroundStyle(.secondary)
                Capsule()
                    .fill(.secondary.opacity(0.45))
                    .frame(width: 9, height: 3)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.primary.opacity(0.06), in: Capsule())

            Rectangle()
                .fill(.primary.opacity(0.14))
                .frame(width: 0.75, height: 8)

            taskbarCapsule(width: 26, tint: .blue, active: false)
            taskbarCapsule(width: 30, tint: .accentColor, active: activeWindowHighlight)
            taskbarCapsule(width: 24, tint: .green, active: false)
        }
        .padding(.horizontal, 6)
        .frame(height: 15)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.primary.opacity(dark ? 0.18 : 0.10), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
    }

    private func taskbarCapsule(width: CGFloat, tint: Color, active: Bool) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(tint.opacity(active ? 0.90 : 0.45))
                .frame(width: 5, height: 5)
            Capsule()
                .fill(.primary.opacity(active ? 0.55 : 0.22))
                .frame(width: width - 13, height: 2.5)
        }
        .padding(.horizontal, 3.5)
        .frame(height: 10)
        .background(
            Capsule().fill(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05))
        )
        .overlay(
            Capsule().strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 0.5)
        )
    }

    private var pointerCursor: some View {
        Image(systemName: "cursorarrow")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.primary)
            .background(
                Image(systemName: "cursorarrow")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            )
            .offset(x: 4, y: 6)
    }

    private var touchOverlay: some View {
        let contacts = fingerContacts
        let width: CGFloat = settings.fingers == 3 ? 46 : 58
        let height: CGFloat = settings.fingers == 3 ? 20 : 27
        return ZStack(alignment: .topLeading) {
            ForEach(contacts.indices, id: \.self) { index in
                let contact = contacts[index]
                Circle()
                    .fill(.primary.opacity(colorScheme == .dark ? 0.72 : 0.58))
                    .overlay(
                        Circle()
                            .strokeBorder(Color(nsColor: .windowBackgroundColor).opacity(0.85), lineWidth: 0.8)
                    )
                    .frame(width: contact.2, height: contact.2)
                    .offset(x: contact.0, y: contact.1)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
        .accessibilityHidden(true)
    }

    private var exampleWindow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 4.5, height: 4.5)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 4.5, height: 4.5)
                Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 4.5, height: 4.5)
                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .frame(height: 13)
            .background(.primary.opacity(0.03))
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(.primary.opacity(0.04))
                        .frame(width: max(0, geometry.size.width * 0.24))
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(0..<4, id: \.self) { index in
                            Capsule()
                                .fill(index == 0 ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.16))
                                .frame(width: max(0, geometry.size.width * (index == 0 ? 0.36 : 0.54)), height: 3.5)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 3)
                }
            }
            .padding(7)
        }
        .clipped()
    }

    private var stageCaption: some View {
        HStack(spacing: 6) {
            if let activeStep {
                Image(systemName: activeStep.direction.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                let suffix = activeStep.action.isExecutable(with: resolvedEngine) || activeStep.action == .none
                    ? activeStep.action.title
                    : L10n.fmt("%@ (Requires Rectangle)", activeStep.action.title)
                Text(L10n.fmt("%1$@: %2$@", activeStep.direction.title, suffix))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(
                    settings.fingers == 3
                        ? L10n.tr("Three-finger swipe over any window to arrange it")
                        : L10n.tr("Four-finger swipe over any window to arrange it")
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background(.primary.opacity(0.04), in: Capsule())
    }

    private var accessibilitySummary: String {
        let mapped = WindowGestureDirection.allCases
            .map { L10n.fmt("%1$@: %2$@", $0.title, settings[$0].title) }
            .joined(separator: ", ")
        return settings.fingers == 3
            ? L10n.fmt("Three-finger window swipe preview. %@", mapped)
            : L10n.fmt("Four-finger window swipe preview. %@", mapped)
    }

    private func stepOrder() -> [(direction: WindowGestureDirection, action: WindowGestureAction)] {
        if let hovered = hoveredDirection {
            return [(hovered, settings[hovered])]
        }
        let candidates: [WindowGestureDirection] = [.left, .right, .up, .down]
        let executable = candidates.compactMap { dir -> (WindowGestureDirection, WindowGestureAction)? in
            let action = settings[dir]
            return action.isExecutable(with: resolvedEngine) ? (dir, action) : nil
        }
        if !executable.isEmpty { return executable }
        return candidates.compactMap { dir in
            let action = settings[dir]
            return action == .none ? nil : (dir, action)
        }
    }

    private func swipeOffset(for direction: WindowGestureDirection) -> CGSize {
        switch direction {
        case .left: return CGSize(width: -26, height: 0)
        case .right: return CGSize(width: 26, height: 0)
        case .up: return CGSize(width: 0, height: -20)
        case .down: return CGSize(width: 0, height: 20)
        }
    }

    private func placement(for action: WindowGestureAction) -> (frame: CGRect, opacity: Double) {
        let workX = 0.025, workY = 0.09, workW = 0.95, workH = 0.77
        let gap = 0.014
        func tile(_ rx: Double, _ ry: Double, _ rw: Double, _ rh: Double) -> (CGRect, Double) {
            (
                CGRect(
                    x: workX + workW * rx + (rx > 0 ? gap * 0.5 : 0),
                    y: workY + workH * ry + (ry > 0 ? gap * 0.5 : 0),
                    width: workW * rw - (rw < 1 ? gap * 0.5 : 0),
                    height: workH * rh - (rh < 1 ? gap * 0.5 : 0)
                ),
                1.0
            )
        }

        switch action {
        case .none, .restore, .cycleStackedWindows, .cycleStackedWindowsBackward:
            return (Self.restingFrame, 1.0)
        case .minimize:
            return (CGRect(x: 0.48, y: 0.89, width: 0.04, height: 0.04), 0.0)
        case .nextDisplay, .displayTwo, .displayFour, .displaySix, .displayEight:
            return (CGRect(x: 1.04, y: 0.16, width: 0.48, height: 0.62), 0.0)
        case .previousDisplay, .displayOne, .displayThree, .displayFive, .displaySeven, .displayNine:
            return (CGRect(x: -0.52, y: 0.16, width: 0.48, height: 0.62), 0.0)
        case .maximize:
            return tile(0, 0, 1, 1)
        case .almostMaximize:
            return (CGRect(x: 0.06, y: 0.11, width: 0.88, height: 0.73), 1.0)
        case .maximizeHeight:
            return (CGRect(x: 0.24, y: workY, width: 0.52, height: workH), 1.0)
        case .leftHalf:
            return tile(0, 0, 0.5, 1)
        case .rightHalf:
            return tile(0.5, 0, 0.5, 1)
        case .topHalf:
            return tile(0, 0, 1, 0.5)
        case .bottomHalf:
            return tile(0, 0.5, 1, 0.5)
        case .centerHalf:
            return tile(0.25, 0, 0.5, 1)
        case .center, .centerProminently:
            return (CGRect(x: 0.21, y: 0.16, width: 0.58, height: 0.64), 1.0)
        case .topLeft:
            return tile(0, 0, 0.5, 0.5)
        case .topRight:
            return tile(0.5, 0, 0.5, 0.5)
        case .bottomLeft:
            return tile(0, 0.5, 0.5, 0.5)
        case .bottomRight:
            return tile(0.5, 0.5, 0.5, 0.5)
        case .firstThird, .firstVerticalSixth:
            return tile(0, 0, 1.0 / 3.0, 1)
        case .centerThird:
            return tile(1.0 / 3.0, 0, 1.0 / 3.0, 1)
        case .lastThird:
            return tile(2.0 / 3.0, 0, 1.0 / 3.0, 1)
        case .firstTwoThirds:
            return tile(0, 0, 2.0 / 3.0, 1)
        case .centerTwoThirds:
            return tile(1.0 / 6.0, 0, 2.0 / 3.0, 1)
        case .lastTwoThirds:
            return tile(1.0 / 3.0, 0, 2.0 / 3.0, 1)
        case .topVerticalThird:
            return tile(0, 0, 1, 1.0 / 3.0)
        case .middleVerticalThird:
            return tile(0, 1.0 / 3.0, 1, 1.0 / 3.0)
        case .bottomVerticalThird:
            return tile(0, 2.0 / 3.0, 1, 1.0 / 3.0)
        case .topVerticalTwoThirds:
            return tile(0, 0, 1, 2.0 / 3.0)
        case .bottomVerticalTwoThirds:
            return tile(0, 1.0 / 3.0, 1, 2.0 / 3.0)
        case .topLeftThird, .topLeftSixth, .topLeftNinth, .topLeftTwelfth, .topLeftSixteenth, .topLeftEighth:
            return tile(0, 0, 1.0 / 3.0, 0.5)
        case .topRightThird, .topRightSixth, .topRightNinth, .topRightTwelfth, .topRightSixteenth, .topRightEighth:
            return tile(2.0 / 3.0, 0, 1.0 / 3.0, 0.5)
        case .bottomLeftThird, .bottomLeftSixth, .bottomLeftNinth, .bottomLeftTwelfth, .bottomLeftSixteenth, .bottomLeftEighth:
            return tile(0, 0.5, 1.0 / 3.0, 0.5)
        case .bottomRightThird, .bottomRightSixth, .bottomRightNinth, .bottomRightTwelfth, .bottomRightSixteenth, .bottomRightEighth:
            return tile(2.0 / 3.0, 0.5, 1.0 / 3.0, 0.5)
        case .firstFourth, .firstVerticalEighth:
            return tile(0, 0, 0.25, 1)
        case .secondFourth, .secondVerticalSixth, .secondVerticalEighth:
            return tile(0.25, 0, 0.25, 1)
        case .thirdFourth, .thirdVerticalSixth, .thirdVerticalEighth, .fourthVerticalSixth, .fourthVerticalEighth, .fifthVerticalSixth, .fifthVerticalEighth, .sixthVerticalEighth, .seventhVerticalEighth:
            return tile(0.5, 0, 0.25, 1)
        case .lastFourth, .lastVerticalSixth, .lastVerticalEighth:
            return tile(0.75, 0, 0.25, 1)
        case .firstThreeFourths:
            return tile(0, 0, 0.75, 1)
        case .centerThreeFourths:
            return tile(0.125, 0, 0.75, 1)
        case .lastThreeFourths:
            return tile(0.25, 0, 0.75, 1)
        case .topCenterSixth, .topCenterNinth, .topCenterLeftTwelfth, .topCenterRightTwelfth,
             .topCenterLeftSixteenth, .topCenterRightSixteenth, .topCenterLeftEighth, .topCenterRightEighth:
            return tile(1.0 / 3.0, 0, 1.0 / 3.0, 0.5)
        case .bottomCenterSixth, .bottomCenterNinth, .bottomCenterLeftTwelfth, .bottomCenterRightTwelfth,
             .bottomCenterLeftSixteenth, .bottomCenterRightSixteenth, .bottomCenterLeftEighth, .bottomCenterRightEighth:
            return tile(1.0 / 3.0, 0.5, 1.0 / 3.0, 0.5)
        case .middleLeftNinth, .middleLeftTwelfth, .upperMiddleLeftSixteenth, .lowerMiddleLeftSixteenth:
            return tile(0, 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0)
        case .middleCenterNinth, .middleCenterLeftTwelfth, .middleCenterRightTwelfth,
             .upperMiddleCenterLeftSixteenth, .upperMiddleCenterRightSixteenth,
             .lowerMiddleCenterLeftSixteenth, .lowerMiddleCenterRightSixteenth:
            return tile(1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0)
        case .middleRightNinth, .middleRightTwelfth, .upperMiddleRightSixteenth, .lowerMiddleRightSixteenth:
            return tile(2.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0)
        case .larger, .largerWidth, .largerHeight, .doubleWidthLeft, .doubleWidthRight, .doubleHeightUp, .doubleHeightDown:
            return (CGRect(x: 0.14, y: 0.12, width: 0.72, height: 0.71), 1.0)
        case .smaller, .smallerWidth, .smallerHeight, .halveWidthLeft, .halveWidthRight, .halveHeightUp, .halveHeightDown, .specified:
            return (CGRect(x: 0.30, y: 0.24, width: 0.40, height: 0.48), 1.0)
        case .moveLeft:
            return (CGRect(x: 0.04, y: 0.19, width: 0.52, height: 0.58), 1.0)
        case .moveRight:
            return (CGRect(x: 0.44, y: 0.19, width: 0.52, height: 0.58), 1.0)
        case .moveUp:
            return (CGRect(x: 0.24, y: 0.09, width: 0.52, height: 0.58), 1.0)
        case .moveDown:
            return (CGRect(x: 0.24, y: 0.28, width: 0.52, height: 0.58), 1.0)
        }
    }

    @MainActor private func demonstrate() async {
        windowFrame = Self.restingFrame
        windowOpacity = 1.0
        contactOffset = .zero
        contactOpacity = 0.0
        activeStep = nil

        let steps = stepOrder()
        guard settings.enabled, !steps.isEmpty else { return }

        if reduceMotion {
            if let hovered = hoveredDirection {
                let target = placement(for: settings[hovered])
                windowFrame = target.frame
                windowOpacity = max(0.35, target.opacity)
                activeStep = (hovered, settings[hovered])
            }
            return
        }

        do {
            try await Task.sleep(for: .milliseconds(hoveredDirection == nil ? 280 : 100))
            while !Task.isCancelled {
                for step in steps {
                    if windowOpacity < 0.5 || !settings[step.direction].isExecutable(with: resolvedEngine) {
                        withAnimation(.easeOut(duration: 0.28)) {
                            windowFrame = Self.restingFrame
                            windowOpacity = 1.0
                        }
                        try await Task.sleep(for: .milliseconds(320))
                    } else if hoveredDirection != nil || step.action == .restore {
                        // Start hover demos and Restore previews from an unambiguous non-resting offset.
                        let preFrame = step.action == .restore ? placement(for: .maximize).frame : Self.restingFrame
                        withAnimation(.easeOut(duration: 0.22)) {
                            windowFrame = preFrame
                            windowOpacity = 1.0
                        }
                        try await Task.sleep(for: .milliseconds(250))
                    }

                    activeStep = step
                    contactOffset = .zero
                    contactOpacity = 0.0
                    withAnimation(.easeOut(duration: 0.20)) {
                        contactOpacity = 0.95
                    }
                    try await Task.sleep(for: .milliseconds(220))

                    withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.56)) {
                        contactOffset = swipeOffset(for: step.direction)
                    }
                    try await Task.sleep(for: .milliseconds(140))

                    let target = placement(for: step.action)
                    withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.56)) {
                        windowFrame = target.frame
                        windowOpacity = target.opacity
                    }
                    try await Task.sleep(for: .milliseconds(420))

                    withAnimation(.easeOut(duration: 0.22)) {
                        contactOpacity = 0.0
                    }
                    try await Task.sleep(for: .milliseconds(hoveredDirection == nil ? 880 : 620))
                }
            }
        } catch {}
    }
}
