import Foundation

/// Bounded summaries are always available; detailed rows and disk I/O require
/// --refresh-trace PATH. No titles, screenshots or AX content are recorded.
final class RefreshDiagnostics: @unchecked Sendable {
    static let shared = RefreshDiagnostics()
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "app.mactaskbar.refresh-trace",qos: .utility)
    private var counts: [String:Int] = [:]
    private var timings: [String:(count: Int,total: Double,max: Double)] = [:]
    private var rows: [[String:Any]] = []
    private var dropped = 0
    private var writing = false
    private let url: URL?
    private let writeRows: ([[String:Any]],URL) -> Void
    init(url: URL? = nil, writeRows: (([[String:Any]],URL) -> Void)? = nil) {
        self.writeRows = writeRows ?? Self.appendRows
        let args = ProcessInfo.processInfo.arguments
        if let url { self.url = url }
        else if let index = args.firstIndex(of: "--refresh-trace"), index+1 < args.count {
            self.url = URL(fileURLWithPath: args[index+1])
        } else { self.url = nil }
    }
    func record(_ event: String, fields: [String:Any] = [:], elapsed: Double? = nil) {
        lock.lock(); defer { lock.unlock() }
        counts[event,default: 0] += 1
        if let elapsed {
            var metric = timings[event] ?? (0,0,0)
            metric.count += 1; metric.total += elapsed; metric.max = max(metric.max,elapsed)
            timings[event] = metric
        }
        guard url != nil else { return }
        if rows.count >= 512 { rows.removeFirst(); dropped += 1 }
        var row = fields
        row["event"] = event; row["uptime"] = ProcessInfo.processInfo.systemUptime
        if let elapsed { row["elapsed"] = elapsed }
        rows.append(row)
    }
    func snapshot() -> [String:Any] {
        lock.lock(); defer { lock.unlock() }
        return ["counts":counts,"timings":timings.mapValues {
            ["count":Double($0.count),"totalSeconds":$0.total,"maxSeconds":$0.max]
        },"droppedTraceRows":dropped,"bufferedTraceRows":rows.count]
    }
    func flush(wait: Bool = false) {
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
