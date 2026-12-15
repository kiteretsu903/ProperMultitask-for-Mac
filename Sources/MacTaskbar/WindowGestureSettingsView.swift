import AppKit
import SwiftUI
import TaskbarCore

@MainActor struct WindowGestureSettingsSection: View {
    @ObservedObject var model: SettingsPanelModel
    @State private var showingExample = false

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

    private var showsWarning: Bool {
        config.enabled && (wg.needsAttention || (wg.status != "Ready" && wg.status != "Off"))
    }

    var body: some View {
        Section {
            Toggle("Trackpad gestures", isOn: enabledBinding)
                .toggleStyle(.switch)
                .accessibilityIdentifier("window-gesture-enabled")

            if showsWarning {
                warningBanner
            }

            VStack(alignment: .leading, spacing: 10) {
                Picker("Snap with", selection: snapModeBinding) {
                    ForEach(WindowGestureSnapMode.availableModes(supportsMacOSTiling: supportsMacOSTiling), id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("window-gesture-snap-mode")

                Text(wg.engineSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if wg.resolvedEngine == .rectangle,
                   model.settings.keepTaskbarSpaceClear,
                   !model.settings.autoHideTaskbar,
                   model.controller.rectangle.installed,
                   !model.controller.rectangle.enabled {
                    Button("Match Taskbar Bottom Gap…") {
                        model.owner?.navigation.select(.taskbar)
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("window-gesture-rectangle-gap-shortcut")
                }

                Picker("Fingers", selection: fingersBinding) {
                    Text("Three fingers").tag(3)
                    Text("Four fingers").tag(4)
                }
                .accessibilityIdentifier("window-gesture-fingers")

                Picker("Sensitivity", selection: sensitivityBinding) {
                    ForEach(WindowGestureSensitivity.allCases, id: \.self) { sensitivity in
                        Text(sensitivity.title).tag(sensitivity)
                    }
                }
                .accessibilityIdentifier("window-gesture-sensitivity")

                VStack(spacing: 6) {
                    ForEach(WindowGestureDirection.allCases, id: \.self) { direction in
                        directionRow(direction)
                    }
                }
                .padding(.top, 2)
            }
            .disabled(!config.enabled)

            Text("Applies to the window under the pointer when the gesture starts.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            HStack(spacing: 6) {
                Text("Trackpad Gestures").font(.headline)
                Button {
                    showingExample.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Trackpad gestures example")
                .accessibilityIdentifier("window-gesture-example")
                .popover(isPresented: $showingExample, arrowEdge: .trailing) {
                    WindowGestureExampleView()
                }
                if config.enabled && wg.needsAttention {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help(wg.status)
                }
            }
        }
    }

    private func directionRow(_ direction: WindowGestureDirection) -> some View {
        let action = config[direction]
        let rectangleActive = wg.resolvedEngine == .rectangle
        let title = (action.requiresRectangle && !rectangleActive)
            ? "\(action.title) (Requires Rectangle)"
            : action.title
        let choice = WindowGestureChoiceButton(
            selection: actionBinding(for: direction),
            entries: actionEntries(rectangleActive: rectangleActive),
            title: title,
            label: direction.title
        )
        return HStack(spacing: 8) {
            Image(systemName: direction.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(direction.title)
            Spacer(minLength: 12)
            choice
                .frame(width: choice.preferredWidth, height: 24)
                .accessibilityIdentifier("window-gesture-action-" + direction.rawValue)
        }
        .frame(minHeight: 26)
    }

    private var warningBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(wg.status)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("window-gesture-status")

                HStack(spacing: 8) {
                    if wg.awaitingPermission {
                        Button("Open \(WindowControlPermission.name) Settings") {
                            SettingsWindow.openAX()
                        }
                        .accessibilityIdentifier("window-gesture-permission")
                    }
                    if wg.systemConflict {
                        Button("Open Trackpad Settings") {
                            SettingsWindow.openTrackpadSettings()
                        }
                        .accessibilityIdentifier("window-gesture-trackpad-settings")
                        Button("Check System Gestures") {
                            wg.refreshSystemSettings()
                            model.controller.refreshSetupAlerts()
                            model.refresh()
                        }
                        .accessibilityIdentifier("window-gesture-check-system")
                    }
                    if wg.needsRectangleLaunch {
                        Button("Open Rectangle") {
                            model.controller.launchRectangleInBackground()
                        }
                        .accessibilityIdentifier("window-gesture-open-rectangle")
                    }
                    if model.controller.canRetryWindowGesture,
                       !wg.registered,
                       !wg.awaitingPermission,
                       !wg.systemConflict,
                       !wg.needsEngineAlert {
                        Button("Reconnect Gestures") {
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
            moreChildren.append(.header("Start Rectangle to enable"))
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
        entries.append(.submenu("More (Rectangle)", moreChildren))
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

private struct WindowGestureExampleView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var windowFrame = CGRect(x: 0.23, y: 0.22, width: 0.54, height: 0.60)
    @State private var windowOpacity = 1.0
    @State private var contactOffset = CGSize.zero
    @State private var contactOpacity = 0.65

    private let contacts: [(CGFloat, CGFloat, CGFloat)] = [
        (0, 13, 11), (20, 1, 12), (41, 5, 12), (61, 23, 10)
    ]

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Swipe over any window to arrange it")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            desktop
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.primary.opacity(0.10), lineWidth: 1)
                ZStack(alignment: .topLeading) {
                    ForEach(contacts.indices, id: \.self) { index in
                        let contact = contacts[index]
                        Circle()
                            .fill(.secondary)
                            .frame(width: contact.2, height: contact.2)
                            .offset(x: contact.0, y: contact.1)
                    }
                }
                .frame(width: 76, height: 37, alignment: .topLeading)
                .offset(contactOffset)
                .opacity(contactOpacity)
            }
            .frame(width: 156, height: 98)
            .padding(.vertical, 2)
            .accessibilityHidden(true)
        }
        .padding(20)
        .frame(width: 440)
        .task(id: reduceMotion) { await demonstrate() }
    }

    private var desktop: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(red: 0.20, green: 0.24, blue: 0.33), Color(red: 0.20, green: 0.29, blue: 0.27)]
                            : [Color(red: 0.88, green: 0.90, blue: 0.95), Color(red: 0.82, green: 0.89, blue: 0.87)],
                        startPoint: .topTrailing, endPoint: .bottomLeading
                    ))
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(index == 3 ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.18))
                            .frame(width: 14, height: 7)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
                .position(x: geometry.size.width / 2, y: geometry.size.height - 12)

                exampleWindow
                    .frame(width: geometry.size.width * windowFrame.width,
                           height: geometry.size.height * windowFrame.height)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    .opacity(windowOpacity)
                    .offset(x: geometry.size.width * windowFrame.minX,
                            y: geometry.size.height * windowFrame.minY)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .frame(height: 225)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Four-finger gestures: swipe left or right to snap a window, up to maximize, and down to minimize.")
    }

