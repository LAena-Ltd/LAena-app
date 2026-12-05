import Foundation
import SQLite3

/// 분석 결과 저장소 (SQLite). 같은 그림을 다시 물어보면 모델을 켜지 않고 바로 답합니다.
/// 위치: ~/Library/Application Support/LAena Host/captions.sqlite
final class CaptionStore: @unchecked Sendable {
    struct Entry {
        var text: String
        var model: String
        var seconds: Double
    }

    private var db: OpaquePointer?
    private let lock = NSLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LAena Host", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("captions.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            NSLog("LAena Host: 캡션 저장소를 열지 못했습니다 (\(path))")
            db = nil
            return
        }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS captions (
                key TEXT NOT NULL,
                mode TEXT NOT NULL,
                text TEXT NOT NULL,
                model TEXT NOT NULL,
                seconds REAL NOT NULL,
                created REAL NOT NULL,
                PRIMARY KEY (key, mode)
            );
            """, nil, nil, nil)
    }

    deinit {
        sqlite3_close(db)
    }

    func get(key: String, mode: CaptionMode) -> Entry? {
        get(key: key, kind: mode.rawValue)
    }

    func put(key: String, mode: CaptionMode, entry: Entry) {
        put(key: key, kind: mode.rawValue, entry: entry)
    }

    /// kind: 캡션 모드(short·long·tags) 또는 "persona:<id>:<지문>"
    func get(key: String, kind: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT text, model, seconds FROM captions WHERE key = ? AND mode = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        sqlite3_bind_text(statement, 2, kind, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Entry(
            text: String(cString: sqlite3_column_text(statement, 0)),
            model: String(cString: sqlite3_column_text(statement, 1)),
            seconds: sqlite3_column_double(statement, 2))
    }

    func put(key: String, kind: String, entry: Entry) {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO captions (key, mode, text, model, seconds, created) VALUES (?, ?, ?, ?, ?, ?)", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        sqlite3_bind_text(statement, 2, kind, -1, Self.transient)
        sqlite3_bind_text(statement, 3, entry.text, -1, Self.transient)
        sqlite3_bind_text(statement, 4, entry.model, -1, Self.transient)
        sqlite3_bind_double(statement, 5, entry.seconds)
        sqlite3_bind_double(statement, 6, Date().timeIntervalSince1970)
        sqlite3_step(statement)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM captions", -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        sqlite3_exec(db, "DELETE FROM captions", nil, nil, nil)
    }
}
