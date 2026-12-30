import Foundation
import XCTest
@testable import TaskbarCore

final class LocalizationTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func loadStrings(at url: URL) throws -> [String: String] {
        let raw = try PropertyListSerialization.propertyList(from: try Data(contentsOf: url), options: [], format: nil)
        return try XCTUnwrap(raw as? [String: String], "Expected [String: String] in \(url.path)")
    }

    private func rawStringsKeys(at url: URL) throws -> [String] {
        let s = Array(try String(contentsOf: url, encoding: .utf8).unicodeScalars)
        var i = 0, keys: [String] = []
        func skipWS() {
            while i < s.count {
                if s[i] == " " || s[i] == "\t" || s[i] == "\n" || s[i] == "\r" { i += 1 }
                else if s[i] == "/" && i + 1 < s.count && s[i + 1] == "/" { while i < s.count && s[i] != "\n" { i += 1 } }
                else if s[i] == "/" && i + 1 < s.count && s[i + 1] == "*" { i += 2; while i + 1 < s.count && !(s[i] == "*" && s[i + 1] == "/") { i += 1 }; i = min(i + 2, s.count) }
                else { break }
            }
        }
        func readQuoted() -> String? {
            guard i < s.count, s[i] == "\"" else { return nil }; i += 1
            var out = ""
            while i < s.count {
                let c = s[i]; i += 1
                if c == "\"" { return out }
                if c == "\\", i < s.count {
                    let e = s[i]; i += 1
                    switch e { case "n": out += "\n"; case "r": out += "\r"; case "t": out += "\t"; case "\"": out += "\""; case "\\": out += "\\"; default: out.unicodeScalars.append(e) }
                } else { out.unicodeScalars.append(c) }
            }
            return nil
        }
        while i < s.count {
            skipWS(); if i >= s.count { break }
            guard let key = readQuoted() else { XCTFail("Malformed key in \(url.path)"); break }
            keys.append(key); skipWS()
            guard i < s.count, s[i] == "=" else { XCTFail("Missing '=' after \(key)"); break }
            i += 1; skipWS()
            guard readQuoted() != nil else { XCTFail("Malformed value for \(key)"); break }
            skipWS(); if i < s.count, s[i] == ";" { i += 1 }
        }
        return keys
    }

    private func extractStaticL10nKeys(from sourcesRoot: URL) throws -> (keys: Set<String>, interpolated: [String]) {
        let callRegex = try NSRegularExpression(pattern: #"\bL10n\.(?:tr|fmt)\s*\("#)
        var keys = Set<String>(), interpolated: [String] = []
        for subdir in ["TaskbarCore", "ProperMultitask", "TaskbarTrash"] {
            guard let files = FileManager.default.enumerator(at: sourcesRoot.appendingPathComponent(subdir), includingPropertiesForKeys: nil) else { continue }
            for case let fileURL as URL in files where fileURL.pathExtension == "swift" {
                let src = try String(contentsOf: fileURL, encoding: .utf8), s = Array(src.unicodeScalars)
                var u16Map: [Int: Int] = [:], u16 = 0
                for (si, sc) in s.enumerated() { u16Map[u16] = si; u16 += sc.utf16.count }; u16Map[u16] = s.count
                for match in callRegex.matches(in: src, range: NSRange(location: 0, length: (src as NSString).length)) {
                    guard var i = u16Map[match.range.location + match.range.length] else { continue }
                    while i < s.count && (s[i] == " " || s[i] == "\t" || s[i] == "\n" || s[i] == "\r") { i += 1 }
                    guard i < s.count, s[i] == "\"" else { continue }; i += 1
                    var out = "", hasInterp = false, closed = false
                    while i < s.count {
                        let c = s[i]; i += 1
                        if c == "\"" { closed = true; break }
                        if c == "\\", i < s.count {
                            let e = s[i]; i += 1
                            if e == "(" { hasInterp = true; out += "\\(" }
                            else if e == "n" { out += "\n" } else if e == "r" { out += "\r" } else if e == "t" { out += "\t" } else if e == "0" { out += "\0" }
                            else if e == "u", i < s.count, s[i] == "{" {
                                i += 1; var hex = ""
                                while i < s.count && s[i] != "}" { hex.unicodeScalars.append(s[i]); i += 1 }
                                if let code = UInt32(hex, radix: 16), let sc = UnicodeScalar(code) { out.unicodeScalars.append(sc) }
                                if i < s.count { i += 1 }
                            } else { out.unicodeScalars.append(e) }
                        } else { out.unicodeScalars.append(c) }
                    }
                    if closed { if hasInterp { interpolated.append("\(fileURL.lastPathComponent): \(out)") } else { keys.insert(out) } }
                }
            }
        }
        return (keys, interpolated)
    }

    private func formatSpecifiers(in text: String) throws -> [Int: String] {
        let regex = try NSRegularExpression(pattern: #"%(?:%|(?:(\d+)\$)?([+\- #0]*)(\d*|\*)?(?:\.(\d*|\*))?(hh|h|ll|l|q|L|z|t|j)?([@dDuUxXoOfeEgGcCsSpaAF]))"#)
        let ns = text as NSString
        var specs: [Int: String] = [:], seq = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where ns.substring(with: m.range) != "%%" {
            let len = m.range(at: 5).location != NSNotFound ? ns.substring(with: m.range(at: 5)) : ""
            let spec = len + ns.substring(with: m.range(at: 6))
            if m.range(at: 1).location != NSNotFound, let pos = Int(ns.substring(with: m.range(at: 1))) { specs[pos] = spec }
            else { seq += 1; specs[seq] = spec }
        }
        return specs
    }

    func testMissingTranslationUsesEnglishFormatInsteadOfTheKey() {
        let untranslated = Bundle(for: Self.self)
        XCTAssertEqual(L10n.fmt("Folder, %lld applications", bundle: untranslated, 3), "Folder, apps: 3")
    }

    func testCatalogCompletenessParityFormatSpecifiersAndRuntimeResolution() throws {
        let release = ProcessInfo.processInfo.environment["PROPERMULTITASK_RELEASE"] == "1"
        let resources = Self.repoRoot.appendingPathComponent("Sources/TaskbarCore/Resources")
        let folders = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        if release {
            XCTAssertEqual(folders.map { $0.deletingPathExtension().lastPathComponent }.sorted(),
                           ["ar", "de", "en", "es", "fr", "hi", "ja", "ko", "pt-BR", "ru", "zh-Hans", "zh-Hant"])
        }
        let enTable = try loadStrings(at: resources.appendingPathComponent("en.lproj/Localizable.strings"))
        let enInfo = try loadStrings(at: resources.appendingPathComponent("en.lproj/InfoPlist.strings"))
        let (sourceKeys, interpolated) = try extractStaticL10nKeys(from: Self.repoRoot.appendingPathComponent("Sources"))
        XCTAssertEqual(interpolated, [], "L10n calls must not use string interpolation")
        XCTAssertGreaterThan(sourceKeys.count, 300)
        XCTAssertEqual(sourceKeys.subtracting(enTable.keys).sorted(), [], "Missing en keys")

        for folder in folders {
            let code = folder.deletingPathExtension().lastPathComponent
            let bundle = try XCTUnwrap(L10n.bundle(forLanguage: code), code)
            XCTAssertNotEqual(L10n.tr("Center Third", bundle: bundle), L10n.tr("Middle Third", bundle: bundle), code)
            for (name, reference) in [("Localizable", enTable), ("InfoPlist", enInfo)] {
                let url = folder.appendingPathComponent(name + ".strings")
                let table = try loadStrings(at: url)
                let label = "\(code)/\(name)"
                XCTAssertEqual(try rawStringsKeys(at: url).count, table.count, "Duplicate keys in \(label)")
                if release {
                    XCTAssertEqual(Set(reference.keys).subtracting(table.keys).sorted(), [], "Missing keys in \(label)")
                    XCTAssertEqual(Set(table.keys).subtracting(reference.keys).sorted(), [], "Obsolete keys in \(label)")
                }
                for (key, value) in table {
                    let context = "\(label): \(key)"
                    XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, context)
                    XCTAssertEqual(bundle.localizedString(forKey: key, value: "__MISSING_L10N__", table: name), value, context)
                    XCTAssertEqual(try formatSpecifiers(in: value), try formatSpecifiers(in: key), context)
                }
                if name == "InfoPlist", code != "en" {
                    XCTAssertNotEqual(table["NSScreenCaptureUsageDescription"], enInfo["NSScreenCaptureUsageDescription"], code)
                }
            }
        }

        let zhBundle = try XCTUnwrap(L10n.bundle(forLanguage: "zh-Hans"))
        XCTAssertEqual(L10n.tr("App Panel", bundle: zhBundle), "应用面板")
        XCTAssertEqual(L10n.tr("Running Apps", bundle: zhBundle), "运行中的应用")
        XCTAssertEqual(L10n.fmt("%1$@, %2$lld windows", bundle: zhBundle, "Safari", 3), "Safari，3 个窗口")
        XCTAssertEqual(L10n.fmt("Page %lld of %lld", bundle: zhBundle, 2, 5), "第 2 页，共 5 页")
    }
}
