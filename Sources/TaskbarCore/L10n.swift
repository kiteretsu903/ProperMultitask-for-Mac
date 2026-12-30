import Foundation

public enum L10n {
    private static let resolvedBundle: Bundle = {
        if Bundle.main.url(forResource: "Localizable", withExtension: "strings") != nil {
            return Bundle.main
        }
        // Helper binaries live in Contents/Helpers/; resolve their parent .app bundle
        // so packaged helpers use shipped .lproj files without touching SwiftPM's Bundle.module.
        let enclosingAppURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if enclosingAppURL.pathExtension == "app",
           let appBundle = Bundle(url: enclosingAppURL),
           appBundle.url(forResource: "Localizable", withExtension: "strings") != nil {
            return appBundle
        }
        return Bundle.module
    }()

    public static var bundle: Bundle { resolvedBundle }

    public static func bundle(forLanguage code: String) -> Bundle? {
        // SwiftPM lowercases processed .lproj directories (e.g. zh-hans.lproj), while
        // .app bundles keep canonical casing (zh-Hans.lproj).
        for candidate in [code, code.lowercased()] {
            if let url = bundle.url(forResource: candidate, withExtension: "lproj"),
               let localized = Bundle(url: url) {
                return localized
            }
        }
        return nil
    }

    private static let english = bundle(forLanguage: "en")

    public static func tr(_ key: String, bundle: Bundle = L10n.bundle) -> String {
        let fallback = english?.localizedString(forKey: key, value: nil, table: nil)
        return bundle.localizedString(forKey: key, value: fallback, table: nil)
    }

    public static func fmt(_ key: String, _ args: CVarArg...) -> String {
        String(format: tr(key), locale: Locale.current, arguments: args)
    }

    public static func fmt(_ key: String, bundle: Bundle, _ args: CVarArg...) -> String {
        String(format: tr(key, bundle: bundle), locale: Locale.current, arguments: args)
    }
}
