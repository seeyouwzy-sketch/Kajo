import Foundation
import SQLite3

// Each space-separated group is mandatory. "|" lists equivalent columns on supported
// releases. An invalid optional table blocks only the features that read it.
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
            "thread_turns": "thread_id turn_id rollout_ordinal status started_at completed_at"
        ], optional: [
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
    static let traeQuota = Self("TRAE 额度", ["itemtable": "key value"])
    static let workBuddy = Self(
        "WorkBuddy",
        [
            "sessions": "id cwd status created_at space_id session_settings user_id transport deleted_at visibility"
        ], optional: ["spaces": "id deleted_at status"])
    static let miniMax = Self(
        "MiniMax",
        [
            "local_runtime_sessions": "session_id updated_at_ms|created_at_ms"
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
            "message": "session_id", "part": "id message_id data",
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
            "steps": "idx", "trajectory_metadata_blob": "data", "parent_references": "",
        ])

    fileprivate struct Snapshot {
        var columns = [String: Set<String>]()
        var invalid = Set<String>()
    }

    // Treat absence and a damaged table as distinct. Visibility checks may
    // tolerate an absent table on older clients but must never trust bad data.
    fileprivate func validate(_ db: OpaquePointer, initializing: Bool) throws -> Snapshot {
        var result = Snapshot()
        func names(_ pragma: String, tables: Bool = false) throws -> Set<String> {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, pragma, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SourceIssue.sqlite(db)
            }
            defer { sqlite3_finalize(stmt) }
            var names = Set<String>()
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_DONE: return names
                case SQLITE_ROW:
                    guard let text = sqlite3_column_text(stmt, 1) else { continue }
                    let name = String(cString: text).lowercased()
                    if tables {
                        guard let kind = sqlite3_column_text(stmt, 2), String(cString: kind) == "table" else {
                            result.invalid.insert(name)
                            continue
                        }
                    }
                    names.insert(name)
                default: throw SourceIssue.sqlite(db)
                }
            }
        }
        let tables = try names("PRAGMA main.table_list", tables: true)
        if initializing && tables.isSubset(of: ["sqlite_schema", "sqlite_master"]) && result.invalid.isEmpty {
            throw SourceIssue.unavailable
        }

        // Names in the PRAGMA come only from the compile-time layout.
        for (table, pattern) in required.merging(optional, uniquingKeysWith: { a, _ in a }) {
            guard tables.contains(table) else {
                if required[table] != nil { throw SourceIssue.incompatible }
                continue
            }
            do {
                let fields = try names("PRAGMA main.table_info(\(table))")
                for group in pattern.lowercased().split(separator: " ") {
                    guard group.split(separator: "|").contains(where: { fields.contains(String($0)) }) else {
                        throw SourceIssue.incompatible
                    }
                }
                if table == "threads", fields.contains("creator_user_id") != fields.contains("creator_account_id") {
                    throw SourceIssue.incompatible
                }
                result.columns[table] = fields
            } catch {
                guard optional[table] != nil else { throw error }
                result.invalid.insert(table)
            }
        }
        guard !result.columns.isEmpty else { throw SourceIssue.incompatible }
        return result
    }
}

// Each read transaction owns its own validated schema. This lock protects
// only the map; it never spans SQLite calls, file access or a caller's work.
enum SQLitePolicy {
    private static let lock = NSLock()
    private static var approved = [OpaquePointer: SQLiteLayout.Snapshot]()

    static func hasTable(_ db: OpaquePointer, _ table: String) -> Bool {
        let name = table.lowercased()
        return lock.withLock { approved[db]?.columns[name] != nil }
    }

    static func invalidTable(_ db: OpaquePointer, _ table: String) -> Bool {
        let name = table.lowercased()
        return lock.withLock { approved[db]?.invalid.contains(name) == true }
    }

    static func columns(_ db: OpaquePointer, _ table: String) -> Set<String> {
        let name = table.lowercased()
        return lock.withLock { approved[db]?.columns[name] ?? [] }
    }

