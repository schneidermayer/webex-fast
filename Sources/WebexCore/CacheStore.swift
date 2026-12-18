import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class CacheStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(path: String = ":memory:") throws {
        if path != ":memory:" {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            db = nil
            throw WebexError.sqlite(msg)
        }
        // REPLACE must fire the delete trigger for the previous message.
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA recursive_triggers=ON;")
        try exec("""
            CREATE TABLE IF NOT EXISTS teams (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS spaces (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                kind TEXT NOT NULL,
                team_id TEXT,
                last_activity REAL NOT NULL,
                unread_count INTEGER NOT NULL,
                is_locked INTEGER NOT NULL,
                members_json TEXT NOT NULL,
                public_description TEXT,
                is_read_only INTEGER NOT NULL DEFAULT 0,
                announcement_only INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS messages (
                id TEXT PRIMARY KEY,
                room_id TEXT NOT NULL,
                parent_id TEXT,
                person_id TEXT NOT NULL,
                person_name TEXT NOT NULL,
                person_email TEXT NOT NULL,
                text TEXT NOT NULL,
                created REAL NOT NULL,
                updated REAL,
                files TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_messages_room_created ON messages(room_id, created);
            CREATE VIRTUAL TABLE IF NOT EXISTS message_search USING fts5(person_name, text, content='messages');
            CREATE TRIGGER IF NOT EXISTS index_message AFTER INSERT ON messages BEGIN
                INSERT INTO message_search(rowid, person_name, text) VALUES (new.rowid, new.person_name, new.text);
            END;
            CREATE TRIGGER IF NOT EXISTS unindex_message AFTER DELETE ON messages BEGIN
                INSERT INTO message_search(message_search, rowid, person_name, text)
                VALUES ('delete', old.rowid, old.person_name, old.text);
            END;
            CREATE TABLE IF NOT EXISTS meetings (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                start_ts REAL NOT NULL,
                end_ts REAL NOT NULL,
                host_name TEXT NOT NULL,
                web_link TEXT,
                sip_address TEXT,
                meeting_number TEXT,
                state TEXT NOT NULL,
                room_id TEXT
            );
            CREATE TABLE IF NOT EXISTS calls (
                id TEXT PRIMARY KEY,
                payload TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS marks (
                kind TEXT NOT NULL,
                id TEXT NOT NULL,
                PRIMARY KEY (kind, id)
            );
            CREATE TABLE IF NOT EXISTS people (
                id TEXT PRIMARY KEY,
                payload TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS drafts (
                room_id TEXT PRIMARY KEY,
                text TEXT NOT NULL,
                reply_id TEXT
            );
            """)
        for (table, name, type) in [
            ("messages", "files", "TEXT"), ("meetings", "room_id", "TEXT"),
            ("spaces", "public_description", "TEXT"), ("spaces", "is_read_only", "INTEGER NOT NULL DEFAULT 0"),
            ("spaces", "announcement_only", "INTEGER NOT NULL DEFAULT 0"),
            ("drafts", "reply_id", "TEXT"),
        ] where sqlite3_table_column_metadata(db, nil, table, name, nil, nil, nil, nil, nil) != SQLITE_OK {
            try exec("ALTER TABLE \(table) ADD COLUMN \(name) \(type)")
        }
        if let legacy = prepare("SELECT 1 FROM messages_fts LIMIT 0") {
            sqlite3_finalize(legacy)
            try exec("""
                BEGIN IMMEDIATE;
                INSERT INTO message_search(message_search) VALUES ('rebuild');
                DROP TABLE messages_fts;
                COMMIT;
                """)
        }
    }

    deinit {
        sqlite3_close(db)
    }

    public static func resolveDirectory(
        in appSupport: URL = URL.applicationSupportDirectory,
        fileManager: FileManager = .default
    ) -> URL {
        let target = appSupport.appending(path: "webex-fast", directoryHint: .isDirectory)
        let legacy = appSupport.appending(path: "webex-lite", directoryHint: .isDirectory)
        if !fileManager.fileExists(atPath: target.path), fileManager.fileExists(atPath: legacy.path) {
            try? fileManager.moveItem(at: legacy, to: target)
        }
        return target
    }

    public static let directory = resolveDirectory()

    public static func defaultPath(accountId: String, directory: URL = directory) -> String {
        let safe = accountId.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent("\(safe).sqlite").path
    }

    public func saveTeams(_ teams: [Team]) {
        save(teams, clearing: "teams", sql: "INSERT INTO teams (id, name) VALUES (?, ?)") { stmt, team in
            bind(stmt, 1, team.id)
            bind(stmt, 2, team.name)
        }
    }

    public func loadTeams() -> [Team] {
        rows("SELECT id, name FROM teams ORDER BY name COLLATE NOCASE") { stmt in
            Team(id: colText(stmt, 0), name: colText(stmt, 1))
        }
    }

    private static let spaceColumns = """
        id, title, kind, team_id, last_activity, unread_count, is_locked, is_read_only,
        announcement_only, public_description, members_json
        """

    public func saveSpaces(_ spaces: [Space]) {
        let sql = """
            INSERT OR REPLACE INTO spaces (\(Self.spaceColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        save(spaces, sql: sql) { stmt, space in
            bind(stmt, 1, space.id)
            bind(stmt, 2, space.title)
            bind(stmt, 3, space.kind.rawValue)
            bind(stmt, 4, space.teamId)
            bind(stmt, 5, space.lastActivity)
            sqlite3_bind_int(stmt, 6, Int32(space.unreadCount))
            sqlite3_bind_int(stmt, 7, space.isLocked ? 1 : 0)
            sqlite3_bind_int(stmt, 8, space.isReadOnly ? 1 : 0)
            sqlite3_bind_int(stmt, 9, space.isAnnouncementOnly ? 1 : 0)
            bind(stmt, 10, space.publicDescription)
            bind(stmt, 11, try json(space.members))
        }
    }

    func deleteSpace(id: String) { executeBound("DELETE FROM spaces WHERE id = ?", id) }

    func setUnreadCount(_ count: Int, roomId: String) {
        executeBound("UPDATE spaces SET unread_count = ? WHERE id = ?", String(count), roomId)
    }

    public func loadSpaces() -> [Space] {
        let sql = "SELECT \(Self.spaceColumns) FROM spaces ORDER BY last_activity DESC"
        return rows(sql) { stmt in
            Space(
                id: colText(stmt, 0),
                title: colText(stmt, 1),
                kind: SpaceKind(rawValue: colText(stmt, 2)) ?? .group,
                teamId: colOptionalText(stmt, 3),
                lastActivity: colDate(stmt, 4),
                unreadCount: Int(sqlite3_column_int(stmt, 5)),
                isLocked: sqlite3_column_int(stmt, 6) != 0,
                isReadOnly: sqlite3_column_int(stmt, 7) != 0,
                isAnnouncementOnly: sqlite3_column_int(stmt, 8) != 0,
                publicDescription: colOptionalText(stmt, 9),
                members: colJSON(stmt, 10) ?? []
            )
        }
    }

    public func saveMessages(_ messages: [Message]) {
        guard !messages.isEmpty else { return }
        let sql = """
            INSERT OR REPLACE INTO messages
            (id, room_id, parent_id, person_id, person_name, person_email, text, files, created, updated)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        save(messages, sql: sql) { stmt, message in
            bind(stmt, 1, message.id)
            bind(stmt, 2, message.roomId)
            bind(stmt, 3, message.parentId)
            bind(stmt, 4, message.personId)
            bind(stmt, 5, message.personName)
            bind(stmt, 6, message.personEmail)
            bind(stmt, 7, message.text)
            bind(stmt, 8, message.files.isEmpty ? nil : try json(message.files))
            bind(stmt, 9, message.created)
            bind(stmt, 10, message.updated)
        }
    }

    private static let messageColumns = """
        m.id, m.room_id, m.parent_id, m.person_id, m.person_name, m.person_email, m.text, m.files, m.created, m.updated
        """

    public func loadMessages(roomId: String, before: Message? = nil, after: Message? = nil, limit: Int = 200) -> [Message] {
        let pivot = before ?? after
        let comparison = after == nil ? "<" : ">"
        let order = after == nil ? "DESC" : "ASC"
        let range = pivot == nil ? "" : "AND (created, id) \(comparison) (?2, ?3)"
        let sql = """
            SELECT \(Self.messageColumns) FROM messages m WHERE room_id = ?1 \(range)
            ORDER BY created \(order), id \(order) LIMIT ?4
            """
        let page = rows(sql, bind: { stmt in
            bind(stmt, 1, roomId)
            if let pivot {
                bind(stmt, 2, pivot.created)
                bind(stmt, 3, pivot.id)
            }
            sqlite3_bind_int64(stmt, 4, Int64(limit))
        }, read: readMessage)
        return after == nil ? page.reversed() : page
    }

    func record(_ call: RecentCall) {
        save([call], sql: "INSERT OR REPLACE INTO calls VALUES (?, ?)") { stmt, call in
            bind(stmt, 1, call.id)
            bind(stmt, 2, try json(call))
        }
    }

    func recentCalls() -> [RecentCall] {
        rows("SELECT payload FROM calls ORDER BY rowid DESC") { colJSON($0, 0) as RecentCall? }.compactMap(\.self)
    }

    func clearCalls() { executeBound("DELETE FROM calls") }

    func savePeople(_ people: [Person]) {
        save(people, sql: "INSERT OR REPLACE INTO people VALUES (?, ?)") { stmt, person in
            bind(stmt, 1, person.id)
            bind(stmt, 2, try json(person))
        }
    }

    func loadPeople() -> [String: Person] {
        let people = rows("SELECT payload FROM people") { colJSON($0, 0) as Person? }.compactMap(\.self)
        return Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) })
    }

    func marks(_ kind: String) -> Set<String> {
        Set(rows("SELECT id FROM marks WHERE kind = ?", bind: { bind($0, 1, kind) }) { colText($0, 0) })
    }

    func mark(_ kind: String, id: String, enabled: Bool) {
        let sql = enabled ? "INSERT OR IGNORE INTO marks VALUES (?, ?)" : "DELETE FROM marks WHERE kind = ? AND id = ?"
        executeBound(sql, kind, id)
    }

    func pinnedMessages(roomId: String) -> [Message] {
        let sql = """
            SELECT \(Self.messageColumns) FROM messages m
            WHERE room_id = ? AND id IN (SELECT id FROM marks WHERE kind = 'pin')
            ORDER BY created DESC
            """
        return rows(sql, bind: { bind($0, 1, roomId) }, read: readMessage)
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func sharedContent(roomId: String) async -> (files: [Message], links: [URL]) {
        let sql = """
            SELECT \(Self.messageColumns) FROM messages m
            WHERE room_id = ? AND (files IS NOT NULL OR text GLOB '*.[A-Za-z]*' OR text LIKE '%http%')
            ORDER BY created DESC
            """
        let messages = rows(sql, bind: { bind($0, 1, roomId) }, read: readMessage)
        var seen = Set<URL>()
        var links: [URL] = []
        for message in messages {
            if Task.isCancelled { break }
            let text = message.text
            let matches = Self.detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
            for match in matches {
                guard let url = match.url, url.scheme == "https" || url.scheme == "http" else { continue }
                if seen.insert(url).inserted { links.append(url) }
            }
        }
        return (messages.filter { !$0.files.isEmpty }, links)
    }

    func message(id: String) -> Message? {
        rows("SELECT \(Self.messageColumns) FROM messages m WHERE id = ?", bind: { bind($0, 1, id) }, read: readMessage).first
    }

    func containsMessage(_ id: String) -> Bool {
        !rows("SELECT 1 FROM messages WHERE id = ?", bind: { bind($0, 1, id) }) { _ in true }.isEmpty
    }

    public func deleteMessage(id: String) {
        executeBound("DELETE FROM messages WHERE id = ?", id)
    }

    public func searchMessages(query: String, roomId: String? = nil, limit: Int = 50) -> [Message] {
        let tokens = query.split { !$0.isLetter && !$0.isNumber }.map { "\"\($0)\"*" }
        guard !tokens.isEmpty else { return [] }
        let sql = """
            SELECT \(Self.messageColumns)
            FROM message_search JOIN messages m ON m.rowid = message_search.rowid
            JOIN spaces s ON s.id = m.room_id
            WHERE message_search MATCH ?1 AND (?2 IS NULL OR m.room_id = ?2)
            ORDER BY m.created DESC LIMIT ?3
            """
        return rows(sql, bind: { stmt in
            bind(stmt, 1, tokens.joined(separator: " "))
            bind(stmt, 2, roomId)
            sqlite3_bind_int(stmt, 3, Int32(limit))
        }, read: readMessage)
    }

    private func readMessage(_ stmt: OpaquePointer) -> Message {
        Message(
            id: colText(stmt, 0),
            roomId: colText(stmt, 1),
            parentId: colOptionalText(stmt, 2),
            personId: colText(stmt, 3),
            personName: colText(stmt, 4),
            personEmail: colText(stmt, 5),
            text: colText(stmt, 6),
            files: colJSON(stmt, 7) ?? [],
            created: colDate(stmt, 8),
            updated: sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : colDate(stmt, 9)
        )
    }

    public func saveMeetings(_ meetings: [Meeting]) {
        let sql = """
            INSERT INTO meetings (id, title, start_ts, end_ts, host_name, web_link, sip_address, meeting_number, room_id, state)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        save(meetings, clearing: "meetings", sql: sql) { stmt, meeting in
            bind(stmt, 1, meeting.id)
            bind(stmt, 2, meeting.title)
            bind(stmt, 3, meeting.start)
            bind(stmt, 4, meeting.end)
            bind(stmt, 5, meeting.hostName)
            bind(stmt, 6, meeting.webLink?.absoluteString)
            bind(stmt, 7, meeting.sipAddress)
            bind(stmt, 8, meeting.meetingNumber)
            bind(stmt, 9, meeting.roomId)
            bind(stmt, 10, meeting.state.rawValue)
        }
    }

    public func loadMeetings() -> [Meeting] {
        let sql = """
            SELECT id, title, start_ts, end_ts, host_name, web_link, sip_address, meeting_number, room_id, state
            FROM meetings ORDER BY start_ts
            """
        return rows(sql) { stmt in
            Meeting(
                id: colText(stmt, 0),
                title: colText(stmt, 1),
                start: colDate(stmt, 2),
                end: colDate(stmt, 3),
                hostName: colText(stmt, 4),
                webLink: colOptionalText(stmt, 5).flatMap(URL.init(string:)),
                sipAddress: colOptionalText(stmt, 6),
                meetingNumber: colOptionalText(stmt, 7),
                roomId: colOptionalText(stmt, 8),
                state: MeetingState(rawValue: colText(stmt, 9)) ?? .scheduled
            )
        }
    }

    public func saveDraft(roomId: String, text: String, replyId: String? = nil) {
        if text.allSatisfy(\.isWhitespace) {
            executeBound("DELETE FROM drafts WHERE room_id = ?", roomId)
        } else {
            executeBound("INSERT OR REPLACE INTO drafts (room_id, text, reply_id) VALUES (?, ?, ?)", roomId, text, replyId)
        }
    }

    public func loadDrafts() -> [String: String] {
        let drafts = rows("SELECT room_id, text FROM drafts") { (colText($0, 0), colText($0, 1)) }
        return Dictionary(uniqueKeysWithValues: drafts)
    }

    func draftReplies() -> [String: Message] {
        let sql = """
            SELECT \(Self.messageColumns) FROM drafts d
            JOIN messages m ON m.id = d.reply_id AND m.room_id = d.room_id
            """
        return Dictionary(uniqueKeysWithValues: rows(sql, read: readMessage).map { ($0.roomId, $0) })
    }

    private func rows<T>(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }, read: (OpaquePointer) -> T) -> [T] {
        lock.withLock {
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            bind(stmt)
            var result: [T] = []
            while sqlite3_step(stmt) == SQLITE_ROW { result.append(read(stmt)) }
            return result
        }
    }

    private func save<T>(
        _ items: [T], clearing table: String? = nil, sql: String,
        bind: (OpaquePointer, T) throws -> Void
    ) {
        lock.withLock {
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }
            let batch = table != nil || items.count > 1
            do {
                if batch { try exec("BEGIN IMMEDIATE") }
                if let table { try exec("DELETE FROM \(table)") }
                for item in items {
                    sqlite3_reset(stmt)
                    try bind(stmt, item)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw WebexError.sqlite(String(cString: sqlite3_errmsg(db)))
                    }
                }
                if batch { try exec("COMMIT") }
            } catch {
                if batch { try? exec("ROLLBACK") }
            }
        }
    }

    private func executeBound(_ sql: String, _ values: String?...) {
        lock.withLock {
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }
            for (index, value) in values.enumerated() { bind(stmt, Int32(index + 1), value) }
            sqlite3_step(stmt)
        }
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw WebexError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        return sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK ? stmt : nil
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ date: Date?) {
        if let date { sqlite3_bind_double(stmt, index, date.timeIntervalSince1970) } else { sqlite3_bind_null(stmt, index) }
    }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func colText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        colOptionalText(stmt, index) ?? ""
    }

    private func colOptionalText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(stmt, index).map { String(cString: $0) }
    }

    private func colDate(_ stmt: OpaquePointer, _ index: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    private func colJSON<T: Decodable>(_ stmt: OpaquePointer, _ index: Int32) -> T? {
        colOptionalText(stmt, index).flatMap { try? decoder.decode(T.self, from: Data($0.utf8)) }
    }
}
