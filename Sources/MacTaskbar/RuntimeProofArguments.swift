import Foundation

enum RuntimeProofArguments {
    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    /// Validate before constructing a controller that can persist catalogue and layout state.
    static func validate(_ arguments: [String], normalDirectory: URL, currentBundleIdentifier: String? = nil,
                         bundleIdentifier: (Int32) -> String?) throws -> Int32? {
        if let retired = ["--recover","--verify-sdr","--verify-sdr-only"].first(where: arguments.contains) {
            throw Invalid(message:"Unsupported argument: \(retired).")
        }
        let modes = ["--shelf-proof","--work-area-proof","--e2e"].filter(arguments.contains)
        guard currentBundleIdentifier != "app.mactaskbar.reliability-proof" || modes == ["--shelf-proof"] else {
            throw Invalid(message:"The reliability proof app requires --shelf-proof and isolated state on every launch.")
        }
        guard modes.count <= 1 else { throw Invalid(message:"Runtime proof modes cannot be combined.") }
        guard let mode = modes.first else { return nil }
        func value(_ key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), index+1 < arguments.count,
                  !arguments[index+1].isEmpty, !arguments[index+1].hasPrefix("--") else { return nil }
            return arguments[index+1]
        }
        guard let path = value("--state-dir") else {
            throw Invalid(message:"\(mode) requires an explicit isolated --state-dir PATH.")
        }
        // URL equality also compares its directory/trailing-slash representation.
        // Filesystem isolation depends on the resolved path instead.
        let directory = URL(fileURLWithPath:path).resolvingSymlinksInPath().standardizedFileURL.path
        guard directory != normalDirectory.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw Invalid(message:"\(mode) cannot use the normal app state directory.")
        }
        guard mode == "--work-area-proof" else { return nil }
        guard let raw = value(mode), let pid = Int32(raw), pid > 0,
              bundleIdentifier(pid) == "app.mactaskbar.work-area-proof" else {
            throw Invalid(message:"Work-area proof requires the positive PID of its disposable fixture.")
        }
        return pid
    }
}
