import SwiftUI
import TaskbarCore

@MainActor struct ShortcutsSettingsSections: View {
    @ObservedObject var model: SettingsPanelModel
    @State private var pendingConflict: PendingConflict?
    @State private var appPanelAutoStartToken = 0

    private enum PendingConflict: Equatable {
        case singleOverSingle(target: ShortcutAction, combo: KeyCombo, existing: ShortcutAction)
        case singleOverSlots(target: ShortcutAction, combo: KeyCombo, modifier: TaskbarSlotModifier)
        case singleOverSwitcher(target: ShortcutAction, combo: KeyCombo, switcher: KeyCombo)
        case slotsOverSingle(modifier: TaskbarSlotModifier, conflicting: [ShortcutAction])
        case slotsOverSwitcher(modifier: TaskbarSlotModifier, switcher: KeyCombo)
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
                if shortcutSettings.conflictsWithWindowSwitcher(for: nextModifier) {
                    pendingConflict = .slotsOverSwitcher(modifier: nextModifier, switcher: shortcutSettings.switcherShortcut)
                    return
                }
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
            taskbarSection
            appPanelSection
            windowSwitcherSection
            applicationSection
            resetSection
            builtInSection
        }
        .onChange(of: model.keyboardLayout) { _, _ in
            pendingConflict = nil
        }
        .onChange(of: shortcutSettings) { _, _ in
            pendingConflict = nil
        }
    }

    private var appPanelSection: some View {
        let enabled = settings.appPanelEnabled
        return Section {
            if !enabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("App Panel is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable App Panel")) {
                        settings.appPanelEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("shortcut-enable-app-panel")
                }
            }

            Group {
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
                            keyboardLayout: model.keyboardLayout,
                            autoStartToken: appPanelAutoStartToken,
                            onChange: { handleChange($0, for: .toggleAppPanel) },
                            onRecordingChanged: { model.controller.recordShortcut($0) }
                        )
                        .frame(width: 176, height: 26)
                    }
                }

                if let conflict = pendingConflict, conflictMatchesAction(conflict, action: .toggleAppPanel) {
                    conflictView(for: conflict)
                }
            }
            .disabled(!enabled)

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
        if settings.appPanelEnabled {
            if case .awaitingPermission(let message) = state {
                HStack(spacing: 8) {
                    warning(message).accessibilityIdentifier("shortcut-app-panel-status")
                    Spacer(minLength: 8)
                    Button(L10n.fmt("Open %@ Settings", WindowControlPermission.name)) { model.controller.permissionGuide.begin(.windows) }
                        .controlSize(.small)
                        .accessibilityIdentifier("shortcut-open-ax")
                }
            } else if case .failed(let message) = state {
                HStack(spacing: 8) {
                    warning(message).accessibilityIdentifier("shortcut-app-panel-status")
                    Spacer(minLength: 8)
                    retryButton.accessibilityIdentifier("shortcut-retry-button")
                }
            } else if case .layoutConflict(let message) = state {
                warning(message).accessibilityIdentifier("shortcut-app-panel-status")
            }
        }
    }

    private var taskbarSection: some View {
        let enabled = settings.taskbarEnabled
        return Section {
            if !enabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("Taskbar is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable Taskbar")) {
                        settings.taskbarEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("shortcut-enable-taskbar")
                }
            }

            Group {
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
                } else if case .slotsOverSwitcher = pendingConflict {
                    conflictView(for: pendingConflict!)
                }

                if enabled, case .failed(let message) = manager.taskbarSlotsState {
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

                Divider()

                if enabled && !settings.runningAppsEnabled {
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

                shortcutRow(for: .toggleClipboard)
                shortcutRow(for: .toggleRunningApps)
                    .disabled(!enabled || !settings.runningAppsEnabled)

                Divider()

                if enabled && !settings.stickiesEnabled {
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
                        .disabled(!enabled || !settings.stickiesEnabled)
                }
            }
            .disabled(!enabled)
        } header: {
            Text(L10n.tr("Taskbar")).font(.headline)
        }
    }

    private var windowSwitcherSection: some View {
        let enabled = settings.windowSwitcherEnabled
        return Section {
            if !enabled {
                HStack(spacing: 8) {
                    Text(L10n.tr("Window Switcher is turned off."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("Enable Window Switcher")) {
                        settings.windowSwitcherEnabled = true
                        model.refresh()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("shortcut-enable-window-switcher")
                }
            }

            WindowSwitcherShortcutEditor(model: model, title: L10n.tr("Switch windows"))
                .disabled(!enabled)

            Button(L10n.tr("Configure in Window Switcher…")) {
                model.owner?.navigation.select(.switcher)
            }
            .controlSize(.small)
            .accessibilityIdentifier("shortcut-open-switcher-tab")
        } header: {
            Text(L10n.tr("Window Switcher")).font(.headline)
        }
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
                Text(L10n.tr("App Panel defaults to Double-tap Right ⌘ and Window Switcher defaults to ⌘Tab; all other shortcuts are unset."))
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
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("App Panel (when open)"))
                            .font(.subheadline.weight(.medium))
                        builtInRow(L10n.tr("Close panel"), "⎋")
                        builtInRow(L10n.tr("Search apps"), "⌘F")
                        builtInRow(L10n.tr("Navigate grid"), "← ↑ ↓ →")
                        builtInRow(L10n.tr("Switch pages"), L10n.tr("⌘← / ⌘→ or ⇞ / ⇟"))
                        builtInRow(L10n.tr("Launch selected app"), L10n.tr("↩ or Space"))
                        builtInRow(L10n.tr("Move focus"), "⇥")
                    }
                    .opacity(settings.appPanelEnabled ? 1 : 0.5)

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
                    .opacity(settings.taskbarEnabled && settings.stickiesEnabled ? 1 : 0.5)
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
                    keyboardLayout: model.keyboardLayout,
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
            } else if case .layoutConflict(let message) = manager.state(for: action) {
                warning(message)
                    .accessibilityIdentifier("shortcut-layout-warning-\(action.rawValue)")
            }
        }
    }

    private func conflictMatchesAction(_ conflict: PendingConflict, action: ShortcutAction) -> Bool {
        switch conflict {
        case .singleOverSingle(let target, _, _),
             .singleOverSlots(let target, _, _),
             .singleOverSwitcher(let target, _, _):
            return target == action
        case .slotsOverSingle, .slotsOverSwitcher:
            return false
        }
    }

    @ViewBuilder
    private func conflictView(for conflict: PendingConflict) -> some View {
        switch conflict {
        case .singleOverSingle(let target, let combo, let existing):
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ is already used by %2$@.", model.keyboardLayout.title(for: combo), existing.title))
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
                Text(L10n.fmt("%1$@ conflicts with Switch to items 1–9 (%2$@).", model.keyboardLayout.title(for: combo), modifier.summaryTitle))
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
        case .singleOverSwitcher(_, let combo, let switcher):
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ conflicts with Window Switcher (%2$@).", model.keyboardLayout.title(for: combo), model.keyboardLayout.switcherPairTitle(for: switcher)))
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
        case .slotsOverSwitcher(let modifier, let switcher):
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ conflicts with Window Switcher (%2$@).", modifier.summaryTitle, model.keyboardLayout.switcherPairTitle(for: switcher)))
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
            case .windowSwitcher(let switcher):
                pendingConflict = .singleOverSwitcher(target: action, combo: combo, switcher: switcher)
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

@MainActor struct WindowSwitcherShortcutEditor: View {
    @ObservedObject var model: SettingsPanelModel
    let title: String
    @State private var recordingCustom = false
    @State private var customAutoStartToken = 0
    @State private var pendingConflict: PendingConflict?

    private enum PendingConflict: Equatable {
        case actions(combo: KeyCombo, actions: [ShortcutAction])
        case taskbarSlots(combo: KeyCombo, modifier: TaskbarSlotModifier)
    }

    private var settings: Settings { model.settings }
    private var shortcutSettings: ShortcutSettings { settings.shortcutSettings }
    private var activeShortcut: KeyCombo { shortcutSettings.switcherShortcut }
    private var isDefault: Bool { activeShortcut.sameBinding(.commandTabSwitcher) }

    private var presetBinding: Binding<WindowSwitcherShortcutPreset> {
        Binding(
            get: { recordingCustom ? .custom : activeShortcut.windowSwitcherPreset },
            set: { nextPreset in
                pendingConflict = nil
                switch nextPreset {
                case .commandTab:
                    recordingCustom = false
                    var updated = shortcutSettings
                    updated.setSwitcherShortcut(.commandTabSwitcher)
                    settings.shortcutSettings = updated
                    model.refresh()
                case .optionTab:
                    recordingCustom = false
                    applyShortcut(.optionTabSwitcher)
                case .custom:
                    if activeShortcut.windowSwitcherPreset != .custom {
                        recordingCustom = true
                        customAutoStartToken += 1
                    }
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker(title, selection: presetBinding) {
                    ForEach(WindowSwitcherShortcutPreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .accessibilityIdentifier("shortcut-window-switcher-preset")

                if !isDefault || recordingCustom {
                    Button {
                        pendingConflict = nil
                        recordingCustom = false
                        var updated = shortcutSettings
                        updated.setSwitcherShortcut(.commandTabSwitcher)
                        settings.shortcutSettings = updated
                        model.refresh()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.tr("Reset shortcut"))
                    .accessibilityLabel(L10n.tr("Reset shortcut"))
                    .accessibilityIdentifier("shortcut-window-switcher-reset")
                }
            }

            if recordingCustom || activeShortcut.windowSwitcherPreset == .custom {
                HStack {
                    Text(L10n.tr("Custom shortcut"))
                    Spacer()
                    ShortcutRecorder(
                        value: recordingCustom ? nil : activeShortcut,
                        label: L10n.tr("Window Switcher"),
                        identifier: "shortcut-recorder-windowSwitcher",
                        keyboardLayout: model.keyboardLayout,
                        mode: .windowSwitcher,
                        autoStartToken: customAutoStartToken,
                        onChange: { combo in
                            guard let combo else { return }
                            applyShortcut(combo)
                        },
                        onRecordingChanged: { isRecording in
                            model.controller.recordShortcut(isRecording)
                            if isRecording {
                                pendingConflict = nil
                            } else if recordingCustom && pendingConflict == nil {
                                recordingCustom = false
                            }
                        }
                    )
                    .frame(width: 176, height: 26)
                }
            }

            if let pendingConflict {
                conflictView(for: pendingConflict)
            }

            if let layoutConflictMessage {
                Text(layoutConflictMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shortcut-window-switcher-layout-warning")
            }

            if let conflict = model.windowSwitcherCycleConflict, model.windowSwitcherLayoutConflict != .reservedBySystem {
                let key = KeyCombo.modifierSymbols(for: activeShortcut.modifiers) + (conflict == .closeWindow ? "W" : "Q")
                let action = conflict == .closeWindow ? L10n.tr("Close window") : L10n.tr("Quit app")
                Text(L10n.fmt("%1$@ is unavailable because %2$@ cycles windows within the group on this keyboard layout.", action, key))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shortcut-window-switcher-cycle-warning")
            }

            if settings.windowSwitcherEnabled && model.controller.windowSwitcher.failed {
                Text(L10n.fmt("Could not capture %@. Check Accessibility access.", model.keyboardLayout.switcherTitle(for: activeShortcut)))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shortcut-window-switcher-error")
            }
        }
        .onChange(of: model.keyboardLayout) { _, _ in
            guard pendingConflict != nil else { return }
            pendingConflict = nil
            recordingCustom = false
        }
        .onChange(of: shortcutSettings) { _, _ in
            pendingConflict = nil
            recordingCustom = false
        }
    }

    private var layoutConflictMessage: String? {
        guard let conflict = model.windowSwitcherLayoutConflict else { return nil }
        let heldMods = KeyCombo.modifierSymbols(for: activeShortcut.modifiers & KeyCombo.requiredModifierMask)
        switch conflict {
        case .reservedBySystem:
            return L10n.fmt(
                "%@ is reserved by macOS on the current keyboard layout, so Window Switcher is temporarily unavailable.",
                model.keyboardLayout.switcherTitle(for: activeShortcut)
            )
        case .unavailableAction(.closeWindow):
            return L10n.fmt(
                "Close window (%@) is unavailable on the current keyboard layout because it conflicts with the Window Switcher shortcut.",
                "\(heldMods)W"
            )
        case .unavailableAction(.quitApp):
            return L10n.fmt(
                "Quit app (%@) is unavailable on the current keyboard layout because it conflicts with the Window Switcher shortcut.",
                "\(heldMods)Q"
            )
        }
    }

    private func applyShortcut(_ combo: KeyCombo) {
        pendingConflict = nil
        if let conflict = shortcutSettings.switcherConflict(for: combo) {
            switch conflict {
            case .actions(let actions):
                pendingConflict = .actions(combo: combo, actions: actions)
            case .taskbarSlots(let modifier):
                pendingConflict = .taskbarSlots(combo: combo, modifier: modifier)
            }
            model.refresh()
            return
        }
        recordingCustom = false
        var updated = shortcutSettings
        guard updated.setSwitcherShortcut(combo) else { return }
        settings.shortcutSettings = updated
        model.refresh()
    }

    @ViewBuilder
    private func conflictView(for conflict: PendingConflict) -> some View {
        switch conflict {
        case .actions(let combo, let actions):
            let names = actions.map(\.title).joined(separator: ", ")
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ is already used by %2$@.", model.keyboardLayout.switcherPairTitle(for: combo), names))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.tr("Replace")) {
                    var updated = shortcutSettings
                    updated.setSwitcherShortcut(combo, replacingConflicts: true)
                    settings.shortcutSettings = updated
                    pendingConflict = nil
                    recordingCustom = false
                    model.refresh()
                }
                .controlSize(.small)
                .accessibilityIdentifier("shortcut-switcher-conflict-replace")
                Button(L10n.tr("Cancel")) {
                    pendingConflict = nil
                    recordingCustom = false
                    model.refresh()
                }
                .controlSize(.small)
            }
        case .taskbarSlots(let combo, let modifier):
            HStack(spacing: 8) {
                Text(L10n.fmt("%1$@ conflicts with Switch to items 1–9 (%2$@).", model.keyboardLayout.switcherPairTitle(for: combo), modifier.summaryTitle))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.tr("Dismiss")) {
                    pendingConflict = nil
                    recordingCustom = false
                    model.refresh()
                }
                .controlSize(.small)
            }
        }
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
        let activeShortcut = settings.shortcutSettings.switcherShortcut
        let layout = model.keyboardLayout
        let heldMask = activeShortcut.modifiers & KeyCombo.requiredModifierMask
        let heldMods = KeyCombo.modifierSymbols(for: heldMask)
        let groupMods = KeyCombo.modifierSymbols(for: activeShortcut.switcherGroupModifiers)
        let withinKey = layout.displayKeyName(forKeyCode: KeyCombo.switcherCycleKeyCode, modifiers: heldMask, fallback: "`")
        let layoutConflict = model.windowSwitcherLayoutConflict
        let cycleConflict = model.windowSwitcherCycleConflict
        Group {
            if !settings.windowSwitcherEnabled {
                ModuleDisabledBanner(
                    title: L10n.tr("Window Switcher is turned off."),
                    detail: L10n.tr("Your existing settings are preserved and restored when you turn Window Switcher back on."),
                    actionTitle: L10n.tr("Enable Window Switcher"),
                    id: "enable-window-switcher-module"
                ) {
                    settings.windowSwitcherEnabled = true
                    model.refresh()
                }
            }

            Group {
                Section {
                    WindowSwitcherShortcutEditor(model: model, title: L10n.tr("Shortcut"))
                    slider(L10n.tr("Show delay"),key:\Settings.switcherShowDelay,
                           range:Settings.switcherDelayRange,initial:Settings.defaultSwitcherDelay,unit:"ms",
                           reset:L10n.tr("Reset show delay"),id:"switcher-show-delay",resetID:"switcher-delay-reset")
                    Text(L10n.fmt("Press %@ again to show the switcher immediately.", layout.switcherKeyTitle(for: activeShortcut)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    slider(L10n.tr("Preview height"),key:\Settings.switcherPreviewHeight,
                           range:Settings.switcherHeightRange,initial:Settings.defaultSwitcherHeight,unit:"pt",
                           reset:L10n.tr("Reset preview height"),id:"switcher-preview-height",resetID:"switcher-height-reset")
                    SwitcherSizeSample(height: settings.switcherPreviewHeight, style: settings.style)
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
                            builtInRow(L10n.tr("Switch windows"), layout.switcherPairTitle(for: activeShortcut))
                            builtInRow(L10n.tr("Switch app groups"), "\(groupMods)← / \(groupMods)→")
                            builtInRow(L10n.tr("Cycle within group"), "\(heldMods)\(withinKey)")
                            builtInRow(L10n.tr("Navigate grid"), "\(heldMods)← ↑ ↓ →")
                            builtInRow(
                                L10n.tr("Close window"),
                                (cycleConflict == .closeWindow || layoutConflict == .unavailableAction(.closeWindow)) ? L10n.tr("Unavailable") : "\(heldMods)W"
                            )
                            builtInRow(
                                L10n.tr("Quit app"),
                                (cycleConflict == .quitApp || layoutConflict == .unavailableAction(.quitApp)) ? L10n.tr("Unavailable") : "\(heldMods)Q"
                            )
                            builtInRow(L10n.tr("Close panel"), "⎋")
                        }
                    }
                }
            }
            .disabled(!settings.windowSwitcherEnabled)
        }
    }
}
