import AppKit
import SwiftUI
import TaskbarCore
import UniformTypeIdentifiers

@MainActor struct ClipboardSettings: View {
    @ObservedObject var panel: SettingsPanelModel

    var body: some View {
        @Bindable var model = panel.controller.clipboard
        Form {
            if !panel.settings.taskbarEnabled {
                ModuleDisabledBanner(
                    title: L10n.tr("Clipboard requires Taskbar."),
                    detail: L10n.tr("Your existing settings are preserved and restored when you turn Taskbar back on."),
                    actionTitle: L10n.tr("Enable Taskbar"),
                    id: "enable-taskbar-module"
                ) {
                    panel.settings.taskbarEnabled = true
                    panel.refresh()
                }
            }

            Section {
                Toggle(isOn: $model.options.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Enable Clipboard History"))
                        Text(L10n.tr("Clipboard history is encrypted and stored on this Mac."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!panel.settings.taskbarEnabled && !model.options.enabled)

                Group {
                    if model.options.pausedUntil != nil {
                        Button(L10n.tr("Resume Recording")) { model.options.pausedUntil = nil }
                    }
                    Toggle(L10n.tr("Show Clipboard button"), isOn: $model.options.button)
                    Picker(L10n.tr("Open on"), selection: $model.options.hover) {
                        ForEach(PopoverOpenTrigger.allCases, id: \.self) { Text($0.title).tag($0 == .hover) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!model.options.button)
                    .accessibilityIdentifier("clipboard-open-trigger")

                    Picker(L10n.tr("Default action"), selection: $model.options.copyOnly) {
                        Text(L10n.tr("Paste")).tag(false)
                        Text(L10n.tr("Copy")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("clipboard-default-action")
                    if !WindowControlPermission.granted {
                        Button(L10n.tr("Enable direct paste in Accessibility…")) { SettingsWindow.openWindowControlSettings() }
                    }
                }
                .disabled(!panel.settings.taskbarEnabled)
            } header: {
                Text(L10n.tr("Clipboard")).font(.headline)
            }

            Section {
                LabeledContent(L10n.tr("Toggle Clipboard"), value: panel.controller.globalShortcut.shortcutTitle(for: .toggleClipboard))
                Button(L10n.tr("Configure in Shortcuts…")) { panel.owner?.navigation.select(.shortcuts) }
            } header: {
                Text(L10n.tr("Shortcuts")).font(.headline)
            }

            Section {
                Picker(L10n.tr("Card size"), selection: $model.options.size) {
                    ForEach(StickyCardSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("clipboard-card-size")
                ClipboardSample(model: model)
                Toggle(L10n.tr("Show Source App"), isOn: $model.options.source)
                Toggle(L10n.tr("Use App Colors"), isOn: $model.options.colors)
                    .disabled(!model.options.source)
                Toggle(L10n.tr("Show Copy Time"), isOn: $model.options.time)
            } header: {
                Text(L10n.tr("Appearance")).font(.headline)
            }
            Section(L10n.tr("History")) {
                Toggle(L10n.tr("Text and Links"), isOn: $model.options.text)
                Toggle(L10n.tr("Images"), isOn: $model.options.images)
                Toggle(L10n.tr("Files"), isOn: $model.options.files)
                Picker(L10n.tr("Keep History"), selection: $model.options.days) {
                    ForEach([1, 7, 30, 90, 365, 0], id: \.self) { days in
                        Text(days == 0 ? L10n.tr("Forever") : Duration.seconds(days * 86400).formatted(.units(allowed: [.days])))
                            .tag(days)
                    }
                }
                Picker(L10n.tr("Storage Limit"), selection: $model.options.megabytes) {
                    ForEach([100, 500, 1000, 2000, 5000, 0], id: \.self) { mb in
                        Text(mb == 0 ? L10n.tr("Unlimited") : bytes(Int64(mb) * 1_000_000)).tag(mb)
                    }
                }
            }
            Section(L10n.tr("Excluded Apps")) {
                ForEach(model.options.exclusions, id: \.self) { id in
                    HStack {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                            Text(FileManager.default.displayName(atPath: url.path))
                        } else {
                            Text(id)
                        }
                        Spacer()
                        Button {
                            model.options.exclusions.removeAll { $0 == id }
                        } label: {
                            Label(L10n.tr("Remove"), systemImage: "minus.circle").labelStyle(.iconOnly)
                        }
                    }
                }
                Button(L10n.tr("Add Application…")) {
                    let chooser = NSOpenPanel()
                    chooser.allowedContentTypes = [.application]
                    chooser.directoryURL = URL(fileURLWithPath: "/Applications")
                    if chooser.runModal() == .OK, let url = chooser.url, let id = Bundle(url: url)?.bundleIdentifier,
                        !model.options.exclusions.contains(id)
                    {
                        model.options.exclusions.append(id)
                    }
                }
            }
            Section(L10n.tr("Storage")) {
                if !model.keyUnavailable {
                    LabeledContent(L10n.tr("History"), value: bytes(model.usage.1))
                    LabeledContent(L10n.tr("Favorites"), value: bytes(model.usage.2))
                    HStack {
                        Text(L10n.fmt("%lld items", model.usage.0))
                        Spacer()
                        Button(L10n.tr("Clear History…")) { model.clear(all: false) }.disabled(model.usage.1 == 0)
                        Button(L10n.tr("Clear All Data…")) { model.clear(all: true) }.disabled(model.usage.0 == 0)
                    }
                }
                if let message = model.message { Text(message).foregroundStyle(.red) }
                if model.keyUnavailable { Button(L10n.tr("Retry")) { model.retryAccess() } }
            }
        }
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
