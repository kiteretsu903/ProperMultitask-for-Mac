import AppKit
import SwiftUI
import TaskbarCore

struct DockPreferences: Codable, Equatable {
    enum Edge: String, Codable { case left, right, bottom }
    var orientation: Edge?
    var autohide: Bool?
    static let recommended = Self(orientation: .right, autohide: true)
    private static let domain = "com.apple.dock" as CFString
    private static let keys = ["orientation", "autohide"]

    static func read() throws -> Self {
        guard CFPreferencesAppSynchronize(domain) else { throw CocoaError(.fileReadUnknown) }
        let values = CFPreferencesCopyMultiple(keys as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        return try PropertyListDecoder().decode(Self.self, from: data)
    }

    func apply() throws {
        var values: [String: Any] = [:]
        values["orientation"] = orientation?.rawValue
        values["autohide"] = autohide
        let removed = Self.keys.filter { values[$0] == nil }
        CFPreferencesSetMultiple(values as CFDictionary, removed as CFArray, Self.domain,
                                 kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard try Self.read() == self else { throw CocoaError(.fileWriteUnknown) }
        for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") {
            let pid = dock.processIdentifier
            if pid > 0 && kill(pid, SIGTERM) != 0 && errno != ESRCH {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }
}

struct DockPreferenceRow: View {
    let settings: Settings
    @State private var current: DockPreferences?
    @State private var previous: DockPreferences?
    @State private var error: String?

    private func refresh() {
        do {
            let live = try DockPreferences.read()
            current = live
            previous = try settings.previousDock.map {
                try PropertyListDecoder().decode(DockPreferences.self, from: $0)
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func change() {
        do {
            let live = try DockPreferences.read()
            guard live == current else { refresh(); return }
            if let previous, live == .recommended {
                try previous.apply()
                settings.previousDock = nil
            } else {
                settings.previousDock = try PropertyListEncoder().encode(live)
                try DockPreferences.recommended.apply()
            }
            refresh()
        } catch {
            refresh()
            self.error = error.localizedDescription
        }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("macOS Dock")).fontWeight(.medium)
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                } else if current?.autohide == true && (current?.orientation == .left || current?.orientation == .right) {
                    Text(current?.orientation == .left ? L10n.tr("Hidden on the left.") : L10n.tr("Hidden on the right."))
                        .foregroundStyle(.secondary).font(.callout)
                } else {
                    Text(L10n.tr("Move the Dock to the right and automatically hide it to make room for the taskbar."))
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if error != nil {
                Button(L10n.tr("Retry")) { refresh() }
            } else if current == .recommended && previous != nil {
                Button(L10n.tr("Undo")) { change() }
            } else if let current, current.autohide != true || current.orientation == nil || current.orientation == .bottom {
                Button(L10n.tr("Move & Hide")) { change() }
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }
}
