import SwiftUI
import TaskbarCore

@MainActor struct ShortcutsSettingsSections: View {
    @ObservedObject var model: SettingsPanelModel
    @State private var pendingConflict: PendingConflict?
    @State private var appPanelAutoStartToken = 0

    private enum PendingConflict: Equatable {
        case singleOverSingle(target: ShortcutAction, combo: KeyCombo, existing: ShortcutAction)
        case singleOverSlots(target: ShortcutAction, combo: KeyCombo, modifier: TaskbarSlotModifier)
        case slotsOverSingle(modifier: TaskbarSlotModifier, conflicting: [ShortcutAction])
    }

    private var settings: Settings { model.settings }
    private var shortcutSettings: ShortcutSettings { settings.shortcutSettings }
    private var manager: GlobalShortcutManager { model.controller.globalShortcut }

    private var appPanelModeBinding: Binding<AppPanelShortcutMode> {
        Binding(
            get: { shortcutSettings.appPanelMode },
            set: { nextMode in
                pendingConflict = nil
                var updated = shortcutSettings
                updated.appPanelMode = nextMode
                settings.shortcutSettings = updated
                if nextMode == .custom && updated.bindings[.toggleAppPanel] == nil {
                    appPanelAutoStartToken += 1
                }
                model.refresh()
            }
        )
    }

    private var taskbarSlotModifierBinding: Binding<TaskbarSlotModifier> {
        Binding(
            get: { shortcutSettings.taskbarSlotModifier },
            set: { nextModifier in
                let conflicts = shortcutSettings.conflictingActions(for: nextModifier)
                if !conflicts.isEmpty {
                    pendingConflict = .slotsOverSingle(modifier: nextModifier, conflicting: conflicts)
                    return
                }
                pendingConflict = nil
                var updated = shortcutSettings
                updated.setTaskbarSlotModifier(nextModifier)
                settings.shortcutSettings = updated
                model.refresh()
            }
        )
    }

    var body: some View {
        Group {
            appPanelSection
            runningAppsSection
            stickiesSection
            taskbarSection
            applicationSection
            resetSection
            builtInSection
        }
        .onChange(of: shortcutSettings) { _, _ in
            pendingConflict = nil
        }
    }

