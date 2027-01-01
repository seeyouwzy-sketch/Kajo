import Foundation
import SQLite3

let dbSetup = "CREATE TABLE settings(scope, key, value); INSERT INTO settings VALUES ('s','k',42)"
func storage(_ dir: URL) throws {
    let file = dir.appendingPathComponent("one.db")
    let other = dir.appendingPathComponent("other.db")
    try writeSQL(file, dbSetup)
    try writeSQL(
        other,
        "CREATE TABLE workflow_tasks(task_id, project_path, json, updated_at); INSERT INTO workflow_tasks VALUES(7, 0, 0, 0)"
    )
    let opened = try openVerified(other, .kettu)
    defer { opened.close() }
    guard let existing = prepared(opened.handle, "SELECT task_id FROM workflow_tasks") else {
        throw SourceIssue.unavailable
    }
    defer { sqlite3_finalize(existing) }
    let bad = readScalar(file, .queue, "SELECT count(*) FROM queued_items")
    expect(bad == nil, "bad shape produces no result")
    expect(
        SQLitePolicy.step(existing) == SQLITE_ROW && sqlite3_column_int64(existing, 0) == 7,
        "unrelated already-prepared statement survives")
    expect(readScalar(other, .kettu, "SELECT task_id FROM workflow_tasks") == 7, "unrelated new connection survives")
    expect(readScalar(file) == 42, "same file next valid query still works")
}
func recovery(_ dir: URL) throws {
    let file = dir.appendingPathComponent("same.db")
    try writeSQL(file, dbSetup)
    let conn = try openVerified(file)
    defer { conn.close() }
    expect(prepared(conn.handle, "SELECT missing FROM settings") == nil, "just one statement fails")
    if let stmt = prepared(conn.handle) {
        defer { sqlite3_finalize(stmt) }
        expect(
            SQLitePolicy.step(stmt) == SQLITE_ROW && sqlite3_column_int64(stmt, 0) == 42,
            "same connection reads after bad statement")
    } else {
        expect(false, "same connection reads after bad statement")
    }
    let bad = dir.appendingPathComponent("fix.db")
    try writeSQL(bad, "CREATE TABLE settings(scope,key); INSERT INTO settings VALUES('s','k')")
    expect(readScalar(bad) == nil, "missing field is empty")
    try writeSQL(bad, "ALTER TABLE settings ADD COLUMN value;UPDATE settings SET value=36")
    expect(readScalar(bad) == 36, "same query after schema repair without manual retry")
}
func corrupt(_ dir: URL) throws {
    let file = dir.appendingPathComponent("same.db")
    try writeSQL(file, dbSetup)
    let d = dir.appendingPathComponent("invalid.db")
    try Data("not an sqlite file".utf8).write(to: d)
    expect(readScalar(d) == nil, "non-SQLite file refused")
    expect(readScalar(file) == 42, "good file after corrupt database still works")
}
func optional(_ dir: URL) throws {
    let file = dir.appendingPathComponent("v2/sqlite/runtime-state.sqlite")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeSQL(
        file,
        """
        CREATE TABLE local_runtime_sessions(
        session_id TEXT PRIMARY KEY,status TEXT,updated_at_ms INTEGER,visibility TEXT,archived INTEGER,
        session_kind TEXT,title TEXT,parent_session_id TEXT,workspace_dir TEXT);
        INSERT INTO local_runtime_sessions VALUES ('case1','started',1799999000000,'visible',0,'conversation','first',NULL,'/fixture');
        INSERT INTO local_runtime_sessions VALUES ('hide1','started',1799999000000,'hidden',0,'conversation','hidden',NULL,'/fixture');
        CREATE TABLE local_runtime_message_rows(id INTEGER PRIMARY KEY,session_id TEXT,role TEXT,turn_id TEXT,created_at_ms INTEGER,data_json TEXT);
        INSERT INTO local_runtime_message_rows VALUES(0,'case1','user','t1',1799998999000,'{"msg_content":"begin"}');
        INSERT INTO local_runtime_message_rows VALUES(1,'case1','assistant','t1',1799999000000,'{"msg_content":"progress","finish_reason":"toolUse"}');
        """)
    let reader = MiniMaxAdapter(home: dir, now: { stamp })
    let first = try reader.snapshot()
    expect(first.count == 1 && first.first?.message == "progress", "MiniMax fixture control")
    try writeSQL(
        file,
        "CREATE TABLE questionnaire_requests(session_id TEXT,status TEXT,created_at INTEGER,answered_at INTEGER)")
    let before = try Data(contentsOf: file)
    let partial = (try? reader.snapshot()) ?? []
    expect(
        partial.count == 1 && partial.first?.id == "case1",
        "optional questionnaire mismatch preserves visible sessions", "count=\(partial.count)")
    expect(
        partial.first?.message == "progress" && partial.first?.phase == .running,
        "optional mismatch preserves distinct message and state query")
    expect(!partial.contains { $0.id == "hide1" }, "hidden row remains hidden")
    expect((try Data(contentsOf: file)) == before, "read-only bytes unchanged")
    try writeSQL(
        file,
        "ALTER TABLE questionnaire_requests ADD COLUMN dismissed_at INTEGER; INSERT INTO questionnaire_requests VALUES('case1','pending',1799999000000,NULL,NULL)"
    )
    let recovered = (try? reader.snapshot()) ?? []
    expect(recovered.first?.phase == .question, "repaired questionnaire re-used next scan without manual reset")
}

