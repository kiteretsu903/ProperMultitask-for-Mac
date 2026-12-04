import Foundation

/// Opt-in diagnostic trace. Returns immediately when disabled; detailed rows
/// and disk I/O require --refresh-trace PATH (or proof/status flags).
final class RefreshDiagnostics: @unchecked Sendable {
    static var shared = RefreshDiagnostics()
    let enabled: Bool
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "app.mactaskbar.refresh-trace",qos: .utility)
    private var counts: [String:Int] = [:]
    private var timings: [String:(count: Int,total: Double,max: Double)] = [:]
    private var rows: [[String:Any]] = []
    private var dropped = 0
    private var writing = false
    private let url: URL?
    private let writeRows: ([[String:Any]],URL) -> Void
    init(url: URL? = nil, enabled: Bool? = nil, writeRows: (([[String:Any]],URL) -> Void)? = nil) {
        self.writeRows = writeRows ?? Self.appendRows
        let args = ProcessInfo.processInfo.arguments
        if let url { self.url = url }
        else if let index = args.firstIndex(of: "--refresh-trace"), index+1 < args.count {
            self.url = URL(fileURLWithPath: args[index+1])
        } else { self.url = nil }
        let optInArgs = ["--refresh-trace","--status-file","--shelf-proof","--work-area-proof","--e2e"]
        self.enabled = enabled ?? (self.url != nil || optInArgs.contains(where: args.contains))
    }
    func record(_ event: String, fields: @autoclosure () -> [String:Any] = [:], elapsed: Double? = nil) {
        guard enabled else { return }
        let resolvedFields = fields()
        lock.lock(); defer { lock.unlock() }
        counts[event,default: 0] += 1
        if let elapsed {
            var metric = timings[event] ?? (0,0,0)
            metric.count += 1; metric.total += elapsed; metric.max = max(metric.max,elapsed)
            timings[event] = metric
        }
        guard url != nil else { return }
        if rows.count >= 512 { rows.removeFirst(); dropped += 1 }
        var row = resolvedFields
        row["event"] = event; row["uptime"] = ProcessInfo.processInfo.systemUptime
        if let elapsed { row["elapsed"] = elapsed }
        rows.append(row)
    }
    func snapshot() -> [String:Any] {
        guard enabled else { return [:] }
        lock.lock(); defer { lock.unlock() }
        return ["counts":counts,"timings":timings.mapValues {
            ["count":Double($0.count),"totalSeconds":$0.total,"maxSeconds":$0.max]
        },"droppedTraceRows":dropped,"bufferedTraceRows":rows.count]
    }
    func flush(wait: Bool = false) {
        guard enabled, url != nil else { return }
        lock.lock()
        if let url, !writing, !rows.isEmpty {
            let batch = rows; rows.removeAll(keepingCapacity: true); writing = true
            writer.async {
                self.writeRows(batch,url)
                self.lock.lock(); self.writing = false; self.lock.unlock()
                // Flushes received during disk I/O leave at most one bounded
                // buffer. Drain it even when no later UI update arrives.
                self.flush()
            }
        }
        lock.unlock()
        if wait {
            writer.sync {}
            // A previous batch may have been writing when this call started.
            flush()
            writer.sync {}
        }
    }
    private static func appendRows(_ rows: [[String:Any]], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path,contents: nil) }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        for row in rows {
            guard var data = try? JSONSerialization.data(withJSONObject: row,options: [.sortedKeys]) else { continue }
            data.append(10); try? file.write(contentsOf: data)
        }
    }
}
