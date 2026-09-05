import AppKit
import TaskbarCore

struct RecoveryJournal: Codable {
    var version = 1
    var ownerPID: Int32
    var windows: [ParkedWindow]
    static func read(_ url: URL) -> RecoveryJournal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

enum Recovery {
    static func run(journalURL: URL) -> Bool {
        guard var journal = RecoveryJournal.read(journalURL) else { return true }
        let displays = DisplayState.read().map(\.geometry)
        journal.windows = journal.windows.filter { record in
            guard let app = NSRunningApplication(processIdentifier: record.identity.pid), !app.isTerminated,
                  abs((app.launchDate?.timeIntervalSince1970 ?? 0) - record.identity.launched) < 0.01 else { return false }
            let application = AXUIElementCreateApplication(record.identity.pid)
            AXUIElementSetMessagingTimeout(application, 0.3)
            guard let windows = AX.windows(application) else { return true }
            guard let e = windows.first(where: { PrivateWindowAPI.shared.id($0) == record.identity.windowID }) else { return true }
            AXUIElementSetMessagingTimeout(e, 0.3)
            let target = Geometry.restoredFrame(record.original, preferredID: record.displayID, displays: displays)
            // If the user already moved the window to a usable location, respect that move.
            if let frame = AX.frame(e), !Geometry.approximatelyEqual(frame, record.parked),
               Geometry.owner(of: frame, displays: displays) != nil,
               !Geometry.isSafelyParked(frame, owner: record.displayID, displays: displays) { return false }
            guard AX.setFrame(e, target), let frame = AX.frame(e), Geometry.approximatelyEqual(frame, target) else { return true }
            return false
        }
        try? journal.write(journalURL)
        return journal.windows.isEmpty
    }
    static func watchdog(parent: Int32, journalURL: URL) {
        while kill(parent, 0) == 0 { usleep(500_000) }
        // Run on the initial thread so NSScreen is read on the main thread.
        for _ in 0..<5 {
            // A new taskbar process may already have taken responsibility for recovery.
            guard RecoveryJournal.read(journalURL)?.ownerPID == parent else { return }
            if run(journalURL: journalURL) { return }
            usleep(500_000)
        }
    }
}

final class Settings {
    let defaults: UserDefaults
    var changed: (() -> Void)?
    init(suite: String? = nil) { defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }
    var allSpaces: Bool { get { defaults.bool(forKey: "allSpaces") } set { defaults.set(newValue, forKey: "allSpaces"); changed?() } }
    var theme: String { get { defaults.string(forKey: "theme") ?? "system" } set { defaults.set(newValue, forKey: "theme"); changed?() } }
    // Standard blur only. Liquid Glass density belongs to the system and ignores this value.
    var backgroundOpacity: Double { get { defaults.object(forKey: "backgroundOpacity") as? Double ?? 0 } set { defaults.set(min(1,max(0,newValue)), forKey: "backgroundOpacity"); changed?() } }
    var liquidGlass: Bool {
        get {
            if #available(macOS 26.0, *) { return defaults.object(forKey: "liquidGlass") as? Bool ?? true }
            return false
        }
        set { defaults.set(newValue,forKey: "liquidGlass"); changed?() }
    }
    var floatingCapsules: Bool { get { defaults.bool(forKey: "floatingCapsules") } set { defaults.set(newValue,forKey: "floatingCapsules"); changed?() } }
    var cornerAnimation: Bool { get { defaults.object(forKey: "cornerAnimation") as? Bool ?? true } set { defaults.set(newValue, forKey: "cornerAnimation"); changed?() } }
    var previews: Bool { get { defaults.object(forKey: "previews") as? Bool ?? true } set { defaults.set(newValue, forKey: "previews"); changed?() } }
    var dark: Bool {
        theme == "black" || (theme == "system" && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua)
    }
}
