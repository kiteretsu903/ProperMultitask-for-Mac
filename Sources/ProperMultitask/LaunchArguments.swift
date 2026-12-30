import Foundation

enum LaunchArguments {
    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Options: Equatable {
        var showHelp = false
        var stateDirectory: URL
        var watchdogParentPID: Int32?
        var relaunchToAdvanced = false
        var writeStatusFile = false
        var refreshTraceURL: URL?
    }

    static let helpText = """
    ProperMultitask options:
      --state-dir PATH             Use a custom state directory
      --status-file                Write local status.json including window titles to the state directory
      --refresh-trace PATH         Write opt-in refresh diagnostics trace to PATH
      --watchdog PID               Run shortcut-lease recovery watchdog for parent PID
      --relaunch-advanced          Wait for the state directory and open Advanced settings
      -h, --help                   Print this help and exit
    """

    static func argumentValue(_ key: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count,
              !arguments[index + 1].isEmpty, !arguments[index + 1].hasPrefix("--") else { return nil }
        return arguments[index + 1]
    }

    static func parse(_ arguments: [String], defaultStateDirectory: URL) throws -> Options {
        if arguments.contains("--help") || arguments.contains("-h") {
            return Options(showHelp: true, stateDirectory: defaultStateDirectory)
        }
        var stateDirectory = defaultStateDirectory
        var watchdogParentPID: Int32?
        var relaunchToAdvanced = false
        var writeStatusFile = false
        var refreshTraceURL: URL?

        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--state-dir":
                guard index + 1 < arguments.count,
                      !arguments[index + 1].isEmpty,
                      !arguments[index + 1].hasPrefix("--") else {
                    throw Invalid(message: "--state-dir requires a PATH.")
                }
                stateDirectory = URL(fileURLWithPath: arguments[index + 1])
                index += 2
            case "--relaunch-advanced":
                relaunchToAdvanced = true
                index += 1
            case "--watchdog":
                guard index + 1 < arguments.count,
                      !arguments[index + 1].isEmpty,
                      !arguments[index + 1].hasPrefix("--"),
                      let pid = Int32(arguments[index + 1]), pid > 0 else {
                    throw Invalid(message: "--watchdog requires a positive parent PID.")
                }
                watchdogParentPID = pid
                index += 2
            case "--refresh-trace":
                guard index + 1 < arguments.count,
                      !arguments[index + 1].isEmpty,
                      !arguments[index + 1].hasPrefix("--") else {
                    throw Invalid(message: "--refresh-trace requires a PATH.")
                }
                refreshTraceURL = URL(fileURLWithPath: arguments[index + 1])
                index += 2
            case "--status-file":
                writeStatusFile = true
                index += 1
            default:
                if arg.hasPrefix("--") {
                    throw Invalid(message: "Unknown option: \(arg)")
                }
                index += 1
            }
        }
        return Options(
            showHelp: false,
            stateDirectory: stateDirectory,
            watchdogParentPID: watchdogParentPID,
            relaunchToAdvanced: relaunchToAdvanced,
            writeStatusFile: writeStatusFile,
            refreshTraceURL: refreshTraceURL
        )
    }
}
