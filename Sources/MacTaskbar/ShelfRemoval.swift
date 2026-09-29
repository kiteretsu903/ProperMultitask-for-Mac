import AppKit

// Source hints are not a promise of complete uninstallation. Both removable
// kinds use Finder's public recycle operation and preserve external app data.
enum ShelfRemovalKind: String, Codable, Sendable {
    case storeReceipt, ordinary, protected
    static func protectedPath(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return ["/System", "/usr", "/bin", "/sbin", "/Library/Apple"].contains {
            path == $0 || path.hasPrefix($0 + "/")
        }
    }
    static func inspect(_ url: URL) -> Self {
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        guard !protectedPath(target), target.path != Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path,
              target.pathExtension.lowercased() == "app",
              let values = try? target.resourceValues(forKeys: [.isDirectoryKey,.volumeIsReadOnlyKey]),
              values.isDirectory == true, values.volumeIsReadOnly != true else { return .protected }
        let receipt = Bundle(url: target)?.appStoreReceiptURL
        return receipt.map { FileManager.default.isReadableFile(atPath: $0.path) } == true ? .storeReceipt : .ordinary
    }
}

struct ShelfRemovalTarget {
    let url: URL
    let kind: ShelfRemovalKind
    private let file: UInt64
    private let device: UInt64
    private let modified: Date?
    init(url: URL) throws {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        guard canonical.path == url.standardizedFileURL.path, ShelfRemovalKind.inspect(canonical) != .protected else {
            throw ShelfRemovalError("This application cannot be removed from App Panel.")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: canonical.path)
        guard let file = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else {
            throw ShelfRemovalError("Could not verify the application on disk.")
        }
        self.url = canonical; self.kind = ShelfRemovalKind.inspect(canonical)
        self.file = file.uint64Value; self.device = device.uint64Value
        self.modified = attributes[.modificationDate] as? Date
    }
    func validate() throws {
        let latest = try Self(url: url)
        guard latest.file == file, latest.device == device, latest.modified == modified, latest.kind == kind else {
            throw ShelfRemovalError("The application changed after confirmation. Please try again.")
        }
    }
    @MainActor func recycle(using operation: ([URL]) async throws -> [URL:URL] = { try await NSWorkspace.shared.recycle($0) }) async throws {
        try validate()
        let result = try await operation([url])
        guard result.keys.contains(where: { $0.standardizedFileURL.path == url.path }), !FileManager.default.fileExists(atPath: url.path) else {
            throw ShelfRemovalError("The application was not moved to the Trash.")
        }
    }
}
struct ShelfRemovalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class ShelfRemoveButton: NSButton {
    var kind: ShelfRemovalKind = .ordinary { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false; focusRingType = .none; title = ""
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel("Move to Trash")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let circle = bounds.insetBy(dx: 2,dy: 2)
        (kind == .storeReceipt ? NSColor(calibratedWhite: 0.22,alpha: 0.96) : NSColor.systemOrange).setFill()
        NSBezierPath(ovalIn: circle).fill()
        (kind == .storeReceipt ? NSColor.white : NSColor.black.withAlphaComponent(0.8)).setStroke()
        let cross = NSBezierPath(); cross.lineWidth = 1.8; cross.lineCapStyle = .round
        let radius: CGFloat = isHighlighted ? 2.6 : 3.1
        cross.move(to: NSPoint(x: bounds.midX-radius,y: bounds.midY-radius)); cross.line(to: NSPoint(x: bounds.midX+radius,y: bounds.midY+radius))
        cross.move(to: NSPoint(x: bounds.midX-radius,y: bounds.midY+radius)); cross.line(to: NSPoint(x: bounds.midX+radius,y: bounds.midY-radius)); cross.stroke()
    }
}
