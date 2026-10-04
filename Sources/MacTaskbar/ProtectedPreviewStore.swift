import AppKit
import ImageIO

/// Session-only last-good images. The index owns file metadata, never decoded
/// pixels, so ordinary cache eviction and memory pressure can release all RAM.
@MainActor final class ProtectedPreviewStore<Key: Hashable> {
    private struct Entry {
        let url: URL
        let size: CGSize
        let bytes: Int
    }
    private var entries: [Key:Entry] = [:]
    private var writes: [Key:UUID] = [:]
    private let queue = DispatchQueue(label:"app.mactaskbar.protected-previews",qos:.utility)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mac-taskbar-previews-"+UUID().uuidString,isDirectory:true)
    var count: Int { entries.count }
    var diskBytes: Int { entries.values.reduce(0) { $0+$1.bytes } }

    func save(_ image: CGImage, size: CGSize, for key: Key, replacing: (Key) -> Bool) async {
        let ticket=UUID(), url=directory.appendingPathComponent(UUID().uuidString+".png")
        for old in writes.keys.filter({ $0 == key || replacing($0) }) { writes[old]=nil }
        writes[key]=ticket
        let directory=directory
        let bytes: Int? = await withCheckedContinuation { continuation in
            queue.async {
                do {
                    if !FileManager.default.fileExists(atPath:directory.path) {
                        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                    }
                    let data=NSMutableData()
                    guard let destination=CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil) else { continuation.resume(returning:nil); return }
                    CGImageDestinationAddImage(destination,image,nil)
                    guard CGImageDestinationFinalize(destination) else { continuation.resume(returning:nil); return }
                    try (data as Data).write(to:url,options:.atomic)
                    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
                    continuation.resume(returning:data.length)
                } catch { try? FileManager.default.removeItem(at:url); continuation.resume(returning:nil) }
            }
        }
        guard writes[key] == ticket else { removeFile(url); return }
        writes[key]=nil
        guard let bytes else { return }
        // Keep only the most recent thumbnail and full-size variant per window.
        for old in entries.keys.filter({ $0 == key || replacing($0) }) {
            if let entry=entries.removeValue(forKey:old) { removeFile(entry.url) }
        }
        entries[key]=Entry(url:url,size:size,bytes:bytes)
    }
    func load(_ key: Key) async -> NSImage? {
        guard let entry=entries[key] else { return nil }
        let image: CGImage? = await withCheckedContinuation { continuation in
            queue.async {
                guard let source=CGImageSourceCreateWithURL(entry.url as CFURL,nil) else { continuation.resume(returning:nil); return }
                continuation.resume(returning:CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary))
            }
        }
        guard entries[key]?.url == entry.url, let image else { return nil }
        return NSImage(cgImage:image,size:entry.size)
    }
    func remove(where shouldRemove: (Key) -> Bool) {
        for key in writes.keys.filter(shouldRemove) { writes[key]=nil }
        for key in entries.keys.filter(shouldRemove) {
            if let entry=entries.removeValue(forKey:key) { removeFile(entry.url) }
        }
    }
    func cancelWrites() { writes.removeAll() }
    func clear() { remove { _ in true } }
    func shutdown() {
        clear()
        let directory=directory
        queue.sync { try? FileManager.default.removeItem(at:directory) }
    }
    private func removeFile(_ url: URL) { queue.async { try? FileManager.default.removeItem(at:url) } }
    deinit {
        let directory=directory
        queue.async { try? FileManager.default.removeItem(at:directory) }
    }
}
