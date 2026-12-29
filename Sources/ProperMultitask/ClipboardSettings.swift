import AppKit
import SwiftUI
import TaskbarCore
import UniformTypeIdentifiers

@MainActor struct ClipboardSettings: View {
    @ObservedObject var model: ClipboardController
    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    sample("Safari", "apple.com", "safari.fill", .blue)
                    sample(L10n.tr("Text"), "Aa", "note.text", .orange)
                    sample(L10n.tr("Color"), "#526EB9", "paintpalette.fill", .purple)
                }
                .padding(12)
                .background(PreviewPlate(style: model.host.settings.style, shape: RoundedRectangle(cornerRadius: 24)))
                Toggle(L10n.tr("Enable Clipboard History"), isOn: $model.options.enabled)
                Text(L10n.tr("Clipboard history is encrypted and stored on this Mac.")).foregroundStyle(.secondary)
                Toggle(L10n.tr("Show in Taskbar"), isOn: $model.options.button)
                Toggle(L10n.tr("Open on Hover"), isOn: $model.options.hover)
                Picker(L10n.tr("Click Action"), selection: $model.options.copyOnly) {
                    Text(L10n.tr("Paste")).tag(false)
                    Text(L10n.tr("Copy")).tag(true)
                }
                Button(L10n.tr("Shortcuts")) { model.host.showSettings(page: .shortcuts) }
                if model.options.pausedUntil != nil {
                    Button(L10n.tr("Resume Recording")) { model.options.pausedUntil = nil }
                }
                if !WindowControlPermission.granted {
                    Button(L10n.tr("Enable direct paste in Accessibility…")) { SettingsWindow.openWindowControlSettings() }
                }
            }
            Section(L10n.tr("Appearance")) {
                Picker(L10n.tr("Card size"), selection: $model.options.size) {
                    ForEach(StickyCardSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(L10n.tr("Use App Colors"), isOn: $model.options.colors)
                Toggle(L10n.tr("Show Source App"), isOn: $model.options.source)
                Toggle(L10n.tr("Show Copy Time"), isOn: $model.options.time)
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
    private func sample(_ title: String, _ text: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading) {
            Label(title, systemImage: symbol).foregroundStyle(model.options.colors ? tint : .primary)
                .opacity(model.options.source ? 1 : 0)
            Text(text).font(.headline).frame(maxWidth: .infinity, minHeight: model.options.width / 5)
            if model.options.time { Text(L10n.tr("Just now")).font(.caption).foregroundStyle(.secondary) }
        }.padding(10).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
}
