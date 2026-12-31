import Foundation
import SQLite3

// Each space-separated group is mandatory. "|" lists equivalent columns on supported
// releases. Optional tables may be absent, but if present must satisfy their contract.
struct SQLiteLayout {
    let label: String
    let required: [String: String]
    let optional: [String: String]

    init(_ label: String, _ required: [String: String], optional: [String: String] = [:]) {
        self.label = label
        self.required = required
        self.optional = optional
    }

    static let catalog = Self(
        "Codex 会话",
        [
            "threads": "id rollout_path source|originator updated_at_ms|updated_at|updatedAt|created_at"
        ],
        optional: [
            "thread_read_receipts":
                "thread_id first_unread_turn|first_unread|first_unread_id|first_unread_message_id|first_unread_event_id last_published_turn|last_published|last_published_id|last_published_message_id|last_published_event_id"
        ])
    static let history = Self(
        "Codex 历史",
        [
            "thread_turns": "thread_id turn_id rollout_ordinal status started_at completed_at",
            "thread_items": "thread_id turn_id item_type item_json rollout_ordinal created_at_ms",
        ])
    static let queue = Self("Codex 队列", ["queued_items": "thread_id created_at_ms payload_json"])
    static let projects = Self("Codex 项目", ["settings": "scope key value"])
    static let kettu = Self("KETTU", ["workflow_tasks": "task_id project_path json updated_at"])
    static let orcaProfile = Self("Orca 项目", ["profile_state_documents": "domain payload"])
    static let orcaSessions = Self("Orca 会话", ["agent_session_records": "session_id record_json"])
    static let orcaTasks = Self(
        "Orca 任务",
        [
            "dispatch_contexts": "id task_id run_id assignee_orca_session_id creator_orca_session_id created_at",
            "tasks": "id run_id display_name task_title created_at", "runs": "id coordinator_orca_session_id",
        ])
    static let grokWindow = Self("Grok Build", ["cursordiskkv": "key value"])
    static let workBuddy = Self(
        "WorkBuddy",
        [
            "sessions":
                "id cwd custom_title title status unread last_activity_at updated_at created_at space_id session_settings user_id transport deleted_at visibility",
            "spaces": "id deleted_at status",
        ])
    static let miniMax = Self(
        "MiniMax",
        [
            "local_runtime_sessions": "session_id status updated_at_ms|created_at_ms"
        ],
        optional: [
            "local_runtime_projects": "project_id project_kind display_name workspace_dir hidden",
            "local_runtime_message_rows": "session_id role turn_id created_at_ms data_json",
            "local_runtime_turn_ingress": "session_id turn_id status accepted_at_ms completed_at_ms",
            "local_runtime_session_agent_state": "session_id turn_id terminal_outcome updated_at_ms",
            "questionnaire_requests": "session_id status created_at answered_at dismissed_at",
        ])
    static let zcode = Self(
        "ZCode", ["session": "id time_created|time_updated"],
        optional: [
            "message": "id session_id data", "part": "id message_id data",
            "session_task_link": "child_session_id parent_session_id",
            "turn_usage": "session_id turn_id started_at status",
        ])
    static let zcodeTasks = Self(
        "ZCode 任务", ["tasks": "task_id"],
        optional: [
            "projects": "project_id name host_id deleted deleted_at name_overridden",
            "project_roots": "project_id root_path is_primary",
        ])
    static let antigravity = Self(
        "Antigravity", [:],
        optional: [
            "steps": "idx step_type metadata status", "trajectory_metadata_blob": "data", "parent_references": "",
        ])
    // Enumerate only ordinary main-schema tables. Never evaluate a view or a
    // virtual table from an external store. Table names below are code constants.
    fileprivate func validate(_ db: OpaquePointer, initializing: Bool = false) throws {
        func names(_ pragma: String, tables: Bool) throws -> Set<String> {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, pragma, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SourceIssue.sqlite(db)
            }
            defer { sqlite3_finalize(stmt) }
            var result = Set<String>()
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_DONE: return result
                case SQLITE_ROW:
                    if tables {
                        guard let kind = sqlite3_column_text(stmt, 2), String(cString: kind) == "table" else {
                            if let key = sqlite3_column_text(stmt, 1) {
                                let name = String(cString: key).lowercased()
                                if optional[name] != nil { throw Mismatch(name) }
                            }
                            continue
                        }
                    }
                    if let name = sqlite3_column_text(stmt, 1) { result.insert(String(cString: name).lowercased()) }
                default: throw SourceIssue.sqlite(db)
                }
            }
        }
        let tables = try names("PRAGMA main.table_list", tables: true)
        // A fresh Antigravity file can have a SQLite header but no committed
        // schema yet. Reject this scan before any application SQL. Once a table
        // exists, or after the short creation window, every mismatch is fatal.
        if initializing && tables.isSubset(of: ["sqlite_schema", "sqlite_master"]) {
            throw SourceIssue.unavailable
        }
        var checked = 0
        for (table, pattern) in required.merging(optional, uniquingKeysWith: { a, _ in a }) {
            guard tables.contains(table) else {
                if required[table] != nil { throw Mismatch(table) }
                continue
            }
            let fields = try names("PRAGMA main.table_info(\(table))", tables: false)
            for group in pattern.lowercased().split(separator: " ") {
                guard group.split(separator: "|").contains(where: { fields.contains(String($0)) }) else {
                    throw Mismatch("\(table).\(group)")
                }
            }
            if table == "tasks", tables.isSuperset(of: ["projects", "project_roots"]), optional["project_roots"] != nil
            {
                for column in ["project_id", "host_id", "archived", "deleted", "cli_deleted"]
                where !fields.contains(column) {
                    throw Mismatch("tasks." + column)
                }
            }
            if table == "threads", fields.contains("creator_user_id") != fields.contains("creator_account_id") {
                throw Mismatch("threads.creator_user_id/creator_account_id")
            }
            checked += 1
        }
        if checked == 0 { throw Mismatch("无兼容表") }
    }
    struct Mismatch: Error {
        let field: String
        init(_ field: String) { self.field = field }
    }
}

