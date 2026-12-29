import AppKit
import SwiftUI
import TaskbarCore

@MainActor struct AboutView: View {
    static let repository = URL(string: "https://github.com/kiteretsu903/ProperMultitask-for-Mac")!
    private static let window: NSWindow = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.title = L10n.tr("About ProperMultitask")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }()

    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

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
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 96, height: 96).accessibilityHidden(true)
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
        .padding(.top, 10)
        .padding(.bottom, 46)
        .frame(width: 380)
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
         ("ProperMultitask", "LICENSE")].map { name, file in
            do {
                let text = try String(contentsOf: Bundle.main.resourceURL!.appending(path: file), encoding: .utf8)
                return "\(name)\n\n\(text)"
            } catch {
                return "\(name)\n\n\(error.localizedDescription)"
            }
        }.joined(separator: "\n\n")
    }
}
