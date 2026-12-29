import Foundation

/// Coalesces disposable diagnostic snapshots without blocking the caller.
final class StatusSnapshotWriter: @unchecked Sendable {
    // Callers hand over freshly assembled JSON value trees, never mutable AppKit objects.
    private struct Snapshot { let object: [String:Any]; let url: URL }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.propermultitask.status-writer",qos: .utility)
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
            do {
                let data = try JSONSerialization.data(withJSONObject: snapshot.object,options: [.prettyPrinted,.sortedKeys])
                if last?.url == snapshot.url, last?.data == data,
                   FileManager.default.fileExists(atPath: snapshot.url.path) { continue }
                try FileManager.default.createDirectory(at: snapshot.url.deletingLastPathComponent(),withIntermediateDirectories: true)
                try data.write(to: snapshot.url,options: .atomic)
                last = (snapshot.url,data)
            } catch {
                NSLog("StatusSnapshotWriter failed for %@: %@", snapshot.url.path, error.localizedDescription)
            }
        }
    }
    /// For shutdown/fixtures that require the latest diagnostic file to be durable.
    func flush() { queue.sync {} }
}
