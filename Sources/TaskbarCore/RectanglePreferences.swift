import Foundation
import CoreFoundation

public struct RectangleLayoutHelperStatus: Codable, Equatable, Sendable {
    public var masterEnabled: Bool
    public var urlEnabled: Bool
    public init(masterEnabled: Bool = false, urlEnabled: Bool = false) {
        self.masterEnabled = masterEnabled
        self.urlEnabled = urlEnabled
    }
}

public struct RectangleLayoutHelperRestartState: Codable, Equatable, Sendable {
    public var token: String
    public var baseline: RectangleLayoutHelperStatus
    public init(token: String, baseline: RectangleLayoutHelperStatus) {
        self.token = token
        self.baseline = baseline
    }
}

public struct RectangleLayoutHelperJournal: Sendable {
    let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> RectangleLayoutHelperRestartState? {
        do {
            return try JSONDecoder().decode(RectangleLayoutHelperRestartState.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
    public func save(_ state: RectangleLayoutHelperRestartState?) throws {
        if let state {
            try JSONEncoder().encode(state).write(to: url, options: .atomic)
        } else {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            }
        }
    }
}

public struct RectanglePreferences: RectangleGapPreferences, Sendable {
    public static let domain = "com.knollsoft.Rectangle"
    public static let key = "screenEdgeGapBottom"
    public static let layoutHelperKey = "layoutHelper"
    public static let layoutHelperUrlKey = "layoutHelperUrl"
    let domain: String
    public init(domain: String = Self.domain) { self.domain = domain }
    private func synchronize() throws {
        guard CFPreferencesSynchronize(domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) else {
            throw NSError(domain: "RectangleCompatibility",code: 1,userInfo: [NSLocalizedDescriptionKey: L10n.tr("Could not synchronize Rectangle preferences. Try again.")])
        }
    }
    public func read() throws -> RectangleGapValue {
        try synchronize()
        guard let value = CFPreferencesCopyValue(Self.key as CFString,domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) else { return RectangleGapValue() }
        return RectangleGapValue(data: try PropertyListSerialization.data(fromPropertyList: ["value": value],format: .binary,options: 0))
    }
    public func write(_ value: RectangleGapValue) throws {
        let object: Any?
        if let data = value.data {
            let dict = try PropertyListSerialization.propertyList(from: data,format: nil) as? [String: Any]
            guard let stored = dict?["value"] else { throw RectangleGapError.invalidGap }
            object = stored
        } else { object = nil }
        CFPreferencesSetValue(Self.key as CFString,object as CFPropertyList?,domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        try synchronize()
    }
    public func readLayoutHelperStatus() throws -> RectangleLayoutHelperStatus {
        try synchronize()
        let masterRaw = CFPreferencesCopyValue(
            Self.layoutHelperKey as CFString,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let masterEnabled = (masterRaw as? NSNumber)?.intValue == 1
        let urlRaw = CFPreferencesCopyValue(
            Self.layoutHelperUrlKey as CFString,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let urlEnabled = (urlRaw as? NSNumber)?.boolValue == true
        return RectangleLayoutHelperStatus(masterEnabled: masterEnabled, urlEnabled: urlEnabled)
    }
    public func writeLayoutHelperUrl(_ enabled: Bool, enableMaster: Bool) throws {
        if enableMaster {
            CFPreferencesSetValue(Self.layoutHelperKey as CFString, 1 as NSNumber,
                                  domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        let value: CFPropertyList? = enabled ? kCFBooleanTrue : nil
        CFPreferencesSetValue(
            Self.layoutHelperUrlKey as CFString,
            value,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        try synchronize()
    }
    public var mainScreenOnly: Bool {
        (CFPreferencesCopyValue("screenEdgeGapsOnMainScreenOnly" as CFString,domain as CFString,kCFPreferencesCurrentUser,kCFPreferencesAnyHost) as? NSNumber)?.boolValue == true
    }

    public func ignoredApps() -> (disabled: Set<String>, fullIgnorePrefixes: [String]?) {
        _ = CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let disabled: Set<String> = decodeStringList(forKey: "disabledApps").map(Set.init) ?? []
        let prefixes = decodeStringList(forKey: "fullIgnoreBundleIds")
        return (disabled, prefixes)
    }

    private func decodeStringList(forKey key: String) -> [String]? {
        guard let raw = CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            return nil
        }
        if let strings = raw as? [String] {
            return strings
        }
        let data: Data?
        if let str = raw as? String {
            data = str.data(using: .utf8)
        } else if let rawData = raw as? Data {
            data = rawData
        } else {
            return nil
        }
        guard let data else { return nil }
        do {
            return try JSONDecoder().decode([String].self, from: data)
        } catch {
            return nil
        }
    }
}

public struct RectangleJournal: RectangleGapJournal {
    let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> RectangleGapState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(RectangleGapState.self,from: Data(contentsOf: url))
    }
    public func save(_ state: RectangleGapState) throws { try JSONEncoder().encode(state).write(to: url,options: .atomic) }
}

