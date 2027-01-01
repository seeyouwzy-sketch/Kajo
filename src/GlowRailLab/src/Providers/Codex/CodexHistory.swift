import Foundation
import SQLite3

// Codex may compress the original rollout after projecting it into this store.
// Seek to one turn per visible thread using the page indexes. Never scan tool output.
final class CodexHistory {
    private var connection: ReadOnlySQLiteConnection?
    private var turn: OpaquePointer?
    private var message: OpaquePointer?
    private var summary: OpaquePointer?
    private var prompt: OpaquePointer?
    private var questions: OpaquePointer?

    init?(home: URL) throws {
        guard let file = try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
            .filter({ $0.lastPathComponent.range(of: #"^thread_history_[0-9]+\.sqlite$"#, options: .regularExpression) != nil })
            .max(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) else {
            return nil // Older stores can legitimately have rollouts only.
        }
        guard file.resolvingSymlinksInPath().deletingLastPathComponent().path == home.resolvingSymlinksInPath().path
        else { throw SourceIssue.unavailable }
        guard let conn = ReadOnlySQLiteConnection(url: file, busyTimeoutMs: 150) else {
            // A CLI process may remove SHM before removing its WAL. Never let
            // SQLite recreate it, or read an immutable database ignoring the WAL.
            let status = ReadOnlySQLiteConnection.fileStatus
            if status(file.path) == .regular, status(file.path + "-wal") == .regular,
               status(file.path + "-shm") == .missing, status(file.path + "-journal") == .missing {
                throw SourceIssue.partial
            }
            throw SourceIssue.unavailable
        }
        self.connection = conn
        let db = conn.handle
        try SQLitePolicy.verify(db,.history,file)
        let hasItemID = SQLitePolicy.columns(db, "thread_items").contains("item_id")
        let messageID = hasItemID ? "coalesce(nullif(item_id,''),json_extract(item_json,'$.id'))" : "json_extract(item_json,'$.id')"
        let asyncQuestion = """
            coalesce(json_extract(item_json,'$.delivery'),'')='async'
            AND coalesce(json_array_length(item_json,'$.questions'),0)>0
            """
        let latest = """
            SELECT turn_id,status,started_at,completed_at FROM thread_turns
            WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 1
            """
        let text = """
            SELECT CASE WHEN ?4=1 THEN json_extract(item_json,'$.text')
                        ELSE substr(json_extract(item_json,'$.text'),1,4000) END, created_at_ms,
                   rollout_ordinal, CASE WHEN coalesce(json_extract(item_json,'$.delivery'),'')<>'async'
                       THEN json_extract(item_json,'$.phase') END, \(messageID)
            FROM thread_items WHERE thread_id=?1 AND turn_id=?2 AND item_type='agentMessage'
            AND json_valid(item_json) AND coalesce(json_extract(item_json,'$.phase'),'') IN ('','commentary','partial_answer','final_answer','final')
            AND NOT (\(asyncQuestion))
            ORDER BY rollout_ordinal DESC LIMIT ?3
            """
        // Query active turns only. Ordinals disambiguate events in the same millisecond.
        // The history schema exposes public summaries as an array of strings.
        let progress = """
            SELECT substr(p.value,1,2048), i.created_at_ms
            FROM thread_items i, json_each(CASE WHEN json_valid(i.item_json) THEN i.item_json END,'$.summary') p
            WHERE i.thread_id=?1 AND i.turn_id=?2 AND i.item_type='reasoning'
              AND i.rollout_ordinal > max(?3, coalesce((
                  SELECT max(rollout_ordinal) FROM thread_items
                  WHERE thread_id=?1 AND turn_id=?2 AND item_type='userMessage'),-1))
              AND typeof(p.key)='integer' AND p.type='text' AND length(trim(p.value))>0
            ORDER BY i.rollout_ordinal DESC, p.key DESC LIMIT 1
            """
        let request = """
            SELECT substr(json_extract(part.value,'$.text'),1,4096)
            FROM (SELECT item_json FROM thread_items
                  WHERE thread_id=? AND turn_id=? AND item_type='userMessage'
                  AND json_valid(item_json) AND coalesce(instr(ltrim(json_extract(item_json,'$.content[0].text'),char(9,10,13,32)),
                    '\(CodexQuestions.replyTag)'),0)<>1
                  ORDER BY rollout_ordinal DESC LIMIT 1) AS current,
                 json_each(CASE WHEN json_valid(current.item_json) THEN current.item_json END,'$.content') AS part
            WHERE part.type='object' AND json_extract(part.value,'$.type') IN ('text','input_text','Text')
              AND json_type(part.value,'$.text')='text'
            """
        // Only the active turn. A question can be older than the last message
        // or outside the rollout tail. Never fetch command or reasoning bodies.
        let pending = """
            SELECT rollout_ordinal, created_at_ms, \(messageID), json_extract(item_json,'$.questions')
            FROM thread_items
            WHERE thread_id=?1 AND turn_id=?2 AND item_type='agentMessage' AND json_valid(item_json)
              AND coalesce(json_extract(item_json,'$.phase'),'') IN ('','commentary','partial_answer','final_answer','final')
              AND \(asyncQuestion)
            UNION ALL
            SELECT i.rollout_ordinal, i.created_at_ms, NULL, json_extract(p.value,'$.text')
            FROM thread_items i, json_each(CASE WHEN json_valid(i.item_json) THEN i.item_json END,'$.content') p
            WHERE i.thread_id=?1 AND i.turn_id=?2 AND i.item_type='userMessage'
              AND instr(i.item_json,'send_user_message_question_reply')>0
              AND p.type='object' AND json_extract(p.value,'$.type') IN ('text','input_text','Text')
              AND json_type(p.value,'$.text')='text'
            ORDER BY 1
            """
        guard SQLitePolicy.prepare(db, latest, -1, &turn, nil) == SQLITE_OK else {
            throw SourceIssue.sqlite(db)
        }
        // A turn's status is independent of the optional item queries.
        guard SQLitePolicy.hasTable(db, "thread_items") else { return }
        func prepare(_ sql: String) -> OpaquePointer? {
            var statement: OpaquePointer?
            guard SQLitePolicy.prepare(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
            return statement
        }
        message = prepare(text)
        summary = prepare(progress)
        prompt = prepare(request)
        questions = prepare(pending)
    }

    deinit {
        sqlite3_finalize(questions)
        sqlite3_finalize(prompt)
        sqlite3_finalize(summary)
        sqlite3_finalize(turn)
        sqlite3_finalize(message)
        connection?.close()
    }

    // Metadata only, restricted to a thread already admitted by the catalog.
    // Reading a turn's start never requires loading its messages.
    func quotaTurns(_ id: String, since cutoff: Date) -> [QuotaTurn]? {
        guard let db = connection?.handle else { return nil }
        let sql = """
            SELECT turn_id, started_at FROM thread_turns
            WHERE thread_id=?1 AND started_at>?2 AND length(turn_id)>0
            ORDER BY rollout_ordinal DESC
            """
        var statement: OpaquePointer?
        guard SQLitePolicy.prepare(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, id, -1, copy) == SQLITE_OK,
              sqlite3_bind_double(statement, 2, cutoff.timeIntervalSince1970) == SQLITE_OK else { return nil }
        var starts = [QuotaTurn]()
        while true {
            switch SQLitePolicy.step(statement) {
            case SQLITE_DONE: return starts
            case SQLITE_ROW:
                guard let key = sqlite3_column_text(statement, 0) else { continue }
                let start = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
                starts.append(QuotaTurn(String(cString: key), at: start))
            default: return nil
            }
        }
    }

    func latest(_ id: String) throws -> CodexTurn? {
        guard let turn, let db = connection?.handle else { throw SourceIssue.unavailable }
        func next(_ stmt: OpaquePointer) throws -> Bool {
            switch SQLitePolicy.step(stmt) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw SourceIssue.sqlite(db)
            }
        }
        defer { sqlite3_reset(turn); sqlite3_clear_bindings(turn) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(turn, 1, id, -1, copy) == SQLITE_OK else { return nil }
        guard try next(turn) else { return nil }
        guard let key = sqlite3_column_text(turn,0), let state = sqlite3_column_text(turn,1),
              sqlite3_column_bytes(turn,0) > 0 else { throw SourceIssue.incompatible }
        let turnID = String(cString:key)
        let phase: AgentPhase
        switch String(cString:state) {
        case "inProgress", "in_progress": phase = .running
        case "completed": phase = .completed
        case "failed": phase = .failed
        case "interrupted": phase = .interrupted
        case "awaitingApproval": phase = .approval
        case "awaitingUserInput": phase = .question
        default: phase = .unknown
        }
        func date(_ stmt: OpaquePointer, _ index: Int32, scale: Double = 1) -> Date? {
            let n = sqlite3_column_double(stmt,index)
            return n > 0 ? Date(timeIntervalSince1970:n/scale) : nil
        }
        // Commit each optional result only after its query finishes. One bad
        // row must not leak half a questionnaire or discard another field.
        func read<T>(_ statement: OpaquePointer?, _ body: (OpaquePointer) throws -> T) -> T? {
            guard let statement else { return nil }
            defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
            guard sqlite3_bind_text(statement, 1, id, -1, copy) == SQLITE_OK,
                  sqlite3_bind_text(statement, 2, turnID, -1, copy) == SQLITE_OK else { return nil }
            return try? body(statement)
        }
        let start = date(turn,2)
        var update = date(turn,3)
        typealias Message = (id: String?, text: String, at: Date?, ordinal: Int64, final: Bool)
        let messages: [Message] = read(message) { stmt in
            let limit = phase == .running ? Int32(ReplyStream.limit) : 1
            guard sqlite3_bind_int(stmt, 3, limit) == SQLITE_OK, sqlite3_bind_int(stmt, 4, 0) == SQLITE_OK
            else { throw SourceIssue.sqlite(db) }
            var items = [Message]()
            while try next(stmt) {
                let text = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let key = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                let kind = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
                items.append((key.isEmpty ? nil : key, text, date(stmt, 1, scale: 1000), sqlite3_column_int64(stmt, 2),
                              kind == "final" || kind == "final_answer"))
            }
            return items
        } ?? []
        let last = messages.first
        update = update ?? last?.at
        var replies = ReplyStream()
        if phase == .running {
            for item in messages.reversed() {
                replies.put(id: item.id ?? "ordinal:\(item.ordinal)", text: item.text)
            }
        }
        var reasoningSummary: String?
        if phase == .running, last?.final != true, let summary = read(summary, { stmt -> (String, Date?) in
            guard sqlite3_bind_int64(stmt, 3, last?.ordinal ?? -1) == SQLITE_OK, try next(stmt),
                  let raw = sqlite3_column_text(stmt, 0),
                  let visible = CodexTurn.publicSummary(String(cString: raw)) else { throw SourceIssue.unavailable }
            return (visible, date(stmt, 1, scale: 1000))
        }) {
            reasoningSummary = summary.0
            if let at = summary.1 { update = max(at, update ?? .distantPast) }
        }
        let question = read(prompt) { stmt in
            var result: String?
            while try next(stmt) {
                guard let raw = sqlite3_column_text(stmt, 0) else { continue }
                let text = CardContent.request(String(cString: raw))
                if !text.isEmpty { result = text }
            }
            return result
        } ?? nil
        var pending = CodexQuestions()
        if phase.isActive {
            pending = read(questions) { stmt in
                var forms = CodexQuestions()
                while try next(stmt) {
                    guard let value = sqlite3_column_text(stmt, 3), let at = date(stmt, 1, scale: 1000) else { continue }
                    if let key = sqlite3_column_text(stmt, 2) {
                        let data = Data(bytes: value, count: Int(sqlite3_column_bytes(stmt, 3)))
                        if let items = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                            forms.add(id: String(cString: key), items: items, at: at)
                        }
                    } else {
                        forms.answer(String(cString: value), at: at)
                    }
                }
                return forms
            } ?? CodexQuestions()
        }
        return CodexTurn(id: turnID, phase: phase, message: last?.text ?? "", started: start, updated: update ?? start,
                         prompt: question, summary: reasoningSummary, isFinal: last?.final ?? false, asyncQuestions: pending,
                         messageID: last?.id, replies: replies)
    }
}

extension CodexHistory {
    // The expanded reader uses exactly the live visibility rules, but only
    // for one catalog-authorized turn. Do not materialize an entire thread.
    func publicReplies(_ id: String, turnID: String, cancelled: () -> Bool) throws -> [ReplyStream.Message] {
        guard let message, let db = connection?.handle else { throw SourceIssue.unavailable }
        defer { sqlite3_reset(message); sqlite3_clear_bindings(message) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(message, 1, id, -1, copy)
        sqlite3_bind_text(message, 2, turnID, -1, copy)
        sqlite3_bind_int(message, 3, -1)
        sqlite3_bind_int(message, 4, 1)
        var output = [ReplyStream.Message](), seen = Set<String>()
        while !cancelled() {
            let step = SQLitePolicy.step(message)
            if step == SQLITE_DONE { return output.reversed() }
            guard step == SQLITE_ROW else { throw SourceIssue.sqlite(db) }
            guard let value = sqlite3_column_text(message,0) else { continue }
            let text = sanitizeVisibleText(String(cString:value))
            let key = sqlite3_column_text(message,4).map { String(cString:$0) } ?? ""
            let item = key.isEmpty ? "ordinal:\(sqlite3_column_int64(message,2))" : key
            if !text.isEmpty, seen.insert(item).inserted { output.append(.init(id:item,text:text)) }
        }
        return []
    }

    // Use the catalog's visible thread IDs only. The snapshot's LIMIT 1 and
    // display substrings would otherwise lose old turns and long-answer hits.
    func read(_ batch: HistoryBatch, catalog: [CodexRecord]) throws {
        guard let db = connection?.handle else { throw SourceIssue.unavailable }
        let sql = """
            SELECT t.turn_id, i.item_type, i.created_at_ms,
              CASE WHEN i.item_type='userMessage' THEN
                (SELECT json_group_array(json_extract(p.value,'$.text'))
                 FROM json_each(i.item_json,'$.content') p
                 WHERE p.type='object' AND json_extract(p.value,'$.type') IN ('text','input_text','Text')
                   AND json_type(p.value,'$.text')='text')
              WHEN coalesce(json_extract(i.item_json,'$.phase'),'') IN
                ('','commentary','partial_answer','final_answer','final')
                AND json_type(i.item_json,'$.text')='text' THEN json_extract(i.item_json,'$.text') END
            FROM thread_turns t JOIN thread_items i
              ON i.thread_id=t.thread_id AND i.turn_id=t.turn_id
            WHERE t.thread_id=? AND length(t.turn_id)>0 AND i.item_type IN ('userMessage','agentMessage')
              AND json_valid(i.item_json)
            ORDER BY t.rollout_ordinal, i.rollout_ordinal
            """
        var stmt: OpaquePointer?
        guard SQLitePolicy.prepare(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw SourceIssue.sqlite(db) }
        defer { sqlite3_finalize(stmt) }
        for row in catalog.sorted(by: { $0.updated > $1.updated }) {
            if batch.cancelled() { return }
            guard batch.wants(row.id, client: row.client) else { continue }
            sqlite3_bind_text(stmt, 1, row.id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            let document = HistoryDocument()
            var status = SQLitePolicy.step(stmt)
            while status == SQLITE_ROW {
                if batch.cancelled() { return }
                defer { status = SQLitePolicy.step(stmt) }
                guard let turn = sqlite3_column_text(stmt, 0), let kind = sqlite3_column_text(stmt, 1),
                      let value = sqlite3_column_text(stmt, 3) else { continue }
                let key = String(cString: turn)
                let ms = sqlite3_column_double(stmt, 2)
                let date = ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
                if String(cString: kind) == "userMessage" {
                    let data = Data(bytes: value, count: Int(sqlite3_column_bytes(stmt, 3)))
                    if let parts = try? JSONDecoder().decode([String].self, from: data) {
                        for part in parts {
                            if part.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix(CodexQuestions.replyTag) { continue }
                            document.add(key, question: part, at: date)
                        }
                    }
                } else {
                    document.add(key, reply: String(cString: value), at: date)
                }
            }
            sqlite3_reset(stmt)
            // Leave a failed query unclaimed so Hook history or the API can answer it.
            if status == SQLITE_DONE { batch.emit(row.id, document) }
        }
    }
}