func workbuddy(_ dir: URL) throws {
    let file = dir.appendingPathComponent("workbuddy.db")
    let id = UUID().uuidString.lowercased()
    let hidden = UUID().uuidString.lowercased()
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    try writeSQL(
        file,
        """
        CREATE TABLE spaces(id PRIMARY KEY,name,status,deleted_at);
        CREATE TABLE sessions(id PRIMARY KEY,cwd,title,custom_title,status,unread,created_at,updated_at,last_activity_at,deleted_at,transport,visibility,session_settings,space_id,user_id);
        INSERT INTO sessions VALUES('\(id)','/fixture','fallback','preferred','completed',1,\(now-2500),\(now),\(now),NULL,'local',NULL,NULL,NULL,'one');
        INSERT INTO sessions VALUES('\(hidden)','/fixture','hidden','hidden','completed',1,\(now-2500),\(now),\(now),NULL,'local','hidden',NULL,NULL,'one');
        """)
    let reader = WorkBuddyAdapter(home: dir)
    func rows() -> [AgentSession] { (try? reader.snapshot()) ?? [] }
    let control = rows()
    expect(
        control.count == 1 && control.first?.title == "preferred" && control.first?.read == .unread,
        "WorkBuddy fixture control")
    guard let detail = control.first?.row(now: Date()).live else { throw SourceIssue.unavailable }
    try writeSQL(file, "ALTER TABLE sessions DROP COLUMN custom_title")
    let missing = rows()
    expect(
        missing.count == 1 && missing.first?.id == id && missing.first?.title == "fallback"
            && missing.first?.read == .unread, "WorkBuddy missing custom_title keeps title and receipt")
    try writeSQL(file, "ALTER TABLE sessions DROP COLUMN unread")
    let noReceipt = rows()
    expect(
        noReceipt.count == 1 && noReceipt.first?.read == .unknown && noReceipt.first?.phase == .completed,
        "WorkBuddy missing unread keeps visible status")
    expect(reader.target(detail) != nil, "WorkBuddy optional field cannot prevent validated target")
    try writeSQL(file, "ALTER TABLE sessions DROP COLUMN visibility")
    expect(
        rows().isEmpty && reader.target(detail) == nil,
        "WorkBuddy missing privacy field prevents visibility and click")
    try writeSQL(
        file,
        "ALTER TABLE sessions ADD COLUMN visibility TEXT;UPDATE sessions SET visibility='hidden' WHERE id='\(hidden)'"
    )
    expect(rows().count == 1 && reader.target(detail) != nil, "WorkBuddy privacy check retries after recovery")
}
func codex(_ dir: URL) throws {
    let file = dir.appendingPathComponent("state_1.sqlite")
    let id = UUID().uuidString.lowercased()
    let hidden = UUID().uuidString.lowercased()
    try writeSQL(
        file,
        """
        CREATE TABLE threads(id,source,originator,rollout_path,updated_at,title,thread_source,archived);
        INSERT INTO threads VALUES('\(id)','vscode','Codex Desktop','sessions/qa.jsonl',1799999000,'main','user',0);
        INSERT INTO threads VALUES('\(hidden)','vscode','Codex Desktop','sessions/child.jsonl',1799999000,'private','guardian_review',0);
        """)
    let source = CodexCatalog(home: dir)
    func rows() -> [CodexRecord] { (try? source.load()) ?? [] }
    expect(rows().map(\.id) == [id], "Codex catalog control")
    try writeSQL(file, "CREATE TABLE thread_read_receipts(thread_id TEXT,unrecognized TEXT)")
    let partial = rows()
    expect(
        partial.map(\.id) == [id] && partial.first?.receipt(for: "turn") == ReadState.unknown,
        "Codex missing receipt columns retain approved thread")
    try writeSQL(
        file,
        "DROP TABLE thread_read_receipts;CREATE TABLE thread_read_receipts(thread_id,first_unread_turn,last_published_turn);INSERT INTO thread_read_receipts VALUES('\(id)','turn','turn')"
    )
    expect(rows().first?.receipt(for: "turn") == .unread, "Codex receipt query recovers automatically")
}
func zcode(_ dir: URL) throws {
    let file = dir.appendingPathComponent("cli/db/db.sqlite")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeSQL(
        file,
        """
        CREATE TABLE session(id TEXT,time_created INTEGER);
        CREATE TABLE message(id TEXT,session_id TEXT,data TEXT);
        CREATE TABLE part(id TEXT,message_id TEXT,data TEXT);
        INSERT INTO session VALUES('legacy',1799999000000);
        INSERT INTO message VALUES('u','legacy','{"role":"user"}'),('a','legacy','{"role":"assistant","finish":"stop"}');
        INSERT INTO part VALUES('text','a','{"type":"text","text":"body"}');
        """)
    let reader = ZCodeAdapter(home: dir, temporaryDirectory: dir, clock: { stamp })
    func rows() -> [AgentSession] { (try? reader.snapshot()) ?? [] }
    expect(rows().first?.message == "body", "ZCode control")
    try writeSQL(file, "CREATE TABLE turn_usage(session_id,turn_id,started_at)")
    let partial = rows()
    expect(
        partial.first?.message == "body" && partial.first?.phase == .completed,
        "ZCode optional usage failure retains primary messages")
    try writeSQL(file, "DROP TABLE turn_usage; UPDATE part SET data='{\"type\":\"text\",\"text\":\"updated\"}'")
    expect(rows().first?.message == "updated", "ZCode following query independent of earlier schema failure")
}
func antigravity(_ dir: URL) throws {
    let id = UUID().uuidString.lowercased()
    let file = dir.appendingPathComponent("antigravity/conversations/" + id + ".db")
    let log = dir.appendingPathComponent("antigravity/brain/" + id + "/.system_generated/logs/transcript.jsonl")
    for url in [file, log] {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    let now = Int(Date().timeIntervalSince1970) - 3
    let transcript = """
        {"type":"USER_INPUT","step_index":3,"created_at":\(now-2),"content":"<USER_REQUEST>input</USER_REQUEST>"}
        {"type":"PLANNER_RESPONSE","step_index":4,"timestamp":\(now),"status":"DONE","content":"body"}

        """
    try Data(transcript.utf8).write(to: log)
    try writeSQL(
        file,
        "CREATE TABLE steps(idx INTEGER PRIMARY KEY,step_type INTEGER,metadata BLOB,status INTEGER);INSERT INTO steps VALUES(3,14,NULL,3);CREATE TABLE parent_references(p);"
    )
    let reader = AntigravityAdapter(home: dir, temporaryDirectory: dir.appendingPathComponent("tmp"))
    func rows() -> [AgentSession] { (try? reader.snapshot()) ?? [] }
    expect(rows().first?.message == "body", "Antigravity control")
    try writeSQL(file, "ALTER TABLE steps DROP COLUMN status")
    expect(rows().first?.message == "body", "Antigravity optional step status failure keeps public log")
    try writeSQL(file, "INSERT INTO parent_references VALUES('parent')")
    expect(rows().isEmpty, "Antigravity does not lose subagent gate")
    try writeSQL(file, "DELETE FROM parent_references; ALTER TABLE steps ADD COLUMN status INTEGER;")
    expect(rows().first?.message == "body", "Antigravity valid query works after repair")
}
func suspect(_ dir: URL) throws {
    let file = dir.appendingPathComponent("views.db")
    try writeSQL(
        file,
        """
        CREATE TABLE local_runtime_sessions(session_id,status,updated_at_ms);
        INSERT INTO local_runtime_sessions VALUES('valid','started',100);
        CREATE VIEW questionnaire_requests AS SELECT session_id,status,updated_at_ms AS created_at,NULL AS answered_at,NULL AS dismissed_at FROM local_runtime_sessions;
        """)
    let bad = readScalar(file, .miniMax, "SELECT count(*) FROM questionnaire_requests")
    expect(bad == nil, "view cannot masquerade as real optional table")
    expect(
        readScalar(file, .miniMax, "SELECT count(*) FROM local_runtime_sessions") == 1,
        "invalid view does not block valid table")
}
func isolate(_ dir: URL) throws {
    let key = Fixed(.kimi)
    let multi = MultiAgentAdapter(adapters: [key])
    key.items = [item(.kimi, .running, 0)]
    multi.receive([try makePulse("TurnStarted", 0)], now: stamp)
    let active = multi.snapshotDetailed(now: stamp)
    expect(active.sessions.count == 1, "healthy Kimi + Hook join before separate schema fault")
    let path = dir.appendingPathComponent("broken.db")
    try writeSQL(path, "CREATE TABLE settings(scope,key)")
    expect(readScalar(path) == nil, "unrelated invalid database fails locally")
    key.items = []
    let archived = multi.snapshotDetailed(now: stampAt(6))
    expect(archived.sessions.isEmpty, "Kimi archive remains authoritative despite unrelated SQL failure")
}
func official(_ dir: URL) throws {
    let path = dir.appendingPathComponent("state_2.sqlite")
    try writeSQL(path, "CREATE TABLE threads(id)")
    let thread = UUID().uuidString.lowercased()
    let turn = "t1"
    let now = Int(Date().timeIntervalSince1970)
    typealias JSON = [String: Any]
    let server = CodexAppServer(home: dir) { method, args in
        switch method {
        case "thread/list":
            guard args["currentAccountOnly"] as? Bool == true else { throw SourceIssue.unavailable }
            if args["attachedToThreadId"] != nil { return ["data": []] }
            let record: JSON = [
                "id": thread, "source": "vscode", "name": "fixture", "originator": "Codex Desktop", "updatedAt": now,
                "threadSource": "user", "status": ["type": "active"],
            ]
            return [
                "data": [record],
                "readStates": [thread: ["revision": "r", "firstUnread": ["type": "turn", "turnId": turn]]],
            ]
        case "project/list": return ["data": []]
        case "thread/turns/list":
            return [
                "data": [
                    ["id": turn, "status": "completed", "startedAt": now, "completedAt": now, "items": []] as JSON
                ]
            ]
        case "thread/items/list":
            let first: JSON = ["type": "userMessage", "content": [["type": "text", "text": "request"]]]
            let reply: JSON = ["type": "agentMessage", "id": "reply", "text": "answer"]
            return ["data": [first, reply].map { ["turnId": turn, "item": $0, "startedAtMs": now * 1000] as JSON }]
        case "thread/queue/list": return ["data": []]
        default: throw SourceIssue.unavailable
        }
    }
    let adapter = CodexAdapter(home: dir, status: { _ in [:] }, server: server)
    let sessions = (try? adapter.snapshot()) ?? []
    expect(
        sessions.count == 1 && sessions.first?.message == "answer" && sessions.first?.read == .unread,
        "Codex official API survives corrupt legacy catalog")
    let file = dir.appendingPathComponent("healthy.db")
    try writeSQL(file, dbSetup)
    expect(readScalar(file) == 42, "another database still works after Codex legacy fault")
}

func workSetup(_ dir: URL) throws -> (WorkBuddyAdapter, String, URL) {
    let file = dir.appendingPathComponent("workbuddy.db")
    let id = UUID().uuidString.lowercased()
    let now = Int64(Date().timeIntervalSince1970 * 1000) - 2000
    try writeSQL(
        file,
        """
        CREATE TABLE spaces(id PRIMARY KEY,name,status,deleted_at);
        CREATE TABLE sessions(id PRIMARY KEY,cwd,title,custom_title,status,unread,created_at,updated_at,last_activity_at,deleted_at,transport,visibility,session_settings,space_id,user_id);
        INSERT INTO sessions VALUES('\(id)','/fixture','fallback','preferred','completed',1,\(now-2500),\(now),\(now),NULL,'local',NULL,NULL,NULL,'one');
        """)
    let hist = dir.appendingPathComponent("projects/fixture/" + id + ".jsonl")
    try FileManager.default.createDirectory(at: hist.deletingLastPathComponent(), withIntermediateDirectories: true)
    let record = """
        {"id":"u1","type":"message","role":"user","sessionId":"\(id)","timestamp":\(now-1000),"providerData":{"conversationRequestId":"1"},"status":"completed","content":[{"type":"input_text","text":"synthetic"}]}
        {"id":"a1","type":"message","role":"assistant","sessionId":"\(id)","timestamp":\(now),"providerData":{"conversationRequestId":"1"},"status":"completed","content":[{"type":"output_text","text":"from-db"}]}

        """
    try Data(record.utf8).write(to: hist)
    return (WorkBuddyAdapter(home: dir), id, file)
}

func archiveCases(_ dir: URL, rolling: Bool) throws {
    let (source, id, file) = try workSetup(dir)
    let multi = MultiAgentAdapter(adapters: [source])
    let now = Date()
    let fields: [String: Any] = ["generation_id": "1"]
    let start = try makePulse("UserPromptSubmit", 0, id: id, source: "workbuddy", fields: fields, realtime: true)
    let stop = try makePulse("Stop", 1, id: id, source: "workbuddy", fields: fields, realtime: true)
    multi.receive([start, stop], now: Date())
    let joined = multi.snapshotDetailed(now: Date())
    let control = joined.sessions.first
    expect(
        joined.statuses.first?.issue == nil && control?.turnID == "1" && control?.read == .unread
            && control?.message == "approved-response", "WorkBuddy real index + exact Hook join")
    guard let detail = control?.row(now: now).live else { throw SourceIssue.unavailable }
    if rolling {
        let moved = dir.appendingPathComponent("move.db")
        try FileManager.default.moveItem(at: file, to: moved)
        let absent = multi.snapshotDetailed(now: now.addingTimeInterval(9))
        expect(
            absent.sessions.first?.message == "approved-response" && absent.sessions.first?.phase == .completed,
            "temporary absence of WorkBuddy index cannot erase current hook", "count=\(absent.sessions.count)")
        expect(source.target(detail) == nil, "missing index cannot authorize desktop jump")
        try FileManager.default.moveItem(at: moved, to: file)
        let resumed = multi.snapshotDetailed(now: now.addingTimeInterval(10))
        expect(
            resumed.sessions.first?.message == "approved-response" && resumed.sessions.first?.read == .unread,
            "restored index re-enriches original hook")
    } else {
        try writeSQL(file, "ALTER TABLE spaces DROP COLUMN status;UPDATE sessions SET status='archived'")
        let off = multi.snapshotDetailed(now: now.addingTimeInterval(9))
        expect((try? source.snapshot().isEmpty) == true, "WorkBuddy native query confirms archived task")
        expect(
            off.sessions.isEmpty, "broken optional spaces cannot preserve explicitly archived unscoped task",
            "count=\(off.sessions.count)")
        expect(source.target(detail) == nil, "archived task cannot authorize jump")
    }
}
func wireConflict(_ dir: URL) throws {
    let root = dir.appendingPathComponent("sessions")
    let id = "session_probe"
    let folder = root.appendingPathComponent("project/" + id)
    let wire = folder.appendingPathComponent("agents/main/wire.jsonl")
    let state = folder.appendingPathComponent("state.json")
    let other = root.appendingPathComponent("project/bad/agents/main/wire.jsonl")
    for file in [wire, other] {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    let body = """
        {"type":"turn.prompt","turnId":1,"input":"synthetic","time":1799999000000}
        {"type":"content.part","turnId":1,"part":{"type":"text","text":"native"},"time":1799999001000}
        {"type":"turn.ended","turnId":1,"reason":"completed","time":1799999001000}

        """
    try Data(body.utf8).write(to: wire)
    let ready = Data(
        #"{"id":"session_probe","clientKind":"desktop","visibility":["desktop","cli"],"archived":false}"#.utf8)
    try ready.write(to: state)
    let src = KimiAdapter(sessionRoots: [root], now: { stampAt(8) })
    let multi = MultiAgentAdapter(adapters: [src])
    multi.receive([try makePulse("TurnStarted", 0), try makePulse("Stop", 1)], now: stampAt(1))
    let a = multi.snapshotDetailed(now: stampAt(1))
    expect(
        a.sessions.first?.message == "approved-response" && a.sessions.first?.targetURL != nil,
        "Kimi real wire + Hook join")
    try Data("{broken".utf8).write(to: state)
    let broken = multi.snapshotDetailed(now: stampAt(8))
    expect(
        broken.sessions.first?.message == "approved-response" && broken.sessions.first?.targetURL == nil,
        "malformed Kimi state cannot erase current hook or grant jump", "count=\(broken.sessions.count)")
    try ready.write(to: state)
    multi.receive([try makePulse("TurnStarted", 9), try makePulse("Stop", 10)], now: stampAt(10))
    let ok = multi.snapshotDetailed(now: stampAt(10))
    expect(ok.sessions.first?.targetURL != nil, "restored Kimi state restores link")
    try Data("{\"unexpected\":12}\n".utf8).write(to: other)
    try Data(#"{"id":"session_probe","clientKind":"desktop","visibility":["desktop","cli"],"archived":true}"#.utf8)
        .write(to: state)
    let archive = multi.snapshotDetailed(now: stampAt(20))
    expect((try? src.snapshot().isEmpty) == true, "Kimi native query confirms archived task")
    expect(
        archive.sessions.isEmpty, "one bad wire cannot preserve explicitly archived sibling",
        "count=\(archive.sessions.count)")
}
func sourceFailure(_ dir: URL) throws {
    let (src, _, file) = try workSetup(dir)
    let repo = MultiAgentAdapter(adapters: [src])
    let live = LiveProjection()
    guard
        let row = live.feed(repo.snapshotDetailed(), projects: ProjectLinks(), dark: false, now: Date())?.visible
            .first, let detail = row.live
    else { throw SourceIssue.unavailable }
    expect(row.blue && row.opensExactSession, "source failure control was unread and eligible")
    try FileManager.default.removeItem(at: file)
    var didFinish = false
    var result: JumpIssue?
    guard src.target(detail) == nil else { throw SourceIssue.unavailable }
    repo.open(detail, via: .original) { issue in
        didFinish = true
        result = issue
    }
    expect(until(1, { didFinish }), "failed source click finishes promptly")
    expect(result?.message.isEmpty == true, "missing WorkBuddy visibility data does not issue UI error")
    live.recordJump(row, issue: result)
    expect(live.receipts.receipt(for: row.id) == nil, "source failure cannot clear unread")
}

func zeroWire(_ dir: URL) throws {
    let root = dir.appendingPathComponent("sessions")
    let folder = root.appendingPathComponent("project/session_probe")
    let wire = folder.appendingPathComponent("agents/main/wire.jsonl")
    let state = folder.appendingPathComponent("state.json")
    try FileManager.default.createDirectory(at: wire.deletingLastPathComponent(), withIntermediateDirectories: true)
    let doc = """
        {"type":"turn.prompt","turnId":1,"input":"synthetic","time":1799999000000}
        {"type":"content.part","turnId":1,"part":{"type":"text","text":"native"},"time":1799999001000}
        {"type":"turn.ended","turnId":1,"reason":"completed","time":1799999001000}

        """
    try Data(doc.utf8).write(to: wire)
    try Data(#"{"id":"session_probe","clientKind":"desktop","visibility":["desktop","cli"],"archived":false}"#.utf8)
        .write(to: state)
    let source = KimiAdapter(sessionRoots: [root], now: { stampAt(8) })
    let multi = MultiAgentAdapter(adapters: [source])
    multi.receive([try makePulse("TurnStarted", 0), try makePulse("Stop", 1)], now: stampAt(1))
    let baseline = multi.snapshotDetailed(now: stampAt(1))
    expect(
        baseline.sessions.first?.message == "approved-response" && baseline.sessions.first?.targetURL != nil,
        "Kimi healthy current row control")
    try Data().write(to: wire)
    let empty = multi.snapshotDetailed(now: stampAt(8))
    expect(
        empty.sessions.first?.message == "approved-response" && empty.sessions.first?.phase == .completed,
        "live session with empty wire is not archived")
    try Data(doc.utf8).write(to: wire)
    let back = multi.snapshotDetailed(now: stampAt(9))
    expect(
        back.sessions.first?.message == "approved-response" && back.sessions.first?.targetURL != nil,
        "recovered wire must not mask hook answer")
}
func zcodeMissing(_ dir: URL) throws {
    let file = dir.appendingPathComponent("cli/db/db.sqlite")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeSQL(
        file,
        """
        CREATE TABLE session(id TEXT,time_created INTEGER);
        CREATE TABLE message(id TEXT,session_id TEXT,data TEXT);
        CREATE TABLE part(id TEXT,message_id TEXT,data TEXT);
        INSERT INTO session VALUES('legacy',1799999000000);
        INSERT INTO message VALUES('u','legacy','{"role":"user"}'),('a','legacy','{"role":"assistant","finish":"stop"}');
        INSERT INTO part VALUES('text','a','{"type":"text","text":"body"}');
        """)
    let source = ZCodeAdapter(home: dir, temporaryDirectory: dir, clock: { stampAt(3) })
    guard let turn = try source.snapshot().first?.turnID else { throw SourceIssue.incompatible }
    let multi = MultiAgentAdapter(adapters: [source])
    multi.receive(
        [
            try makePulse("UserPromptSubmit", 0, turn: turn, id: "legacy", source: "zcode"),
            try makePulse("Stop", 1, turn: turn, id: "legacy", source: "zcode"),
        ], now: stampAt(1))
    let snap = multi.snapshotDetailed(now: stampAt(1))
    expect(
        snap.sessions.first?.message == "approved-response" && snap.sessions.first?.turnID == turn
            && snap.statuses.first?.issue == nil, "ZCode confirmed prior joined hook")
    let temp = dir.appendingPathComponent("rollover.db")
    try FileManager.default.moveItem(at: file, to: temp)
    let missing = multi.snapshotDetailed(now: stampAt(8))
    expect(
        missing.sessions.first?.message == "approved-response",
        "ZCode temporary primary catalog absence preserves hook")
    try FileManager.default.moveItem(at: temp, to: file)
    let back = multi.snapshotDetailed(now: stampAt(9))
    expect(
        back.sessions.first?.message == "approved-response", "restored ZCode cannot replace surviving hook message")
}
func busy(_ dir: URL) throws {
    let (source, id, file) = try workSetup(dir)
    let multi = MultiAgentAdapter(adapters: [source])
    let now = Date()
    let fields: [String: Any] = ["generation_id": "1"]
    multi.receive(
        [
            try makePulse("UserPromptSubmit", 0, id: id, source: "workbuddy", fields: fields, realtime: true),
            try makePulse("Stop", 1, id: id, source: "workbuddy", fields: fields, realtime: true),
        ], now: Date())
    let control = multi.snapshotDetailed(now: Date())
    expect(
        control.sessions.first?.message == "approved-response" && control.sessions.first?.read == .unread,
        "WorkBuddy hot journal control")
    var pointer: OpaquePointer?
    guard sqlite3_open(file.path, &pointer) == SQLITE_OK, let db = pointer else { throw SourceIssue.unavailable }
    defer { sqlite3_close(db) }
    guard
        sqlite3_exec(db, "PRAGMA journal_mode=DELETE; BEGIN IMMEDIATE;UPDATE sessions SET unread=0", nil, nil, nil)
            == SQLITE_OK
    else { throw SourceIssue.unavailable }
    guard FileManager.default.fileExists(atPath: file.path + "-journal") else { throw SourceIssue.unavailable }
    let active = multi.snapshotDetailed(now: now.addingTimeInterval(9))
    expect(
        active.sessions.first?.message == "approved-response" && active.sessions.first?.phase == .completed
            && active.sessions.first?.read != .read, "uncommitted read flag cannot acknowledge reply")
    guard sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK else { throw SourceIssue.unavailable }
    let back = multi.snapshotDetailed(now: now.addingTimeInterval(10))
    expect(
        back.sessions.first?.message == "approved-response" && back.sessions.first?.read == .unread,
        "first read after journal closes restores native receipt")
}
func interruptRead(_ dir: URL) throws {
    let file = dir.appendingPathComponent("interrupt.db")
    try writeSQL(file, dbSetup)
    let conn = try openVerified(file)
    guard let stmt = prepared(conn.handle) else { throw SourceIssue.unavailable }
    sqlite3_progress_handler(conn.handle, 1, { _ in 1 }, nil)
    let code = SQLitePolicy.step(stmt)
    sqlite3_finalize(stmt)
    sqlite3_progress_handler(conn.handle, 0, nil, nil)
    expect(code == SQLITE_INTERRUPT, "injected statement interruption control")
    expect(readScalar(file) == 42, "same query succeeds on next connection after actual SQL interruption")
    conn.close()
}

// A valid server header and a broken items page can coexist. A lower-level
// substitute must match the same turn and must not fill the server cache.
func codexItems(_ dir: URL) throws {
    typealias JSON = [String: Any]
    let thread = UUID().uuidString.lowercased()
    let now = Int(Date().timeIntervalSince1970) - 120
    let page = dir.appendingPathComponent("thread_history_1.sqlite")
    var itemsAvailable = false
    var turnAvailable = true
    let api = CodexAppServer(home: dir) { method, args in
        switch method {
        case "thread/list":
            if args["attachedToThreadId"] != nil { return ["data": []] }
            let row: JSON = ["id": thread, "name": "fixture", "source": "vscode", "originator": "Codex Desktop",
                             "threadSource": "user", "updatedAt": now, "status": ["type": "idle"]]
            let mark: JSON = ["revision": "same", "firstUnread": ["type": "turn", "turnId": "new"]]
            return ["data": [row], "readStates": [thread: mark]]
        case "thread/turns/list":
            guard turnAvailable else { throw SourceIssue.unavailable }
            return ["data": [["id": "new", "status": "completed", "startedAt": now, "items": []] as JSON]]
        case "thread/items/list":
            guard itemsAvailable else { throw SourceIssue.unavailable }
            let reply: JSON = ["type": "agentMessage", "id": "m", "text": "official"]
            return ["data": [["turnId": "new", "item": reply] as JSON]]
        default: throw SourceIssue.unavailable
        }
    }
    let reader = CodexAdapter(home: dir, server: api)
    let first = try reader.snapshot().first
    expect(first?.turnID == "new" && first?.phase == .completed && first?.read == .unread,
           "a confirmed turn survives an unavailable items page")
    try writeSQL(page, """
        CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO thread_turns VALUES('\(thread)','old',1,'completed',\(now),\(now));
        INSERT INTO thread_items VALUES('\(thread)','old','agentMessage','{"text":"older"}',1,\(now*1000));
        """)
    let other = try reader.snapshot().first
    expect(other?.turnID == "new" && other?.message.isEmpty == true, "foreign turn cannot backfill a server answer")
    try writeSQL(page, "UPDATE thread_turns SET turn_id='new';UPDATE thread_items SET turn_id='new'")
    let match = try reader.snapshot().first
    expect(match?.turnID == "new" && match?.message == "older", "matching local material can fill the missing field")
    itemsAvailable = true
    expect(try reader.snapshot().first?.message == "official", "items page retried with an unchanged revision")
    let second = CodexAdapter(home: dir, server: api)
    turnAvailable = false
    expect(try second.snapshot().first?.message == "older", "local fallback when the turn API is unavailable")
    turnAvailable = true
    expect(try second.snapshot().first?.message == "official", "local fallback cannot masquerade as an API cache hit")
}
