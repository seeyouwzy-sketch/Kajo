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
        let hasItemID = sqlite3_table_column_metadata(db,nil,"thread_items","item_id",nil,nil,nil,nil,nil) == SQLITE_OK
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
        guard SQLitePolicy.prepare(db,latest,-1,&turn,nil) == SQLITE_OK,
              SQLitePolicy.prepare(db,text,-1,&message,nil) == SQLITE_OK,
              SQLitePolicy.prepare(db,progress,-1,&summary,nil) == SQLITE_OK,
              SQLitePolicy.prepare(db,request,-1,&prompt,nil) == SQLITE_OK,
              SQLitePolicy.prepare(db,pending,-1,&questions,nil) == SQLITE_OK else {
            throw SourceIssue.sqlite(db)
        }
    }

    deinit {
        sqlite3_finalize(questions)
        sqlite3_finalize(prompt)
        sqlite3_finalize(summary)
        sqlite3_finalize(turn)
        sqlite3_finalize(message)
        connection?.close()
    }

    func latest(_ id: String) throws -> CodexTurn? {
        guard let turn, let message, let db = connection?.handle else { throw SourceIssue.unavailable }
        func next(_ stmt: OpaquePointer) throws -> Bool {
            switch SQLitePolicy.step(stmt) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw SourceIssue.sqlite(db)
            }
        }
        defer { sqlite3_reset(turn); sqlite3_reset(message) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(turn,1,id,-1,copy)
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
        let start = date(turn,2)
        var update = date(turn,3)
        var content = ""
        var messageID: String?
        var ordinal: Int64 = -1
        var isFinal = false
        var reasoningSummary: String?
        sqlite3_bind_text(message,1,id,-1,copy)
        sqlite3_bind_text(message,2,turnID,-1,copy)
        // Keep the one-row lookup for inactive threads. Active threads need
        // every public item between polls, including equal timestamps.
        sqlite3_bind_int(message,3,phase == .running ? Int32(ReplyStream.limit) : 1)
        sqlite3_bind_int(message,4,0)
        var replies = ReplyStream()
        if try next(message) {
            if let str = sqlite3_column_text(message,0) { content = String(cString:str) }
            if let key = sqlite3_column_text(message,4),sqlite3_column_bytes(message,4)>0 {
                messageID = String(cString:key)
            }
            update = update ?? date(message,1,scale:1000)
            ordinal = sqlite3_column_int64(message,2)
            if let raw = sqlite3_column_text(message,3) {
                isFinal = ["final","final_answer"].contains(String(cString:raw))
            }
            if phase == .running {
                var tail = [(String, String)]()
                repeat {
                    if let bytes = sqlite3_column_text(message,0) {
                        let key = sqlite3_column_text(message,4).map { String(cString:$0) } ?? ""
                        let item = key.isEmpty ? "ordinal:\(sqlite3_column_int64(message,2))" : key
                        tail.append((item, String(cString:bytes)))
                    }
                } while try next(message)
                for (id, text) in tail.reversed() { replies.put(id:id, text:text) }
            }
        }
        if phase == .running, !isFinal, let summary {
            defer { sqlite3_reset(summary) }
            sqlite3_bind_text(summary,1,id,-1,copy)
            sqlite3_bind_text(summary,2,turnID,-1,copy)
            sqlite3_bind_int64(summary,3,ordinal)
            if try next(summary), let raw = sqlite3_column_text(summary,0),
               let visible = CodexTurn.publicSummary(String(cString:raw)) {
                reasoningSummary = visible
                if let at = date(summary,1,scale:1000) { update = max(at, update ?? .distantPast) }
            }
        }
        var question: String?
        if let prompt {
            defer { sqlite3_reset(prompt) }
            sqlite3_bind_text(prompt,1,id,-1,copy)
            sqlite3_bind_text(prompt,2,turnID,-1,copy)
            while try next(prompt) {
                guard let raw = sqlite3_column_text(prompt,0) else { continue }
                let text = CardContent.request(String(cString:raw))
                if !text.isEmpty { question = text }
            }
        }
        var pending = CodexQuestions()
        if phase.isActive, let questions {
            defer { sqlite3_reset(questions) }
            sqlite3_bind_text(questions,1,id,-1,copy)
            sqlite3_bind_text(questions,2,turnID,-1,copy)
            while try next(questions) {
                guard let value = sqlite3_column_text(questions,3),
                      let at = date(questions,1,scale:1000) else { continue }
                if let key = sqlite3_column_text(questions,2) {
                    let data = Data(bytes:value,count:Int(sqlite3_column_bytes(questions,3)))
                    if let items = try? JSONSerialization.jsonObject(with:data) as? [Any] {
                        pending.add(id:String(cString:key),items:items,at:at)
                    }
                } else {
                    pending.answer(String(cString:value),at:at)
                }
            }
        }
        return CodexTurn(id:turnID,phase:phase,message:content,started:start,updated:update ?? start,
                         prompt:question,summary:reasoningSummary,isFinal:isFinal,asyncQuestions:pending,
                         messageID:messageID,replies:replies)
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
            document.partial = status != SQLITE_DONE
            batch.emit(row.id, document)
        }
    }
}
