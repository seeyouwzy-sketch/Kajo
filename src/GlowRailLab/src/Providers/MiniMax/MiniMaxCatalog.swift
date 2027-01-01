import Foundation
import SQLite3

private typealias Fields = [String: String]

extension MiniMaxFiles {
    var indexPath: String { home.appendingPathComponent("v2/sqlite/runtime-state.sqlite").path }

    func loadIndex(into records: inout [String: MiniMaxRecord], now: Date, history: HistoryBatch? = nil) -> Bool {
        let path = indexPath
        let url = URL(fileURLWithPath: path)
        guard fileStatus(path) == .regular, fileStatus(path + "-wal") != .unsafe,
              fileStatus(path + "-shm") != .unsafe, fileStatus(path + "-journal") == .missing,
              let connection = ReadOnlySQLiteConnection(url: url) else { return false }
        defer { connection.close() }
        guard (try? SQLitePolicy.verify(connection.handle, .miniMax, url)) != nil else { return false }
        let db = MiniMaxCatalog(connection.handle)
        guard let rows = db.sessions() else { return false }
        let projects = history == nil ? db.namedProjects() : [:]
        for row in rows {
            guard let id = row["session_id"], MiniMaxAdapter.validID(id) else { continue }
            var item = MiniMaxRecord(id: id)
            item.checkpoint = MiniMaxRecord.date(row["updated_at_ms"] ?? row["created_at_ms"]) ?? .distantPast
            if let old = records[id], old.checkpoint > item.checkpoint { continue }
            item.hidden = MiniMaxRecord.excluded(archived: row["archived"], visibility: row["visibility"],
                parent: row["parent_session_id"], kinds: [row["session_kind"], row["session_type"],
                row["purpose_kind"], row["origin"], row["sessionOrigin"]])
            // Unfamiliar visibility values suppress this row, but they cannot
            // revoke another source's independently verified observation.
            item.withdrawn = ["1","true"].contains(row["archived"]?.lowercased() ?? "") ||
                ["hidden","private","internal","deleted","archived"].contains(row["visibility"]?.lowercased() ?? "") ||
                row["parent_session_id"]?.isEmpty == false
            records[id] = item // Keep tombstones so a journal cannot resurrect a hidden session.
            if item.hidden { continue }
            item.history = row["history_relative_dir"]
            item.title = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if row["is_default_workspace"] == "0", let key = row["project_id"] {
                item.project = projects[key]
            }
            if let path = [row["project_workspace_dir"], row["workspace_dir"]].compactMap({ $0 }).first(where: { $0.hasPrefix("/") }),
               row["is_default_workspace"] != "1" { item.cwd = path }
            if [row["client"], row["sessionOrigin"], row["origin"], row["runtime"]].contains(where: {
                ["cli", "minimax-code-cli", "mcode-cli", "mcode"].contains($0?.lowercased() ?? "")
            }) { item.client = .cli }
            switch row["unread"] {
            case "1", "true": item.receipt = .unread
            default:
                // Explicit manual unread wins. Otherwise a dated receipt must
                // actually cover the displayed reply before it can mark it read.
                item.readThrough = MiniMaxRecord.date(row["lastReadAtMs"])
                if row["unread"] == "0" || row["unread"] == "false" { item.receipt = .read }
            }
            if let history {
                if history.wants(id) {
                    let doc = HistoryDocument()
                    _ = db.messages(id, history: doc, cancelled: history.cancelled)
                    if doc.turns.isEmpty || !doc.turns.contains(where: { !$0.questions.isEmpty }) {
                        supplement(item, document: doc, batch: history)
                    }
                    history.emit(id, doc)
                }
            } else { db.reduce(&item, status: row["status"], now: now) }
            records[id] = item
        }
        // Active children affect only the parent's presentation clock, never its text or receipt.
        for row in rows where row["archived"] != "1" && MiniMaxRecord.phase(row["status"]) == .running {
            guard let parent = row["parent_session_id"], var item = records[parent], !item.hidden,
                  let child = row["session_id"], child != parent, let state = db.agentState(child),
                  state["terminal_outcome"] == nil, let time = MiniMaxRecord.date(state["updated_at_ms"]),
                  now.timeIntervalSince(time) <= 900 else { continue }
            item.childActivity = max(item.childActivity ?? time, time)
            records[parent] = item
        }
        return true
    }
}

private final class MiniMaxCatalog {
    private let db: OpaquePointer

    init(_ db: OpaquePointer) { self.db = db }

