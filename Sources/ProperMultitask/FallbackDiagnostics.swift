#if EXPERIMENTAL_DIAGNOSTICS
import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class FallbackLog: ObservableObject {
    enum Kind: String, Codable {
        case started, recovered, quit, hidden, disappeared, disabled, accessLost, shutdown, ended

        var title: String {
            switch self {
            case .started: return L10n.tr("Fallback started")
            case .recovered: return L10n.tr("AX recovered")
            case .quit: return L10n.tr("App quit")
            case .hidden: return L10n.tr("App hidden")
            case .disappeared: return L10n.tr("Window disappeared")
            case .disabled: return L10n.tr("Taskbar turned off")
            case .accessLost: return L10n.tr("Accessibility access lost")
            case .shutdown: return L10n.tr("ProperMultitask quit")
            case .ended: return L10n.tr("Fallback ended")
            }
        }
    }

    struct Event: Codable {
        let time: Date
        let app: String
        let bundleID: String
        let kind: Kind
        let duration: TimeInterval?
    }

    struct History {
        var events: [Event] = []
        var apps = Set<String>()
        var starts = 0
        var recoveries = 0

        mutating func append(_ event: Event) {
            events.append(event)
            apps.insert(event.bundleID)
            if event.kind == .started { starts += 1 }
            if event.kind == .recovered { recoveries += 1 }
        }
    }

    private let url: URL
    private let settings: Settings
    private let io = DispatchQueue(label: "app.propermultitask.fallback-log", qos: .utility)
    private var started: [String:TimeInterval] = [:]
    private(set) var history: History?
    @Published private(set) var errorMessage: String?
    var enabled: Bool {
        get { settings.logWindowServerFallback }
        set {
            objectWillChange.send()
            settings.logWindowServerFallback = newValue
        }
    }

    init(directory: URL, settings: Settings) {
        url = directory.appendingPathComponent("windowserver-fallback.jsonl")
        self.settings = settings
    }

    func recordChanges(from old: [String:WindowServerApp], to new: [String:WindowServerApp], scan: WindowScan) {
        for (bundle, app) in old where new[bundle]?.identity != app.identity {
            let id = app.identity
            let reason: Kind
            if !scan.runningPIDs.contains(id.pid) || scan.processLaunches[id.pid].map({ $0 != id.launched }) == true {
                reason = .quit
            } else if scan.serverWindowIDs?.contains(id.windowID) == false {
                reason = .disappeared
            } else if NSRunningApplication(processIdentifier: id.pid)?.isHidden == true {
                reason = .hidden
            } else if !scan.lifecycleOnly, scan.processLaunches[id.pid] != nil, !scan.failedWindowLists.contains(id.pid) {
                reason = .recovered
            } else {
                reason = .ended
            }
            record(app, reason)
        }
        for (bundle, app) in new where old[bundle]?.identity != app.identity {
            record(app, .started)
        }
    }

    func end(_ apps: [String:WindowServerApp], reason: Kind) {
        for app in apps.values { record(app, reason) }
    }

    private func record(_ app: WindowServerApp, _ kind: Kind) {
        let now = ProcessInfo.processInfo.systemUptime
        let duration = started.removeValue(forKey: app.bundleID).map { now - $0 }
        if kind == .started { started[app.bundleID] = now }
        guard enabled else { return }
        let event = Event(time: Date(), app: app.name, bundleID: app.bundleID, kind: kind, duration: duration)
        io.async { [url] in
            do {
                var data = try JSONEncoder().encode(event)
                data.append(10)
                do {
                    let file = try FileHandle(forWritingTo: url)
                    defer { try? file.close() }
                    try file.seekToEnd()
                    try file.write(contentsOf: data)
                } catch CocoaError.fileNoSuchFile {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                }
                DispatchQueue.main.async {
                    self.objectWillChange.send()
                    self.history?.append(event)
                }
            } catch {
                DispatchQueue.main.async { self.errorMessage = error.localizedDescription }
            }
        }
    }

    // Read once when General opens. Reads, appends and clears share the same order.
    func load() {
        guard history == nil else { return }
        io.async { [url] in
            do {
                let data = try Data(contentsOf: url)
                let decoder = JSONDecoder()
                var loaded = History()
                for line in data.split(separator: 10) {
                    loaded.append(try decoder.decode(Event.self, from: line))
                }
                DispatchQueue.main.async { [loaded] in
                    self.objectWillChange.send()
                    self.history = loaded
                }
            } catch CocoaError.fileReadNoSuchFile {
                DispatchQueue.main.async {
                    self.objectWillChange.send()
                    self.history = History()
                }
            } catch {
                DispatchQueue.main.async { self.errorMessage = error.localizedDescription }
            }
        }
    }

    func clear() {
        io.async { [url] in
            do {
                try Data().write(to: url, options: .atomic)
                DispatchQueue.main.async {
                    self.history = History()
                    self.errorMessage = nil
                }
            } catch {
                DispatchQueue.main.async { self.errorMessage = error.localizedDescription }
            }
        }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            io.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
}

struct FallbackDot: View {
    var body: some View {
        Circle().fill(.orange)
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 0.75))
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }
}

struct FallbackLogSection: View {
    @ObservedObject var log: FallbackLog

    var body: some View {
        Section {
            Toggle(isOn: $log.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Log WindowServer fallback events"))
                    Text(log.enabled
                         ? L10n.tr("App names, times, durations and exit reasons are saved on this Mac.")
                         : L10n.tr("Logging is off. Previous events are still available."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .accessibilityIdentifier("fallback-logging")
            .onAppear { log.load() }

            HStack(spacing: 6) {
                FallbackDot()
                Text(L10n.tr("An orange dot on an app icon means WindowServer fallback is active."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = log.errorMessage {
                Text(error).foregroundStyle(.red).font(.caption)
            }
            if let history = log.history {
                HStack(spacing: 18) {
                    statistic(L10n.tr("Fallbacks"), history.starts)
                    statistic(L10n.tr("Apps"), history.apps.count)
                    statistic(L10n.tr("AX recoveries"), history.recoveries)
                    Spacer(minLength: 0)
                    Button(L10n.tr("Clear")) { log.clear() }
                        .controlSize(.small).disabled(history.events.isEmpty)
                }
                if history.events.isEmpty {
                    Text(L10n.tr("No fallback events")).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(history.events.indices.reversed(), id: \.self) { index in
                                let event = history.events[index]
                                HStack(spacing: 10) {
                                    Text(event.time, format: .dateTime.month().day().hour().minute().second())
                                        .monospacedDigit().foregroundStyle(.secondary)
                                    Text(event.app).fontWeight(.medium)
                                    Spacer(minLength: 0)
                                    Text(event.kind.title)
                                    if let duration = event.duration {
                                        Text(Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, fractionalPart: .show(length: 1))))
                                            .monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 5)
                            }
                        }
                    }
                    .font(.callout)
                    .frame(maxHeight: 140)
                    .textSelection(.enabled)
                }
            }
        } header: {
            Text(L10n.tr("Experimental Build")).font(.headline)
        }
    }

    private func statistic(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            Text(count, format: .number).monospacedDigit().fontWeight(.medium)
        }
    }
}
#endif
