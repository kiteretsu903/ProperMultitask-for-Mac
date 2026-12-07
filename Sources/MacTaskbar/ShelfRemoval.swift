import AppKit
import SwiftUI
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
    @MainActor static func dialog(name: String, target: ShelfRemovalTarget, error: Error) -> AppDialog {
        let notWritable = !FileManager.default.isWritableFile(atPath:target.url.path)
        let canAuthorize = ShelfAuthorizedTrash.supports(target.url)
        let message = (notWritable ? "This app’s folder is not writable by your account. " : "") + (canAuthorize ? "Authorize this removal with macOS to move the confirmed app to your Trash. Cancelling keeps the app in place." : "You can finish removing this app in Finder.") + "\n\nIf macOS blocks app changes, allow Mac Taskbar in System Settings → Privacy & Security → App Management."
        var actions: [AppDialog.Action] = []
        if canAuthorize { actions.append(.init(id:ShelfRemovalRecoveryAction.authorize.rawValue,title:"Authorize and Move to Trash",destructive:true)) }
        actions.append(.init(id:ShelfRemovalRecoveryAction.finder.rawValue,title:"Show in Finder"))
        actions.append(.init(id:ShelfRemovalRecoveryAction.appManagement.rawValue,title:"App Management…"))
        actions.append(.init(id:ShelfRemovalRecoveryAction.cancel.rawValue,title:"Cancel",cancel:true))
        let codes = errors(error).map { "\($0.domain) (\($0.code))" }.joined(separator:" → ")
        return AppDialog(title:"macOS denied permission to remove “\(name)”",message:message,
            icon:NSWorkspace.shared.icon(forFile:target.url.path),details:target.url.path+"\n"+error.localizedDescription+"\n"+codes,actions:actions)
    }
    static let appManagementURL = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!
}
enum ShelfRemovalRecoveryAction: Int { case authorize, finder, appManagement, cancel }

@MainActor final class ShelfRemovalBadgeState: ObservableObject {
    struct Value: Equatable {
        var visible = false
        var hovered = false
        var pressed = false
        var glass = false
        var calibratedGlass = false
        var frame = CGRect.zero
    }
    @Published private(set) var value = Value()
    func update(_ change:(inout Value) -> Void) {
        var next = value; change(&next)
        if next != value { value = next }
    }
}

/// Native pointer tracking only. Its visible circle and glyph
/// are drawn by the shared SwiftUI page, including the persistent glass plane.
final class ShelfRemoveButton: NSButton {
    let presentation = ShelfRemovalBadgeState()
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet { presentation.update { $0.glass = renderingMode.resolved == .liquidGlass } }
    }
    var calibratedGlass = false {
        didSet { presentation.update { $0.calibratedGlass = calibratedGlass } }
    }
    override var isHidden: Bool {
        didSet { presentation.update { $0.visible = !isHidden } }
    }
    private var tracking: NSTrackingArea?
    override init(frame: NSRect) {
        super.init(frame:frame)
        focusRingType = .none; title = ""; isBordered = false
        setButtonType(.momentaryPushIn)
        setAccessibilityElement(false); setAccessibilityHidden(true)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layout() {
        super.layout(); presentation.update { $0.frame = frame }
    }
    override func draw(_ dirtyRect:NSRect) {}
    override func highlight(_ flag:Bool) {
        super.highlight(flag); presentation.update { $0.pressed = flag }
    }
    override func hitTest(_ point:NSPoint) -> NSView? {
        bounds.contains(convert(point,from:superview)) && !isHidden ? self : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:bounds,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self)
        tracking = area; addTrackingArea(area)
    }
    override func mouseEntered(with event:NSEvent) { presentation.update { $0.hovered = true }; super.mouseEntered(with:event) }
    override func mouseExited(with event:NSEvent) { presentation.update { $0.hovered = false }; super.mouseExited(with:event) }
}