    // Only constant identifiers and allowlisted JSON fields enter SQL. Session IDs are bound.
    private func query(_ sql: String, id: String? = nil, since: Date? = nil, consume: ((Fields) -> Bool)? = nil) -> [Fields]? {
        var stmt: OpaquePointer?
        guard SQLitePolicy.prepare(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        if let id, sqlite3_bind_text(stmt, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) != SQLITE_OK { return nil }
        if let since, sqlite3_bind_double(stmt, 2, since.timeIntervalSince1970 * 1000) != SQLITE_OK { return nil }
        var rows = [Fields]()
        while true {
            switch SQLitePolicy.step(stmt) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                var row = Fields()
                for i in 0..<sqlite3_column_count(stmt) {
                    if let value = sqlite3_column_text(stmt, i) {
                        row[String(cString: sqlite3_column_name(stmt, i))] = String(cString: value)
                    }
                }
                if let consume { if !consume(row) { return nil } }
                else { rows.append(row) }
            default: return nil
            }
        }
    }

    private func columns(_ table: String) -> Set<String> {
        SQLitePolicy.columns(db, table)
    }

    // The default workspace and automatically indexed directories have IDs
    // too. Only display_name records a user choice. listed_at_ms controls sorting.
    func namedProjects() -> [String: ProjectRoot] {
        guard columns("local_runtime_projects").isSuperset(of: [
            "project_id", "project_kind", "display_name", "workspace_dir", "hidden"
        ]), let rows = query("""
            SELECT project_id, display_name, workspace_dir
            FROM local_runtime_projects
            GROUP BY project_id
            HAVING count(*)=1 AND project_kind='workspace' AND hidden=0
               AND display_name IS NOT NULL
            """) else { return [:] }
        var result = [String: ProjectRoot]()
        for row in rows {
            guard let id = row["project_id"], let value = Int64(id), value > 0 else { continue }
            result[id] = ProjectRoot(row["workspace_dir"], name: row["display_name"])
        }
        return result
    }

    func sessions() -> [Fields]? {
        let fields = columns("local_runtime_sessions")
        guard fields.contains("session_id"),
              !fields.isDisjoint(with: ["updated_at_ms","created_at_ms"]) else { return nil }
        let keys = ["session_id", "updated_at_ms", "created_at_ms", "title", "status", "archived", "visibility",
                    "parent_session_id", "session_kind", "session_type", "purpose_kind", "project_workspace_dir",
                    "workspace_dir", "project_id", "is_default_workspace", "history_relative_dir", "runtime", "client", "unread", "lastReadAtMs"]
        var select = keys.filter { fields.contains($0.lowercased()) }.map { "\($0) AS \($0)" }
        if fields.contains("extra_data_json") {
            for key in ["origin", "sessionOrigin", "client", "unread", "lastReadAtMs"] where !fields.contains(key.lowercased()) {
                select.append("CASE WHEN json_valid(extra_data_json) THEN json_extract(extra_data_json,'$.\(key)') END AS \(key)")
            }
        }
        return query("SELECT \(select.joined(separator: ",")) FROM local_runtime_sessions")
    }

    func messages(_ id: String, firstRequests: Bool = false, history: HistoryDocument? = nil,
                  cancelled: (() -> Bool)? = nil) -> [Fields] {
        let fields = columns("local_runtime_message_rows")
        guard !fields.isEmpty else {history?.partial = true; return []}
        let source = fields.contains("source") ? "AND coalesce(source,'') != 'subagent-lifecycle'" : ""
        let roles = firstRequests ? "role='user'" : "role IN ('user','assistant')"
        let order = history != nil ? "ASC" : firstRequests ? "ASC LIMIT 8" : "DESC LIMIT 64"
        let body = history == nil ? "substr(json_extract(data_json,'$.msg_content'),1,65536)" : "json_extract(data_json,'$.msg_content')"
        var receive: ((Fields) -> Bool)?
        if let history {
            var ordinal = 0
            receive = { row in
                guard cancelled?() != true else { return false }
                ordinal += 1
                guard let role = row["role"], let raw = row["body"] else { return true }
                let visible = MiniMaxVisibleText.extract(raw, full: true)
                let key = row["turn_id"].flatMap { $0.isEmpty ? nil : $0 }
                if key == nil { history.fragments = true }
                history.add(key ?? "message-\(ordinal)", question: role == "user" ? visible : nil,
                            reply: role == "assistant" ? visible : nil, at: MiniMaxRecord.date(row["created_at_ms"]))
                return true
            }
        }
        // Parse only display text and finish reasons, never tool arguments, results or reasoning.
        let result = query("""
            SELECT role,turn_id,created_at_ms,
              CASE WHEN json_valid(data_json) THEN json_extract(data_json,'$.finish_reason') END AS finish,
              CASE WHEN json_valid(data_json) THEN
                CASE WHEN json_type(data_json,'$.msg_content')='text'
                     THEN \(body) END END AS body
            FROM local_runtime_message_rows WHERE session_id=? AND \(roles) \(source)
            ORDER BY \(fields.contains("id") ? "id" : "created_at_ms") \(order)
            """, id: id, consume: receive)
        if result == nil { history?.partial = true }
        return result ?? []
    }

