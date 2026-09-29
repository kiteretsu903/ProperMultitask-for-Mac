import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
import TaskbarCore

/// Diagnostic only: never changes window admission. All files remain local.
struct WindowIncidentGate {
    private var seen: [WindowIdentity:Double] = [:]
    mutating func reserve(_ id: WindowIdentity, frame: CGRect, layer: Int?, now: Double) -> Bool {
        guard (layer ?? 0) != 0 || (frame.width <= 240 && frame.height <= 160) else { return false }
        guard seen[id].map({ now-$0 >= 60 }) ?? true else { return false }
        if seen.count >= 256, let oldest = seen.min(by: { $0.value < $1.value })?.key { seen[oldest] = nil }
        seen[id] = now; return true
    }
}

final class WindowIncidentDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var gate = WindowIncidentGate()
    private var busy = false
    private var lastCapture = -Double.infinity
    private let logger: RuntimeDiagnostics
    private let directory: URL
    private let writer = DispatchQueue(label:"app.mactaskbar.window-evidence",qos:.utility)
    private var cleanupTimer: DispatchSourceTimer?
    init(directory: URL, logger: RuntimeDiagnostics) {
        self.directory = directory; self.logger = logger
        writer.async { Self.prune(directory) }
        let timer = DispatchSource.makeTimerSource(queue:writer)
        timer.schedule(deadline:.now()+3600,repeating:3600)
        timer.setEventHandler { Self.prune(directory) }
        cleanupTimer = timer; timer.resume()
    }
    deinit { cleanupTimer?.cancel() }
    func reserve(_ id: WindowIdentity, frame: CGRect, layer: Int?) -> String? {
        guard logger.windowCaptureToken != nil else { return nil }
        lock.lock(); defer { lock.unlock() }
        return gate.reserve(id,frame:frame,layer:layer,now:ProcessInfo.processInfo.systemUptime) ? UUID().uuidString : nil
    }
    func record(_ id: WindowIdentity, incident: String, fields: [String:Any], capture: Bool) {
        guard let captureToken = logger.windowCaptureToken else { return }
        var row = fields; row["incident"] = incident; row["token"] = id.token
        row["ownerPID"] = id.pid; row["window"] = id.windowID
        logger.record("window.candidate",fields:row)
        guard capture else {
            logger.record("window.capture",fields:["incident":incident,"outcome":"not-visible"]); return
        }
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        let allowed = !busy && now-lastCapture >= 2
        if allowed { busy = true; lastCapture = now }
        lock.unlock()
        guard allowed else {
            logger.record("window.capture",fields:["incident":incident,"outcome":"rate-limited"]); return
        }
        // No waiting queue, no scan blocking, and only one physical capture.
        Task { @MainActor [self] in
            do {
                guard logger.windowCaptureToken == captureToken else { release(); return }
                let image = try await Self.captureWindow(id)
                writer.async { [self] in
                    defer { release() }
                    do {
                        guard let file = try logger.withWindowCapture(captureToken, prepare: {
                            try Self.stage(image,directory:directory)
                        }, publish: { temporary in
                            let file = directory.appendingPathComponent(incident+".png")
                            // Same-directory rename is the sole publication boundary.
                            guard Darwin.rename(temporary.path,file.path) == 0 else {
                                throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
                            }
                            return file
                        }, discard: { temporary in
                            try? FileManager.default.removeItem(at:temporary)
                        }) else { return }
                        Self.prune(directory)
                        logger.record("window.capture",fields:["incident":incident,"outcome":"saved","file":file.lastPathComponent,
                            "width":image.width,"height":image.height])
                    } catch { logger.record("window.capture",fields:["incident":incident,"outcome":"write-failed","error":String(describing:error)]) }
                }
            } catch {
                logger.record("window.capture",fields:["incident":incident,"outcome":"unavailable","error":String(describing:error)])
                release()
            }
        }
    }
    private func release() { lock.lock(); busy = false; lock.unlock() }
    enum CaptureError: Error { case permission, staleProcess, vanished, invalidSize, encoding
        case ownerMismatch(Int32?) }
    @MainActor static func captureWindow(_ id: WindowIdentity) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.permission }
        guard let app = NSRunningApplication(processIdentifier:id.pid), ProcessLaunch.matches(id,app:app) else { throw CaptureError.staleProcess }
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
        guard let window = content.windows.first(where: { $0.windowID == id.windowID }) else { throw CaptureError.vanished }
        guard window.owningApplication?.processID == id.pid else { throw CaptureError.ownerMismatch(window.owningApplication?.processID) }
        let filter = SCContentFilter(desktopIndependentWindow:window)
        let size = filter.contentRect.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { throw CaptureError.invalidSize }
        let scale = min(CGFloat(filter.pointPixelScale),1024/max(size.width,size.height))
        let config = SCStreamConfiguration()
        config.width = max(1,Int(ceil(size.width*scale))); config.height = max(1,Int(ceil(size.height*scale)))
        config.showsCursor = false; config.ignoreShadowsSingleWindow = true; config.shouldBeOpaque = false
        config.colorSpaceName = CGColorSpace.sRGB
        if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
        let image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        guard ProcessLaunch.matches(id,app:app) else { throw CaptureError.staleProcess }
        return image
    }
    static func stage(_ image: CGImage, directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { throw CaptureError.encoding }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.encoding }
        let file = directory.appendingPathComponent(".capture-"+UUID().uuidString+".tmp")
        do {
            try (data as Data).write(to:file,options:.atomic)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
            return file
        } catch {
            try? fm.removeItem(at:file)
            throw error
        }
    }
    /// 24 images, 32 MiB total, 24 hours; cleanup also runs hourly and at startup.
    static func prune(_ directory: URL, now: Date = Date()) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey])) ?? []
        // A process can exit between staging and publication. Apply the same age
        // limit to our abandoned temporary images without touching unrelated files.
        for file in files where file.lastPathComponent.hasPrefix(".capture-") && file.pathExtension == "tmp" {
            if let date = try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
               now.timeIntervalSince(date) > 86400 { try? fm.removeItem(at:file) }
        }
        let rows = files.filter { $0.pathExtension == "png" }.compactMap { file -> (URL,Date,Int)? in
            guard let values = try? file.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]) else { return nil }
            return (file,values.contentModificationDate ?? .distantPast,values.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var count = 0, bytes = 0
        for (file,date,size) in rows {
            if now.timeIntervalSince(date) > 86400 || count >= 24 || bytes+size > 32*1024*1024 { try? fm.removeItem(at:file) }
            else { count += 1; bytes += size }
        }
    }
}
