import Foundation

#if canImport(SQLite3)
    import SQLite3
#else
    import CSQLite
#endif

/// Persistent event log (SQLite, same schema as the Rust version). Live
/// state lives in the app; this keeps the history of what each agent did,
/// so it survives restarts. LLM traces will land here too.
public final class EventStore: @unchecked Sendable {
    public struct Event: Equatable, Sendable {
        public var timestamp: Int64
        public var kind: String
        public var detail: String
    }

    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(path: URL) throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        guard sqlite3_open(path.path, &db) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            throw GlassmuxError("could not open the event log at \(path.path): \(message)")
        }
        sqlite3_busy_timeout(db, 5000)
        try exec("PRAGMA journal_mode=WAL")
        try exec(
            """
            CREATE TABLE IF NOT EXISTS events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                workspace TEXT NOT NULL,
                ts INTEGER NOT NULL,
                kind TEXT NOT NULL,
                detail TEXT NOT NULL DEFAULT ''
            );
            CREATE INDEX IF NOT EXISTS events_ws ON events(workspace, id);
            """)
    }

    deinit {
        sqlite3_close(db)
    }

    public func record(workspace: String, kind: String, detail: String, at date: Date = Date()) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("INSERT INTO events (workspace, ts, kind, detail) VALUES (?1, ?2, ?3, ?4)")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, workspace)
        sqlite3_bind_int64(stmt, 2, Int64(date.timeIntervalSince1970))
        bind(stmt, 3, kind)
        bind(stmt, 4, detail)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError("recording an event") }
    }

    /// Most recent events first.
    public func events(workspace: String, limit: Int) throws -> [Event] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare(
            "SELECT ts, kind, detail FROM events WHERE workspace = ?1 ORDER BY id DESC LIMIT ?2"
        )
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, workspace)
        sqlite3_bind_int64(stmt, 2, Int64(limit))
        var out: [Event] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                Event(
                    timestamp: sqlite3_column_int64(stmt, 0),
                    kind: String(cString: sqlite3_column_text(stmt, 1)),
                    detail: String(cString: sqlite3_column_text(stmt, 2))))
        }
        return out
    }

    // MARK: - SQLite helpers

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw lastError("setting up the event log") }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError("preparing a query") }
        return stmt
    }

    /// SQLITE_TRANSIENT: SQLite copies the string before we free it.
    private func bind(_ stmt: OpaquePointer?, _ index: Int32, _ text: String) {
        sqlite3_bind_text(stmt, index, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func lastError(_ doing: String) -> GlassmuxError {
        GlassmuxError("event log error while \(doing): \(String(cString: sqlite3_errmsg(db)))")
    }
}
