import AppKit
import ScreenCaptureKit
import TaskbarCore

enum WindowContentEvidence { case clear, visible, unavailable }

enum ContentWindowInspection: Equatable { case exclude, confirmedClear, include, inspect }

// Guarded across AX worker and MainActor via LockedContentAdmission.
// An unknown capture is never proof of transparency; a confirmed-clear candidate remains retryable.
struct ContentWindowAdmission {
    struct Pending {
        var clear = false
        var request: UUID?
        var nextAttempt: TimeInterval = 0
        var clearReads = 0
    }
    private var admitted = Set<WindowIdentity>()
    private var excluded = Set<WindowIdentity>()
    private var confirmedClear = Set<WindowIdentity>()
    private var pending: [WindowIdentity:Pending] = [:]
    func inspection(for id: WindowIdentity) -> ContentWindowInspection {
        if excluded.contains(id) { return .exclude }
        if confirmedClear.contains(id) { return .confirmedClear }
        if admitted.contains(id) { return .include }
        return .inspect
    }
    mutating func reconsiderConfirmedClear(_ id: WindowIdentity, positiveStructure: Bool) -> Bool {
        guard confirmedClear.contains(id) else { return true }
        guard positiveStructure else { return false }
        confirmedClear.remove(id)
        admitted.insert(id)
        pending[id] = nil
        return true
    }
    mutating func includes(_ id: WindowIdentity, suspect: Bool, onScreen: Bool?, hidden: Bool,
                           minimized: Bool, now: TimeInterval) -> (include: Bool, request: UUID?) {
        guard !excluded.contains(id), !confirmedClear.contains(id) else { return (false,nil) }
        if admitted.contains(id) || minimized {
            admitted.insert(id); pending[id] = nil; return (true,nil)
        }
        if pending[id] == nil && (!suspect || hidden || onScreen != true) {
            admitted.insert(id); return (true,nil)
        }
        var state = pending[id] ?? Pending()
        if !hidden && onScreen == true && state.request == nil && now >= state.nextAttempt {
            let token = UUID(); state.request = token; pending[id] = state
            return (false,token)
        }
        pending[id] = state
        return (false,nil)
    }
    @discardableResult mutating func complete(_ id: WindowIdentity, token: UUID,
                                               evidence: WindowContentEvidence, now: TimeInterval) -> Bool {
        guard var state = pending[id], state.request == token else { return false }
        state.request = nil
        switch evidence {
        case .visible:
            pending[id] = nil; admitted.insert(id)
        case .clear:
            state.clear = true; state.clearReads += 1
            if state.clearReads >= 6 {
                pending[id] = nil
                confirmedClear.insert(id)
            } else {
                state.nextAttempt = now + (state.clearReads < 3 ? 0.5 : 1.5)
                pending[id] = state
            }
        case .unavailable:
            if state.clear { state.nextAttempt = now + 2; pending[id] = state }
            else { pending[id] = nil; admitted.insert(id) }
        }
        return true
    }
    func isCurrent(_ id: WindowIdentity, token: UUID) -> Bool { pending[id]?.request == token }
    func retryAt(_ id: WindowIdentity) -> Double? { pending[id].flatMap { $0.request == nil ? $0.nextAttempt : nil } }
    mutating func invalidate(_ id: WindowIdentity) {
        excluded.insert(id); admitted.remove(id); pending[id] = nil
    }
    mutating func allow(_ id: WindowIdentity) { excluded.remove(id) }
    mutating func retain(_ ids: Set<WindowIdentity>) {
        excluded.formIntersection(ids)
        confirmedClear.formIntersection(ids)
        admitted.formIntersection(ids); pending = pending.filter { ids.contains($0.key) }
    }
}