// Process-wide, including background readers and statements prepared before the
// failure. Keep a read transaction open from schema inspection through the last row.
enum SQLitePolicy {
    private static let lock = NSLock()
    private static var approved = Set<OpaquePointer>()
    private static var failure: (SQLiteLayout, URL, String)?
    static var warning: String? {
        lock.withLock { failure.map { "\($0.0.label) 结构不兼容（\($0.2)）· 已暂停全部 SQLite 查询" } }
    }
    static var allowed: Bool { lock.withLock { failure == nil } }

    static func verify(_ db: OpaquePointer, _ schema: SQLiteLayout, _ source: URL) throws {
        try lock.withLock {
            guard failure == nil else { throw SourceIssue.incompatible }
            if sqlite3_get_autocommit(db) != 0, sqlite3_exec(db, "BEGIN", nil, nil, nil) != SQLITE_OK {
                throw SourceIssue.sqlite(db)
            }
            approved.remove(db)
            do {
                let initializing = schema.label == SQLiteLayout.antigravity.label &&
                    (try? source.resourceValues(forKeys: [.creationDateKey]).creationDate)
                        .map { (-15...1).contains($0.timeIntervalSinceNow) } == true
                try schema.validate(db, initializing: initializing)
                approved.insert(db)
            } catch let mismatch as SQLiteLayout.Mismatch {
                approved.removeAll()
                failure = (schema, source, mismatch.field)
                throw SourceIssue.incompatible
            }
        }
    }

    // Only an explicit user retry can reopen a failed source. No other business
    // statement runs until that same contract passes on a fresh snapshot.
    static func recheck() {
        guard let (schema, url, _) = lock.withLock({ failure }) else { return }
        guard let db = ReadOnlySQLiteConnection(url: url, rechecking: true) else { return }
        defer { db.close() }
        lock.withLock {
            guard failure?.1 == url, sqlite3_exec(db.handle, "BEGIN", nil, nil, nil) == SQLITE_OK,
                (try? schema.validate(db.handle)) != nil
            else { return }
            failure = nil
        }
    }

    static func prepare(
        _ db: OpaquePointer?, _ sql: String, _ length: Int32,
        _ stmt: UnsafeMutablePointer<OpaquePointer?>?, _ tail: UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32 {
        lock.withLock {
            guard failure == nil, let db, approved.contains(db), sqlite3_get_autocommit(db) == 0 else {
                return SQLITE_ABORT
            }
            return sqlite3_prepare_v2(db, sql, length, stmt, tail)
        }
    }
    static func step(_ stmt: OpaquePointer?) -> Int32 {
        lock.withLock {
            guard failure == nil, let stmt, let db = sqlite3_db_handle(stmt), approved.contains(db),
                sqlite3_get_autocommit(db) == 0
            else { return SQLITE_ABORT }
            return sqlite3_step(stmt)
        }
    }

    static func close(_ db: OpaquePointer?) {
        guard let db else { return }
        _ = lock.withLock { approved.remove(db) }
        sqlite3_close(db)
    }

    static func resetFixture() {
        precondition(CommandLine.arguments.contains("--offline"))
        lock.withLock { failure = nil }
    }
}
