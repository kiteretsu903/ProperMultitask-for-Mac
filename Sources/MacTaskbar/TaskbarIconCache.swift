import AppKit
import TaskbarCore

struct TaskbarAppIdentity: Hashable {
    let pid: Int32
    let launched: TimeInterval
    init(pid: Int32, launched: TimeInterval) { self.pid = pid; self.launched = launched }
    init(_ window: WindowIdentity) { self.init(pid: window.pid,launched: window.launched) }
}

// Confined to the inventory worker. Renderers receive immutable image snapshots,
// never a request that could load an application icon on the main thread.
final class TaskbarIconCache {
    private struct Entry {
        let image: NSImage
        let checked: TimeInterval
        let digest: UInt64
    }
    private var entries: [TaskbarAppIdentity:Entry] = [:]
    func image(for app: TaskbarAppIdentity, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
               load: () -> NSImage?) -> NSImage? {
        if let entry = entries[app], now-entry.checked < 60 { return entry.image }
        // Periodic refresh supports changing app artwork without clearing a live
        // icon first. A transient lookup failure preserves the previous image.
        guard let candidate = load() else {
            if let existing = entries[app] {
                entries[app] = Entry(image: existing.image, checked: now, digest: existing.digest)
                return existing.image
            }
            return nil
        }
        let digest = Self.digest(of: candidate)
        if let existing = entries[app], existing.digest == digest {
            entries[app] = Entry(image: existing.image, checked: now, digest: digest)
            return existing.image
        }
        entries[app] = Entry(image: candidate, checked: now, digest: digest)
        return candidate
    }
    func image(for app: TaskbarAppIdentity, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
               preparedFrom source: () -> NSImage?) -> NSImage? {
        if let entry = entries[app], now-entry.checked < 60 { return entry.image }
        guard let prepared = Self.prepareWithDigest(source()) else {
            if let existing = entries[app] {
                entries[app] = Entry(image: existing.image, checked: now, digest: existing.digest)
                return existing.image
            }
            return nil
        }
        if let existing = entries[app], existing.digest == prepared.digest {
            entries[app] = Entry(image: existing.image, checked: now, digest: prepared.digest)
            return existing.image
        }
        entries[app] = Entry(image: prepared.image, checked: now, digest: prepared.digest)
        return prepared.image
    }
    func retain(_ apps: Set<TaskbarAppIdentity>) { entries = entries.filter { apps.contains($0.key) } }

    static func prepare(_ image: NSImage?) -> NSImage? {
        prepareWithDigest(image)?.image
    }

    private static func prepareWithDigest(_ image: NSImage?) -> (image: NSImage, digest: UInt64)? {
        guard let image else { return nil }
        var rect = NSRect(x: 0,y: 0,width: 128,height: 128)
        let source = image.cgImage(forProposedRect: &rect,context: nil,hints: nil)
        // Preserve the artwork's RGB profile; SDR does not require clipping its gamut.
        let space = source?.colorSpace.flatMap { profile in
            profile.model == .rgb ? CGColorSpaceCreateCopyWithStandardRange(profile) : nil
        } ?? CGColorSpace(name:CGColorSpace.displayP3)
        guard let space,
              let context = CGContext(data: nil,width: 128,height: 128,bitsPerComponent: 8,bytesPerRow: 0,
                                      space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return (image, digest(of: image))
        }
        context.interpolationQuality = .high
        if let source { context.draw(source,in: CGRect(x: 0,y: 0,width: 128,height: 128)) }
        else {
            // Native icon recipes need AppKit drawing; many valid application
            // icons expose no direct CGImage representation on current macOS.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context,flipped: false)
            image.draw(in: NSRect(x: 0,y: 0,width: 128,height: 128),from: .zero,operation: .copy,fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let bitmap = context.makeImage() else { return (image, digest(of: image)) }
        let (body, rawDigest) = visibleBodyAndDigest(in: context, isTemplate: image.isTemplate)
        let face = bitmap.cropping(to:body) ?? bitmap
        let prepared = NSImage(cgImage:face,size:NSSize(width:face.width,height:face.height))
        prepared.isTemplate = image.isTemplate
        return (prepared, rawDigest)
    }

    private static func digest(of image: NSImage) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        func mix(_ value: UInt64) {
            hash ^= value
            hash &*= 1099511628211
        }
        mix(image.isTemplate ? 1 : 0)
        mix(UInt64(bitPattern: Int64((image.size.width * 100).rounded())))
        mix(UInt64(bitPattern: Int64((image.size.height * 100).rounded())))
        let side = max(1, min(64, Int(max(image.size.width, image.size.height).rounded())))
        if let space = CGColorSpace(name: CGColorSpace.displayP3),
           let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
           let bytes = context.data {
            var rect = NSRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))
            if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                context.draw(cg, in: rect)
            } else {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                image.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
            }
            let count = (side * side)
            let words = bytes.assumingMemoryBound(to: UInt32.self)
            for i in 0..<count { mix(UInt64(words[i])) }
        }
        return hash
    }

    // The system shadow is translucent black. Include colored translucent
    // artwork so a small opaque glyph cannot become the entire icon.
    private static func visibleBodyAndDigest(in context: CGContext, isTemplate: Bool) -> (CGRect, UInt64) {
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let width = context.width, height = context.height
        let bytesPerRow = context.bytesPerRow
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            let row = bytes.advanced(by:y*bytesPerRow)
            for x in 0..<width {
                let i = x*4
                if row[i+3] < 128 && row[i] == 0 && row[i+1] == 0 && row[i+2] == 0 { continue }
                left = min(left,x); right = max(right,x); top = min(top,y); bottom = max(bottom,y)
            }
        }
        let body = right >= left ? CGRect(x:left,y:top,width:right-left+1,height:bottom-top+1)
            : CGRect(x:0,y:0,width:width,height:height)
        let minX = Int(body.minX), maxX = Int(body.maxX) - 1
        let minY = Int(body.minY), maxY = Int(body.maxY) - 1
        var hash: UInt64 = 14695981039346656037
        func mix(_ value: UInt64) {
            hash ^= value
            hash &*= 1099511628211
        }
        mix(isTemplate ? 1 : 0)
        mix(UInt64(maxX - minX + 1))
        mix(UInt64(maxY - minY + 1))
        for y in minY...maxY {
            let row = bytes.advanced(by: y * bytesPerRow)
            for x in minX...maxX {
                let i = x * 4
                let packed = UInt64(row[i]) | (UInt64(row[i + 1]) << 8) | (UInt64(row[i + 2]) << 16) | (UInt64(row[i + 3]) << 24)
                mix(packed)
            }
        }
        return (body, hash)
    }
}
