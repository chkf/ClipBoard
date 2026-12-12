import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

struct ClipRow: Identifiable, Equatable {
    let id: String
    let preview: String
    let isImage: Bool
    let updated: Double
    var pinnedAt: Double = 0
    var categoryID: String? = nil
    var isPinned: Bool { pinnedAt > 0 }

    func isRetained(after cutoff: TimeInterval) -> Bool {
        isPinned || categoryID != nil || updated > cutoff
    }
}

struct ClipBody: Codable {
    let type: String
    let data: Data
    var text: String? {
        type == UTType.utf8PlainText.identifier ? String(data: data, encoding: .utf8) : nil
    }
}

struct PreparedClip: Codable {
    let key: String
    let preview: String
    let body: ClipBody
    let thumbnail: Data?

    static func text(_ text: String) -> Self {
        let data = Data(text.utf8)
        return Self(key: "t-" + SHA256.hash(data: data).hex,
                    preview: String(text.prefix(240)), body: ClipBody(type: UTType.utf8PlainText.identifier, data: data),
                    thumbnail: nil)
    }
}

struct CapturedItem: Codable {
    let id: UUID
    let date: Date
    let clip: PreparedClip
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

struct PasteStamp: Equatable {
    let boot: Double
    let count: Int

    static let systemBoot: Double = {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        var mib = [CTL_KERN, KERN_BOOTTIME]
        if sysctl(&mib, 2, &time, &size, nil, 0) == 0 { return Double(time.tv_sec) }
        return (Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime).rounded()
    }()

    func sameBoot(as other: Self) -> Bool { abs(boot - other.boot) <= 2 }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.count == rhs.count && lhs.sameBoot(as: rhs) }
}

struct PasteEvent: Equatable {
    let stamp: PasteStamp
    let key: String?
}

struct HistorySettings: Equatable {
    static let defaultRetention = 3
    static let durations = [3, 7, 15, 30, 90]
    var retention = HistorySettings.defaultRetention
    var autoSwitch = false

    func cutoff(at now: Date) -> TimeInterval {
        now.timeIntervalSince1970 - Double(retention) * 86_400
    }
}

struct HistoryState {
    let settings: HistorySettings
    let revision: Int
    let event: PasteEvent?
}

