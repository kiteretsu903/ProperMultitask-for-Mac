import Foundation

/// Independently switchable bounded evidence, independent of UI automation and screen capture.
/// Producers only append small rows. Encoding, deduplication and rotation are off-main.
final class RuntimeDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "app.mactaskbar.runtime-diagnostics",qos: .utility)
    private let url: URL
    private let limit: Int
    private var rows: [([String:Any],String?)] = []
    private var dropped = 0
    private var signatures: [String:Data] = [:] // writer queue only
    private var timer: DispatchSourceTimer?
    private var motionTimer: DispatchSourceTimer?
    private var motion: (id: String,started: Double,pending: Bool,maxDelay: Double)?
    private let session = UUID().uuidString
    private var windowLogging = true
    private var animationLogging = true
    private var captureGeneration = UUID()
    private let automatic: Bool

    // The generation invalidates screenshots already in flight across off/on toggles.
    var windowCaptureToken: UUID? {
        lock.lock(); defer { lock.unlock() }
        return windowLogging ? captureGeneration : nil
    }
    /// Prepare bytes and a temporary file without owning the main-thread producer
    /// lock. Only the final rename belongs in publish, serialized with off/on.
    func withWindowCapture<Prepared,Result>(_ token: UUID, prepare: () throws -> Prepared,
        publish: (Prepared) throws -> Result, discard: (Prepared) -> Void) rethrows -> Result? {
        guard windowCaptureToken == token else { return nil }
        let prepared = try prepare()
        defer { discard(prepared) }
        lock.lock(); defer { lock.unlock() }
        guard windowLogging, token == captureGeneration else { return nil }
        return try publish(prepared)
    }
    private func allows(_ event: String) -> Bool {
        if event.hasPrefix("window.") || event.hasPrefix("inventory.") || event == "bar.layout" { return windowLogging }
        if event.hasPrefix("animation.") || event.hasPrefix("main.") || event.hasPrefix("input.") || event == "runtime.panels" { return animationLogging }
        return windowLogging || animationLogging
    }
    func configure(windows: Bool, animation: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard windows != windowLogging || animation != animationLogging else { return }
        if windows != windowLogging { captureGeneration = UUID() }
        windowLogging = windows; animationLogging = animation
        writer.async { [weak self] in self?.signatures.removeAll(keepingCapacity:true) }
        rows.removeAll { !allows($0.0["event"] as? String ?? "") }
        if !animation { motion = nil; motionTimer?.cancel(); motionTimer = nil }
        if !windows && !animation { timer?.cancel(); timer = nil }
        else if automatic && timer == nil { startDrainTimer() }
    }
    private func startDrainTimer() {
        let source = DispatchSource.makeTimerSource(queue:writer)
        source.schedule(deadline:.now()+2,repeating:2,leeway:.milliseconds(250))
        source.setEventHandler { [weak self] in self?.drain() }
        timer = source; source.resume()
    }

    init(directory: URL,limit: Int = 2*1024*1024,automatic: Bool = true) {
        url = directory.appendingPathComponent("runtime.jsonl"); self.limit = limit; self.automatic = automatic
        if automatic { startDrainTimer() }
        record("session.start",fields: ["os":ProcessInfo.processInfo.operatingSystemVersionString,
                                        "executable":Bundle.main.executableURL?.lastPathComponent ?? "unknown"])
    }
    deinit { timer?.cancel(); motionTimer?.cancel() }
    func record(_ event: String,fields: [String:Any] = [:],changedKey: String? = nil) {
        var row = fields
        row["event"] = event
        lock.lock(); defer { lock.unlock() }
        guard allows(event) else { return }
        if rows.count >= 512 { dropped += 1; return }
        row["time"] = Date().timeIntervalSince1970
        row["uptime"] = ProcessInfo.processInfo.systemUptime
        row["pid"] = ProcessInfo.processInfo.processIdentifier
        row["session"] = session
        rows.append((row,changedKey))
    }
    func beginMotion(_ fields: [String:Any]) {
        endMotion(fields: ["outcome":"interrupted"])
        let id = UUID().uuidString
        lock.lock()
        guard animationLogging else { lock.unlock(); return }
        motion = (id,ProcessInfo.processInfo.systemUptime,false,0)
        lock.unlock()
        var row = fields; row["motionID"] = id
        record("animation.begin",fields: row)
        let pulse = DispatchSource.makeTimerSource(queue: writer)
        pulse.schedule(deadline: .now()+0.1,repeating: 0.1,leeway: .milliseconds(10))
        pulse.setEventHandler { [weak self] in self?.probeMain(id: id) }
        motionTimer = pulse; pulse.resume()
    }
    private func probeMain(id: String) {
        lock.lock()
        guard var current = motion, current.id == id, !current.pending else { lock.unlock(); return }
        current.pending = true; motion = current
        lock.unlock()
        let sent = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let delay = ProcessInfo.processInfo.systemUptime-sent
            self.lock.lock()
            guard var current = self.motion, current.id == id else { self.lock.unlock(); return }
            current.pending = false; current.maxDelay = max(current.maxDelay,delay); self.motion = current
            self.lock.unlock()
            if delay > 0.025 { self.record("main.response-delay",fields: ["motionID":id,"seconds":delay]) }
        }
    }
    func endMotion(fields: [String:Any]) {
        motionTimer?.cancel(); motionTimer = nil
        lock.lock(); let current = motion; motion = nil; lock.unlock()
        guard let current else { return }
        var row = fields
        row["motionID"] = current.id
        row["elapsed"] = ProcessInfo.processInfo.systemUptime-current.started
        row["maxMainResponseDelay"] = current.maxDelay
        row["thermalState"] = ProcessInfo.processInfo.thermalState.rawValue
        row["lowPowerMode"] = ProcessInfo.processInfo.isLowPowerModeEnabled
        record("animation.end",fields: row)
    }
    func flush(wait: Bool = false) {
        if wait { writer.sync { drain() } }
        else { writer.async { self.drain() } }
    }
    private func drain() {
        lock.lock(); let batch = rows; rows.removeAll(keepingCapacity: true)
        let lost = dropped; dropped = 0; lock.unlock()
        guard !batch.isEmpty || lost > 0 else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),withIntermediateDirectories: true)
        var records = batch
        if lost > 0 { records.append((["event":"log.dropped","count":lost,"time":Date().timeIntervalSince1970],nil)) }
        for (row,key) in records {
            if let key {
                var stable = row; stable["time"] = nil; stable["uptime"] = nil
                guard let signature = try? JSONSerialization.data(withJSONObject:stable,options:[.sortedKeys]) else { continue }
                if signatures[key] == signature { continue }
                if signatures.count >= 128 { signatures.removeAll(keepingCapacity:true) }
                signatures[key] = signature
            }
            guard var data = try? JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]),data.count <= 128*1024 else { continue }
            data.append(10)
            let size = ((try? FileManager.default.attributesOfItem(atPath:url.path)[.size]) as? NSNumber)?.intValue ?? 0
            if size+data.count > limit {
                for index in stride(from: 3,through: 1,by: -1) {
                    let dst = URL(fileURLWithPath:url.path+".\(index)")
                    let src = index == 1 ? url : URL(fileURLWithPath:url.path+".\(index-1)")
                    try? FileManager.default.removeItem(at:dst)
                    try? FileManager.default.moveItem(at:src,to:dst)
                }
            }
            if !FileManager.default.fileExists(atPath:url.path) { FileManager.default.createFile(atPath:url.path,contents:nil) }
            guard let file = try? FileHandle(forWritingTo:url) else { continue }
            _ = try? file.seekToEnd(); try? file.write(contentsOf:data); try? file.close()
        }
    }
}
