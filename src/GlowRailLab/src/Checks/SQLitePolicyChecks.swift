import Foundation
import SQLite3

func verifySQLitePolicy(_ check: (Bool, String) -> Void) {
    let temp = FileManager.default.temporaryDirectory.path
    let root = URL(fileURLWithPath: temp.hasPrefix("/var/") || temp.hasPrefix("/tmp/") ? "/private" + temp : temp)
        .appendingPathComponent(UUID().uuidString)
    let file = root.appendingPathComponent("source.db")
    defer { try? FileManager.default.removeItem(at: root) }
    let contracts: [SQLiteLayout] = [
        .catalog, .history, .queue, .projects, .kettu, .orcaProfile, .orcaSessions,
        .orcaTasks, .grokWindow, .traeQuota, .workBuddy, .miniMax, .zcode, .zcodeTasks, .antigravity,
    ]
    func database(_ path: String = ":memory:") throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, let db else { throw SourceIssue.unavailable }
        return db
    }
    func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw SourceIssue.unavailable }
    }
    func read(_ db: OpaquePointer, _ sql: String) -> Int32 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let rc = SQLitePolicy.prepare(db, sql, -1, &stmt, nil)
        return rc == SQLITE_OK ? SQLitePolicy.step(stmt) : rc
    }

    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fresh = root.appendingPathComponent("initial.db")
        let initDB = try database(fresh.path)
        defer { SQLitePolicy.close(initDB) }
        do {
            try SQLitePolicy.verify(initDB, .antigravity, fresh)
            check(false, "empty database was approved")
        } catch SourceIssue.unavailable {}
        check(read(initDB, "SELECT 1") == SQLITE_ABORT, "unchecked connection refused")
        try execute(initDB, "CREATE TABLE steps(missing_idx, step_type)")
        do {
            try SQLitePolicy.verify(initDB, .antigravity, fresh)
            check(false, "new database missing mandatory field")
        } catch SourceIssue.incompatible {}
        try execute(initDB, "ALTER TABLE steps ADD COLUMN idx")
        try SQLitePolicy.verify(initDB, .antigravity, fresh)
        check(read(initDB, "SELECT idx FROM steps") == SQLITE_DONE, "failed validation can be retried immediately")

        var missing = 0
        for contract in contracts {
            let tables = contract.required.merging(contract.optional, uniquingKeysWith: { a, _ in a })
            let shapes = tables.mapValues {
                $0.split(separator: " ").compactMap { $0.split(separator: "|").first.map(String.init) }
            }
            let keys = shapes.flatMap { table, fields in fields.map { table + "." + $0 } }
            for drop in [""] + keys {
                let db = try database()
                defer { SQLitePolicy.close(db) }
                for (table, fields) in shapes {
                    let cols = fields.filter { table + "." + $0 != drop }.map { "\"" + $0 + "\"" } + ["additive_column"]
                    try execute(db, "CREATE TABLE \(table)(\(cols.joined(separator:",")))")
                }
                let omitted = String(drop.prefix { $0 != "." })
                do {
                    try SQLitePolicy.verify(db, contract, file)
                    if !drop.isEmpty {
                        check(contract.optional[omitted] != nil && SQLitePolicy.invalidTable(db, omitted),
                              "missing field quarantines only its table: " + drop)
                        check(read(db, "SELECT 1 FROM \(omitted)") == SQLITE_AUTH, "invalid optional table denied")
                    }
                    for table in tables.keys where table != omitted {
                        check(SQLitePolicy.hasTable(db, table) && read(db, "SELECT 1 FROM \(table)") == SQLITE_DONE,
                              "independent table still readable: " + table)
                    }
                } catch SourceIssue.incompatible {
                    check(contract.required[omitted] != nil, "only required columns can reject a connection: " + drop)
                }
                if !drop.isEmpty { missing += 1 }
            }
        }

        let ok = try database()
        defer { SQLitePolicy.close(ok) }
        try execute(ok, "CREATE TABLE settings(scope,key,value); INSERT INTO settings VALUES(1,2,3)")
        try SQLitePolicy.verify(ok, .projects, file)
        var statement: OpaquePointer?
        check(SQLitePolicy.prepare(ok, "SELECT key FROM settings", -1, &statement, nil) == SQLITE_OK,
              "prepare after successful schema check")
        defer { sqlite3_finalize(statement) }
        let source = try database(file.path)
        try execute(source, "CREATE TABLE settings(scope,key);")
        SQLitePolicy.close(source)
        func verifyDisk() throws {
            guard let db = ReadOnlySQLiteConnection(url: file) else { throw SourceIssue.unavailable }
            defer { db.close() }
            try SQLitePolicy.verify(db.handle, .projects, file)
        }
        do {
            try verifyDisk()
            check(false, "missing settings.value accepted")
        } catch SourceIssue.incompatible {}
        check(SQLitePolicy.step(statement) == SQLITE_ROW, "unrelated malformed database preserves prepared reader")
        check(read(ok, "SELECT missing FROM settings") == SQLITE_ERROR, "bad column rejected")
        check(read(ok, "SELECT json_extract('bad','$') FROM settings") == SQLITE_ERROR, "step failure observed")
        check(read(ok, "SELECT key FROM settings") == SQLITE_ROW, "next query on same connection succeeds")
        check(read(ok, "DELETE FROM settings") == SQLITE_AUTH && read(ok, "SELECT key FROM settings") == SQLITE_ROW,
              "write denied without losing verified reader")
        do {
            try SQLitePolicy.verify(ok, .queue, file)
            check(false, "wrong schema accepted")
        } catch SourceIssue.incompatible {}
        check(read(ok, "SELECT key FROM settings") == SQLITE_ROW, "failed alternate preflight does not revoke live reader")
        let writer = try database(file.path)
        try execute(writer, "ALTER TABLE settings ADD COLUMN value")
        SQLitePolicy.close(writer)
        try verifyDisk()

        let mixed = try database()
        defer { SQLitePolicy.close(mixed) }
        try execute(mixed, """
            CREATE TABLE threads(id,rollout_path,originator,updatedAt);
            INSERT INTO threads VALUES ('one','session','desktop',123);
            CREATE VIEW thread_read_receipts AS SELECT id AS thread_id,1 AS first_unread,2 AS last_published FROM threads;
            """)
        try SQLitePolicy.verify(mixed, .catalog, file)
        check(SQLitePolicy.invalidTable(mixed, "thread_read_receipts") &&
              read(mixed, "SELECT * FROM thread_read_receipts") == SQLITE_AUTH, "untrusted optional view rejected")
        check(read(mixed, "WITH q AS (SELECT id FROM threads) SELECT id FROM q") == SQLITE_ROW &&
              read(mixed, "SELECT p.value FROM threads,json_each('[1]') p") == SQLITE_ROW &&
              read(mixed, "PRAGMA table_info(threads)") == SQLITE_ROW, "CTE, JSON1 and schema reads remain available")

        let fast = try database()
        defer { SQLitePolicy.close(fast) }
        try execute(fast, "CREATE TABLE ItemTable(key,value); INSERT INTO ItemTable VALUES('k','v')")
        try SQLitePolicy.verify(fast, .traeQuota, file)
        check(SQLitePolicy.columns(fast, "ItemTable") == ["key","value"], "mixed case table validated")
        try verifyIndependentReaders(slow: ok, fast: fast, check)
        print("PASS SQLite \(contracts.count) contracts, \(missing) missing columns, scoped failures, parallel readers and automatic retry")
    } catch { check(false, "SQLite policy fixture failed: \(error)") }
}

