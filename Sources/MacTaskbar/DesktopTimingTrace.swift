import AppKit

/// Opt-in diagnostic recording. No tracing or disk work during ordinary runs.
@MainActor enum DesktopTimingTrace {
    private static let path: String? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--desktop-timing-trace"), i+1 < args.count else { return nil }
        return args[i+1]
    }()
    // Share the bounded trace buffer: a slow destination must not retain an
    // unbounded queue of per-refresh batches during a motion investigation.
    private static let trace = path.map { RefreshDiagnostics(url: URL(fileURLWithPath: $0)) }
    static func record(_ event: String, panel: BarPanel? = nil, revision: UInt64? = nil) {
        guard let trace else { return }
        var row: [String:Any] = [:]
        if let revision { row["revision"] = revision }
        if let panel {
            row["display"] = panel.displayID; row["window"] = panel.windowNumber
            row["prepared"] = panel.desktopPresentationSpace ?? 0; row["rendered"] = panel.renderedSpace ?? 0
            row["alpha"] = panel.alphaValue; row["pending"] = panel.desktopArrivalPending
            row["buttons"] = panel.buttons.map { $0.accessibilityIdentifier() }
        }
        trace.record(event,fields: row)
    }
    static func flush() {
        trace?.flush()
    }
}
