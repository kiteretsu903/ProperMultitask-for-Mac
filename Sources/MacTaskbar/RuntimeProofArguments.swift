import Foundation

enum RuntimeProofArguments {
    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    static let helpText = """
    ProperTaskbar options:
      --state-dir PATH             Use a custom state directory (required for proof modes)
      --shelf-proof                Run isolated App Panel proof mode (requires --state-dir)
      --shelf-proof-app-root PATH  Custom application root directory for --shelf-proof
      --show-shelf                 Open App Panel immediately in --shelf-proof mode
      --work-area-proof PID        Run bounded work-area proof against fixture PID (requires --state-dir)
      --e2e                        Run integrated E2E mode (requires --state-dir)
      --status-file                Write status.json telemetry to state directory
      --watchdog PID               Run shortcut-lease recovery watchdog for parent PID
      -h, --help                   Print this help and exit
    """
    static func argumentValue(_ key: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: key), index+1 < arguments.count,
              !arguments[index+1].isEmpty, !arguments[index+1].hasPrefix("--") else { return nil }
        return arguments[index+1]
    }
    /// Validate before constructing a controller that can persist catalogue and layout state.
    static func validate(_ arguments: [String], normalDirectory: URL, currentBundleIdentifier: String? = nil,
                         bundleIdentifier: (Int32) -> String?) throws -> Int32? {
        let modes = ["--shelf-proof","--work-area-proof","--e2e"].filter(arguments.contains)
        guard currentBundleIdentifier != "app.mactaskbar.reliability-proof" || modes == ["--shelf-proof"] else {
            throw Invalid(message:"The reliability proof app requires --shelf-proof and isolated state on every launch.")
        }
        guard modes.count <= 1 else { throw Invalid(message:"Runtime proof modes cannot be combined.") }
        guard let mode = modes.first else { return nil }
        guard let path = argumentValue("--state-dir", in: arguments) else {
            throw Invalid(message:"\(mode) requires an explicit isolated --state-dir PATH.")
        }
        let directory = URL(fileURLWithPath:path).resolvingSymlinksInPath().standardizedFileURL.path
        guard directory != normalDirectory.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw Invalid(message:"\(mode) cannot use the normal app state directory.")
        }
        guard mode == "--work-area-proof" else { return nil }
        guard let raw = argumentValue(mode, in: arguments), let pid = Int32(raw), pid > 0,
              bundleIdentifier(pid) == "app.mactaskbar.work-area-proof" else {
            throw Invalid(message:"Work-area proof requires the positive PID of its disposable fixture.")
        }
        return pid
    }
}