    private var exampleWindow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(.secondary.opacity(0.45)).frame(width: 4, height: 4)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 7)
            .frame(height: 17)
            .background(.primary.opacity(0.025))
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.primary.opacity(0.035))
                        .frame(width: max(0, geometry.size.width * 0.23))
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(0..<4, id: \.self) { index in
                            Capsule()
                                .fill(index == 0 ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.12))
                                .frame(width: max(0, geometry.size.width * (index == 0 ? 0.32 : 0.52)), height: 4)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(9)
        }
        .clipped()
    }

    @MainActor private func demonstrate() async {
        windowFrame = CGRect(x: 0.23, y: 0.22, width: 0.54, height: 0.60)
        windowOpacity = 1
        contactOffset = .zero
        contactOpacity = 0.65
        guard !reduceMotion else { return }
        let steps: [(CGRect, CGSize)] = [
            (CGRect(x: 0.02, y: 0.08, width: 0.47, height: 0.80), CGSize(width: -22, height: 0)),
            (CGRect(x: 0.51, y: 0.08, width: 0.47, height: 0.80), CGSize(width: 22, height: 0)),
            (CGRect(x: 0.02, y: 0.08, width: 0.96, height: 0.80), CGSize(width: 0, height: -17)),
            (CGRect(x: 0.56, y: 0.92, width: 0.02, height: 0.02), CGSize(width: 0, height: 17)),
        ]
        do {
            try await Task.sleep(for: .milliseconds(250))
            for (index, step) in steps.enumerated() {
                contactOffset = .zero
                contactOpacity = 0
                withAnimation(.easeOut(duration: 0.25)) { contactOpacity = 0.9 }
                try await Task.sleep(for: .milliseconds(250))
                withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.70)) {
                    contactOffset = step.1
                }
                try await Task.sleep(for: .milliseconds(187))
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.725)) {
                    windowFrame = step.0
                    windowOpacity = index == 3 ? 0 : 1
                }
                try await Task.sleep(for: .milliseconds(513))
                withAnimation(.easeOut(duration: 0.30)) { contactOpacity = 0 }
                try await Task.sleep(for: .milliseconds(1050))
            }
            contactOffset = .zero
            withAnimation(.easeOut(duration: 0.20)) { contactOpacity = 0.65 }
        } catch {}
    }
}
