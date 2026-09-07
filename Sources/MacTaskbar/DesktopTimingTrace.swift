import AppKit

/// Opt-in diagnostic recording. No tracing or disk work during ordinary runs.
@MainActor enum DesktopTimingTrace {
    private static let path: String? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--desktop-timing-trace"), i+1 < args.count else { return nil }
        return args[i+1]
    }()
    private static var events: [[String:Any]] = []
    private static let writer = DispatchQueue(label: "app.mactaskbar.desktop-timing",qos: .utility)
    static func record(_ event: String, panel: BarPanel? = nil, revision: UInt64? = nil) {
        guard path != nil else { return }
        var row: [String:Any] = ["event":event,"uptime":ProcessInfo.processInfo.systemUptime]
        if let revision { row["revision"] = revision }
        if let panel {
            row["display"] = panel.displayID; row["window"] = panel.windowNumber
            row["prepared"] = panel.desktopPresentationSpace ?? 0; row["rendered"] = panel.renderedSpace ?? 0
            row["alpha"] = panel.alphaValue; row["pending"] = panel.desktopArrivalPending
            row["buttons"] = panel.buttons.map { $0.accessibilityIdentifier() }
        }
        events.append(row)
    }
    static func flush() {
        guard let path, !events.isEmpty else { return }
        let batch = events; events.removeAll(keepingCapacity: true)
        writer.async {
            let url = URL(fileURLWithPath: path)
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path,contents: nil) }
            guard let file = try? FileHandle(forWritingTo: url) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            for row in batch {
                guard var data = try? JSONSerialization.data(withJSONObject: row,options: [.sortedKeys]) else { continue }
                data.append(10); try? file.write(contentsOf: data)
            }
        }
    }
}
