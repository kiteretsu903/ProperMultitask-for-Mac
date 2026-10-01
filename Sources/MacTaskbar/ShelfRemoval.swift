import AppKit
import OSLog
import TaskbarCore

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
    let identity: TrashFileIdentity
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
        self.identity = try TrashFileIdentity.read(canonical)
        self.file = file.uint64Value; self.device = device.uint64Value
        self.modified = attributes[.modificationDate] as? Date
    }
    func validate() throws {
        let latest = try Self(url: url)
        guard latest.file == file, latest.device == device, latest.modified == modified, latest.kind == kind, latest.identity == identity else {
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

enum ShelfRemovalFailure {
    /// Cocoa's permission error does not distinguish TCC from file ownership.
    /// Offer recovery without asserting that either permission alone fixes it.
    static func needsPermission(_ error: Error) -> Bool {
        let chain = errors(error)
        guard !chain.contains(where: { $0.domain == NSCocoaErrorDomain && $0.code == NSUserCancelledError }) else { return false }
        return chain.contains {
            ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteNoPermissionError) ||
            ($0.domain == NSPOSIXErrorDomain && ($0.code == Int(EACCES) || $0.code == Int(EPERM))) ||
            ($0.domain == NSOSStatusErrorDomain && $0.code == -54) // permErr
        }
    }
    static func errors(_ error: Error) -> [NSError] {
        var result: [NSError] = [], current: NSError? = error as NSError
        while let value = current, result.count < 8, !result.contains(where: { $0 === value }) {
            result.append(value); current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }
    static func record(_ error: Error) {
        let codes = errors(error).map { "\($0.domain):\($0.code)" }.joined(separator:" → ")
        Logger(subsystem:"app.mactaskbar.local",category:"AppRemoval").error("Trash operation failed: \(codes,privacy:.public)")
    }
    @MainActor static func alert(name: String, target: ShelfRemovalTarget, error: Error) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "macOS denied permission to remove “\(name)”"
        let notWritable = !FileManager.default.isWritableFile(atPath:target.url.path)
        let canAuthorize = ShelfAuthorizedTrash.supports(target.url)
        alert.informativeText = (notWritable ? "This app’s folder is not writable by your account. " : "") + (canAuthorize ? "Authorize this removal with macOS to move the confirmed app to your Trash. Cancelling keeps the app in place." : "You can finish removing this app in Finder.") + "\n\nIf macOS blocks app changes, allow Mac Taskbar in System Settings → Privacy & Security → App Management."
        alert.icon = NSWorkspace.shared.icon(forFile:target.url.path)
        alert.alertStyle = .warning
        if canAuthorize {
            alert.addButton(withTitle:"Authorize and Move to Trash").tag = ShelfRemovalRecoveryAction.authorize.rawValue
            alert.buttons[0].hasDestructiveAction = true
        }
        alert.addButton(withTitle:"Show in Finder").tag = ShelfRemovalRecoveryAction.finder.rawValue
        alert.addButton(withTitle:"App Management…").tag = ShelfRemovalRecoveryAction.appManagement.rawValue
        alert.addButton(withTitle:"Cancel").tag = ShelfRemovalRecoveryAction.cancel.rawValue
        let codes = errors(error).map { "\($0.domain) (\($0.code))" }.joined(separator:" → ")
        alert.accessoryView = ShelfRemovalDetails(path:target.url.path+"\n"+error.localizedDescription+"\n"+codes,otherCopies:false)
        return alert
    }
    static let appManagementURL = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!
}
enum ShelfRemovalRecoveryAction: Int { case authorize, finder, appManagement, cancel }

final class ShelfRemoveButton: NSButton {
    var kind: ShelfRemovalKind = .ordinary { didSet { needsDisplay = true } }
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet { if oldValue.resolved != renderingMode.resolved { updateStyle() } }
    }
    private var usesGlass: Bool { renderingMode.resolved == .liquidGlass }
    override var isHidden: Bool {
        didSet { if oldValue != isHidden { updateStyle() } }
    }
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var glassSurface: MaterialSurface?
    private let glyph = NSImageView()
    private let cross = NSImage(systemSymbolName:"xmark",accessibilityDescription:nil)?
        .withSymbolConfiguration(.init(pointSize:10,weight:.medium))
    override init(frame: NSRect) {
        super.init(frame: frame)
        focusRingType = .none; title = ""
        setButtonType(.momentaryPushIn)
        imagePosition = .imageOnly; imageScaling = .scaleNone
        wantsLayer = true
        glyph.image = cross; glyph.contentTintColor = .labelColor
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        setAccessibilityRole(.button)
        updateStyle()
        setAccessibilityLabel("Move to Trash")
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateStyle() {
        // NSButton's glass bezel omits its backing at this badge size. Keep
        // the same native optical material in an explicitly sized circle.
        isBordered = false; image = nil
        // Ordinary browsing never displays these controls. Avoid constructing
        // a native glass surface for every hidden badge in the collection.
        if usesGlass && !isHidden {
            if glassSurface == nil {
                let surface = MaterialSurface()
                surface.renderingMode = .liquidGlass; surface.interactive = true
                surface.tintColor = .clear
                surface.setAccessibilityElement(false)
                surface.addContent(glyph)
                addSubview(surface); glassSurface = surface
            }
        } else {
            glassSurface?.removeFromSuperview(); glassSurface = nil
        }
        needsLayout = true
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        glassSurface?.frame = bounds.insetBy(dx:2,dy:2)
        glassSurface?.setShape(radius:min(bounds.width,bounds.height)/2-2)
        if let glassSurface {
            glyph.frame = NSRect(x:glassSurface.bounds.midX-5,y:glassSurface.bounds.midY-5,width:10,height:10)
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point,from:superview)) && !isHidden ? self : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect:bounds,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true; super.mouseEntered(with:event) }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true; super.mouseExited(with:event) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        if usesGlass { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let shade: CGFloat = dark ? (isHighlighted ? 0.26 : hovered ? 0.22 : 0.17) : (isHighlighted ? 0.78 : hovered ? 0.84 : 0.90)
            NSColor(srgbRed:shade,green:shade,blue:shade,alpha:0.96).setFill()
            let circle = NSBezierPath(ovalIn:bounds.insetBy(dx:2,dy:2)); circle.fill()
            NSColor.labelColor.withAlphaComponent(0.10).setStroke(); circle.lineWidth = 0.5; circle.stroke()
            let glyph = cross?.withSymbolConfiguration(.init(paletteColors:[NSColor.labelColor.withAlphaComponent(0.85)]))
            glyph?.draw(in:NSRect(x:bounds.midX-5,y:bounds.midY-5,width:10,height:10),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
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
    @objc private func respond(_ button:NSButton) {
        guard let index = alert.buttons.firstIndex(where: { $0 === button }) else { return }
        finish(NSApplication.ModalResponse(rawValue:NSApplication.ModalResponse.alertFirstButtonReturn.rawValue+index))
    }
    func cancel() { finish(.cancel) }
    private func finish(_ response:NSApplication.ModalResponse) {
        guard let done = completion else { return }; completion = nil
        parent?.removeChildWindow(alert.window); alert.window.orderOut(nil)
        if NSApp.isActive { parent?.makeKey() }
        done(response)
    }
}