// A deliberate pause inside sqlite3_step exposes any lock held across SQL.
// The other reader must finish before we release the first one.
private func verifyIndependentReaders(slow: OpaquePointer, fast: OpaquePointer, _ check: (Bool, String) -> Void) throws {
    final class Gate {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
    }
    final class Read {
        let statement: OpaquePointer
        init(_ db: OpaquePointer, _ sql: String) throws {
            var stmt: OpaquePointer?
            guard SQLitePolicy.prepare(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw SourceIssue.unavailable }
            statement = stmt
        }
        deinit { sqlite3_finalize(statement) }
    }
    let gate = Gate()
    let registered = sqlite3_create_function_v2(slow, "pause_test", 0, SQLITE_UTF8,
        Unmanaged.passUnretained(gate).toOpaque(), { context, _, _ in
            guard let raw = sqlite3_user_data(context) else { return }
            let gate = Unmanaged<Gate>.fromOpaque(raw).takeUnretainedValue()
            gate.started.signal()
            gate.resume.wait()
            sqlite3_result_int(context, 1)
        }, nil, nil, nil)
    guard registered == SQLITE_OK else { throw SourceIssue.unavailable }
    defer { sqlite3_create_function_v2(slow, "pause_test", 0, SQLITE_UTF8, nil, nil, nil, nil, nil) }
    let waiting = try Read(slow, "SELECT pause_test() FROM settings")
    let peer = try Read(fast, "SELECT key FROM ItemTable")
    let group = DispatchGroup()
    let finished = DispatchSemaphore(value: 0)
    let queue = DispatchQueue.global(qos: .userInitiated)
    queue.async(group: group) { _ = SQLitePolicy.step(waiting.statement) }
    let started = gate.started.wait(timeout: .now() + 3)
    queue.async(group: group) {
        if SQLitePolicy.step(peer.statement) == SQLITE_ROW { finished.signal() }
    }
    let independent = finished.wait(timeout: .now() + 3)
    gate.resume.signal()
    group.wait()
    check(started == .success && independent == .success, "slow SQL must never block another connection")
}
