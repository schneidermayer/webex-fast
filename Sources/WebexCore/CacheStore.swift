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
        try exec(path == ":memory:" ? "" : "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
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
                members_json TEXT NOT NULL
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
                updated REAL
            );
            CREATE INDEX IF NOT EXISTS idx_messages_room_created ON messages(room_id, created);
            CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
                id UNINDEXED,
                room_id UNINDEXED,
                person_name,
                text
            );
            CREATE TABLE IF NOT EXISTS meetings (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                start_ts REAL NOT NULL,
                end_ts REAL NOT NULL,
                host_name TEXT NOT NULL,
                web_link TEXT,
                sip_address TEXT,
                meeting_number TEXT,
                state TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS drafts (
                room_id TEXT PRIMARY KEY,
                text TEXT NOT NULL
            );
            """)
    }

    deinit {
        lock.lock()
        if let db { sqlite3_close(db) }
        db = nil
        lock.unlock()
    }

    public static func defaultPath(accountId: String) -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("webex-lite", isDirectory: true)
        let safe = accountId.replacingOccurrences(of: "/", with: "_")
        return base.appendingPathComponent("\(safe).sqlite").path
    }

    // MARK: - Teams

    public func saveTeams(_ teams: [Team]) {
        lock.withLock {
            inTransaction {
                execLocked("DELETE FROM teams;")
                guard let stmt = prepare("INSERT INTO teams (id, name) VALUES (?, ?);") else { return }
                defer { sqlite3_finalize(stmt) }
                for team in teams {
                    sqlite3_reset(stmt)
                    bind(stmt, 1, team.id)
                    bind(stmt, 2, team.name)
                    sqlite3_step(stmt)
                }
            }
        }
    }

    public func loadTeams() -> [Team] {
        lock.withLock {
            guard let stmt = prepare("SELECT id, name FROM teams ORDER BY name COLLATE NOCASE;") else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [Team] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Team(id: colText(stmt, 0), name: colText(stmt, 1)))
            }
            return out
        }
    }

    // MARK: - Spaces

    public func saveSpaces(_ spaces: [Space]) {
        lock.withLock {
            inTransaction {
                execLocked("DELETE FROM spaces;")
                let sql = """
                    INSERT INTO spaces (id, title, kind, team_id, last_activity, unread_count, is_locked, members_json)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                    """
                guard let stmt = prepare(sql) else { return }
                defer { sqlite3_finalize(stmt) }
                for s in spaces {
                    sqlite3_reset(stmt)
                    bind(stmt, 1, s.id)
                    bind(stmt, 2, s.title)
                    bind(stmt, 3, s.kind.rawValue)
                    bindOptional(stmt, 4, s.teamId)
                    sqlite3_bind_double(stmt, 5, s.lastActivity.timeIntervalSince1970)
                    sqlite3_bind_int(stmt, 6, Int32(s.unreadCount))
                    sqlite3_bind_int(stmt, 7, s.isLocked ? 1 : 0)
                    let membersJSON = (try? encoder.encode(s.members)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                    bind(stmt, 8, membersJSON)
                    sqlite3_step(stmt)
                }
            }
        }
    }

    public func loadSpaces() -> [Space] {
        lock.withLock {
            let sql = """
                SELECT id, title, kind, team_id, last_activity, unread_count, is_locked, members_json
                FROM spaces ORDER BY last_activity DESC;
                """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [Space] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let membersData = Data(colText(stmt, 7).utf8)
                let members = (try? decoder.decode([Person].self, from: membersData)) ?? []
                out.append(Space(
                    id: colText(stmt, 0),
                    title: colText(stmt, 1),
                    kind: SpaceKind(rawValue: colText(stmt, 2)) ?? .group,
                    teamId: colOptionalText(stmt, 3),
                    lastActivity: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    unreadCount: Int(sqlite3_column_int(stmt, 5)),
                    isLocked: sqlite3_column_int(stmt, 6) != 0,
                    members: members
                ))
            }
            return out
        }
    }

    // MARK: - Messages & FTS5

    public func saveMessages(_ messages: [Message]) {
        guard !messages.isEmpty else { return }
        lock.withLock {
            inTransaction {
                let upsert = """
                    INSERT OR REPLACE INTO messages
                    (id, room_id, parent_id, person_id, person_name, person_email, text, created, updated)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """
                let delFts = "DELETE FROM messages_fts WHERE id = ?;"
                let insFts = "INSERT INTO messages_fts (id, room_id, person_name, text) VALUES (?, ?, ?, ?);"
                guard let sUp = prepare(upsert), let sDel = prepare(delFts), let sIns = prepare(insFts) else { return }
                defer {
                    sqlite3_finalize(sUp)
                    sqlite3_finalize(sDel)
                    sqlite3_finalize(sIns)
                }
                for m in messages {
                    sqlite3_reset(sUp)
                    bind(sUp, 1, m.id)
                    bind(sUp, 2, m.roomId)
                    bindOptional(sUp, 3, m.parentId)
                    bind(sUp, 4, m.personId)
                    bind(sUp, 5, m.personName)
                    bind(sUp, 6, m.personEmail)
                    bind(sUp, 7, m.text)
                    sqlite3_bind_double(sUp, 8, m.created.timeIntervalSince1970)
                    if let u = m.updated {
                        sqlite3_bind_double(sUp, 9, u.timeIntervalSince1970)
                    } else {
                        sqlite3_bind_null(sUp, 9)
                    }
                    sqlite3_step(sUp)

                    sqlite3_reset(sDel)
                    bind(sDel, 1, m.id)
                    sqlite3_step(sDel)

                    sqlite3_reset(sIns)
                    bind(sIns, 1, m.id)
                    bind(sIns, 2, m.roomId)
                    bind(sIns, 3, m.personName)
                    bind(sIns, 4, m.text)
                    sqlite3_step(sIns)
                }
            }
        }
    }

    public func loadMessages(roomId: String, limit: Int = 200) -> [Message] {
        lock.withLock {
            let sql = """
                SELECT id, room_id, parent_id, person_id, person_name, person_email, text, created, updated
                FROM messages WHERE room_id = ? ORDER BY created ASC LIMIT ?;
                """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, roomId)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            return readMessages(stmt)
        }
    }

    public func deleteMessage(id: String) {
        lock.withLock {
            inTransaction {
                if let s1 = prepare("DELETE FROM messages WHERE id = ?;") {
                    defer { sqlite3_finalize(s1) }
                    bind(s1, 1, id)
                    sqlite3_step(s1)
                }
                if let s2 = prepare("DELETE FROM messages_fts WHERE id = ?;") {
                    defer { sqlite3_finalize(s2) }
                    bind(s2, 1, id)
                    sqlite3_step(s2)
                }
            }
        }
    }

    public func searchMessages(query: String, roomId: String? = nil, limit: Int = 50) -> [Message] {
        let tokens = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { "\($0)*" }
        guard !tokens.isEmpty else { return [] }
        let ftsQuery = tokens.joined(separator: " ")

        return lock.withLock {
            let sql = roomId == nil
                ? """
                  SELECT m.id, m.room_id, m.parent_id, m.person_id, m.person_name, m.person_email, m.text, m.created, m.updated
                  FROM messages_fts f JOIN messages m ON m.id = f.id
                  WHERE messages_fts MATCH ? ORDER BY m.created DESC LIMIT ?;
                  """
                : """
                  SELECT m.id, m.room_id, m.parent_id, m.person_id, m.person_name, m.person_email, m.text, m.created, m.updated
                  FROM messages_fts f JOIN messages m ON m.id = f.id
                  WHERE messages_fts MATCH ? AND m.room_id = ? ORDER BY m.created DESC LIMIT ?;
                  """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, ftsQuery)
            if let roomId {
                bind(stmt, 2, roomId)
                sqlite3_bind_int(stmt, 3, Int32(limit))
            } else {
                sqlite3_bind_int(stmt, 2, Int32(limit))
            }
            return readMessages(stmt)
        }
    }

    // MARK: - Meetings

    public func saveMeetings(_ meetings: [Meeting]) {
        lock.withLock {
            inTransaction {
                execLocked("DELETE FROM meetings;")
                let sql = """
                    INSERT INTO meetings (id, title, start_ts, end_ts, host_name, web_link, sip_address, meeting_number, state)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """
                guard let stmt = prepare(sql) else { return }
                defer { sqlite3_finalize(stmt) }
                for m in meetings {
                    sqlite3_reset(stmt)
                    bind(stmt, 1, m.id)
                    bind(stmt, 2, m.title)
                    sqlite3_bind_double(stmt, 3, m.start.timeIntervalSince1970)
                    sqlite3_bind_double(stmt, 4, m.end.timeIntervalSince1970)
                    bind(stmt, 5, m.hostName)
                    bindOptional(stmt, 6, m.webLink?.absoluteString)
                    bindOptional(stmt, 7, m.sipAddress)
                    bindOptional(stmt, 8, m.meetingNumber)
                    bind(stmt, 9, m.state.rawValue)
                    sqlite3_step(stmt)
                }
            }
        }
    }

    public func loadMeetings() -> [Meeting] {
        lock.withLock {
            let sql = """
                SELECT id, title, start_ts, end_ts, host_name, web_link, sip_address, meeting_number, state
                FROM meetings ORDER BY start_ts ASC;
                """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [Meeting] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Meeting(
                    id: colText(stmt, 0),
                    title: colText(stmt, 1),
                    start: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                    end: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
                    hostName: colText(stmt, 4),
                    webLink: colOptionalText(stmt, 5).flatMap(URL.init(string:)),
                    sipAddress: colOptionalText(stmt, 6),
                    meetingNumber: colOptionalText(stmt, 7),
                    state: MeetingState(rawValue: colText(stmt, 8)) ?? .scheduled
                ))
            }
            return out
        }
    }

    // MARK: - Drafts

    public func saveDraft(roomId: String, text: String) {
        lock.withLock {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let stmt = prepare("DELETE FROM drafts WHERE room_id = ?;") {
                    defer { sqlite3_finalize(stmt) }
                    bind(stmt, 1, roomId)
                    sqlite3_step(stmt)
                }
            } else if let stmt = prepare("INSERT OR REPLACE INTO drafts (room_id, text) VALUES (?, ?);") {
                defer { sqlite3_finalize(stmt) }
                bind(stmt, 1, roomId)
                bind(stmt, 2, text)
                sqlite3_step(stmt)
            }
        }
    }

    public func loadDrafts() -> [String: String] {
        lock.withLock {
            guard let stmt = prepare("SELECT room_id, text FROM drafts;") else { return [:] }
            defer { sqlite3_finalize(stmt) }
            var out: [String: String] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                out[colText(stmt, 0)] = colText(stmt, 1)
            }
            return out
        }
    }

    // MARK: - SQLite Helpers

    private func exec(_ sql: String) throws {
        guard !sql.isEmpty else { return }
        try lock.withLock {
            var err: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
                let msg = err.map { String(cString: $0) } ?? "exec failed"
                sqlite3_free(err)
                throw WebexError.sqlite(msg)
            }
        }
    }

    private func execLocked(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func inTransaction(_ body: () -> Void) {
        execLocked("BEGIN IMMEDIATE;")
        body()
        execLocked("COMMIT;")
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        return sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK ? stmt : nil
    }

    private func bind(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptional(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value { bind(stmt, index, value) } else { sqlite3_bind_null(stmt, index) }
    }

    private func colText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
    }

    private func colOptionalText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : colText(stmt, index)
    }

    private func readMessages(_ stmt: OpaquePointer?) -> [Message] {
        var out: [Message] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let updated: Date? = sqlite3_column_type(stmt, 8) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
            out.append(Message(
                id: colText(stmt, 0),
                roomId: colText(stmt, 1),
                parentId: colOptionalText(stmt, 2),
                personId: colText(stmt, 3),
                personName: colText(stmt, 4),
                personEmail: colText(stmt, 5),
                text: colText(stmt, 6),
                created: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
                updated: updated
            ))
        }
        return out
    }
}
