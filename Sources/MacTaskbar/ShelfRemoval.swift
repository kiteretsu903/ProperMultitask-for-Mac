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
        (kind == .storeReceipt ? NSColor(calibratedWhite:0.84,alpha:0.96) : NSColor(calibratedRed:0.80,green:0.73,blue:0.61,alpha:0.96)).setFill()
        NSBezierPath(ovalIn: circle).fill()
        NSColor(calibratedWhite:0.18,alpha:1).setStroke()
        let cross = NSBezierPath(); cross.lineWidth = 1.8; cross.lineCapStyle = .round
        let radius: CGFloat = isHighlighted ? 2.6 : 3.1
        cross.move(to: NSPoint(x: bounds.midX-radius,y: bounds.midY-radius)); cross.line(to: NSPoint(x: bounds.midX+radius,y: bounds.midY+radius))
        cross.move(to: NSPoint(x: bounds.midX-radius,y: bounds.midY+radius)); cross.line(to: NSPoint(x: bounds.midX+radius,y: bounds.midY-radius)); cross.stroke()
    }
}

/// The exact deletion target is available without dominating the confirmation.
final class ShelfRemovalDetails: NSView {
    private let toggle = NSButton(title:"Show details",target:nil,action:nil)
    private let detail: NSTextField
    var resized: (() -> Void)?
    init(path:String,otherCopies:Bool) {
        detail = NSTextField(wrappingLabelWithString:path + (otherCopies ? "\nOther installed copies will be kept." : ""))
        super.init(frame:NSRect(x:0,y:0,width:300,height:24))
        toggle.isBordered = false; toggle.alignment = .left; toggle.font = .systemFont(ofSize:11)
        toggle.target = self; toggle.action = #selector(expand)
        toggle.setAccessibilityIdentifier("shelf-removal-details")
        detail.font = .systemFont(ofSize:11); detail.textColor = .secondaryLabelColor; detail.isSelectable = true; detail.isHidden = true
        addSubview(toggle); addSubview(detail); layout()
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func expand() {
        detail.isHidden.toggle(); toggle.title = detail.isHidden ? "Show details" : "Hide details"
        let height = ceil(detail.cell?.cellSize(forBounds:NSRect(x:0,y:0,width:bounds.width,height:1000)).height ?? 16)
        frame.size.height = detail.isHidden ? 24 : max(16,height)+28
        needsLayout = true; layoutSubtreeIfNeeded(); resized?()
    }
    override func layout() {
        super.layout(); toggle.frame = NSRect(x:0,y:bounds.height-24,width:bounds.width,height:24)
        detail.frame = NSRect(x:0,y:0,width:bounds.width,height:max(0,bounds.height-28))
    }
}


/// Keep native alert controls without a sheet's rectangular parent-window dimmer
/// or a blocking modal loop that would stall asynchronous application shutdown.
@MainActor final class ShelfRemovalConfirmation: NSObject {
    let alert: NSAlert
    private weak var parent: NSWindow?
    private var completion: ((NSApplication.ModalResponse) -> Void)?
    init(alert:NSAlert,parent:NSWindow,completion:@escaping (NSApplication.ModalResponse) -> Void) {
        self.alert = alert; self.parent = parent; self.completion = completion
        super.init()
    }
    func layout() {
        alert.layout()
        for button in alert.buttons { button.target = self; button.action = #selector(respond(_:)) }
        if let parent {
            let window = alert.window
            window.level = parent.level
            window.setFrameOrigin(NSPoint(x:parent.frame.midX-window.frame.width/2,y:parent.frame.midY-window.frame.height/2))
        }
    }
    func present() {
        guard completion != nil, let parent else { cancel(); return }
        layout()
        let window = alert.window
        parent.addChildWindow(window,ordered:.above)
        NSApp.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil)
    }
    @objc private func respond(_ button:NSButton) { finish(button === alert.buttons.first ? .alertFirstButtonReturn : .alertSecondButtonReturn) }
    func cancel() { finish(.cancel) }
    private func finish(_ response:NSApplication.ModalResponse) {
        guard let done = completion else { return }; completion = nil
        parent?.removeChildWindow(alert.window); alert.window.orderOut(nil)
        if NSApp.isActive { parent?.makeKey() }
        done(response)
    }
}