    func agentState(_ id: String) -> Fields? {
        guard !columns("local_runtime_session_agent_state").isEmpty else { return nil }
        return query("""
            SELECT turn_id,terminal_outcome,updated_at_ms FROM local_runtime_session_agent_state
            WHERE session_id=? ORDER BY updated_at_ms DESC LIMIT 1
            """, id: id)?.first
    }

    func reduce(_ item: inout MiniMaxRecord, status: String?, now: Date) {
        let id = item.id
        let fields = columns("local_runtime_turn_ingress")
        let sequence = fields.contains("accepted_sequence") ? "accepted_sequence DESC," : ""
        let source = fields.contains("source") ? ",source" : ""
        // Old stores have no sequence. Stable ID ordering avoids SQLite scan-order ties.
        let ingress = fields.isEmpty ? nil : query("""
            SELECT turn_id,status,accepted_at_ms,completed_at_ms\(source) FROM local_runtime_turn_ingress
            WHERE session_id=? AND length(turn_id)>0 AND accepted_at_ms>0
            ORDER BY accepted_at_ms DESC, \(sequence) turn_id COLLATE BINARY DESC LIMIT 1
            """, id: id)?.first
        let accepted = MiniMaxRecord.date(ingress?["accepted_at_ms"])
        if let ingress, let time = accepted {
            item.event(.running, at: time, turnID: ingress["turn_id"])
            if ingress["source"] == "cli" { item.client = .cli }
            let cutoff = now.addingTimeInterval(-QuotaUsage.interval)
            if time > cutoff {
                // The user-message tail is bounded and sometimes absent.
                // Read only acceptance IDs and timestamps for older turns.
                let starts = query("""
                    SELECT turn_id,accepted_at_ms FROM local_runtime_turn_ingress
                    WHERE session_id=?1 AND accepted_at_ms>?2 AND length(turn_id)>0
                    ORDER BY accepted_at_ms DESC, turn_id COLLATE BINARY DESC
                    """, id: id, since: cutoff) ?? []
                item.quotaTurns = starts.compactMap { row in
                    guard let date = MiniMaxRecord.date(row["accepted_at_ms"]) else { return nil }
                    return QuotaTurn(row["turn_id"], at: date)
                }
            }
        }
        for row in messages(id).reversed() {
            guard let time = MiniMaxRecord.date(row["created_at_ms"]) else { continue }
            let user = row["role"] == "user"
            if user && accepted == nil { item.quotaTurns.append(QuotaTurn(row["turn_id"], at: time)) }
            let next = user ? AgentPhase.running : MiniMaxRecord.phase(row["finish"])
            item.event(next, at: time, turnID: row["turn_id"], startsTurn: user && accepted == nil,
                       text: user ? nil : row["body"], userText: user ? row["body"] : nil)
        }
        // The current turn can be far from the start of a long session.
        if CardContent.name(item.title) == nil {
            item.firstPrompt = messages(id, firstRequests: true).lazy.compactMap {
                $0["body"].flatMap { CardContent.firstRequest(MiniMaxVisibleText.extract($0)) }
            }.first
        }
        if let ingress, let time = MiniMaxRecord.date(ingress["completed_at_ms"]) {
            item.event(MiniMaxRecord.phase(ingress["status"]), at: time, turnID: ingress["turn_id"])
        }
        if let state = agentState(id), let time = MiniMaxRecord.date(state["updated_at_ms"]) {
            item.event(MiniMaxRecord.phase(state["terminal_outcome"]), at: time, turnID: state["turn_id"])
        }
        let current = MiniMaxRecord.phase(status)
        let newerStatus = item.checkpoint > (item.activity ?? .distantPast)
        if newerStatus && current != .unknown && (item.phase == .unknown || current != .running) &&
            !(current.isWaiting && item.phase.isTerminal) {
            item.phase = current
            if current.isWaiting {
                item.requestedAt = item.requestedAt ?? item.checkpoint
                item.activity = item.checkpoint
            }
        }
        if !columns("questionnaire_requests").isEmpty, let pending = query("""
            SELECT created_at FROM questionnaire_requests WHERE session_id=? AND status='pending'
            AND answered_at IS NULL AND dismissed_at IS NULL ORDER BY created_at DESC LIMIT 1
            """, id: id)?.first, let time = MiniMaxRecord.date(pending["created_at"]),
           time >= (item.started ?? .distantPast), ![.completed, .failed, .interrupted].contains(item.phase) {
            item.phase = .question
            item.requestedAt = time
            item.activity = max(item.activity ?? time, time)
        }
    }
}
