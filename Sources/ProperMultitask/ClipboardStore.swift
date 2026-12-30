import AppKit
import CryptoKit
import SQLite3
import TaskbarCore

struct ClipboardOptions: Codable, Equatable, Sendable {
    var enabled = false
    var button = true
    var hover = false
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
    func digest(using key: SymmetricKey) -> String {
        var hash = HMAC<SHA256>(key: key)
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
    private let loadKey: @Sendable (Bool) throws -> SymmetricKey
    private var crypto: ClipboardCrypto?
    private var locked = false

    init(url: URL, loadKey: @escaping @Sendable (Bool) throws -> SymmetricKey) {
        self.url = url
        self.loadKey = loadKey
    }

    func setLocked(_ value: Bool) {
        locked = value
        if value {
            if let connection { sqlite3_close(connection) }
            connection = nil
            crypto = nil
        }
    }

    deinit { if let connection { sqlite3_close(connection) } }

    private func database() throws -> OpaquePointer {
        guard !locked else { throw CancellationError() }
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
        let create: Bool
        do {
            _ = try FileManager.default.attributesOfItem(atPath: path)
            create = false
        } catch CocoaError.fileReadNoSuchFile { create = true }
        let key = try ClipboardCrypto(master: loadKey(create))
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | (create ? SQLITE_OPEN_CREATE : 0)
        let status = sqlite3_open_v2(path, &db, flags, nil)
        guard status == SQLITE_OK, let db else {
            let reason = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw NSError(domain: "SQLite", code: Int(status), userInfo: [NSLocalizedDescriptionKey: reason])
        }
        let setup = """
            BEGIN IMMEDIATE;
            CREATE TABLE vault(keyCheck TEXT NOT NULL);
            CREATE TABLE clips(
                id TEXT PRIMARY KEY, kind INTEGER, display BLOB, search BLOB, stamp REAL,
                favorite INTEGER DEFAULT 0, bytes INTEGER, payload BLOB
            );
            CREATE INDEX oversized ON clips(bytes) WHERE favorite=0;
            CREATE INDEX pinned ON clips(favorite DESC,stamp);
            CREATE TABLE usage(id INTEGER PRIMARY KEY, total INTEGER, pinned INTEGER, items INTEGER);
            INSERT INTO usage VALUES(1,0,0,0);
            CREATE TRIGGER added AFTER INSERT ON clips BEGIN
                UPDATE usage SET items=items+1,total=total+new.bytes,pinned=pinned+(new.favorite>0)*new.bytes;
            END;
            CREATE TRIGGER removed AFTER DELETE ON clips BEGIN
                UPDATE usage SET items=items-1,total=total-old.bytes,pinned=pinned-(old.favorite>0)*old.bytes;
            END;
            CREATE TRIGGER starred AFTER UPDATE OF favorite ON clips BEGIN
                UPDATE usage SET pinned=pinned+((new.favorite>0)-(old.favorite>0))*new.bytes;
            END;
            """
        connection = db
        do {
            if create {
                let result = sqlite3_exec(db, setup, nil, nil, nil)
                guard result == SQLITE_OK else {
                    throw NSError(domain: "SQLite", code: Int(result), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
                }
                try sql("INSERT INTO vault VALUES(?)", [key.keyCheck])
                try prepareIndexes()
                try sql("COMMIT")
            } else {
                var matches = false
                try sql("SELECT 1 FROM vault WHERE keyCheck=?", [key.keyCheck]) { _ in matches = true }
                guard matches else { throw ClipboardKeyError(status: errSecDecode) }
            }
            try sql("PRAGMA secure_delete=ON")
            crypto = key
        } catch {
            connection = nil
            sqlite3_close(db)
            throw error
        }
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
        _ = try database()
        let id = payload.digest(using: crypto!.deduplication)
        try insert(payload.record(id: id, app: app, bundle: bundle, time: time), payload, options: options)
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
            try save(record, bytes: bytes)
            try enforceLimits(options)
        }
    }

    private func save(_ record: ClipRecord, bytes: Data) throws {
        let key = crypto!
        let id = record.id
        let display = try PropertyListEncoder().encode([record.app, record.bundle, record.text])
        let search = [record.text, record.app, record.bundle].map { $0.clipboardFolded }.joined(separator: "\u{0}")
        try sql(
            """
            INSERT INTO clips(id,kind,display,search,stamp,bytes,payload,favorite) VALUES(?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET stamp=excluded.stamp,display=excluded.display,search=excluded.search,
                favorite=CASE WHEN excluded.favorite>0 THEN excluded.favorite ELSE clips.favorite END
            """,
            [id, record.kind.rawValue, try key.seal(display, id: id, field: "display"),
             try key.seal(Data(search.utf8), id: id, field: "search"), record.time.timeIntervalSince1970,
             bytes.count, try key.seal(bytes, id: id, field: "payload"), record.favorite])
    }

    private func prepareIndexes() throws {
        // SQLite appends rowid ASC to each index. Scan both keys backwards for newest first.
        try sql("CREATE INDEX IF NOT EXISTS chronological ON clips(stamp)")
        try sql("CREATE INDEX IF NOT EXISTS categorized ON clips(kind,stamp)")
        try sql("DROP INDEX IF EXISTS recent")
    }

    func prune(_ options: ClipboardOptions) throws {
        // Upgrade existing stores during maintenance, never on a read or each capture.
        try transaction { try prepareIndexes() }
        try enforceLimits(options)
    }

    private func enforceLimits(_ options: ClipboardOptions) throws {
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

    private func open(_ stmt: OpaquePointer, _ column: Int32, id: String, field: String) throws -> Data {
        guard let ptr = sqlite3_column_blob(stmt, column) else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, column)))
        return try crypto!.open(bytes, id: id, field: field)
    }

    private func identifier(_ stmt: OpaquePointer) throws -> String {
        guard let ptr = sqlite3_column_text(stmt, 0),
              let id = String(bytes: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, 0))), encoding: .utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
        return id
    }

    private func filter(_ favorites: Bool, _ kind: ClipKind?) -> String {
        var clause = favorites ? "favorite>0" : "1"
        if let kind {
            // Favor the ordering index when merging text and colors or browsing by favorite position.
            let type = kind == .text ? "kind IN (\(kind.rawValue),\(ClipKind.color.rawValue))" : "kind=\(kind.rawValue)"
            clause += favorites || kind == .text ? " AND likely(\(type))" : " AND \(type)"
        }
        return clause
    }

    // Close each statement before yielding so capture and lock events can run between batches.
    func search(_ query: String, favorites: Bool, kind: ClipKind?,
                receive: @MainActor @Sendable ([String], Bool) -> Void) async throws {
        let needle = Data(query.clipboardFolded.utf8)
        let column = favorites ? "favorite" : "stamp"
        let clause = filter(favorites, kind)
        var cursor: [Any] = []
        repeat {
            try Task.checkCancellation()
            let after = cursor.isEmpty ? "" : " AND (\(column),rowid)<(?,?)"
            var matches: [String] = []
            var count = 0
            var damaged = false
            try sql("SELECT id,search,\(column),rowid FROM clips WHERE \(clause)\(after) ORDER BY \(column) DESC,rowid DESC LIMIT 200", cursor) { stmt in
                try Task.checkCancellation()
                count += 1
                if count == 200 {
                    let order: Any = favorites ? sqlite3_column_int64(stmt, 2) as Any : sqlite3_column_double(stmt, 2) as Any
                    cursor = [order, sqlite3_column_int64(stmt, 3)]
                }
                do {
                    let id = try identifier(stmt)
                    let text = try open(stmt, 1, id: id, field: "search")
                    if text.range(of: needle) != nil { matches.append(id) }
                } catch { damaged = true }
            }
            if !matches.isEmpty || damaged { await receive(matches, damaged) }
            if count < 200 { return }
            await Task.yield()
        } while true
    }

    func list(matches: [String]?, favorites: Bool, kind: ClipKind?, offset: Int, limit: Int, fromEnd: Bool = false) throws
        -> (rows: [ClipRecord], damaged: Bool)
    {
        let column = favorites ? "favorite" : "stamp"
        let direction = fromEnd ? "ASC" : "DESC"
        var rows: [ClipRecord] = []
        var damaged = false
        var consumed = 0
        repeat {
            let previous = consumed
            let start = offset + previous
            let size = limit - rows.count
            var clause: String
            var values: [Any] = []
            if let matches {
                guard start < matches.count else { break }
                let ids = fromEnd ? Array(matches.reversed().dropFirst(start).prefix(size)) : Array(matches.dropFirst(start).prefix(size))
                clause = "id IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")"
                values = ids
                consumed += ids.count
            } else {
                clause = filter(favorites, kind)
            }
            try sql(
                "SELECT id,kind,display,stamp,favorite FROM clips WHERE \(clause) ORDER BY \(column) \(direction),rowid \(direction) LIMIT ? OFFSET ?",
                values + [size, matches == nil ? start : 0]
            ) { stmt in
                try Task.checkCancellation()
                if matches == nil { consumed += 1 }
                do {
                    let id = try identifier(stmt)
                    let decoded = try open(stmt, 2, id: id, field: "display")
                    let fields = try PropertyListDecoder().decode([String].self, from: decoded)
                    guard fields.count == 3, let kind = ClipKind(rawValue: Int(sqlite3_column_int(stmt, 1))) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    rows.append(ClipRecord(id: id, kind: kind, app: fields[0], bundle: fields[1], text: fields[2],
                        time: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)), favorite: sqlite3_column_int64(stmt, 4)))
                } catch { damaged = true }
            }
            // A damaged display can leave a gap. Read only enough extra candidates to fill it.
            if consumed - previous < size { break }
        } while rows.count < limit
        return (rows, damaged)
    }

    func payload(_ id: String) throws -> ClipPayload {
        var result: ClipPayload?
        try sql("SELECT payload FROM clips WHERE id=?", [id]) { stmt in
            let data = try open(stmt, 0, id: id, field: "payload")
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
