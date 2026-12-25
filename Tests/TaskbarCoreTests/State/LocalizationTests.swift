import Foundation
import XCTest
@testable import TaskbarCore

final class LocalizationTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // State
            .deletingLastPathComponent() // TaskbarCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func loadStringsTable(at url: URL) throws -> [String: String] {
        let data = try Data(contentsOf: url)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = raw as? [String: String] else {
            XCTFail("Expected [String: String] in \(url.path)")
            return [:]
        }
        return dict
    }

    /// Scans a `.strings` file line-by-line for top-level `"key" = "value";` entries to catch duplicate keys
    /// that `PropertyListSerialization` would silently overwrite.
    private func parseRawStringsKeys(at url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        let chars = Array(text.unicodeScalars)
        var idx = 0
        var keys: [String] = []

        func skipWhitespaceAndComments() {
            while idx < chars.count {
                let c = chars[idx]
                if c == " " || c == "\t" || c == "\n" || c == "\r" {
                    idx += 1
                } else if c == "/" && idx + 1 < chars.count && chars[idx + 1] == "/" {
                    idx += 2
                    while idx < chars.count && chars[idx] != "\n" { idx += 1 }
                } else if c == "/" && idx + 1 < chars.count && chars[idx + 1] == "*" {
                    idx += 2
                    while idx + 1 < chars.count && !(chars[idx] == "*" && chars[idx + 1] == "/") {
                        idx += 1
                    }
                    idx = min(idx + 2, chars.count)
                } else {
                    break
                }
            }
        }

        func readQuotedString() -> String? {
            guard idx < chars.count, chars[idx] == "\"" else { return nil }
            idx += 1
            var out = ""
            while idx < chars.count {
                let c = chars[idx]
                if c == "\\" {
                    idx += 1
                    guard idx < chars.count else { return nil }
                    let esc = chars[idx]
                    idx += 1
                    switch esc {
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default: out.unicodeScalars.append(esc)
                    }
                } else if c == "\"" {
                    idx += 1
                    return out
                } else {
                    out.unicodeScalars.append(c)
                    idx += 1
                }
            }
            return nil
        }

        while idx < chars.count {
            skipWhitespaceAndComments()
            if idx >= chars.count { break }
            guard let key = readQuotedString() else {
                XCTFail("Failed parsing key near offset \(idx) in \(url.path)")
                break
            }
            keys.append(key)
            skipWhitespaceAndComments()
            guard idx < chars.count, chars[idx] == "=" else {
                XCTFail("Expected '=' after key \(key) in \(url.path)")
                break
            }
            idx += 1
            skipWhitespaceAndComments()
            guard readQuotedString() != nil else {
                XCTFail("Failed parsing value for key \(key) in \(url.path)")
                break
            }
            skipWhitespaceAndComments()
            if idx < chars.count && chars[idx] == ";" { idx += 1 }
        }
        return keys
    }

    private func extractStaticL10nKeys(from sourcesRoot: URL) throws -> (keys: Set<String>, interpolatedCalls: [String]) {
        let fm = FileManager.default
        let callRegex = try NSRegularExpression(pattern: #"\bL10n\.(?:tr|fmt)\s*\("#)
        var keys = Set<String>()
        var interpolatedCalls: [String] = []

        for subdir in ["TaskbarCore", "MacTaskbar", "TaskbarTrash"] {
            let dir = sourcesRoot.appendingPathComponent(subdir)
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                let src = try String(contentsOf: fileURL, encoding: .utf8)
                let nsSrc = src as NSString
                let matches = callRegex.matches(in: src, range: NSRange(location: 0, length: nsSrc.length))
                let scalars = Array(src.unicodeScalars)
                // Build UTF-16 offset to scalar index map for fast lookup
                var utf16ToScalar: [Int: Int] = [:]
                var u16 = 0
                for (si, sc) in scalars.enumerated() {
                    utf16ToScalar[u16] = si
                    u16 += sc.utf16.count
                }
                utf16ToScalar[u16] = scalars.count

                for match in matches {
                    let afterParenUTF16 = match.range.location + match.range.length
                    guard var i = utf16ToScalar[afterParenUTF16] else { continue }
                    while i < scalars.count && (scalars[i] == " " || scalars[i] == "\t" || scalars[i] == "\n" || scalars[i] == "\r") {
                        i += 1
                    }
                    guard i < scalars.count && scalars[i] == "\"" else { continue }
                    i += 1
                    var decoded = ""
                    var hasInterpolation = false
                    var closed = false
                    while i < scalars.count {
                        let c = scalars[i]
                        if c == "\\" {
                            i += 1
                            guard i < scalars.count else { break }
                            let esc = scalars[i]
                            if esc == "(" {
                                hasInterpolation = true
                                decoded.append("\\(")
                                i += 1
                            } else if esc == "n" {
                                decoded.append("\n"); i += 1
                            } else if esc == "r" {
                                decoded.append("\r"); i += 1
                            } else if esc == "t" {
                                decoded.append("\t"); i += 1
                            } else if esc == "\"" {
                                decoded.append("\""); i += 1
                            } else if esc == "'" {
                                decoded.append("'"); i += 1
                            } else if esc == "\\" {
                                decoded.append("\\"); i += 1
                            } else if esc == "0" {
                                decoded.append("\0"); i += 1
                            } else if esc == "u" && i + 1 < scalars.count && scalars[i + 1] == "{" {
                                i += 2
                                var hex = ""
                                while i < scalars.count && scalars[i] != "}" {
                                    hex.unicodeScalars.append(scalars[i])
                                    i += 1
                                }
                                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                                    decoded.unicodeScalars.append(scalar)
                                }
                                if i < scalars.count { i += 1 }
                            } else {
                                decoded.unicodeScalars.append(esc); i += 1
                            }
                        } else if c == "\"" {
                            closed = true
                            break
                        } else {
                            decoded.unicodeScalars.append(c)
                            i += 1
                        }
                    }
                    if closed {
                        if hasInterpolation {
                            interpolatedCalls.append("\(fileURL.lastPathComponent): \(decoded)")
                        } else {
                            keys.insert(decoded)
                        }
                    }
                }
            }
        }
        return (keys, interpolatedCalls)
    }

    private func formatSpecifiers(in text: String) throws -> [Int: String] {
        let pattern = #"%(?:%|(?:(\d+)\$)?([+\- #0]*)(\d*|\*)?(?:\.(\d*|\*))?(hh|h|ll|l|q|L|z|t|j)?([@dDuUxXoOfeEgGcCsSpaAF]))"#
        let regex = try NSRegularExpression(pattern: pattern)
        let nsText = text as NSString
        var result: [Int: String] = [:]
        var sequentialIndex = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            let full = nsText.substring(with: match.range)
            if full == "%%" { continue }
            let lengthRange = match.range(at: 5)
            let length = lengthRange.location != NSNotFound ? nsText.substring(with: lengthRange) : ""
            let conv = nsText.substring(with: match.range(at: 6))
            let spec = length + conv
            let posRange = match.range(at: 1)
            if posRange.location != NSNotFound, let pos = Int(nsText.substring(with: posRange)) {
                result[pos] = spec
            } else {
                sequentialIndex += 1
                result[sequentialIndex] = spec
            }
        }
        return result
    }

    func testBundlesAndInfoPlistStringsLoad() throws {
        let enBundle = try XCTUnwrap(L10n.bundle(forLanguage: "en"), "Missing en.lproj bundle")
        let zhBundle = try XCTUnwrap(L10n.bundle(forLanguage: "zh-Hans"), "Missing zh-Hans.lproj bundle")

        let enInfoURL = try XCTUnwrap(enBundle.url(forResource: "InfoPlist", withExtension: "strings"))
        let zhInfoURL = try XCTUnwrap(zhBundle.url(forResource: "InfoPlist", withExtension: "strings"))
        let enInfo = try loadStringsTable(at: enInfoURL)
        let zhInfo = try loadStringsTable(at: zhInfoURL)

        XCTAssertEqual(Set(enInfo.keys), Set(zhInfo.keys), "InfoPlist.strings key parity mismatch")
        let enDesc = try XCTUnwrap(enInfo["NSScreenCaptureUsageDescription"])
        let zhDesc = try XCTUnwrap(zhInfo["NSScreenCaptureUsageDescription"])
        XCTAssertFalse(enDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(zhDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNotEqual(zhDesc, enDesc, "zh-Hans NSScreenCaptureUsageDescription should be translated")
    }

    func testSourceCatalogCoverageParityAndFormatSpecifiers() throws {
        let resourcesDir = Self.repoRoot.appendingPathComponent("Sources/TaskbarCore/Resources")
        let enURL = resourcesDir.appendingPathComponent("en.lproj/Localizable.strings")
        let zhURL = resourcesDir.appendingPathComponent("zh-Hans.lproj/Localizable.strings")

        // 1. Zero duplicate keys in raw .strings files
        for (label, url) in [("en", enURL), ("zh-Hans", zhURL)] {
            let rawKeys = try parseRawStringsKeys(at: url)
            var seen = Set<String>()
            let dupes = rawKeys.filter { !seen.insert($0).inserted }
            XCTAssertTrue(dupes.isEmpty, "Duplicate keys in \(label) Localizable.strings: \(dupes)")
        }

        let enTable = try loadStringsTable(at: enURL)
        let zhTable = try loadStringsTable(at: zhURL)

        // 2. Exact key-set parity between en and zh-Hans, and zero empty values
        let enKeys = Set(enTable.keys)
        let zhKeys = Set(zhTable.keys)
        XCTAssertEqual(enKeys.subtracting(zhKeys).sorted(), [], "Keys missing from zh-Hans Localizable.strings")
        XCTAssertEqual(zhKeys.subtracting(enKeys).sorted(), [], "Extra keys in zh-Hans Localizable.strings")

        for (key, value) in enTable {
            XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en value for key: \(key)")
        }
        for (key, value) in zhTable {
            XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans value for key: \(key)")
        }

        // 3. Every static L10n.tr / L10n.fmt key in Sources/ exists in both catalogs, with zero interpolated calls
        let sourcesDir = Self.repoRoot.appendingPathComponent("Sources")
        let (sourceKeys, interpolated) = try extractStaticL10nKeys(from: sourcesDir)
        XCTAssertEqual(interpolated, [], "L10n calls must not use string interpolation")
        XCTAssertGreaterThan(sourceKeys.count, 500, "Expected full source key inventory")

        let missingInEn = sourceKeys.subtracting(enKeys).sorted()
        let missingInZh = sourceKeys.subtracting(zhKeys).sorted()
        XCTAssertEqual(missingInEn, [], "Static L10n keys missing from en.lproj/Localizable.strings")
        XCTAssertEqual(missingInZh, [], "Static L10n keys missing from zh-Hans.lproj/Localizable.strings")

        // 4. Runtime bundle resolution for every key in both en and zh-Hans processed bundles
        let enBundle = try XCTUnwrap(L10n.bundle(forLanguage: "en"))
        let zhBundle = try XCTUnwrap(L10n.bundle(forLanguage: "zh-Hans"))
        let missingSentinel = "__MISSING_LOCALIZATION_KEY__"
        for key in enKeys.sorted() {
            let resolvedEn = enBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            XCTAssertNotEqual(resolvedEn, missingSentinel, "Runtime en bundle missing key: \(key)")
            XCTAssertEqual(resolvedEn, enTable[key], "Runtime en bundle mismatch for key: \(key)")

            let resolvedZh = zhBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            XCTAssertNotEqual(resolvedZh, missingSentinel, "Runtime zh-Hans bundle missing key: \(key)")
            XCTAssertEqual(resolvedZh, zhTable[key], "Runtime zh-Hans bundle mismatch for key: \(key)")
        }
        for action in WindowGestureAction.allCases {
            XCTAssertFalse(action.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        // 5. Exact format-specifier parity between English keys and zh-Hans values
        for key in enKeys.sorted() {
            let enSpecs = try formatSpecifiers(in: key)
            let zhValue = try XCTUnwrap(zhTable[key])
            let zhSpecs = try formatSpecifiers(in: zhValue)
            XCTAssertEqual(
                zhSpecs, enSpecs,
                "Format specifier mismatch for key '\(key)' -> '\(zhValue)': expected \(enSpecs), got \(zhSpecs)"
            )
        }
    }

    func testRepresentativeZhHansTranslationsResolve() throws {
        let zhBundle = try XCTUnwrap(L10n.bundle(forLanguage: "zh-Hans"))

        let expected: [(String, String)] = [
            ("Apps", "应用"),
            ("App Panel", "应用面板"),
            ("Running Apps", "运行中的应用"),
            ("Stickies", "便签"),
            ("No Open Windows", "无打开窗口"),
            ("With Windows", "有打开窗口"),
            ("Running in Background", "在后台运行"),
            ("Stop Running in Background", "停止在后台运行"),
            ("Quit Windowless", "退出无窗口应用"),
            ("Keep on Quit Windowless", "退出无窗口应用时保留"),
            ("Accessibility", "辅助功能"),
            ("Device Control and Data Access", "设备控制与数据访问"),
            ("Screen Recording", "录屏"),
            ("Move to Trash", "移到废纸篓"),
            ("Pin to Taskbar", "固定到任务栏"),
            ("Unpin from Taskbar", "从任务栏取消固定"),
            ("Current Desktop", "当前桌面"),
            ("All Desktops", "所有桌面"),
            ("Window Gestures", "窗口手势"),
            ("Shortcuts", "快捷键"),
            ("Previews", "窗口预览"),
            ("Exclusions", "排除列表"),
            ("Pinned Apps", "已固定应用"),
        ]
        for (key, want) in expected {
            let resolved = L10n.tr(key, bundle: zhBundle)
            XCTAssertEqual(resolved, want, "Unexpected zh-Hans translation for '\(key)'")
            XCTAssertNotEqual(resolved, key, "zh-Hans translation for '\(key)' fell back to English")
        }

        XCTAssertEqual(
            L10n.fmt("%1$@, %2$lld windows", bundle: zhBundle, "Safari", 3),
            "Safari，3 个窗口"
        )
        XCTAssertEqual(
            L10n.fmt("%1$@ conflicts with %2$@.", bundle: zhBundle, "⌥1", "任务栏"),
            "⌥1 与 任务栏 冲突。"
        )
        XCTAssertEqual(
            L10n.fmt("Page %lld of %lld", bundle: zhBundle, 2, 5),
            "第 2 页，共 5 页"
        )
        XCTAssertEqual(
            L10n.fmt("Quit Windowless Apps (%lld)", bundle: zhBundle, 4),
            "退出无窗口应用（4）"
        )
        XCTAssertEqual(
            L10n.fmt("Unsupported stickies version %lld.", bundle: zhBundle, 99),
            "不支持的便签版本 99。"
        )
    }
}
