import AppKit
import CryptoKit
import SQLite3
import TaskbarCore

struct ClipboardOptions: Codable, Equatable, Sendable {
    var enabled = false
    var button = true
    var hover = true
    var copyOnly = false
    var size = StickyCardSize.standard
    var height: Double?
    var colors = true
    var source = true
    var time = true
    var text = true
    var images = true
    var files = true
    var days = 30
    var megabytes = 1000
    var pausedUntil: Date?
    var exclusions = [
        "com.apple.Passwords", "com.agilebits.onepassword7", "com.1password.1password",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.apple.keychainaccess",
    ]
    var width: CGFloat {
        switch size {
        case .compact: 180
        case .standard: 220
        case .large: 280
        }
    }
}

enum ClipKind: Int, Codable, CaseIterable {
    case text, image, link, file, color
    var title: String {
        switch self {
        case .text: L10n.tr("Text")
        case .image: L10n.tr("Image")
        case .link: L10n.tr("Link")
        case .file: L10n.tr("Files")
        case .color: L10n.tr("Color")
        }
    }
}

struct ClipRecord: Identifiable, Codable, Sendable {
    var id: String
    var kind: ClipKind
    var app: String
    var bundle: String
    var text: String
    var time: Date
    var favorite: Int64 = 0
}

struct ClipPayload: Codable, Sendable {
    var items: [[String: Data]]
    var digest: String {
        var hash = SHA256()
        for item in items {
            hash.update(data: withUnsafeBytes(of: item.count.bigEndian) { Data($0) })
            for (type, bytes) in item.sorted(by: { $0.key < $1.key }) {
                for block in [Data(type.utf8), bytes] {
                    hash.update(data: withUnsafeBytes(of: block.count.bigEndian) { Data($0) })
                    hash.update(data: block)
                }
            }
        }
        return Data(hash.finalize()).base64EncodedString()
    }
}

