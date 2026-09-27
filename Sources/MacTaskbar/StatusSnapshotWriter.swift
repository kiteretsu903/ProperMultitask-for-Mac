import Foundation

/// Diagnostic snapshots are disposable. The recovery journal deliberately does not use
/// this writer: journal writes must still succeed synchronously before moving a window.
final class StatusSnapshotWriter: @unchecked Sendable {
    // Callers hand over freshly assembled JSON value trees, never mutable AppKit objects.
    private struct Snapshot { let object: [String:Any]; let url: URL }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.mactaskbar.status-writer",qos: .utility)
    private var pending: Snapshot?
    private var running = false
    private var last: (url: URL,data: Data)? // worker-owned
    func submit(_ object: [String:Any], to url: URL) {
        lock.lock()
        pending = Snapshot(object: object,url: url)
        let start = !running; running = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }
    private func drain() {
        while true {
            lock.lock()
            guard let snapshot = pending else { running = false; lock.unlock(); return }
            pending = nil; lock.unlock()
            guard let data = try? JSONSerialization.data(withJSONObject: snapshot.object,options: [.prettyPrinted,.sortedKeys]) else { continue }
            if last?.url == snapshot.url, last?.data == data,
               FileManager.default.fileExists(atPath: snapshot.url.path) { continue }
            do {
                try FileManager.default.createDirectory(at: snapshot.url.deletingLastPathComponent(),withIntermediateDirectories: true)
                try data.write(to: snapshot.url,options: .atomic)
                last = (snapshot.url,data)
            } catch { /* A later status update retries; no recovery state is stored here. */ }
        }
    }
    /// For shutdown/fixtures that require the latest diagnostic file to be durable.
    func flush() { queue.sync {} }
}