    private var appPanelSection: some View {
        Section {
            Picker(L10n.tr("Toggle App Panel"), selection: appPanelModeBinding) {
                ForEach(AppPanelShortcutMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .accessibilityIdentifier("shortcut-app-panel-mode")

            if shortcutSettings.appPanelMode == .custom {
                HStack {
                    Text(L10n.tr("Shortcut"))
                    Spacer()
                    ShortcutRecorder(
                        value: shortcutSettings.bindings[.toggleAppPanel],
                        label: L10n.tr("Toggle App Panel"),
                        identifier: "shortcut-recorder-toggleAppPanel",
                        autoStartToken: appPanelAutoStartToken,
                        onChange: { handleChange($0, for: .toggleAppPanel) },
                        onRecordingChanged: { model.controller.recordShortcut($0) }
                    )
                    .frame(width: 176, height: 26)
                }
            }

            if case .singleOverSingle(let target, _, _) = pendingConflict, target == .toggleAppPanel {
                conflictView(for: pendingConflict!)
            } else if case .singleOverSlots(let target, _, _) = pendingConflict, target == .toggleAppPanel {
                conflictView(for: pendingConflict!)
            }

            appPanelStateNotice
        } header: {
            Text(L10n.tr("App Panel")).font(.headline)
        }
    }

    private func warning(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var retryButton: some View {
        if model.controller.canRetryShortcuts {
            Button(L10n.tr("Retry")) {
                model.controller.retryShortcuts()
                model.refresh()
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private var appPanelStateNotice: some View {
        let state = manager.appPanelState
        if manager.restorationRequired {
            HStack(spacing: 8) {
                warning(L10n.tr("The original system Launchpad shortcut needs restoration."))
                Spacer(minLength: 8)
                retryButton.accessibilityIdentifier("shortcut-retry-button")
            }
        }
        if case .awaitingPermission(let message) = state {
            HStack(spacing: 8) {
                warning(message).accessibilityIdentifier("shortcut-app-panel-status")
                Spacer(minLength: 8)
                Button(L10n.fmt("Open %@ Settings", WindowControlPermission.name)) { SettingsWindow.openAX() }
                    .controlSize(.small)
                    .accessibilityIdentifier("shortcut-open-ax")
            }
        } else if case .failed(let message) = state {
            HStack(spacing: 8) {
                warning(message).accessibilityIdentifier("shortcut-app-panel-status")
                Spacer(minLength: 8)
                retryButton.accessibilityIdentifier("shortcut-retry-button")
            }
        }
    }

    private var runningAppsSection: some View {
        Section {
            if settings.appPanelOnlyMode {
                Text(L10n.tr("Unavailable in App Panel only mode."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !settings.runningAppsEnabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("Running Apps is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable Running Apps")) {
                        settings.runningAppsEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("shortcut-enable-running-apps")
                }
            }

            shortcutRow(for: .toggleRunningApps)
                .disabled(settings.appPanelOnlyMode || !settings.runningAppsEnabled)
        } header: {
            Text(L10n.tr("Running Apps")).font(.headline)
        }
        .disabled(settings.appPanelOnlyMode)
    }

    private var stickiesSection: some View {
        Section {
            if settings.appPanelOnlyMode {
                Text(L10n.tr("Unavailable in App Panel only mode."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !settings.stickiesEnabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("Stickies is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable Stickies")) {
                        settings.stickiesEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("shortcut-enable-stickies")
                }
            }

            ForEach(ShortcutAction.stickiesActions) { action in
                shortcutRow(for: action)
                    .disabled(settings.appPanelOnlyMode || !settings.stickiesEnabled)
            }
        } header: {
            Text(L10n.tr("Stickies")).font(.headline)
        }
        .disabled(settings.appPanelOnlyMode)
    }

    private var taskbarSection: some View {
        Section {
            if settings.appPanelOnlyMode {
                Text(L10n.tr("Unavailable in App Panel only mode."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker(L10n.tr("Switch to items 1–9"), selection: taskbarSlotModifierBinding) {
                ForEach(TaskbarSlotModifier.allCases, id: \.self) { modifier in
                    Text(modifier.pickerTitle).tag(modifier)
                }
            }
            .accessibilityIdentifier("shortcut-taskbar-slots-modifier")

            if shortcutSettings.taskbarSlotModifier != .off {
                Text(L10n.tr("Hold the modifier key to preview 1–9 badges on the taskbar."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case .slotsOverSingle = pendingConflict {
                conflictView(for: pendingConflict!)
            }

            if case .failed(let message) = manager.taskbarSlotsState {
                HStack(spacing: 8) {
                    warning(message)
                        .accessibilityIdentifier("shortcut-slots-status")
                    Spacer(minLength: 8)
                    retryButton
                }
            }

            ForEach(ShortcutAction.taskbarActions) { action in
                shortcutRow(for: action)
            }
        } header: {
            Text(L10n.tr("Taskbar")).font(.headline)
        }
        .disabled(settings.appPanelOnlyMode)
    }

    private var applicationSection: some View {
        Section {
            shortcutRow(for: .openSettings)
        } header: {
            Text(L10n.tr("Application")).font(.headline)
        }
    }

    private var resetSection: some View {
        Section {
            HStack {
                Text(L10n.tr("App Panel defaults to Double-tap Right ⌘; all other shortcuts are unset."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(L10n.tr("Reset to Defaults")) {
                    model.owner?.confirmShortcutReset()
                }
                .disabled(shortcutSettings.hasDefaultShortcuts)
                .accessibilityIdentifier("shortcut-reset-defaults")
            }
        }
    }

    private var builtInSection: some View {
        Section {
            SettingsDisclosure(title: L10n.tr("Built-in shortcuts"), symbol: "keyboard") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("App Panel (when open)"))
                        .font(.subheadline.weight(.medium))
                    builtInRow(L10n.tr("Close panel"), "⎋")
                    builtInRow(L10n.tr("Search apps"), "⌘F")
                    builtInRow(L10n.tr("Navigate grid"), "← ↑ ↓ →")
                    builtInRow(L10n.tr("Switch pages"), L10n.tr("⌘← / ⌘→ or ⇞ / ⇟"))
                    builtInRow(L10n.tr("Launch selected app"), L10n.tr("↩ or Space"))
                    builtInRow(L10n.tr("Move focus"), "⇥")

                    Divider().padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("Stickies (when editing)"))
                            .font(.subheadline.weight(.medium))
                        builtInRow(L10n.tr("New sticky"), "⌘N")
                        builtInRow(L10n.tr("Search stickies"), "⌘F")
                        builtInRow(L10n.tr("Bold / Italic / Code"), "⌘B / ⌘I / ⌘E")
                        builtInRow(L10n.tr("Strikethrough"), "⌘⇧X")
                        builtInRow(L10n.tr("Font size"), "⌘+ / ⌘− / ⌘0")
                        builtInRow(L10n.tr("Dock floating sticky / Exit"), "⌘W / ⎋")
                    }
                    .opacity(settings.appPanelOnlyMode ? 0.5 : 1)
                }
            }
        }
    }

    private func shortcutRow(for action: ShortcutAction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(action.title)
                Spacer()
                ShortcutRecorder(
                    value: shortcutSettings.bindings[action],
                    label: action.title,
                    identifier: "shortcut-recorder-\(action.rawValue)",
                    onChange: { handleChange($0, for: action) },
                    onRecordingChanged: { model.controller.recordShortcut($0) }
                )
                .frame(width: 176, height: 26)
            }

            if let conflict = pendingConflict, conflictMatchesAction(conflict, action: action) {
                conflictView(for: conflict)
            } else if case .failed(let message) = manager.state(for: action) {
                HStack(spacing: 8) {
                    warning(message)
                    Spacer(minLength: 8)
                    retryButton
                }
            }
        }
    }

    private func conflictMatchesAction(_ conflict: PendingConflict, action: ShortcutAction) -> Bool {
        switch conflict {
        case .singleOverSingle(let target, _, _),
             .singleOverSlots(let target, _, _):
            return target == action
        case .slotsOverSingle:
            return false
        }
    }

    @ViewBuilder
    private func conflictView(for conflict: PendingConflict) -> some View {
        switch conflict {
        case .singleOverSingle(let target, let combo, let existing):
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ is already used by %2$@.", combo.title, existing.title))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.tr("Replace")) {
                    var updated = shortcutSettings
                    updated.assign(combo, to: target, replacingConflicts: true)
                    settings.shortcutSettings = updated
                    pendingConflict = nil
                    model.refresh()
                }
                .controlSize(.small)
                .accessibilityIdentifier("shortcut-conflict-replace")
                Button(L10n.tr("Cancel")) {
                    pendingConflict = nil
                    model.refresh()
                }
                .controlSize(.small)
            }
        case .singleOverSlots(_, let combo, let modifier):
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ conflicts with Switch to items 1–9 (%2$@).", combo.title, modifier.summaryTitle))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.tr("Dismiss")) {
                    pendingConflict = nil
                    model.refresh()
                }
                .controlSize(.small)
            }
        case .slotsOverSingle(let modifier, let conflicting):
            let names = conflicting.map(\.title).joined(separator: ", ")
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ conflicts with %2$@.", modifier.summaryTitle, names))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.tr("Clear Conflicting & Enable")) {
                    var updated = shortcutSettings
                    updated.setTaskbarSlotModifier(modifier, clearingConflicts: true)
                    settings.shortcutSettings = updated
                    pendingConflict = nil
                    model.refresh()
                }
                .controlSize(.small)
                .accessibilityIdentifier("shortcut-conflict-clear-slots")
                Button(L10n.tr("Cancel")) {
                    pendingConflict = nil
                    model.refresh()
                }
                .controlSize(.small)
            }
        }
    }

    private func handleChange(_ combo: KeyCombo?, for action: ShortcutAction) {
        pendingConflict = nil
        guard let combo else {
            var updated = shortcutSettings
            updated.assign(nil, to: action)
            settings.shortcutSettings = updated
            model.refresh()
            return
        }
        if let conflict = shortcutSettings.conflict(for: combo, assigningTo: action) {
            switch conflict {
            case .action(let existing):
                pendingConflict = .singleOverSingle(target: action, combo: combo, existing: existing)
            case .taskbarSlots(let modifier):
                pendingConflict = .singleOverSlots(target: action, combo: combo, modifier: modifier)
            }
            model.refresh()
            return
        }
        var updated = shortcutSettings
        updated.assign(combo, to: action)
        settings.shortcutSettings = updated
        model.refresh()
    }
}

@MainActor private func builtInRow(_ title: String, _ keys: String) -> some View {
    HStack {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
        Spacer(minLength: 12)
        Text(keys)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

@MainActor struct SwitcherSettingsSections: View {
    @ObservedObject var model: SettingsPanelModel

    private func slider(_ title: String, key: ReferenceWritableKeyPath<Settings,Double>,
                        range: ClosedRange<Double>, initial: Double, unit: String,
                        reset: String, id: String, resetID: String) -> some View {
        let value = Binding<Double>(get: { model.settings[keyPath:key] }, set: { newValue in
            model.objectWillChange.send()
            model.settings[keyPath:key] = newValue.rounded()
        })
        let amount = "\(Int(value.wrappedValue)) \(unit)"
        return HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            Slider(value:value,in:range)
                .labelsHidden()
                .frame(width:200)
                .overlay(alignment:.bottom) {
                    let fraction = (initial - range.lowerBound) / (range.upperBound - range.lowerBound)
                    // The thumb center travels 180 pt on this 200 pt slider.
                    Capsule().fill(.secondary).frame(width:2,height:4)
                        .offset(x:(fraction - 0.5) * 180,y:6)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel(title)
                .accessibilityValue(amount)
                .accessibilityIdentifier(id)
            Text(amount)
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width:52,alignment:.trailing)
            Button {
                value.wrappedValue = initial
            } label: {
                Image(systemName:"arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .help(reset)
            .accessibilityLabel(reset)
            .accessibilityIdentifier(resetID)
        }
    }

    var body: some View {
        let settings = model.settings
        let shortcuts = model.binding(\Settings.shortcutSettings)
        Section {
            Toggle(L10n.tr("Replace system ⌘Tab"), isOn: shortcuts.replaceCommandTab)
                .accessibilityIdentifier("switcher-enabled")
                .disabled(settings.appPanelOnlyMode)
            if settings.appPanelOnlyMode {
                Text(L10n.tr("Unavailable in App Panel only mode.")).font(.caption).foregroundStyle(.secondary)
            } else if model.controller.windowSwitcher.failed {
                Text(L10n.tr("Could not capture ⌘Tab. Check Accessibility access."))
                    .font(.caption).foregroundStyle(.orange)
            }
            slider(L10n.tr("Show delay"),key:\Settings.switcherShowDelay,
                   range:Settings.switcherDelayRange,initial:Settings.defaultSwitcherDelay,unit:"ms",
                   reset:L10n.tr("Reset show delay"),id:"switcher-show-delay",resetID:"switcher-delay-reset")
            Text(L10n.tr("Press Tab again to show the switcher immediately."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            SwitcherSizeSample(height: settings.switcherPreviewHeight, style: settings.style)
            slider(L10n.tr("Preview height"),key:\Settings.switcherPreviewHeight,
                   range:Settings.switcherHeightRange,initial:Settings.defaultSwitcherHeight,unit:"pt",
                   reset:L10n.tr("Reset preview height"),id:"switcher-preview-height",resetID:"switcher-height-reset")
        } header: {
            Text(L10n.tr("Appearance")).font(.headline)
        }
        Section {
            Toggle(L10n.tr("Show windows from current desktop only"), isOn: shortcuts.switcherCurrentDesktop)
            Toggle(L10n.tr("Include minimized windows"), isOn: shortcuts.switcherMinimized)
            Toggle(L10n.tr("Include hidden apps"), isOn: shortcuts.switcherHidden)
        } header: {
            Text(L10n.tr("Windows to show")).font(.headline)
        }
        Section {
            SettingsDisclosure(title: L10n.tr("Keyboard shortcuts"), symbol: "keyboard") {
                VStack(alignment: .leading, spacing: 10) {
                    builtInRow(L10n.tr("Switch windows"), "⌘Tab / ⇧⌘Tab")
                    builtInRow(L10n.tr("Switch app groups"), "⌥⌘← / ⌥⌘→")
                    builtInRow(L10n.tr("Cycle within group"), "⌘`")
                    builtInRow(L10n.tr("Navigate grid"), "← ↑ ↓ →")
                    builtInRow(L10n.tr("Close window"), "⌘W")
                    builtInRow(L10n.tr("Quit app"), "⌘Q")
                    builtInRow(L10n.tr("Close panel"), "⎋")
                }
            }
        }
    }
}

private struct SwitcherSizeSample: View {
    let height: CGFloat
    let style: TaskbarStyle
    private static let finder = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")

    var body: some View {
        let h = height * 0.36
        HStack(spacing: 2) {
            sampleWindow(height: h, folders: true)
                .background {
                    if style.usesLiquidGlass, #available(macOS 26, *) {
                        let glass = style.dark ? Glass.regular : .clear
                        let shape = RoundedRectangle(cornerRadius: 9)
                        shape.fill(.white.opacity(style.dark ? 0.23 : 0.70))
                            .overlay {
                                Color.clear.glassEffect(glass.tint(.white.opacity(style.dark ? 0.18 : 0.48)), in: shape)
                                    .mask(shape.strokeBorder(lineWidth: 1))
                            }
                    } else {
                        RoundedRectangle(cornerRadius: 9).fill(.white.opacity(style.dark ? 0.28 : 0.76))
                    }
                }
            sampleWindow(height: h, folders: false)
        }
        .padding(9)
        .background(PreviewPlate(style: style, radius: 18))
        .shadow(color: .black.opacity(0.09), radius: 5, y: 2)
        .environment(\.colorScheme, style.dark ? .dark : .light)
        .frame(maxWidth: .infinity).frame(height: 184)
        .accessibilityHidden(true)
    }

    private func sampleWindow(height: CGFloat, folders: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Image(nsImage: Self.finder).resizable().frame(width: 13, height: 13)
                Text(folders ? L10n.tr("Documents") : L10n.tr("Downloads"))
                    .font(.system(size: 10, weight: folders ? .semibold : .medium))
            }
            .lineLimit(1)
            .padding(.horizontal, 5).frame(height: 22)
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { color in
                        Circle().fill(color).frame(width: 4, height: 4)
                    }
                    Spacer()
                }
                .padding(.horizontal, 6).frame(height: height * 0.19)
                .background(.primary.opacity(0.06))
                HStack(spacing: 0) {
                    Rectangle().fill(.primary.opacity(0.035)).frame(width: height * 0.3)
                    Grid(horizontalSpacing: height * 0.08, verticalSpacing: height * 0.06) {
                        ForEach(0..<2) { _ in
                            GridRow {
                                ForEach(0..<3) { _ in
                                    Image(systemName: folders ? "folder.fill" : "doc.text.fill")
                                        .foregroundStyle(folders ? Color.cyan : .secondary)
                                        .font(.system(size: height * 0.21))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: height * (folders ? 1.6 : 1.35), height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(style.usesLiquidGlass ? 0.15 : 0), radius: 1.5, y: 1)
            .padding([.horizontal, .bottom], 3)
        }
        .frame(width: height * (folders ? 1.6 : 1.35) + 6)
        .background {
            if !style.usesLiquidGlass {
                RoundedRectangle(cornerRadius: 7).fill(.white.opacity(style.dark ? 0.11 : 0.42))
            }
        }
        .padding(4)
    }
}
