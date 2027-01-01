import Foundation
import SQLite3

func verifyMiniMaxAdapter(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let home = root.appendingPathComponent("data")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var unnumbered = MiniMaxRecord(id: "unnumbered")
    unnumbered.event(.completed, at: now.addingTimeInterval(-5), turnID: nil, text: "previous")
    unnumbered.event(.running, at: now, turnID: nil, startsTurn: true, userText: "new question")
    check(unnumbered.prompt == "new question" && unnumbered.message.isEmpty && unnumbered.messageAt == nil &&
          unnumbered.session(now: now)?.row(now: now).live?.activity == .processing, "MiniMax unnumbered turn clears old answer")
    let adapter = MiniMaxAdapter(home: home, now: { now })
    defer { try? fm.removeItem(at: root) }

    check(adapter.provider == .minimax, "minimax provider registered")
    check(MiniMaxAdapter.dataDirectory(["MINIMAX_DATA_DIR": "/one", "MAVIS_DATA_DIR": "/two"]).path == "/one" &&
          MiniMaxAdapter.dataDirectory(["MINIMAX_DATA_DIR": "relative", "MAVIS_DATA_DIR": "/two"]).path == "/two",
          "minimax absolute directory precedence")
    func detail(_ id: String, _ provider: AgentProvider = .minimax, _ url: String? = nil) -> LiveDetail {
        LiveDetail(provider: provider, nativeID: id, phase: .completed, client: .desktop,
                   message: "", turnID: nil, read: .unknown, targetURL: url)
    }
    check(MiniMaxAdapter.canOpen(detail("abc_123-456")), "minimax native ID")
    for invalid in [detail(""), detail("../other"), detail("x", .codex), detail("x", .minimax, "file:///tmp")] {
        var result: Bool?
        adapter.open(invalid) { result = $0 }
        check(result == false, "minimax rejects untrusted activation")
    }

    func write(_ path: String, _ text: String) throws {
        let file = home.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func snapshot() throws -> [String: AgentSession] {
        let rows = try adapter.snapshot()
        let unique = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        check(rows.count == unique.count, "minimax does not duplicate copies")
        return unique
    }
    do {
        check(try adapter.snapshot().isEmpty, "minimax missing root")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        check(try adapter.snapshot().isEmpty, "minimax empty root")
        let journal = """
        {"turn_id":"t","message":{"role":"user","content":"private","timestamp":1799999990000}}
        broken
        {"turn_id":"t","message":{"role":"assistant","content":[{"type":"thinking","text":"private"},{"type":"text","text":"answer"},{"type":"toolCall","text":"private"}],"timestamp":1799999991000,"stopReason":"stop"}}
        {"message":
        """
        try write("sessions/legacy/messages.jsonl", journal)
        try write("sessions/broken/messages.jsonl", "not json")
        try write("sessions/legacy/workspace/messages.jsonl", journal)
        let dir = "v2/sessions/2026/01/01/12-00-00-000-copy"
        try write(dir + "/manifest.json", #"{"sessionId":"legacy","updatedAtMs":1800000000000,"source":"cli"}"#)
        try write(dir + "/messages.jsonl", journal)
        try write("sessions/archived/manifest.json", #"{"sessionId":"archived","archived":true,"updatedAtMs":1800000000000}"#)
        try write("sessions/archived/messages.jsonl", journal)
        try write("sessions/escaped/manifest.json", #"{"sessionId":"../bad"}"#)
        try write("sessions/escaped/messages.jsonl", journal)
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(journal.utf8).write(to: outside.appendingPathComponent("messages.jsonl"))
        try fm.createSymbolicLink(at: home.appendingPathComponent("sessions/link"), withDestinationURL: outside)
        try fm.createDirectory(at: home.appendingPathComponent("sessions/filelink"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("sessions/filelink/messages.jsonl"),
                                  withDestinationURL: outside.appendingPathComponent("messages.jsonl"))
        var rows = try snapshot()
        check(rows.count == 1 && rows["legacy"]?.message == "answer" && rows["legacy"]?.client == .cli &&
              rows["legacy"]?.phase == .completed && rows["legacy"]?.updated == now.addingTimeInterval(-9),
              "minimax history deduplication, bounded visible text, bad lines and symlink exclusion")
        let database = "v2/sqlite/runtime-state.sqlite"
        try write(database, "damaged")
        let orphan = "v2/sessions/2026/01/01/orphan"
        try write(orphan + "/manifest.json", #"{"sessionId":"orphan","source":"local-runtime"}"#)
        try write(orphan + "/messages.jsonl", journal)
        rows = try snapshot()
        check(rows["legacy"]?.message == "answer" && rows["orphan"] == nil,
              "minimax corrupt catalog preserves independent logs and protects runtime visibility")
        try fm.removeItem(at: home.appendingPathComponent(database))
        var handle: OpaquePointer?
        guard sqlite3_open(home.appendingPathComponent(database).path, &handle) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            check(false, "minimax fixture open")
            return
        }
        defer { if let handle { sqlite3_close(handle) } }
        func sql(_ statement: String) {
            check(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK, "minimax fixture SQL")
        }
        sql("""
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE local_runtime_sessions(
                session_id TEXT PRIMARY KEY, status TEXT, updated_at_ms INTEGER DEFAULT 1800000000000,
                session_type TEXT DEFAULT 'branch', visibility TEXT DEFAULT 'visible', archived INTEGER DEFAULT 0,
                session_kind TEXT DEFAULT 'conversation', parent_session_id TEXT, title TEXT DEFAULT 'name',
                project_workspace_dir TEXT DEFAULT '/fixture', is_default_workspace INTEGER DEFAULT 0,
                extra_data_json TEXT, history_relative_dir TEXT);
            CREATE TABLE local_runtime_message_rows(id INTEGER PRIMARY KEY,session_id TEXT,role TEXT,turn_id TEXT,
                created_at_ms INTEGER,data_json TEXT,source TEXT DEFAULT 'api');
            CREATE TABLE local_runtime_session_agent_state(session_id TEXT,turn_id TEXT,terminal_outcome TEXT,updated_at_ms INTEGER);
            CREATE TABLE local_runtime_turn_ingress(session_id TEXT,turn_id TEXT,source TEXT,status TEXT,
                accepted_at_ms INTEGER,completed_at_ms INTEGER);
            CREATE TABLE questionnaire_requests(session_id TEXT,status TEXT,created_at INTEGER,answered_at INTEGER,dismissed_at INTEGER);
            INSERT INTO local_runtime_sessions(session_id,status,extra_data_json) VALUES
                ('legacy','idle',NULL), ('done','idle','{"unread":true}'), ('live','started','{"client":"cli"}'),
                ('stale','started',NULL), ('allow','pending_approval',NULL), ('ask','started',NULL),
                ('error','idle','{"lastReadAtMs":1800000000000}'), ('abort','aborted',NULL), ('unknown','idle','broken'),
                ('hidden','started',NULL), ('child','started',NULL), ('task','started',NULL), ('archive','started',NULL);
            UPDATE local_runtime_sessions SET visibility='hidden' WHERE session_id='hidden';
            UPDATE local_runtime_sessions SET archived=1 WHERE session_id='archive';
            UPDATE local_runtime_sessions SET parent_session_id='done' WHERE session_id='child';
            UPDATE local_runtime_sessions SET session_kind='task' WHERE session_id='task';
            UPDATE local_runtime_sessions SET history_relative_dir='2026/01/01/12-00-00-000-copy' WHERE session_id='legacy';
            INSERT INTO local_runtime_turn_ingress VALUES
                ('done','a','turn','completed',1799999980000,1799999995000),
                ('live','b','turn','accepted',1799999991000,NULL),
                ('error','c','turn','failed',1799999981000,1799999992000);
            INSERT INTO local_runtime_session_agent_state VALUES
                ('done','a','completed',1799999996000), ('stale','s',NULL,1799999000000),
                ('live','old','completed',1800000000000);
            INSERT INTO local_runtime_message_rows(session_id,role,turn_id,created_at_ms,data_json) VALUES
                ('done','user','a',1799999980000,'{"msg_content":"private"}'),
                ('done','assistant','a',1799999981000,'{"msg_content":"early"}'),
                ('done','assistant','a',1799999982000,'{"msg_content":" final ","finish_reason":"stop"}'),
                ('done','assistant','a',1799999983000,'{"thinking_content":"private","tool_calls":[{}]}'),
                ('done','assistant','a',1799999984000,'{'),
                ('live','assistant','old',1799999980000,'{"msg_content":"old"}'),
                ('live','assistant','b',1799999992000,'{"msg_content":"working","finish_reason":"toolUse"}');
            INSERT INTO questionnaire_requests VALUES ('ask','pending',1799999990000,NULL,NULL);
            """)
        try write("sessions/hidden/messages.jsonl", journal)
        try write("sessions/archive/messages.jsonl", journal)
        rows = try snapshot()
        check(rows.values.allSatisfy { $0.registeredProject == nil }, "MiniMax missing project schema")
        sql("""
            ALTER TABLE local_runtime_sessions ADD COLUMN project_id INTEGER;
            ALTER TABLE local_runtime_sessions ADD COLUMN project_name TEXT DEFAULT 'Unverified';
            CREATE TABLE local_runtime_projects(project_id INTEGER, project_kind TEXT, workspace_dir TEXT,
                display_name TEXT, hidden INTEGER, listed_at_ms INTEGER);
            INSERT INTO local_runtime_projects VALUES
                (1,'workspace','/sample/root','Named',0,NULL), (2,'default','/sample/root','Default',0,1),
                (3,'workspace','/sample/root',NULL,0,1), (4,'workspace','/sample/root','Hidden',1,1),
                (5,'workspace','/sample/root','   ',0,1), (6,'workspace','/sample/root','First',0,1),
                (6,'workspace','/sample/other','Second',0,1);
            UPDATE local_runtime_sessions SET project_id=CASE session_id
                WHEN 'done' THEN 1 WHEN 'live' THEN 2 WHEN 'stale' THEN 3 WHEN 'allow' THEN 4
                WHEN 'ask' THEN 5 WHEN 'error' THEN 6 WHEN 'abort' THEN 1 END;
            UPDATE local_runtime_sessions SET is_default_workspace=1 WHERE session_id='abort';
            """)
        let named = try snapshot()
        let members = ProjectLinks().rows(Array(named.values), now: now)
        check(named.count == rows.count && named["done"]?.cwd == "/fixture" &&
              SessionFolders(members).projectForID.mapValues(\.path) == ["MiniMax/done":"/sample/root"] &&
              members.first { $0.id == "MiniMax/done" }?.folder == "Named",
              "MiniMax only a named, visible, unambiguous workspace project, even without a sorting timestamp")
        sql("ALTER TABLE local_runtime_projects RENAME COLUMN display_name TO title_v2")
        let noProject = try snapshot()
        check(noProject["done"]?.registeredProject == nil && noProject["done"]?.message == "final" &&
              noProject["ask"]?.phase == .question && noProject["hidden"] == nil,
              "MiniMax malformed project table disables project display only")
        sql("ALTER TABLE local_runtime_projects RENAME COLUMN title_v2 TO display_name")
        check(try snapshot()["done"]?.registeredProject?.name == "Named", "MiniMax next read restores project")
        sql("DROP TABLE local_runtime_projects")
        check(try snapshot()["done"]?.registeredProject == nil, "MiniMax removed project never retained")
        let past = try historyFixture(adapter, rows["done"])
        check(past.matches("early").count == 1 && past.matches("final").first?.key == "a", "MiniMax earlier visible output in turn")
        let legacyHistory = try historyFixture(adapter, rows["legacy"])
        check(legacyHistory.matches("answer").count == 1, "MiniMax CLI journal history")
        check(rows.count == 9 && rows["legacy"]?.message == "answer" && rows["archive"] == nil &&
              rows["hidden"] == nil && rows["task"] == nil && rows["child"] == nil, "minimax index owns visibility")
        let late = try MiniMaxAdapter(home: home, now: { now.addingTimeInterval(1801) }).snapshot()
        check(late.filter { $0.id == "ask" || $0.id == "allow" }.map(\.phase) == [.unknown,.unknown],
              "MiniMax expired question and permission")
        sql("ALTER TABLE questionnaire_requests RENAME COLUMN answered_at TO answered_v2")
        let incompatible = try snapshot()
        check(incompatible["ask"]?.phase == .running && incompatible["allow"]?.phase == .approval &&
              incompatible["done"]?.message == "final" && incompatible["done"]?.read == .unread &&
              adapter.confirmedHiddenIDs.isSuperset(of: ["hidden","archive","child"]) &&
              !adapter.confirmedHiddenIDs.contains("ask"),
              "MiniMax missing answer field drops that enhancement, leaves base state and other sessions intact")
        check(try historyFixture(adapter, incompatible["done"]).matches("final").count == 1,
              "MiniMax questionnaire failure does not block historical messages")
        sql("ALTER TABLE questionnaire_requests RENAME COLUMN answered_v2 TO answered_at")
        check(try snapshot()["ask"]?.phase == .question && adapter.snapshotIssue == nil,
              "MiniMax next poll picks up repaired questionnaire")
        sql("ALTER TABLE local_runtime_message_rows RENAME COLUMN data_json TO text_v2")
        let noMessage = try snapshot()
        check(noMessage["done"]?.phase == .completed && noMessage["done"]?.message.isEmpty == true &&
              noMessage["done"]?.read == .unread && noMessage["ask"]?.phase == .question,
              "MiniMax message failure removes stale text, preserves ingress, read state and questionnaire")
        sql("ALTER TABLE local_runtime_message_rows RENAME COLUMN text_v2 TO data_json")
        check(try snapshot()["done"]?.message == "final", "MiniMax next operation restores text")
        sql("ALTER TABLE local_runtime_sessions RENAME COLUMN status TO status_v2")
        let noStatus = try snapshot()
        check(noStatus["done"]?.phase == .completed && noStatus["done"]?.message == "final" &&
              noStatus["allow"]?.phase == .unknown && noStatus["ask"]?.phase == .question &&
              noStatus["hidden"] == nil && noStatus["archive"] == nil,
              "MiniMax unavailable status only drops its own evidence")
        sql("ALTER TABLE local_runtime_sessions RENAME COLUMN status_v2 TO status")
        check(try snapshot()["allow"]?.phase == .approval, "MiniMax session status retries after repair")
        let done = rows["done"]
        check(done?.phase == .completed && done?.message == "final" && done?.read == .unread &&
              done?.updated == now.addingTimeInterval(-4) && done?.started == now.addingTimeInterval(-20) &&
              done?.cwd == "/fixture" && done?.title == "name", "minimax presentation time and display messages")
        check(rows["live"]?.phase == .running && rows["live"]?.client == .cli && rows["live"]?.turnID == "b" &&
              rows["live"]?.message == "working", "minimax current turn beats old outcome")
        check(rows["stale"]?.phase == .unknown && rows["unknown"]?.read == .unknown &&
              rows["unknown"]?.phase == .unknown, "minimax checkpoint cannot refresh stale activity")
        check(rows["ask"]?.phase == .question && rows["allow"]?.phase == .approval, "minimax pending requests")
        check(rows["error"]?.phase == .failed && rows["error"]?.read == .read &&
              rows["abort"]?.phase == .interrupted, "minimax terminal outcomes")
        sql("""
            UPDATE questionnaire_requests SET answered_at=1799999998000;
            UPDATE local_runtime_sessions SET extra_data_json='{"unread":false}' WHERE session_id='done';
            UPDATE local_runtime_sessions SET archived=1 WHERE session_id='allow';
            INSERT INTO local_runtime_turn_ingress VALUES ('live','next','turn','accepted',1799999999000,NULL);
            INSERT INTO local_runtime_session_agent_state VALUES ('child','private',NULL,1799999999000);
            """)
        rows = try snapshot()
        check(rows["ask"]?.phase == .running && rows["done"]?.read == .read && rows["allow"] == nil &&
              rows["live"]?.message == "" && rows["live"]?.turnID == "next", "minimax WAL refresh and turn reset")
        check(rows["live"]?.quotaTurns.count == 2, "MiniMax counts both accepted turns without user message rows")
        check(rows["done"]?.updated == now.addingTimeInterval(-1) && rows["done"]?.message == "final" &&
              rows["done"]?.phase == .completed && rows["child"] == nil, "minimax active child presentation only")

        // P1-01: ingress, messages and agent state can arrive out of order.
        sql("""
            INSERT INTO local_runtime_sessions(session_id,status) VALUES
                ('noIngress','started'), ('noID','started'), ('oldStatus','aborted'), ('tie','idle'),
                ('receipt','idle'), ('wrapped','idle'), ('boundary','started'), ('over','started');
            UPDATE local_runtime_sessions SET updated_at_ms=1799999980000 WHERE session_id='oldStatus';
            INSERT INTO local_runtime_turn_ingress VALUES
                ('noID','B','turn','accepted',1799999990000,NULL),
                ('oldStatus','B','turn','accepted',1799999990000,NULL),
                ('tie','A','turn','accepted',1799999990000,NULL),
                ('tie','B','turn','accepted',1799999990000,NULL);
            INSERT INTO local_runtime_message_rows(session_id,role,turn_id,created_at_ms,data_json) VALUES
                ('noIngress','user','A',1799999980000,'{}'),
                ('noIngress','user','B',1799999990000,'{}'),
                ('noIngress','assistant','A',1799999991000,'{"msg_content":"late","finish_reason":"stop"}'),
                ('noID','assistant',NULL,1799999995000,'{"msg_content":"unscoped","finish_reason":"stop"}'),
                ('receipt','assistant','B',1799999995000,'{"msg_content":"new","finish_reason":"stop"}'),
                ('wrapped','assistant','B',1799999995000,'{"msg_content":"<think>CANARY</think>visible","finish_reason":"stop"}');
            INSERT INTO local_runtime_session_agent_state VALUES
                ('noIngress','A','completed',1799999999000),
                ('boundary','B',NULL,1799999100000), ('over','B',NULL,1799999099999);
            UPDATE local_runtime_sessions SET extra_data_json='{"unread":false,"lastReadAtMs":1799999990000}'
                WHERE session_id='receipt';
            """)
        rows = try snapshot()
        func currentB(_ item: AgentSession?) -> Bool {
            item?.phase == .running && item?.turnID == "B" && item?.message == "" &&
                item?.updated == now.addingTimeInterval(-10)
        }
        check(currentB(rows["noIngress"]), "P1-01 stale state and messages without ingress")
        check(currentB(rows["noID"]), "P1-01 unattributed completion must not attach to B")
        check(currentB(rows["oldStatus"]), "P1-01 older session abort must not end B")
        sql("DELETE FROM local_runtime_message_rows WHERE session_id='noIngress' AND role='assistant'")
        check(currentB(try snapshot()["noIngress"]), "P1-01 agent state alone cannot change current turn")
        sql("""
            INSERT INTO local_runtime_sessions(session_id,status,updated_at_ms) VALUES ('partial','aborted',1799999980000);
            INSERT INTO local_runtime_message_rows(session_id,role,turn_id,created_at_ms,data_json)
                VALUES ('partial','assistant','B',1799999995000,'{"msg_content":"partial"}');
            """)
        check(try snapshot()["partial"]?.phase == .unknown, "P1-01 older abort cannot classify a partial new reply")
        check(rows["tie"]?.turnID == "B", "P1-02 deterministic legacy tie")
        sql("""
            ALTER TABLE local_runtime_turn_ingress ADD COLUMN accepted_sequence INTEGER;
            UPDATE local_runtime_turn_ingress SET accepted_sequence=CASE turn_id WHEN 'A' THEN 1 ELSE 2 END WHERE session_id='tie';
            """)
        check(try snapshot()["tie"]?.turnID == "B", "P1-02 same millisecond prefers higher accepted_sequence")
        sql("UPDATE local_runtime_turn_ingress SET accepted_sequence=3 WHERE session_id='tie' AND turn_id='A'")
        check(try snapshot()["tie"]?.turnID == "A", "P1-02 sequence outranks ID")
        check(rows["receipt"]?.read == .unread && rows["receipt"]?.row(now: now).s == 4,
              "P1-03 old timestamp overrides stale boolean and restores unread row")
        sql("""
            UPDATE local_runtime_sessions SET extra_data_json='{"unread":false,"lastReadAtMs":1799999995000}'
                WHERE session_id='receipt';
            """)
        check(try snapshot()["receipt"]?.read == .read, "P1-03 equal receipt covers reply")
        check(rows["wrapped"]?.message == "visible", "P1-04 SQLite strips inline reasoning")
        check(rows["boundary"]?.phase == .running && rows["over"]?.phase == .unknown, "P2-02 stale only beyond 900s")
        sql("""
            INSERT INTO questionnaire_requests VALUES ('ask','pending',1799999991000,NULL,NULL),
                ('ask','pending',1799999992000,NULL,NULL);
            """)
        check(try snapshot()["ask"]?.phase == .question, "P2-02 two pending requests")
        sql("UPDATE questionnaire_requests SET dismissed_at=1799999998000 WHERE created_at=1799999992000")
        check(try snapshot()["ask"]?.phase == .question, "P2-02 one request remains pending")
        sql("UPDATE questionnaire_requests SET answered_at=1799999999000 WHERE created_at=1799999991000")
        check(try snapshot()["ask"]?.phase == .running, "P2-02 all requests resolved")
        func activeFiles() throws -> [String: Data] {
            let directory = home.appendingPathComponent("v2/sqlite")
            var files = [String: Data]()
            for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                files[file.lastPathComponent] = try Data(contentsOf: file)
            }
            return files
        }
        sql("UPDATE local_runtime_sessions SET title='fresh' WHERE session_id='done'")
        let active = try activeFiles()
        check(try snapshot()["done"]?.title == "fresh", "P2-02 snapshot sees fresh WAL transaction")
        let unchanged = try activeFiles()
        check(active.count == 3 && active["runtime-state.sqlite-wal"]?.isEmpty == false && active == unchanged,
              "P2-02 active WAL, SHM and database bytes unchanged")

        check(sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK,
              "minimax fixture checkpoint")
        check(sqlite3_close(db) == SQLITE_OK, "minimax fixture close")
        handle = nil
        let sqliteDir = home.appendingPathComponent("v2/sqlite")
        // macOS may retain these even after the last fixture connection closes.
        for suffix in ["-shm", "-wal"] {
            let sidecar = home.appendingPathComponent(database + suffix)
            if fm.fileExists(atPath: sidecar.path) { try fm.removeItem(at: sidecar) }
        }
        let before = try fm.contentsOfDirectory(atPath: sqliteDir.path)
        try write("sessions/standalone/manifest.json", #"{"sessionId":"standalone","source":"cli"}"#)
        try write("sessions/standalone/messages.jsonl", journal)
        rows = try snapshot()
        let after = try fm.contentsOfDirectory(atPath: sqliteDir.path)
        check(before == ["runtime-state.sqlite"] && after == before && rows["done"]?.message == "final" &&
              rows["standalone"]?.client == .cli, "minimax closed WAL database creates no sidecars and retains CLI")

        // P0-01: a legacy copy cannot override a runtime index or prove visibility on its own.
        let managed = ["hidden", "archive", "child", "task"]
        for id in managed {
            let copy = "v2/sessions/2026/01/02/\(id)"
            try write(copy + "/manifest.json", """
                {"sessionId":"\(id)","updatedAtMs":1800000000000,"source":"local-runtime","visibility":"visible"}
                """)
            try write(copy + "/messages.jsonl", journal)
            try write("sessions/\(id)/messages.jsonl", journal)
        }
        func protected(_ items: [String: AgentSession]) -> Bool {
            managed.allSatisfy { items[$0] == nil } && items["standalone"]?.message == "answer"
        }
        check(protected(try snapshot()), "P0-01 index excludes managed copies")
        let saved = root.appendingPathComponent("saved.sqlite")
        try fm.moveItem(at: home.appendingPathComponent(database), to: saved)
        check(protected(try snapshot()), "P0-01 missing index with runtime copies")
        func coldStartProtected() throws -> Bool {
            let items = try MiniMaxAdapter(home: home, now: { now }).snapshot()
            return items.contains { $0.id == "standalone" } && !items.contains { managed.contains($0.id) }
        }
        check(try coldStartProtected(), "P0-01 missing index on first launch")
        try write(database, "damaged")
        check(protected(try snapshot()) && adapter.confirmedHiddenIDs.isEmpty,
              "P0-01 damaged index without legacy manifests cannot claim a current withdrawal")
        check(try historyFixture(adapter, rows["standalone"]).matches("answer").count == 1,
              "MiniMax independent CLI history survives an unreadable runtime index")
        for id in managed {
            try write("sessions/\(id)/manifest.json", """
                {"sessionId":"\(id)","visibility":"visible","updatedAtMs":1800000000001}
                """)
        }
        check(protected(try snapshot()), "P0-01 damaged index with stale visible manifests")
        try write("sessions/hidden/manifest.json", #"{"sessionId":"hidden","source":"cli","visibility":"visible"}"#)
        check(protected(try snapshot()), "P0-01 conflicting CLI copy cannot override runtime ownership")
        check(try coldStartProtected(), "P0-01 cold corrupt index with conflicting copies")
        try fm.removeItem(at: home.appendingPathComponent("v2/sessions/2026/01/02/hidden"))
        check(protected(try snapshot()), "P0-01 previously managed ID cannot become CLI during an outage")
        try fm.removeItem(at: home.appendingPathComponent(database))
        try fm.moveItem(at: saved, to: home.appendingPathComponent(database))

        func cli(_ id: String, _ content: String, kind: String = "conversation") throws {
            try write("sessions/\(id)/manifest.json", """
                {"sessionId":"\(id)","source":"cli","sessionKind":"\(kind)"}
                """)
            try write("sessions/\(id)/messages.jsonl", content)
        }
        try cli("ordered", """
            {"turn_id":"A","message":{"role":"user","timestamp":1799999980000}}
            {"turn_id":"B","message":{"role":"user","timestamp":1799999990000}}
            {"turn_id":"A","message":{"role":"assistant","timestamp":1799999995000,"content":"late","stopReason":"stop"}}
            {"message":{"role":"assistant","timestamp":1799999999000,"content":"unscoped","stopReason":"stop"}}
            """)
        check(currentB(try snapshot()["ordered"]), "P1-01 JSONL late and unscoped terminal")
        try cli("replay", """
            {"turn_id":"A","message":{"role":"user","timestamp":1799999980000}}
            {"turn_id":"B","message":{"role":"user","timestamp":1799999990000}}
            {"turn_id":"A","message":{"role":"user","timestamp":1799999991000}}
            {"turn_id":"A","message":{"role":"assistant","timestamp":1799999992000,"content":"late","stopReason":"stop"}}
            """)
        check(currentB(try snapshot()["replay"]), "P1-01 replayed user start cannot revive a retired turn")
        let wrappers = [
            "a<think>CANARY</think>b", "a<THINK type='a>b'><thinking>CANARY</thinking></THINK>b",
            "a<tool_call name='x'><invoke>CANARY</invoke></tool_call>b",
            "a<reasoning>CANARY", "a<tool_result value='CANARY", "a<minimax:tool_call>CANARY</minimax:tool_call>b",
            "a<tool_output>CANARY</tool_output>b", "a<think>CANARY</thi", "a<thin"
        ]
        for (i, text) in wrappers.enumerated() {
            try cli("wrap\(i)", """
                {"turn_id":"B","message":{"role":"assistant","timestamp":1799999995000,"content":"\(text)","stopReason":"stop"}}
                """)
        }
        let aliases = ["sub_agent", "child", "task", "subagent", "Sub-Agent"]
        for kind in aliases { try cli("alias-" + kind, journal, kind: kind) }
        rows = try snapshot()
        for (i, text) in wrappers.enumerated() {
            check(rows["wrap\(i)"]?.message == (text.hasSuffix("b") ? "ab" : "a"), "P1-04 JSONL wrapper \(i)")
        }
        check(aliases.allSatisfy { rows["alias-" + $0] == nil }, "P2-01 CLI aliases match indexed child filtering")

        check(MiniMaxAdapter.acceptsBundleID("com.minimax.agent.cn") &&
              MiniMaxAdapter.acceptsBundleID("com.minimax.agent") &&
              MiniMaxAdapter.acceptsBundleID("com.minimax.mcode") &&
              !MiniMaxAdapter.acceptsBundleID("com.evil.minimax") &&
              !MiniMaxAdapter.acceptsBundleID("com.minimax.agent\" or true"),
              "minimax bundle id allowlist supports cn and international builds safely")
        let other = root.appendingPathComponent("other")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: other.appendingPathComponent("v2"), withDestinationURL: home.appendingPathComponent("v2"))
        check(try MiniMaxAdapter(home: other).snapshot().isEmpty, "minimax rejects symlinked catalog ancestors")
        try fm.createSymbolicLink(at: home.appendingPathComponent(database + "-wal"),
                                  withDestinationURL: outside.appendingPathComponent("messages.jsonl"))
        check(try snapshot()["done"] == nil, "minimax rejects symlinked WAL")
        check(protected(try snapshot()), "P0-01 unsafe WAL keeps managed histories private")
    } catch {
        check(false, "minimax isolated fixture failure")
    }
}
