import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Settings {
    /// Bundle IDs survive app updates and location changes; App Panel is unaffected.
    var excludedTaskbarApps: [String] {
        get { defaults.stringArray(forKey:"excludedTaskbarApps") ?? [] }
        set {
            let ids = Set(newValue.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }).sorted()
            guard ids != excludedTaskbarApps else { return }
            defaults.set(ids,forKey:"excludedTaskbarApps"); changed?()
        }
    }
}

struct ExcludedTaskbarApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?
    init(id: String, name: String? = nil, icon: NSImage? = nil) {
        self.id = id; self.name = name ?? id; self.icon = icon
    }
    static func load(_ id: String) -> Self {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:id) {
            return Self(id: id,name: (FileManager.default.displayName(atPath:url.path) as NSString).deletingPathExtension,
                        icon: NSWorkspace.shared.icon(forFile:url.path))
        }
        return Self(id: id)
    }
}

/// SwiftUI may evaluate the list several times per status update. Path and icon
/// lookups belong on a worker, with one active batch and the latest requested IDs.
@MainActor final class ExcludedAppMetadataLoader {
    private let queue = DispatchQueue(label: "app.mactaskbar.excluded-app-metadata",qos: .utility)
    private let load: (String) -> ExcludedTaskbarApp
    private var requested = Set<String>()
    private var loading = false
    private(set) var entries: [String:ExcludedTaskbarApp] = [:]
    var changed: (() -> Void)?
    init(load: @escaping (String) -> ExcludedTaskbarApp = ExcludedTaskbarApp.load) { self.load = load }
    func request(_ ids: [String]) {
        requested = Set(ids)
        entries = entries.filter { requested.contains($0.key) }
        guard !loading else { return }
        let missing = requested.subtracting(entries.keys).sorted()
        guard !missing.isEmpty else { return }
        loading = true
        let load = load
        queue.async {
            let loaded = missing.map(load)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for entry in loaded where self.requested.contains(entry.id) { self.entries[entry.id] = entry }
                self.loading = false
                self.changed?()
                self.request(Array(self.requested))
            }
        }
    }
}

extension SettingsPanelModel {
    var excludedApps: [ExcludedTaskbarApp] {
        settings.excludedTaskbarApps.map { excludedAppMetadata.entries[$0] ?? ExcludedTaskbarApp(id:$0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func addExcludedApps(_ urls: [URL]) {
        var ids = settings.excludedTaskbarApps
        var invalid = false
        for url in urls {
            guard url.pathExtension.lowercased() == "app", let id = Bundle(url:url)?.bundleIdentifier, !id.isEmpty else {
                invalid = true; continue
            }
            ids.append(id)
        }
        settings.excludedTaskbarApps = ids
        excludedAppError = invalid ? "Choose an application with a bundle identifier." : ""
        refresh()
    }
    func removeExcludedApp(_ id: String) {
        settings.excludedTaskbarApps.removeAll { $0 == id }
        excludedAppError = ""; refresh()
    }
    func chooseExcludedApps() {
        let picker = NSOpenPanel()
        picker.title = "Exclude apps from the taskbar"
        picker.prompt = "Exclude"
        picker.allowedContentTypes = [.applicationBundle]
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.directoryURL = URL(fileURLWithPath:"/Applications",isDirectory:true)
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.addExcludedApps(picker.urls)
        }
        if let window = owner?.window { picker.beginSheetModal(for:window,completionHandler:completion) }
        else { picker.begin(completionHandler:completion) }
    }
}

@MainActor struct ExcludedAppsSettings: View {
    @ObservedObject var model: SettingsPanelModel
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Hide these apps from the taskbar. They remain available in App Panel.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            if model.excludedApps.isEmpty {
                Text("No excluded apps").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing:8) {
                        ForEach(model.excludedApps) { app in
                            HStack(spacing:8) {
                                if let icon = app.icon { Image(nsImage:icon).resizable().frame(width:24,height:24) }
                                else { Image(systemName:"app").frame(width:24,height:24) }
                                Text(app.name).lineLimit(1).help(app.id)
                                Spacer()
                                Button { model.removeExcludedApp(app.id) } label: { Image(systemName:"minus.circle") }
                                    .buttonStyle(.borderless).help("Show \(app.name) in the taskbar")
                                    .accessibilityLabel("Remove \(app.name) from excluded apps")
                                    .accessibilityIdentifier("remove-excluded-"+app.id)
                            }.frame(height:28)
                        }
                    }.padding(.trailing,4)
                }.frame(height:min(160,CGFloat(model.excludedApps.count)*36-8))
                .accessibilityIdentifier("excluded-apps-list")
            }
            Button("Add apps…") { model.chooseExcludedApps() }.accessibilityIdentifier("add-excluded-apps")
            if !model.excludedAppError.isEmpty {
                Text(model.excludedAppError).font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
        .onAppear { model.excludedAppMetadata.request(model.settings.excludedTaskbarApps) }
    }
}