actor HistoryStore {
    let db: Database
    private let supportsPins: Bool
    let supportsCategories: Bool
    let writable: Bool

    private static func directory(readOnly: Bool) throws -> URL {
        do {
            return try HistoryContainer.url().appendingPathComponent("History", isDirectory: true)
        } catch HistoryError.sharedContainer {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: !readOnly)
            return root.appendingPathComponent("ClipboardHistory", isDirectory: true)
        }
    }

    static func shared(readOnly: Bool = false) async throws -> HistoryStore {
        try HistoryStore(directory: directory(readOnly: readOnly), readOnly: readOnly)
    }

    struct OpeningPage {
        let settings: HistorySettings
        let categories: [ClipCategory]
        let rows: [ClipRow]
    }

    // Read just enough real history for the first frame, even on a new controller.
    // The normal session opens independently for paging, pasteboard access and edits.
    static func openingPage(in folder: URL? = nil, now: Date = Date()) throws -> OpeningPage {
        let directory = try folder ?? self.directory(readOnly: true)
        let db = try Database(url: directory.appendingPathComponent("History.sqlite3"), readOnly: true, busyTimeout: 0)
        return try db.withReadDeadline {
            try db.transaction(readOnly: true) {
                let tables = try db.query("SELECT name FROM sqlite_master WHERE type='table' AND name IN ('categories','pins')") { $0.text(0) }
                let settings = try readState(db, writable: false).settings
                let groups = tables.contains("categories")
                return try OpeningPage(settings: settings, categories: readCategories(db, supportsCategories: groups),
                    rows: readRows(db, supportsPins: tables.contains("pins"), supportsCategories: groups, after: nil,
                                   limit: 12, matching: "", category: ClipCategory.all.id, ordinaryCutoff: settings.cutoff(at: now)))
            }
        }
    }

    init(directory: URL, readOnly: Bool = false) throws {
        if !readOnly {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        let url = directory.appendingPathComponent("History.sqlite3")
        db = try Database(url: url, readOnly: readOnly)
        writable = !readOnly
        if readOnly {
            supportsPins = try !db.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='pins'") { $0.integer(0) }.isEmpty
            supportsCategories = try !db.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='categories'") { $0.integer(0) }.isEmpty
            return
        }
        supportsPins = true
        supportsCategories = true
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        let database = db
        try database.transaction {
            try database.execute("""
                CREATE TABLE IF NOT EXISTS clips (
                    id TEXT PRIMARY KEY, content_key TEXT NOT NULL UNIQUE, preview TEXT NOT NULL,
                    is_image INTEGER NOT NULL, created REAL NOT NULL, updated REAL NOT NULL)
                """)
            try database.execute("CREATE TABLE IF NOT EXISTS capture_deletions (content_key TEXT PRIMARY KEY, removed REAL NOT NULL)")
            try database.execute("CREATE TABLE IF NOT EXISTS capture_receipts (id TEXT PRIMARY KEY, received REAL NOT NULL)")
            try database.execute("CREATE INDEX IF NOT EXISTS recency ON clips(updated DESC, id DESC)")
            try database.execute("CREATE TABLE IF NOT EXISTS pins (id TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE, pinned REAL NOT NULL)")
            try database.execute("""
                CREATE TABLE IF NOT EXISTS bodies (
                    id TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE, uti TEXT NOT NULL,
                    body BLOB NOT NULL, thumb BLOB)
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS state (
                    id INTEGER PRIMARY KEY CHECK(id=1), days INTEGER NOT NULL DEFAULT \(HistorySettings.defaultRetention),
                    auto_switch INTEGER NOT NULL DEFAULT 0, configured INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 0, boot REAL, counter INTEGER, last_key TEXT)
                """)
            try database.execute("INSERT OR IGNORE INTO state(id,days) VALUES(1,?)", [.integer(HistorySettings.defaultRetention)])
            let firstCategories = try database.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='categories'") { $0.integer(0) }.isEmpty
            try database.execute("CREATE TABLE IF NOT EXISTS categories(id TEXT PRIMARY KEY, name TEXT NOT NULL COLLATE NOCASE UNIQUE)")
            if firstCategories { try database.execute("INSERT INTO categories(id,name) VALUES('work','工作'),('frequent','常用')") }
            try database.execute("CREATE TABLE IF NOT EXISTS filing(id TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE, category TEXT NOT NULL REFERENCES categories(id) ON DELETE CASCADE)")
            try database.execute("CREATE INDEX IF NOT EXISTS filing_category ON filing(category,id)")
            let version = try database.query("PRAGMA user_version") { $0.integer(0) }.first
            if version == 0 {
                let settings = HistorySettings()
                try database.execute("UPDATE state SET days=?,revision=revision+1 WHERE id=1", [.integer(settings.retention)])
                try HistoryStore.deleteExpired(in: database, through: settings.cutoff(at: Date()))
                try database.execute("PRAGMA user_version = 1")
            }
        }
        try database.execute("""
            CREATE TEMP TABLE undo_rows(step INTEGER, kind TEXT NOT NULL, id TEXT NOT NULL, category TEXT, pinned REAL,
                content_key TEXT, preview TEXT, is_image INTEGER, created REAL, updated REAL, uti TEXT, body BLOB, thumb BLOB,
                PRIMARY KEY(step,id)) WITHOUT ROWID
            """)
    }

    func state() throws -> HistoryState {
        try Self.readState(db, writable: writable)
    }

    private static func readState(_ db: Database, writable: Bool) throws -> HistoryState {
        // A read-only keyboard can open the old database before either process can migrate it.
        let days = writable ? "days" : "CASE WHEN (SELECT user_version FROM pragma_user_version)=0 THEN \(HistorySettings.defaultRetention) ELSE days END"
        let result = try db.query("SELECT " + days + ",auto_switch,revision,boot,counter,last_key FROM state WHERE id=1") { row in
            let settings = HistorySettings(retention: row.integer(0), autoSwitch: row.integer(1) != 0)
            let stamp = PasteStamp(boot: row.real(3), count: row.integer(4))
            let event = row.isNull(4) ? nil : PasteEvent(stamp: stamp, key: row.isNull(5) ? nil : row.text(5))
            return HistoryState(settings: settings, revision: row.integer(2), event: event)
        }
        guard let state = result.first else { throw HistoryError.database(11) }
        return state
    }

    func page(after cursor: ClipRow? = nil, limit: Int = 60, matching query: String = "", category: String? = nil,
              ordinaryCutoff: TimeInterval? = nil) throws -> [ClipRow] {
        try Self.readRows(db, supportsPins: supportsPins, supportsCategories: supportsCategories, after: cursor,
                          limit: limit, matching: query, category: category, ordinaryCutoff: ordinaryCutoff)
    }

    private static func readRows(_ db: Database, supportsPins: Bool, supportsCategories: Bool, after cursor: ClipRow?,
                                 limit: Int, matching query: String, category: String?, ordinaryCutoff: TimeInterval?) throws -> [ClipRow] {
        let membership = supportsCategories ? "f.category" : "NULL"
        let filingJoin = supportsCategories ? " LEFT JOIN filing f ON f.id=c.id " : " "
        if supportsPins, cursor == nil, query.isEmpty, category == ClipCategory.all.id, let cutoff = ordinaryCutoff, limit > 0 {
            // Bound the recency scan before checking expiry. A keyboard opened after
            // a long absence may have many old unfiled records awaiting the next prune.
            var sql = """
                WITH pinned AS (
                    SELECT c.id,c.preview,c.is_image,c.updated,p.pinned,\(membership)
                    FROM pins p JOIN clips c ON c.id=p.id \(filingJoin)
                    WHERE p.pinned>0 ORDER BY p.pinned DESC,c.updated DESC,c.id DESC LIMIT ?
                ), recent AS (
                    SELECT c.id,c.preview,c.is_image,c.updated,0,\(membership) AS category FROM clips c \(filingJoin)
                    WHERE NOT EXISTS(SELECT 1 FROM pins p WHERE p.id=c.id AND p.pinned>0)
                    ORDER BY c.updated DESC,c.id DESC LIMIT ?
                ), page AS (
                    SELECT * FROM pinned UNION ALL SELECT * FROM recent WHERE updated>? OR category IS NOT NULL
                    ORDER BY 5 DESC,4 DESC,1 DESC LIMIT ?
                )
                SELECT * FROM page
                """
            var values: [SQLValue] = [.integer(limit), .integer(limit), .real(cutoff), .integer(limit)]
            if supportsCategories {
                // Fill any vacant slots from the filing index. Both parts see the same snapshot.
                sql += """
                     UNION ALL SELECT * FROM (
                        SELECT c.id,c.preview,c.is_image,c.updated,0,f.category FROM filing f CROSS JOIN clips c ON c.id=f.id
                        WHERE c.updated<=? AND f.id NOT IN (SELECT id FROM page)
                        AND NOT EXISTS(SELECT 1 FROM pins p WHERE p.id=c.id AND p.pinned>0)
                        ORDER BY c.updated DESC,c.id DESC LIMIT ?-(SELECT COUNT(*) FROM page)
                    ) ORDER BY 5 DESC,4 DESC,1 DESC
                    """
                values += [.real(cutoff), .integer(limit)]
            }
            return try db.query(sql, values, map: decodeRow)
        }
        let rank = supportsPins ? "COALESCE(p.pinned,0)" : "0.0"
        var sql = "SELECT c.id,c.preview,c.is_image,c.updated," + rank + "," + membership + " FROM clips c " + filingJoin
        if supportsPins { sql += "LEFT JOIN pins p ON p.id=c.id " }
        var conditions: [String] = []
        var values: [SQLValue] = []
        if let category {
            if category == ClipCategory.all.id || category == ClipCategory.unfiledID, let ordinaryCutoff {
                conditions.append("(" + rank + " > 0 OR c.updated > ? OR " + membership + " IS NOT NULL)")
                values.append(.real(ordinaryCutoff))
            }
            if category == ClipCategory.unfiledID { conditions.append(membership + " IS NULL") }
            else if category != ClipCategory.all.id {
                guard supportsCategories else { return [] }
                conditions.append("f.category=?")
                values.append(.text(category))
            }
        }
        if !query.isEmpty {
            sql += "JOIN bodies b ON b.id=c.id "
            conditions.append("(CASE WHEN c.is_image=1 THEN instr('图片 image',lower(?))>0 ELSE instr(lower(CAST(b.body AS TEXT)),lower(?))>0 OR clipboard_pinyin(c.preview,?) END)")
            values += [.text(query), .text(query), .text(query)]
        }
        if let cursor {
            conditions.append("(" + rank + ",c.updated,c.id) < (?,?,?)")
            values += [.real(cursor.pinnedAt), .real(cursor.updated), .text(cursor.id)]
        }
        if !conditions.isEmpty { sql += "WHERE " + conditions.joined(separator: " AND ") + " " }
        sql += "ORDER BY 5 DESC,c.updated DESC,c.id DESC LIMIT ?"
        return try db.query(sql, values + [.integer(limit)], map: decodeRow)
    }

    private static func decodeRow(_ row: SQLRow) -> ClipRow {
        ClipRow(id: row.text(0), preview: row.text(1), isImage: row.integer(2) != 0, updated: row.real(3),
                pinnedAt: row.real(4), categoryID: row.isNull(5) ? nil : row.text(5))
    }

    func body(_ id: String) throws -> ClipBody {
        guard let item = try db.query("SELECT uti,body FROM bodies WHERE id=?", [.text(id)], map: {
            ClipBody(type: $0.text(0), data: $0.data(1))
        }).first else { throw HistoryError.missing }
        return item
    }

    func thumbnail(_ id: String) throws -> Data? {
        try db.query("SELECT thumb FROM bodies WHERE id=? AND thumb IS NOT NULL", [.text(id)]) { $0.data(0) }.first
    }

    // An acknowledgement may be lost when switching keyboards. Redelivery must
    // neither resurrect deleted items nor move a newer copy back in time.
    func importCapture(_ item: CapturedItem, now: Date = Date()) throws {
        try db.transaction {
            let timestamp = item.date.timeIntervalSince1970
            guard timestamp > (try state().settings.cutoff(at: now)) else { return }
            let fresh = try db.execute("INSERT OR IGNORE INTO capture_receipts VALUES(?,?)",
                                       [.text(item.id.uuidString), .real(now.timeIntervalSince1970)])
            guard fresh > 0 else { return }
            // A keyboard may have stored and deleted the general pasteboard
            // before the same text arrives from the app for the first time.
            let removed = try db.query("SELECT removed FROM capture_deletions WHERE content_key=?",
                                       [.text(item.clip.key)]) { $0.real(0) }.first
            if let removed, timestamp <= removed { return }
            try save(item.clip, timestamp: timestamp)
            try bumpRevision()
        }
    }

    private func save(_ clip: PreparedClip, timestamp: Double) throws {
        if try db.execute("UPDATE clips SET updated=MAX(updated,?) WHERE content_key=?", [.real(timestamp), .text(clip.key)]) == 0 {
            let id = UUID().uuidString
            try db.execute("INSERT INTO clips(id,content_key,preview,is_image,created,updated) VALUES(?,?,?,?,?,?)", [
                .text(id), .text(clip.key), .text(clip.preview), .integer(clip.thumbnail == nil ? 0 : 1),
                .real(timestamp), .real(timestamp)
            ])
            try db.execute("INSERT INTO bodies VALUES(?,?,?,?)", [
                .text(id), .text(clip.body.type), .blob(clip.body.data), clip.thumbnail.map(SQLValue.blob) ?? .null
            ])
        }
    }

    // The expected event is sampled before the asynchronous pasteboard read. A newer
    // observation in the other process wins; the active monitor will resample.
    func observe(_ clip: PreparedClip?, stamp: PasteStamp, replacing expected: PasteEvent?, now: Date = Date()) throws {
        try db.transaction {
            let previous = try state().event
            guard previous == expected else { return }
            if previous?.stamp == stamp, previous?.key == clip?.key { return }
            let uncertain = previous.map { !stamp.sameBoot(as: $0.stamp) || stamp.count < $0.stamp.count } ?? false
            if let clip, !uncertain || previous?.key != clip.key {
                try save(clip, timestamp: now.timeIntervalSince1970)
                try bumpRevision()
            }
            try remember(stamp, key: clip?.key)
        }
    }

    // Holding the same writer lock as capture and deletion prevents a delayed self-write
    // callback from promoting twice or bringing back an item deleted by the other process.
    func copy(_ id: String, now: Date = Date(), write: @Sendable (ClipBody) throws -> PasteStamp) throws {
        try db.transaction {
            let body = try body(id)
            guard let key = try db.query("SELECT content_key FROM clips WHERE id=?", [.text(id)], map: { $0.text(0) }).first
            else { throw HistoryError.missing }
            let stamp = try write(body)
            try db.execute("UPDATE clips SET updated=? WHERE id=?", [.real(now.timeIntervalSince1970), .text(id)])
            try remember(stamp, key: key)
            try bumpRevision()
        }
    }

    private func remember(_ stamp: PasteStamp, key: String?) throws {
        try db.execute("UPDATE state SET boot=?,counter=?,last_key=? WHERE id=1",
                       [.real(stamp.boot), .integer(stamp.count), key.map(SQLValue.text) ?? .null])
    }

    func bumpRevision() throws {
        try db.execute("UPDATE state SET revision=revision+1 WHERE id=1")
    }

    func recordDeletions(where condition: String, values: [SQLValue], now: Date) throws {
        try db.execute("INSERT OR REPLACE INTO capture_deletions(content_key, removed) " +
                       "SELECT content_key,? FROM clips WHERE is_image=0 AND " + condition,
                       [.real(now.timeIntervalSince1970)] + values)
    }

    func delete(_ id: String? = nil) throws {
        try db.transaction {
            try recordDeletions(where: id == nil ? "1" : "id=?", values: id.map { [.text($0)] } ?? [], now: Date())
            if let id { try db.execute("DELETE FROM clips WHERE id=?", [.text(id)]) }
            else { try db.execute("DELETE FROM clips") }
            try bumpRevision()
        }
    }

    func pin(_ id: String, enabled: Bool, now: Date = Date()) throws {
        try db.transaction {
            if enabled {
                try db.execute("INSERT OR IGNORE INTO pins SELECT id,? FROM clips WHERE id=?", [.real(now.timeIntervalSince1970), .text(id)])
            } else {
                try db.execute("DELETE FROM pins WHERE id=?", [.text(id)])
            }
            try bumpRevision()
        }
    }

    func clearUnpinned() throws {
        try db.transaction {
            let predicate = "id NOT IN (SELECT id FROM pins) AND id NOT IN (SELECT id FROM filing)"
            try recordDeletions(where: predicate, values: [], now: Date())
            if try db.execute("DELETE FROM clips WHERE " + predicate) > 0 { try bumpRevision() }
        }
    }

    @discardableResult
    private static func deleteExpired(in db: Database, through cutoff: TimeInterval) throws -> Int {
        try db.execute("DELETE FROM clips WHERE updated<=? AND id NOT IN (SELECT id FROM pins) AND id NOT IN (SELECT id FROM filing)", [.real(cutoff)])
    }

    func prune(now: Date = Date()) throws {
        try db.transaction {
            let cutoff = try state().settings.cutoff(at: now)
            try db.execute("DELETE FROM capture_deletions WHERE removed<=?",
                           [.real(HistorySettings().cutoff(at: now))])
            let longest = HistorySettings.durations.max() ?? HistorySettings.defaultRetention
            try db.execute("DELETE FROM capture_receipts WHERE received<=?",
                           [.real(HistorySettings(retention: longest).cutoff(at: now))])
            if try Self.deleteExpired(in: db, through: cutoff) > 0 { try bumpRevision() }
        }
    }

    func retention(_ days: Int, now: Date = Date()) throws {
        guard HistorySettings.durations.contains(days) else { return }
        try db.transaction {
            try db.execute("UPDATE state SET days=?,revision=revision+1 WHERE id=1", [.integer(days)])
            try Self.deleteExpired(in: db, through: HistorySettings(retention: days).cutoff(at: now))
        }
    }

    func autoSwitch(_ on: Bool) throws {
        try db.execute("UPDATE state SET auto_switch=?,revision=revision+1 WHERE id=1", [.integer(on ? 1 : 0)])
    }

}
