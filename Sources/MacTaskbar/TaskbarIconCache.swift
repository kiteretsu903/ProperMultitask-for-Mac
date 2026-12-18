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
    }
    private var entries: [TaskbarAppIdentity:Entry] = [:]
    func image(for app: TaskbarAppIdentity, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
               load: () -> NSImage?) -> NSImage? {
        if let entry = entries[app], now-entry.checked < 60 { return entry.image }
        // Periodic refresh supports changing app artwork without clearing a live
        // icon first. A transient lookup failure preserves the previous image.
        let image = load() ?? entries[app]?.image
        if let image { entries[app] = Entry(image: image,checked: now) }
        return image
    }
    func retain(_ apps: Set<TaskbarAppIdentity>) { entries = entries.filter { apps.contains($0.key) } }

    static func prepare(_ image: NSImage?) -> NSImage? {
        guard let image else { return nil }
        var rect = NSRect(x: 0,y: 0,width: 128,height: 128)
        let source = image.cgImage(forProposedRect: &rect,context: nil,hints: nil)
        // Preserve the artwork's RGB profile; SDR does not require clipping its gamut.
        let space = source?.colorSpace.flatMap { profile in
            profile.model == .rgb ? CGColorSpaceCreateCopyWithStandardRange(profile) : nil
        } ?? CGColorSpace(name:CGColorSpace.displayP3)
        guard let space,
              let context = CGContext(data: nil,width: 128,height: 128,bitsPerComponent: 8,bytesPerRow: 0,
                                      space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return image }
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
        guard let bitmap = context.makeImage() else { return image }
        let body = visibleBody(in:context)
        let face = bitmap.cropping(to:body) ?? bitmap
        let prepared = NSImage(cgImage:face,size:NSSize(width:face.width,height:face.height))
        prepared.isTemplate = image.isTemplate
        return prepared
    }

    // The system shadow is translucent black. Include colored translucent
    // artwork so a small opaque glyph cannot become the entire icon.
    private static func visibleBody(in context: CGContext) -> CGRect {
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let width = context.width, height = context.height
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            let row = bytes.advanced(by:y*context.bytesPerRow)
            for x in 0..<width {
                let i = x*4
                if row[i+3] < 128 && row[i] == 0 && row[i+1] == 0 && row[i+2] == 0 { continue }
                left = min(left,x); right = max(right,x); top = min(top,y); bottom = max(bottom,y)
            }
        }
        guard right >= left else { return CGRect(x:0,y:0,width:width,height:height) }
        return CGRect(x:left,y:top,width:right-left+1,height:bottom-top+1)
    }
}
