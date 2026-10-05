import AppKit
import TaskbarCore

/// Rectangle's on-demand preference lookup. Reuse one defaults object; callers
/// refresh once per preview interaction or focus change, never on a timer or per image/frame.
@MainActor enum StageManagerSystemSettings {
    private static let defaults=UserDefaults(suiteName:"com.apple.WindowManager")
    static func enabled() -> Bool { defaults?.object(forKey:"GloballyEnabled") as? Bool ?? false }
}

/// WindowServer vs AX dimension checks. Work on logical
/// server/AX sizes, not output pixels, so Retina and quality scaling agree.
enum StageManagerPreviewGuard {
    static func hasNormalGeometry(server: CGSize?, accessibility: CGSize?) -> Bool {
        guard let server, let accessibility,
              server.width.isFinite, server.height.isFinite, accessibility.width.isFinite, accessibility.height.isFinite,
              server.width > 0, server.height > 0, accessibility.width > 0, accessibility.height > 0 else { return false }
        // A single compressed axis can still be a transformed window; keep the last clear image until geometry recovers.
        return server.width >= accessibility.width*0.9 && server.height >= accessibility.height*0.9
    }
    static func serverSize(_ identity: WindowIdentity) async -> CGSize? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos:.userInitiated).async {
                let rows=CGWindowListCopyWindowInfo(.optionIncludingWindow,identity.windowID) as? [[String:Any]]
                let row=rows?.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == identity.windowID &&
                    ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == identity.pid }
                let bounds=(row?[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation:$0) }
                continuation.resume(returning:bounds?.size)
            }
        }
    }
}

extension Settings {
    var previewStageManagerProtection: Bool {
        get { defaults.object(forKey:"previewStageManagerProtection") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"previewStageManagerProtection"); changed?() }
    }
}