enum WindowContentCapture {
    @MainActor private static var catalog: SCShareableContent?
    @MainActor private static var catalogTime: Double = 0
    @MainActor private static var catalogRequest: Task<SCShareableContent,Error>?
    @MainActor private static var catalogExpiryWork: DispatchWorkItem?
    @MainActor private static func scheduleCatalogExpiry() {
        catalogExpiryWork?.cancel()
        let work = DispatchWorkItem {
            catalog = nil
            catalogTime = 0
            catalogExpiryWork = nil
        }
        catalogExpiryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
    @MainActor private static func shareableContent(force: Bool = false) async throws -> SCShareableContent {
        if !force, let catalog, ProcessInfo.processInfo.systemUptime-catalogTime < 0.25 {
            scheduleCatalogExpiry()
            return catalog
        }
        if let request = catalogRequest { return try await request.value }
        let request = Task { try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly: true) }
        catalogRequest = request
        defer { catalogRequest = nil }
        let value = try await request.value
        catalog = value; catalogTime = ProcessInfo.processInfo.systemUptime
        scheduleCatalogExpiry()
        RefreshDiagnostics.shared.record("content.catalog-refreshed")
        return value
    }
    private static func directAlphaOffset(for image: CGImage) -> Int? {
        if image.alphaInfo == .alphaOnly { return image.bitsPerPixel == 8 ? 0 : nil }
        guard image.bitsPerPixel == 32 else { return nil }
        let order = image.byteOrderInfo
        switch image.alphaInfo {
        case .first, .premultipliedFirst:
            if order == .order32Big { return 0 }
            if order == .order32Little { return 3 }
        case .last, .premultipliedLast:
            if order == .order32Big { return 3 }
            if order == .order32Little { return 0 }
        default:
            break
        }
        return nil
    }
    static func classify(_ image: CGImage) -> WindowContentEvidence {
        guard [.premultipliedFirst,.premultipliedLast,.first,.last,.alphaOnly].contains(image.alphaInfo),
              image.bitsPerComponent == 8 else { return .unavailable }
        if image.width <= 0 || image.height <= 0 { return .clear }
        if let alphaOffset = directAlphaOffset(for: image),
           let data = image.dataProvider?.data,
           let base = CFDataGetBytePtr(data) {
            let bytesPerPixel = image.bitsPerPixel / 8
            let bytesPerRow = image.bytesPerRow
            let needed = (image.height - 1) * bytesPerRow + image.width * bytesPerPixel
            if bytesPerPixel >= 1, bytesPerRow >= image.width * bytesPerPixel, CFDataGetLength(data) >= needed {
                for y in 0..<image.height {
                    let row = base.advanced(by: y * bytesPerRow)
                    for x in 0..<image.width {
                        if row[x * bytesPerPixel + alphaOffset] != 0 { return .visible }
                    }
                }
                return .clear
            }
        }
        // Native size, no grid sampling or percentage threshold: sparse visible
        // content must not become a supposedly empty window.
        guard let context = CGContext(data: nil,width: image.width,height: image.height,bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4,space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return .unavailable }
        context.draw(image,in: CGRect(x: 0,y: 0,width: image.width,height: image.height))
        for offset in stride(from: 3,to: image.width * image.height * 4,by: 4) {
            if bytes[offset] != 0 { return .visible }
        }
        return .clear
    }
    @MainActor static func capture(_ id: WindowIdentity) async -> WindowContentEvidence {
        guard CGPreflightScreenCaptureAccess(), let app = NSRunningApplication(processIdentifier: id.pid),
              ProcessLaunch.matches(id,app: app) else { return .unavailable }
        do {
            var content = try await shareableContent()
            if !content.windows.contains(where: { $0.windowID == id.windowID && $0.owningApplication?.processID == id.pid }) {
                content = try await shareableContent(force: true)
            }
            guard let window = content.windows.first(where: { $0.windowID == id.windowID && $0.owningApplication?.processID == id.pid }),
                  !Task.isCancelled else { return .unavailable }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = max(1,Int(ceil(filter.contentRect.width * CGFloat(filter.pointPixelScale))))
            config.height = max(1,Int(ceil(filter.contentRect.height * CGFloat(filter.pointPixelScale))))
            guard config.width <= 8192, config.height <= 8192, config.width * config.height <= 16_000_000 else { return .unavailable }
            config.showsCursor = false; config.ignoreShadowsSingleWindow = true; config.shouldBeOpaque = false
            let clear = CGColor(red: 0,green: 0,blue: 0,alpha: 0)
            config.backgroundColor = clear
            defer { withExtendedLifetime(clear) {} }
            if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter,configuration: config)
            guard !Task.isCancelled, ProcessLaunch.matches(id,app: app) else { return .unavailable }
            return await Task.detached(priority: .utility) { classify(image) }.value
        } catch { return .unavailable }
    }
}