actor ClipboardStore {
    private let url: URL
    private var connection: OpaquePointer?
    init(url: URL) { self.url = url }
    deinit { if let connection { sqlite3_close(connection) } }

    private func database() throws -> OpaquePointer {
        if let connection { return connection }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var db: OpaquePointer?
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + url.lastPathComponent
        let status = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil)
        guard status == SQLITE_OK, let db else {
            let reason = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw NSError(domain: "SQLite", code: Int(status), userInfo: [NSLocalizedDescriptionKey: reason])
        }
        let setup = """
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS clips(
                id TEXT PRIMARY KEY, kind INTEGER, app TEXT, bundle TEXT, content TEXT, stamp REAL,
                favorite INTEGER DEFAULT 0, bytes INTEGER, payload BLOB
            );
            CREATE INDEX IF NOT EXISTS oversized ON clips(bytes) WHERE favorite=0;
            CREATE INDEX IF NOT EXISTS recent ON clips(stamp DESC);
            CREATE INDEX IF NOT EXISTS pinned ON clips(favorite DESC,stamp);
            CREATE TABLE IF NOT EXISTS usage(id INTEGER PRIMARY KEY, total INTEGER, pinned INTEGER, items INTEGER);
            INSERT OR IGNORE INTO usage VALUES(1,0,0,0);
            CREATE TRIGGER IF NOT EXISTS added AFTER INSERT ON clips BEGIN
                UPDATE usage SET items=items+1,total=total+new.bytes,pinned=pinned+(new.favorite>0)*new.bytes;
            END;
            CREATE TRIGGER IF NOT EXISTS removed AFTER DELETE ON clips BEGIN
                UPDATE usage SET items=items-1,total=total-old.bytes,pinned=pinned-(old.favorite>0)*old.bytes;
            END;
            CREATE TRIGGER IF NOT EXISTS starred AFTER UPDATE OF favorite ON clips BEGIN
                UPDATE usage SET pinned=pinned+((new.favorite>0)-(old.favorite>0))*new.bytes;
            END;
            """
        // Use the same Unicode comparison as the highlighted snippet.
        var result = sqlite3_create_function_v2(db, "clip_contains", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, {
            context, count, args in
            func string(_ value: OpaquePointer?) -> String? {
                guard let ptr = sqlite3_value_text(value) else { return nil }
                return String(bytes: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_value_bytes(value))), encoding: .utf8)
            }
            guard count == 2, let args, let text = string(args[0]), let query = string(args[1]) else {
                sqlite3_result_error_code(context, SQLITE_CORRUPT)
                return
            }
            sqlite3_result_int(context, text.range(of: query, options: .caseInsensitive) == nil ? 0 : 1)
        }, nil, nil, nil)
        if result == SQLITE_OK { result = sqlite3_exec(db, setup, nil, nil, nil) }
        guard result == SQLITE_OK else {
            let reason = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw NSError(domain: "SQLite", code: Int(result), userInfo: [NSLocalizedDescriptionKey: reason])
        }
        connection = db
        return db
    }

    private func sql(_ query: String, _ values: [Any] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
        let db = try database()
        var statement: OpaquePointer?
        func check(_ code: Int32) throws {
            if code != SQLITE_OK {
                throw NSError(
                    domain: "SQLite", code: Int(code), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
        try check(sqlite3_prepare_v2(db, query, -1, &statement, nil))
        let stmt = statement!
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            switch value {
            case let data as Data:
                try data.withUnsafeBytes { try check(sqlite3_bind_blob64(stmt, i, $0.baseAddress, UInt64($0.count), copy)) }
            case let text as String:
                try check(sqlite3_bind_text64(stmt, i, text, UInt64(text.utf8.count), copy, UInt8(SQLITE_UTF8)))
            case let number as Double: try check(sqlite3_bind_double(stmt, i, number))
            case let number as Int: try check(sqlite3_bind_int64(stmt, i, Int64(number)))
            case let number as Int64: try check(sqlite3_bind_int64(stmt, i, number))
            default: preconditionFailure()
            }
        }
        while true {
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { return }
            guard result == SQLITE_ROW else {
                try check(result)
                return
            }
            try row(stmt)
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try sql("BEGIN IMMEDIATE")
        do {
            try body()
            try sql("COMMIT")
        } catch {
            try sql("ROLLBACK")
            throw error
        }
    }

    func capture(_ payload: ClipPayload, app: String, bundle: String, time: Date, options: ClipboardOptions) throws {
        try insert(payload.record(app: app, bundle: bundle, time: time), payload, options: options)
    }

    func insert(_ record: ClipRecord, _ payload: ClipPayload, options: ClipboardOptions) throws {
        let bytes = try PropertyListEncoder().encode(payload)
        if record.favorite == 0 && options.megabytes > 0 && bytes.count > options.megabytes * 1_000_000 {
            var pinned = false
            try sql("SELECT favorite FROM clips WHERE id=?", [record.id]) { pinned = sqlite3_column_int64($0, 0) > 0 }
            guard pinned else {
                throw CocoaError(.fileWriteOutOfSpace, userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr("This item exceeds the clipboard history limit and was not saved.")
                ])
            }
        }
        try transaction {
            // A new favorite may have taken the deleted item's position before Undo.
            if record.favorite > 0 {
                try sql("UPDATE clips SET favorite=favorite+1 WHERE favorite>=?", [record.favorite])
            }
            try sql(
                """
                INSERT INTO clips(id,kind,app,bundle,content,stamp,bytes,payload,favorite) VALUES(?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET stamp=excluded.stamp,app=excluded.app,bundle=excluded.bundle,
                    favorite=CASE WHEN excluded.favorite>0 THEN excluded.favorite ELSE clips.favorite END
                """,
                [
                    record.id, record.kind.rawValue, record.app, record.bundle, record.text,
                    record.time.timeIntervalSince1970, bytes.count, bytes, record.favorite,
                ])
            try prune(options)
        }
    }

    func prune(_ options: ClipboardOptions) throws {
        if options.days > 0 {
            try sql(
                "DELETE FROM clips WHERE favorite=0 AND stamp<=?", [Date().timeIntervalSince1970 - Double(options.days) * 86400])
        }
        if options.megabytes > 0 {
            let limit = Int64(options.megabytes) * 1_000_000
            // A reduced quota or removing a favorite can bring an oversized item into history.
            if try usage().1 > limit {
                try sql("DELETE FROM clips WHERE favorite=0 AND bytes>?", [limit])
            }
            while try usage().1 > limit {
                try sql("DELETE FROM clips WHERE rowid=(SELECT rowid FROM clips WHERE favorite=0 ORDER BY stamp LIMIT 1)")
                guard sqlite3_changes(try database()) == 1 else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
    }

    func usage() throws -> (Int, Int64, Int64, Double?) {
        var result: (Int, Int64, Int64, Double?) = (0, 0, 0, nil)
        try sql("SELECT items,total-pinned,pinned,(SELECT min(stamp) FROM clips WHERE favorite=0) FROM usage") {
            result = (
                Int(sqlite3_column_int64($0, 0)), sqlite3_column_int64($0, 1), sqlite3_column_int64($0, 2),
                sqlite3_column_type($0, 3) == SQLITE_NULL ? nil : sqlite3_column_double($0, 3)
            )
        }
        return result
    }

    func list(query: String, favorites: Bool, kind: ClipKind?, offset: Int, limit: Int, fromEnd: Bool = false) throws -> [ClipRecord] {
        var whereSQL = favorites ? "favorite>0" : "1"
        var values: [Any] = []
        if let kind {
            whereSQL += kind == .text ? " AND kind IN (?,?)" : " AND kind=?"
            values.append(kind.rawValue)
            if kind == .text { values.append(ClipKind.color.rawValue) }
        }
        if !query.isEmpty {
            whereSQL += " AND (clip_contains(content,?) OR clip_contains(app,?))"
            values += [query, query]
        }
        let column = favorites ? "favorite" : "stamp"
        let direction = fromEnd ? "ASC" : "DESC"
        var rows: [ClipRecord] = []
        try sql(
            "SELECT id,kind,app,bundle,content,stamp,favorite FROM clips WHERE \(whereSQL) ORDER BY \(column) \(direction),rowid \(direction) LIMIT ? OFFSET ?",
            values + [limit, offset]
        ) { stmt in
            func string(_ index: Int32) throws -> String {
                guard let ptr = sqlite3_column_text(stmt, index),
                    let s = String(
                        bytes: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, index))), encoding: .utf8)
                else { throw CocoaError(.fileReadCorruptFile) }
                return s
            }
            guard let kind = ClipKind(rawValue: Int(sqlite3_column_int(stmt, 1))) else { throw CocoaError(.fileReadCorruptFile) }
            rows.append(
                try ClipRecord(
                    id: string(0), kind: kind, app: string(2), bundle: string(3), text: string(4),
                    time: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    favorite: sqlite3_column_int64(stmt, 6)))
        }
        return rows
    }

    func payload(_ id: String) throws -> ClipPayload {
        var result: ClipPayload?
        try sql("SELECT payload FROM clips WHERE id=?", [id]) { stmt in
            guard let pointer = sqlite3_column_blob(stmt, 0) else { throw CocoaError(.fileReadCorruptFile) }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, 0)))
            result = try PropertyListDecoder().decode(ClipPayload.self, from: data)
        }
        guard let result else { throw CocoaError(.fileReadNoSuchFile) }
        return result
    }

    func favorite(_ id: String, onto other: String? = nil) throws {
        if let other {
            try transaction {
                var source: Int64 = 0
                var target: Int64 = 0
                try sql("SELECT a.favorite,b.favorite FROM clips a, clips b WHERE a.id=? AND b.id=?", [id, other]) {
                    source = sqlite3_column_int64($0, 0)
                    target = sqlite3_column_int64($0, 1)
                }
                guard source > 0, target > 0, source != target else { return }
                try sql(
                    """
                    UPDATE clips SET favorite=CASE WHEN id=? THEN ? ELSE favorite+? END
                    WHERE favorite BETWEEN ? AND ?
                    """,
                    [id, target, source > target ? 1 : -1, min(source, target), max(source, target)])
            }
        } else {
            try sql(
                "UPDATE clips SET favorite=CASE WHEN favorite>0 THEN 0 ELSE (SELECT coalesce(max(favorite),0)+1 FROM clips) END WHERE id=?",
                [id])
        }
    }

    func touch(_ id: String) throws { try sql("UPDATE clips SET stamp=? WHERE id=?", [Date().timeIntervalSince1970, id]) }
    func remove(_ id: String) throws { try sql("DELETE FROM clips WHERE id=?", [id]) }
    func clear(all: Bool) throws { try sql(all ? "DELETE FROM clips" : "DELETE FROM clips WHERE favorite=0") }
}
