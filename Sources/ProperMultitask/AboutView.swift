import AppKit
import SwiftUI
import TaskbarCore

@MainActor struct AboutView: View {
    static let repository = URL(string: "https://github.com/kiteretsu903/ProperMultitask-for-Mac")!
    let updates: ReleaseUpdates?

    @State private var showingLicenses = false
    private let version: String? = {
        guard let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        return "\(release) (\(build))"
    }()

    private var issueURL: URL {
        let url = Self.repository.appending(path: "issues/new")
        guard let version else { return url }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return url.appending(queryItems: [
            URLQueryItem(name: "body", value: "\n\nProperMultitask \(version)\nmacOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        ])
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 120, height: 120).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("ProperMultitask").font(.largeTitle.bold())
                if let version {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("ProperMultitask \(version)", forType: .string)
                    } label: {
                        Text(L10n.fmt("Version %@", version))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("Copy version"))
                }
            }
            Text(L10n.tr("Multitasking for Mac, done right."))
            if let updates {
                VStack(spacing: 10) {
                    Button(L10n.tr("Check for Updates…")) { updates.check() }
                        .disabled(!updates.canCheck)
                    Toggle(L10n.tr("Automatically check for updates"),
                           isOn: Binding(get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) }))
                        .toggleStyle(.checkbox)
                    HStack(spacing: 16) {
                        Button(L10n.fmt("What’s New in %@", updates.version)) { updates.openNotes() }
                            .buttonStyle(.link)
                        Link(L10n.tr("All Releases"), destination: ReleaseUpdates.releases)
                    }
                }
            }
            Link("@kiteretsu903", destination: Self.repository.deletingLastPathComponent())
            Group {
                if #available(macOS 26, *) {
                    links.buttonStyle(.glass)
                } else {
                    links.buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
            Button(L10n.tr("Open Source Licenses")) { showingLicenses = true }
                .buttonStyle(.link).font(.callout)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingLicenses) {
            VStack(spacing: 16) {
                Text(L10n.tr("Open Source Licenses")).font(.headline)
                ScrollView {
                    Text(licenseText).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button(L10n.tr("Done")) { showingLicenses = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .frame(width: 560, height: 440)
        }
    }

    private var links: some View {
        HStack(spacing: 12) {
            Link(destination: Self.repository) { Label("GitHub", systemImage: "arrow.up.right") }
            Link(destination: issueURL) { Label(L10n.tr("Report Issue"), systemImage: "arrow.up.right") }
        }
    }

    private var licenseText: String {
        [("GenieWarpMesh", "GenieWarpMesh-LICENSE.txt"), ("Rectangle", "Rectangle-LICENSE.txt"),
         ("Sparkle", "Sparkle-LICENSE.txt"), ("ProperMultitask", "LICENSE")].map { name, file in
            do {
                let text = try String(contentsOf: Bundle.main.resourceURL!.appending(path: file), encoding: .utf8)
                return "\(name)\n\n\(text)"
            } catch {
                return "\(name)\n\n\(error.localizedDescription)"
            }
        }.joined(separator: "\n\n")
    }
}
