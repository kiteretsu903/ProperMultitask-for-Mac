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
        let space = source?.colorSpace?.model == .rgb ? source?.colorSpace : CGColorSpace(name: CGColorSpace.displayP3)
        guard let space,
              let context = CGContext(data: nil,width: 128,height: 128,bitsPerComponent: 8,bytesPerRow: 0,
                                      space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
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
        let prepared = NSImage(cgImage: bitmap,size: NSSize(width: 128,height: 128))
        prepared.isTemplate = image.isTemplate
        return prepared
    }
}