    static func verify(_ db: OpaquePointer, _ schema: SQLiteLayout, _ source: URL) throws {
        let start = sqlite3_get_autocommit(db) != 0
        if start {
            _ = lock.withLock { approved.removeValue(forKey: db) }
            sqlite3_set_authorizer(db, nil, nil)
            guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw SourceIssue.sqlite(db) }
        }
        let initializing = schema.label == SQLiteLayout.antigravity.label &&
            (try? source.resourceValues(forKeys: [.creationDateKey]).creationDate)
                .map { (-15...1).contains($0.timeIntervalSinceNow) } == true
        let snapshot: SQLiteLayout.Snapshot
        do {
            snapshot = try schema.validate(db, initializing: initializing)
        } catch {
            if start { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
            throw error
        }
        // Let SQLite resolve dependencies, including joins and aliases. Never
        // evaluate a view or accept an optional table by its name alone.
        let result = sqlite3_set_authorizer(db, { context, action, first, second, database, origin in
            guard let context else { return SQLITE_DENY }
            let db = OpaquePointer(context)
            // SQLite supplies a CTE or view name as origin. Reject views and
            // allow the reader's own CTEs, whose dependencies are checked too.
            if let origin, SQLitePolicy.invalidTable(db, String(cString: origin)) { return SQLITE_DENY }
            switch action {
            case SQLITE_READ:
                // Reads of constants (SELECT 1 FROM ...) omit the schema.
                guard let first else { return SQLITE_DENY }
                if let database, String(cString: database) != "main" { return SQLITE_DENY }
                let name = String(cString: first).lowercased()
                if name == "sqlite_master" || name == "sqlite_schema" || name == "json_each" { return SQLITE_OK }
                return SQLitePolicy.hasTable(db, name) ? SQLITE_OK : SQLITE_DENY
            case SQLITE_PRAGMA:
                guard let first else { return SQLITE_DENY }
                switch String(cString: first).lowercased() {
                case "table_list": return SQLITE_OK
                case "table_info":
                    guard let second, !SQLitePolicy.invalidTable(db, String(cString: second)) else { return SQLITE_DENY }
                    return SQLITE_OK
                default: return SQLITE_DENY
                }
            case SQLITE_SELECT, SQLITE_FUNCTION, SQLITE_RECURSIVE:
                return SQLITE_OK
            default: return SQLITE_DENY
            }
        }, UnsafeMutableRawPointer(db))
        guard result == SQLITE_OK else { throw SourceIssue.sqlite(db) }
        lock.withLock { approved[db] = snapshot }
    }

    static func prepare(
        _ db: OpaquePointer?, _ sql: String, _ length: Int32,
        _ stmt: UnsafeMutablePointer<OpaquePointer?>?, _ tail: UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32 {
        guard let db, let stmt, lock.withLock({ approved[db] != nil }), sqlite3_get_autocommit(db) == 0 else {
            return SQLITE_ABORT
        }
        let code = sqlite3_prepare_v2(db, sql, length, stmt, tail)
        if code == SQLITE_OK, let prepared = stmt.pointee, sqlite3_stmt_readonly(prepared) == 0 {
            sqlite3_finalize(prepared)
            stmt.pointee = nil
            return SQLITE_AUTH
        }
        return code
    }

    static func step(_ stmt: OpaquePointer?) -> Int32 {
        guard let stmt, let db = sqlite3_db_handle(stmt), lock.withLock({ approved[db] != nil }),
              sqlite3_get_autocommit(db) == 0, sqlite3_stmt_readonly(stmt) != 0 else { return SQLITE_ABORT }
        return sqlite3_step(stmt)
    }

    static func close(_ db: OpaquePointer?) {
        guard let db else { return }
        _ = lock.withLock { approved.removeValue(forKey: db) }
        sqlite3_close(db)
    }
}
