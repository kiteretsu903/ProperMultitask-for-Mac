import Foundation
import CoreGraphics
import ImageIO
import CryptoKit

/// App-owned disposable cache. File work is performed only by artwork workers.
struct ShelfIconStore: Sendable {
    let directory: URL
    private func file(_ id: String, extension suffix: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x",$0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension(suffix)
    }
    func load(_ key: ArtworkQueue.Key, current: Bool) -> CGImage? {
        if current {
            guard let data = try? Data(contentsOf: file(key.id,extension: "json")),
                  let saved = try? JSONDecoder().decode(ArtworkQueue.Key.self,from: data), saved == key else { return nil }
        }
        guard let source = CGImageSourceCreateWithURL(file(key.id,extension: "png") as CFURL,nil) else { return nil }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceThumbnailMaxPixelSize:key.pixels,kCGImageSourceShouldCacheImmediately:true]
        return CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
    }
    /// Only known, hash-named entries in this disposable cache are removed.
    /// The queue invokes this at a worker barrier, so it cannot race load/save.
    func prune(retaining ids: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let key = try? JSONDecoder().decode(ArtworkQueue.Key.self,from: data),
                  !ids.contains(key.id), url.lastPathComponent == file(key.id,extension: "json").lastPathComponent else { continue }
            try? FileManager.default.removeItem(at: file(key.id,extension: "png"))
            try? FileManager.default.removeItem(at: url)
        }
    }
    func save(_ image: CGImage, key: ArtworkQueue.Key) {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil) else { return }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { return }
        do {
            try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
            try (data as Data).write(to: file(key.id,extension: "png"),options: .atomic)
            try JSONEncoder().encode(key).write(to: file(key.id,extension: "json"),options: .atomic)
        } catch { /* In-memory artwork remains available if the cache cannot be written. */ }
    }
}
