import Foundation
import SQLite3

private enum ZCodeFixtureError: Error { case sql }

private func zcodeFixture(_ file: URL, _ sql: String) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open(file.path, &db) == SQLITE_OK,
          sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ZCodeFixtureError.sql }
}

// Fixture encoder uses byte slices independently of the reader's word buffer.
// SQLite itself must accept each re-encoded WAL before its checksum is damaged.
private func zcodeTestWAL(_ original: Data, bigEndian: Bool, pageSize: Int) -> Data {
    var bytes = original
    func put(_ value: UInt32, at index: Int) {
        for i in 0..<4 { bytes[index+i] = UInt8(truncatingIfNeeded: value >> (24-8*i)) }
    }
    var x: UInt32 = 0, y: UInt32 = 0
    func sum(_ range: Range<Int>) {
        for i in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
            let word = (0..<4).reduce(UInt32(0)) {
                ($0 << 8) | UInt32(bytes[i + (bigEndian ? $1 : 3-$1)])
            }
            (x, y) = (y, x &+ word &+ y)
        }
    }
    put(bigEndian ? 0x377f0683 : 0x377f0682, at: 0)
    put(UInt32(pageSize), at: 8)
    sum(0..<24)
    put(x, at: 24)
    put(y, at: 28)
    for frame in stride(from: 32, to: bytes.count, by: 24 + pageSize) {
        sum(frame..<frame+8)
        sum(frame+24..<frame+24+pageSize)
        put(x, at: frame+16)
        put(y, at: frame+20)
    }
    return bytes
}

func verifyZCodeAdapter(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let home = root.appendingPathComponent(".zcode")
    let db = home.appendingPathComponent("cli/db/db.sqlite")
    let index = home.appendingPathComponent("v2/tasks-index.sqlite")
    let ms: Int64 = 1_794_320_035_580
    let now = Date(timeIntervalSince1970: Double(ms) / 1000)
    let scratch = root.appendingPathComponent("scratch", isDirectory: true)
    let adapter = ZCodeAdapter(home: home, temporaryDirectory: scratch, clock: { now })
    func item(_ id: String = "sess_a") throws -> AgentSession? {
        try adapter.snapshot().first { $0.id == id }
    }
    do {
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        check(adapter.provider == .zcode, "ZCode provider")
        check(try adapter.snapshot().isEmpty, "ZCode missing home")
        for file in [db,index] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        check(try adapter.snapshot().isEmpty, "ZCode empty directories")
        try zcodeFixture(db, """
            CREATE TABLE session(id TEXT PRIMARY KEY, title TEXT, directory TEXT, path TEXT,
                parent_id TEXT, task_type TEXT, title_source TEXT, time_created INTEGER,
                time_updated INTEGER, time_archived INTEGER, time_deleted INTEGER);
            CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER,
                time_updated INTEGER, data TEXT, sequence INTEGER);
            CREATE TABLE part(id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT,
                time_created INTEGER, time_updated INTEGER, data TEXT, sequence INTEGER);
            CREATE TABLE session_task_link(child_session_id TEXT,parent_session_id TEXT);
            CREATE TABLE turn_usage(session_id TEXT,turn_id TEXT,started_at INTEGER,
                completed_at INTEGER,status TEXT,cancelled_by_user INTEGER);
            INSERT INTO session VALUES('sess_a','Original','/work A&中','/fallback',NULL,'interactive',
                'first_input',\(ms-60000),\(ms),NULL,NULL);
            INSERT INTO message VALUES('u','sess_a',\(ms-5000),\(ms-5000),
                '{"role":"user","anchor":{"turnId":"turn_1"},"semantics":{"origin":"real_user","kind":"user_prompt","uiVisibility":"visible"}}',0);
            INSERT INTO part VALUES('prompt','u','sess_a',NULL,NULL,'{"type":"text","text":"start"}',0);
            """)
        let first = try item()
        check(first?.client == .cli && first?.read == .unknown && first?.prompt == "start" && first?.message == "" && first?.row(now: now).live?.activity == .processing &&
              first?.phase == .running && first?.turnID == "turn_1" && first?.started == now.addingTimeInterval(-5),
              "ZCode prompt before any call")
        do {
            let feed = MultiAgentAdapter(adapters: [adapter])
            let pulses = try ["UserPromptSubmit","Stop"].map { event -> HookPulse in
                let body = ["hook_event_name":event, "session_id":"sess_a", "turn_id":"turn_1",
                            "prompt":"start", "last_assistant_message":"published"]
                guard let pulse = try ProviderHook.decode("zcode", data: JSONSerialization.data(withJSONObject: body), now: now)
                else { throw SourceIssue.unavailable }
                return pulse
            }
            feed.receive(pulses, now: now)
            let start = feed.snapshotDetailed(now: now)
            check(start.sessions.first?.message == "published" && start.sessions.first?.historyTurnID == "turn_1",
                  "ZCode hook joins the primary catalog")
            let moved = root.appendingPathComponent("rollover.sqlite")
            try fm.moveItem(at: db, to: moved)
            let absent = feed.snapshotDetailed(now: now.addingTimeInterval(8))
            check(absent.sessions.first?.message == "published" && adapter.snapshotIssue == .unavailable &&
                  adapter.confirmedHiddenIDs.isEmpty, "ZCode temporary catalog loss never confirms removal")
            try fm.moveItem(at: moved, to: db)
            let back = feed.snapshotDetailed(now: now.addingTimeInterval(9))
            check(back.sessions.first?.message == "published" && adapter.snapshotIssue == nil,
                  "ZCode healthy catalog rejoins the surviving Hook")
        }
        // Keep the writer open so both a live rollback and the idle PERSIST
        // journal are real SQLite output, not hand-built sidecars.
        do {
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            guard sqlite3_open(db.path, &writer) == SQLITE_OK else { throw ZCodeFixtureError.sql }
            func write(_ sql: String) throws {
                guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else { throw ZCodeFixtureError.sql }
            }
            let journal = URL(fileURLWithPath: db.path + "-journal")
            try write("PRAGMA journal_mode=PERSIST; PRAGMA cache_size=1; BEGIN EXCLUSIVE; UPDATE session SET title=hex(zeroblob(32768))")
            check(try Data(contentsOf: journal).count > 28, "P1-06 rollback journal created")
            check(try adapter.snapshot().isEmpty && adapter.snapshotIssue == .unavailable, "P1-06 writer suppresses old CLI state")
            check(try adapter.snapshot().isEmpty, "P1-06 repeated busy never restores cached data")
            check(try ZCodeAdapter(home: home, clock: { now }).snapshot().isEmpty, "P1-06 no dirty read on cold start")
            try write("ROLLBACK; UPDATE session SET title='Committed'")
            let idle = try Data(contentsOf: journal)
            check(idle.count >= 8 && idle.prefix(8).allSatisfy { $0 == 0 }, "P1-06 idle PERSIST header")
            check(try item()?.title == "Committed", "P1-06 committed PERSIST visible")
            check(try ZCodeAdapter(home: home, clock: { now }).snapshot().first?.title == "Committed",
                  "P1-06 cold PERSIST visible")
            check(try Data(contentsOf: journal) == idle, "P1-06 idle journal unchanged")
            try write("PRAGMA journal_mode=DELETE; UPDATE session SET title='Original'")
        }
        try zcodeFixture(index, """
            CREATE TABLE tasks(workspace_key TEXT,task_id TEXT,title TEXT,title_overridden INTEGER,
                archived INTEGER,deleted INTEGER,cli_deleted INTEGER,host_id TEXT,unread_at INTEGER,
                task_status TEXT,updated_at INTEGER);
            INSERT INTO tasks VALUES('w','sess_a','Renamed',1,0,0,0,'local',NULL,'running',\(ms-5000)),
                ('w2','sess_a','Other',0,0,0,0,NULL,NULL,NULL,0),
                ('r','sess_a','Remote',1,1,1,1,'remote',NULL,NULL,0);
            """)
        try zcodeFixture(db, """
            INSERT INTO message VALUES
                ('hidden','sess_a',\(ms),\(ms),'{"role":"user","semantics":{"kind":"system_reminder","uiVisibility":"hidden"}}',3),
                ('timeline','sess_a',\(ms),\(ms),'{"role":"user","semantics":{"kind":"timeline_event","uiVisibility":"visible"}}',4),
                ('a','sess_a',\(ms-3000),\(ms-1000),'{"role":"assistant","anchor":{"turnId":"turn_1"},"finish":"tool-calls"}',1),
                ('bad','sess_a',\(ms),\(ms),'bad',5);
            INSERT INTO part VALUES
                ('tool','a','sess_a',NULL,NULL,'{"type":"tool","tool":"Bash","state":{"status":"pending_approval","input":{"command":"private"}}}',6),
                ('r','a','sess_a',NULL,NULL,'{"type":"reasoning","text":"private"}',5),
                ('s','a','sess_a',NULL,NULL,'{"type":"text","synthetic":true,"text":"private"}',4),
                ('h','a','sess_a',NULL,NULL,'{"type":"text","metadata":{"visibility":"model-only"},"text":"private"}',3),
                ('t','a','sess_a',NULL,NULL,'{"type":"text","text":" visible "}',2),
                ('old','a','sess_a',NULL,NULL,'{"type":"text","text":"earlier"}',1),
                ('x','a','sess_a',NULL,NULL,'{',7),
                ('cross','a','other',NULL,NULL,'{"type":"text","text":"private"}',8),
                ('system','hidden','sess_a',NULL,NULL,'{"type":"text","text":"private"}',0);
            """)
        let pending = try item()
        check(pending?.title == "Renamed" && pending?.client == .desktop && pending?.read == .read &&
              pending?.phase == .approval && pending?.message == "visible" && pending?.updated == now.addingTimeInterval(-1),
              "ZCode local override, approval and public text only")
        try zcodeFixture(db, """
            UPDATE part SET data='{"type":"tool","tool":"AskUserQuestion","state":{"status":"running","input":{"question":"private"}}}' WHERE id='tool';
            """)
        check(try item()?.phase == .question, "ZCode pending question")
        let expired = try ZCodeAdapter(home: home, clock: { now.addingTimeInterval(1801) }).snapshot()
        check(expired.first?.phase == .unknown, "ZCode no stale pending question")
        try zcodeFixture(db, """
            UPDATE part SET data='{"type":"tool","state":{"status":"completed","output":"private"}}' WHERE id='tool';
            """)
        let running = try adapter.snapshot()
        check(running.first?.phase == .running, "ZCode settled tool continues")
        try zcodeFixture(db, """
            INSERT INTO message VALUES('final','sess_a',\(ms-500),\(ms),
                '{"role":"assistant","anchor":{"turnId":"turn_1"},"time":{"completed":\(ms)},"finish":"stop"}',2);
            INSERT INTO part VALUES('last','final','sess_a',NULL,NULL,'{"type":"text","text":"done"}',0);
            INSERT INTO turn_usage VALUES('sess_a','turn_1',\(ms-5100),\(ms),'completed',0);
            """)
        try zcodeFixture(index, """
            ALTER TABLE tasks ADD COLUMN project_id TEXT;
            CREATE TABLE projects(project_id TEXT, host_id TEXT, name TEXT, name_overridden INTEGER,
                                  deleted INTEGER, deleted_at INTEGER);
            CREATE TABLE project_roots(project_id TEXT, root_path TEXT, is_primary INTEGER);
            INSERT INTO projects VALUES('p','local','Named',1,0,NULL);
            INSERT INTO project_roots VALUES('p','/sample/root',1),('p','/sample/secondary',0);
            UPDATE tasks SET project_id='p' WHERE workspace_key='w';
            """)
        check(try item()?.registeredProject == nil, "ZCode ambiguous task IDs cannot infer a project")
        try zcodeFixture(index,"UPDATE tasks SET task_id='another' WHERE workspace_key!='w'")
        let assigned = try adapter.snapshot()
        check(SessionFolders(ProjectLinks().rows(assigned,now:now)).projectForID.mapValues(\.path) == ["ZCode/sess_a":"/sample/root"] &&
              assigned.first?.registeredProject?.name == "Named" && assigned.first?.cwd == "/work A&中",
              "ZCode named project by local task, independent of CLI cwd")
        try zcodeFixture(index, "ALTER TABLE projects RENAME COLUMN name TO new_name")
        let noProject = try item()
        check(noProject?.registeredProject == nil && noProject?.phase == .completed && noProject?.message == "done" &&
              noProject?.read == .read, "ZCode failed project query leaves message, status and receipt intact")
        try zcodeFixture(index, "ALTER TABLE projects RENAME COLUMN new_name TO name")
        check(try item()?.registeredProject?.name == "Named", "ZCode immediate project recovery")
        try zcodeFixture(index, "ALTER TABLE tasks RENAME COLUMN unread_at TO unread_v2")
        let noReceipt = try item()
        check(noReceipt?.read == .unknown && noReceipt?.phase == .completed && noReceipt?.message == "done" &&
              noReceipt?.registeredProject?.name == "Named", "ZCode missing receipt does not suppress other fields")
        try zcodeFixture(index, "ALTER TABLE tasks RENAME COLUMN unread_v2 TO unread_at")
        try zcodeFixture(db, "ALTER TABLE turn_usage RENAME COLUMN status TO status_v2")
        let noUsage = try item()
        check(noUsage?.message == "done" && noUsage?.phase == .completed && noUsage?.read == .read &&
              noUsage?.registeredProject?.name == "Named", "ZCode missing usage preserves transcript outcome")
        check(try historyFixture(adapter, noUsage).matches("done").count == 1,
              "ZCode damaged usage does not block history")
        try zcodeFixture(db, "ALTER TABLE turn_usage RENAME COLUMN status_v2 TO status")
        for table in ["part", "message"] {
            try zcodeFixture(db, "ALTER TABLE \(table) RENAME COLUMN data TO data_v2")
            let noText = try item()
            check(noText?.message == "" && noText?.turnID == "turn_1" && noText?.phase == .completed &&
                  noText?.title == "Renamed" && noText?.read == .read,
                  "ZCode missing \(table) projection preserves independent turn and task evidence")
            try zcodeFixture(db, "ALTER TABLE \(table) RENAME COLUMN data_v2 TO data")
            check(try item()?.message == "done", "ZCode \(table) read recovers on the next query")
        }
        for change in ["name_overridden=0","deleted=1","deleted_at=1","host_id='remote'","name='  '"] {
            try zcodeFixture(index, "UPDATE projects SET \(change)")
            check(try item()?.registeredProject == nil, "ZCode default names, deleted and remote projects")
            try zcodeFixture(index, "UPDATE projects SET name_overridden=1,deleted=0,deleted_at=NULL,host_id='local',name='Named'")
        }
        try zcodeFixture(index, "UPDATE project_roots SET is_primary=1")
        check(try item()?.registeredProject == nil, "ZCode ambiguous primary root")
        try zcodeFixture(index, "DROP TABLE projects; UPDATE tasks SET task_id='sess_a'")
        let completed = try adapter.snapshot()
        let past = try historyFixture(adapter, completed.first)
        check(past.matches("done").first?.key == "turn_1" && past.matches("private").isEmpty, "ZCode turn history excludes tool bodies")
        check(completed.first?.read == .read, "ZCode desktop completion already has NULL unread_at")
        let tracker = LocalCompletionTracker()
        func project(_ sessions: [AgentSession]) -> [Row] {
            tracker.reconcile(sessions).map { $0.row(now: now) }
        }
        let green = project(running)
        let blue = project(completed)
        let arrival = Arrival.changed(from: green, to: blue)
        check(DotGrid(green).green == 1 && DotGrid(blue).green == 0 && DotGrid(blue).blue == 1 &&
              arrival?.row.s == 4 && arrival?.addsDot == true, "ZCode observed completion transfers green to blue even with NULL unread_at")
        let stable = project(completed)
        check(DotGrid(stable).blue == 1 && Arrival.changed(from: blue, to: stable) == nil,
              "ZCode repeated polls keep one local reminder")
        if let detail = stable.first?.live { tracker.acknowledge(detail) }
        check(project(completed).first?.s == 8, "ZCode acknowledged local completion stays recent")
        let cold = LocalCompletionTracker()
        check(cold.reconcile(completed, now: now).first?.read == .read, "ZCode startup does not alert for old completions")
        let late = LocalCompletionTracker()
        _ = late.reconcile([], now: now)
        check(late.reconcile(completed).first?.read == .read, "ZCode late discovery of history stays recent")
        let quick = LocalCompletionTracker()
        _ = quick.reconcile([], now: now.addingTimeInterval(-6))
        check(quick.reconcile(completed).first?.read == .unread, "ZCode new task completed before first sighting")
        try zcodeFixture(index, "UPDATE tasks SET unread_at=\(ms) WHERE workspace_key='w'")
        let done = try item()
        check(done?.phase == .completed && done?.message == "done" && done?.read == .unread &&
              done?.started == now.addingTimeInterval(-5) && done?.updated == now, "ZCode completion and receipt")
        check(try quick.reconcile(adapter.snapshot()).first?.read == .unread &&
              quick.reconcile(completed).first?.read == .read, "ZCode native receipt takes over and clears the local alert")
        try zcodeFixture(db, "UPDATE message SET time_updated=\(ms+1) WHERE id='final'")
        try zcodeFixture(index, "UPDATE tasks SET unread_at=NULL WHERE workspace_key='w'")
        check(try project(adapter.snapshot()).first?.s == 8, "ZCode editing the same turn does not re-alert after acknowledgement")
        try zcodeFixture(db, "UPDATE message SET time_updated=\(ms) WHERE id='final'")
        try zcodeFixture(index, "UPDATE tasks SET unread_at=\(ms) WHERE workspace_key='w'")
        try zcodeFixture(db, """
            INSERT INTO message VALUES('next','sess_a',\(ms+1),\(ms+1),
                '{"role":"user","anchor":{"turnId":"turn_2"},"semantics":{"origin":"real_user","kind":"slash_command","uiVisibility":"visible"}}',6);
            """)
        let next = try item()
        check(next?.phase == .running && next?.turnID == "turn_2" && next?.message == "", "ZCode new turn isolates old result")
        try zcodeFixture(db, """
            INSERT INTO message VALUES('err','sess_a',\(ms+2),\(ms+2),
                '{"role":"assistant","anchor":{"turnId":"turn_2"},"error":{"name":"ApiError","data":{"message":"private"}}}',7);
            """)
        check(try item()?.phase == .failed, "ZCode assistant failure")
        try zcodeFixture(db, "UPDATE message SET data='{\"role\":\"assistant\",\"error\":{\"name\":\"MessageAbortedError\"}}' WHERE id='err'")
        check(try item()?.phase == .interrupted, "ZCode abort")
        try zcodeFixture(db, """
            DELETE FROM message WHERE id='err';
            INSERT INTO turn_usage VALUES('sess_a','turn_2',\(ms+1),\(ms+2),'failed',1);
            """)
        check(try item()?.phase == .interrupted, "ZCode cancelled_by_user overrides failure")
        try zcodeFixture(db, "DELETE FROM turn_usage WHERE turn_id='turn_2'")
        func snapshotAt(_ offset: Int64) throws -> [AgentSession] {
            try ZCodeAdapter(home: home, clock: { Date(timeIntervalSince1970: Double(ms + offset) / 1000) }).snapshot()
        }
        check(try snapshotAt(900_001).first?.phase == .running, "ZCode exactly 900s")
        check(try snapshotAt(900_002).first?.phase == .unknown, "ZCode 900s plus 1ms")
        check(try snapshotAt(2_592_000_000).count == 1, "ZCode exactly 30d")
        check(try snapshotAt(2_592_000_001).isEmpty, "ZCode 30d plus 1ms")

        try zcodeFixture(db, """
            INSERT INTO turn_usage VALUES('sess_a','turn_2',\(ms+1),NULL,'running',0);
            INSERT INTO part VALUES('current','next','sess_a',NULL,NULL,'{"type":"text","text":"B"}',0);
            INSERT INTO message VALUES('late','sess_a',\(ms+20),\(ms+20),
                '{"role":"assistant","anchor":{"turnId":"turn_1"},"finish":"stop"}',8);
            INSERT INTO part VALUES('lateText','late','sess_a',NULL,NULL,'{"type":"text","text":"late A"}',0);
            """)
        let current = try item()
        check(current?.turnID == "turn_2" && current?.phase == .running && current?.prompt == "B" && current?.message == "" &&
              current?.updated == Date(timeIntervalSince1970: Double(ms+1)/1000), "P1-01 late A after B")
        try zcodeFixture(index, "UPDATE tasks SET task_status='completed',updated_at=\(ms+20) WHERE workspace_key='w'")
        check(try item()?.phase == .running, "P1-01 unscoped desktop completion cannot replace running usage")
        try zcodeFixture(db, "DELETE FROM turn_usage WHERE turn_id='turn_2'")
        for terminal in ["completed", "failed", "interrupted"] {
            try zcodeFixture(index, "UPDATE tasks SET task_status='\(terminal)',updated_at=\(ms+20) WHERE workspace_key='w'")
            let sessions = try adapter.snapshot()
            let b = sessions.first
            check(b?.turnID == "turn_2" && b?.phase == .running && b?.prompt == "B" && b?.message == "", "P1-07 ignore unscoped \(terminal)")
            check(b?.updated == Date(timeIntervalSince1970: Double(ms+1)/1000), "P1-07 preserve B timestamp \(terminal)")
            check(DotGrid(sessions.map { $0.row(now: now) }).green == 1, "P1-07 green dot \(terminal)")
        }
        try zcodeFixture(index, "UPDATE tasks SET task_status='running',updated_at=\(ms-5000) WHERE workspace_key='w'")
        check(try item()?.turnID == "turn_2", "P1-01 prompt alone rejects late A")
        try zcodeFixture(db, """
            WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i < 260)
            INSERT INTO message SELECT 'lag'||i,'sess_a',\(ms+20),\(ms+20),
                '{"role":"assistant","anchor":{"turnId":"turn_1"},"finish":"stop"}',i+8 FROM n;
            """)
        let delayed = try item()
        check(delayed?.prompt == "B" && delayed?.message == "", "P1-01 prompt beyond 256 delayed messages")
        try zcodeFixture(db, "DELETE FROM message WHERE id LIKE 'lag%'")
        try zcodeFixture(db, """
            DELETE FROM message WHERE id='late';
            INSERT INTO turn_usage VALUES('sess_a','turn_2',\(ms+1),\(ms+5),'completed',0);
            """)
        let oldReceipt = try item()
        check(oldReceipt?.phase == .completed && oldReceipt?.read == .unknown && oldReceipt?.row(now: now).s == 8,
              "P1-02 old unread does not light B")
        try zcodeFixture(index, "UPDATE tasks SET unread_at=\(ms+5) WHERE workspace_key='w'")
        check(try item()?.read == .unread, "P1-02 current receipt lights B")
        try zcodeFixture(index, "UPDATE tasks SET unread_at=NULL WHERE workspace_key='w'")
        let cleared = try adapter.snapshot()
        check(cleared.first?.read == .read, "P1-02 cleared receipt")
        check(cold.reconcile(cleared, now: now.addingTimeInterval(1)).first?.read == .unread,
              "ZCode catches a new completed turn between polls without observing running")
        try zcodeFixture(db, """
            UPDATE turn_usage SET status='running',completed_at=NULL WHERE turn_id='turn_2';
            INSERT INTO message VALUES
                ('ask','sess_a',\(ms+2),\(ms+2),'{"role":"assistant","anchor":{"turnId":"turn_2"},"finish":"tool-calls"}',7),
                ('answer','sess_a',\(ms+3),\(ms+3),'{"role":"assistant","anchor":{"turnId":"turn_2"},"finish":"tool-calls"}',8);
            INSERT INTO part VALUES
                ('A','ask','sess_a',NULL,NULL,'{"type":"tool","callID":"A","tool":"Bash","state":{"status":"pending_approval"}}',0),
                ('B','ask','sess_a',NULL,NULL,'{"type":"tool","callID":"B","tool":"AskUserQuestion","state":{"status":"running"}}',1),
                ('receipt','answer','sess_a',NULL,NULL,'{"type":"tool","callID":"B","state":{"status":"completed"}}',0);
            """)
        check(try item()?.phase == .approval, "P1-03 settling B keeps A")
        try zcodeFixture(db, "UPDATE part SET data=json_set(data,'$.callID','A') WHERE id='receipt'")
        check(try item()?.phase == .question, "P1-03 settling A keeps B")
        try zcodeFixture(db, """
            INSERT INTO part VALUES('second','answer','sess_a',NULL,NULL,'{"type":"tool","callID":"B","state":{"status":"error"}}',1);
            """)
        check(try item()?.phase == .running, "P1-03 both settled")
        try zcodeFixture(db, """
            INSERT INTO part VALUES('reading','answer','sess_a',NULL,NULL,'{"type":"tool","callID":"read","tool":"Read","state":{"status":"running"}}',2);
            """)
        let toolRow = try item()?.row(now: now)
        check(toolRow?.live?.activity == .reading && toolRow?.liveMessage == "" && toolRow?.live?.prompt == "B",
              "ZCode only reports the active tool, not the prompt")
        try zcodeFixture(db, """
            DELETE FROM message WHERE id IN ('ask','answer');
            DELETE FROM turn_usage WHERE turn_id='turn_2';
            INSERT INTO message VALUES('filter','sess_a',\(ms+2),\(ms+2),'{"role":"assistant","anchor":{"turnId":"turn_2"}}',9);
            INSERT INTO part VALUES('masked','filter','sess_a',NULL,NULL,'{"type":"text","text":"private"}',0);
            """)
        for prefix in ["", "metadata.", "semantics."] {
            for key in ["visibility", "uiVisibility"] {
                for marker in ["hidden","model-only","internal"] {
                    let path = prefix + key
                    try zcodeFixture(db, """
                        UPDATE part SET data=json_set('{"type":"text","text":"private"}','$.\(path)','\(marker)') WHERE id='masked';
                        """)
                    check(try item()?.message == "", "P1-05 part \(path) \(marker)")
                    try zcodeFixture(db, """
                        UPDATE part SET data='{"type":"text","text":"private"}' WHERE id='masked';
                        UPDATE message SET data=json_set(data,'$.\(path)','\(marker)') WHERE id='filter';
                        """)
                    check(try item()?.message == "", "P1-05 message \(path) \(marker)")
                    try zcodeFixture(db, "UPDATE message SET data=json_remove(data,'$.semantics','$.metadata','$.visibility','$.uiVisibility') WHERE id='filter'")
                }
            }
        }
        try zcodeFixture(db, """
            DELETE FROM message WHERE id='filter';
            DELETE FROM part WHERE id IN ('masked','current','lateText','A','B','receipt','second');
            """)
        let later = ZCodeAdapter(home: home, clock: { now.addingTimeInterval(901) })
        check(try later.snapshot().first?.phase == .unknown, "ZCode stale running")
        try zcodeFixture(db, """
            WITH ids(id) AS (VALUES('empty'),('arch'),('deleted'),('child'),('linked'),('fork'),('workflow'),
                ('old'),('taskArch'),('taskDel'),('cliDel'),('broken'))
            INSERT INTO session SELECT id,'New session',NULL,'/fallback',NULL,'interactive','default',\(ms),\(ms),NULL,NULL FROM ids;
            INSERT INTO message SELECT id,id,\(ms),\(ms),'{}',0 FROM session WHERE id NOT IN ('empty','sess_a');
            UPDATE session SET time_archived=\(ms) WHERE id='arch';
            UPDATE session SET time_deleted=\(ms) WHERE id='deleted';
            UPDATE session SET task_type='subagent',parent_id='sess_a' WHERE id='child';
            UPDATE session SET task_type='workflow_step' WHERE id='linked';
            INSERT INTO session_task_link VALUES('linked','sess_a');
            UPDATE session SET task_type='fork',parent_id='sess_a' WHERE id='fork';
            UPDATE session SET task_type='workflow_parent',parent_id='sess_a' WHERE id='workflow';
            UPDATE session SET time_created=1,time_updated=1 WHERE id='old';
            UPDATE message SET data='corrupt' WHERE id='broken';
            """)
        try zcodeFixture(index, """
            INSERT INTO tasks(task_id,archived,deleted,cli_deleted) VALUES('taskArch',1,0,0),('taskDel',0,1,0),('cliDel',0,0,1);
            INSERT INTO tasks(task_id,title) VALUES('fork','Fallback');
            """)
        let all = try adapter.snapshot()
        check(Set(all.map(\.id)) == ["sess_a","broken","fork","workflow"], "ZCode archived, deleted, untouched, expired and child filters")
        try zcodeFixture(db, "ALTER TABLE session_task_link RENAME COLUMN parent_session_id TO unknown_parent")
        check(try adapter.snapshot() == all && adapter.snapshotIssue == .partial,
              "ZCode unverifiable child links do not reveal children or suppress explicit main sessions")
        check(adapter.confirmedHiddenIDs.isSuperset(of: ["arch", "deleted", "taskArch", "taskDel", "cliDel"]) &&
              !adapter.confirmedHiddenIDs.contains("linked"),
              "ZCode unavailable associations cannot revoke independently admitted hooks")
        try zcodeFixture(db, "ALTER TABLE session_task_link RENAME COLUMN unknown_parent TO parent_session_id")
        check(try adapter.snapshot() == all && adapter.snapshotIssue == nil, "ZCode link verification resumes")
        check(try item("broken")?.phase == .unknown, "ZCode malformed message")
        check(try item("fork")?.title == "Fallback" && item("fork")?.cwd == "/fallback", "ZCode desktop fallback")
        if let detail = done?.row(now: now).live, let link = ZCodeAdapter.target(detail, bundleID: "dev.zcode.app") {
            check(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name:"path",value:"/work A&中")],
                  "ZCode canonical workspace encoding")
            check(ZCodeAdapter.target(detail,bundleID:nil) == nil && ZCodeAdapter.target(detail,bundleID:"other") == nil,
                  "ZCode missing or wrong handler")
            for (provider,id,url) in [(AgentProvider.codex,"sess_a",link.absoluteString),(.zcode,"../bad",link.absoluteString),
                (.zcode,"sess_a","zcode://oauth/callback"),(.zcode,"sess_a",link.absoluteString+"&extra=1")] {
                let forged = LiveDetail(provider: provider,nativeID:id,phase:.completed,client:.desktop,message:"",
                                        turnID:nil,read:.unknown,targetURL:url,cwd:detail.cwd)
                check(ZCodeAdapter.target(forged,bundleID:"dev.zcode.app") == nil,"ZCode reject forged link")
            }
        } else { check(false, "ZCode projected link") }
        for path in ["relative","/","//host","/a/../b","/a\n"] {
            check(ZCodeAdapter.link(path) == nil, "ZCode reject invalid workspace")
        }

        // A small uncommitted update can still have zero magic before sync.
        do {
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            guard sqlite3_open(db.path, &writer) == SQLITE_OK,
                  sqlite3_exec(writer, "BEGIN EXCLUSIVE; UPDATE session SET title='Pending'", nil, nil, nil) == SQLITE_OK
            else { throw ZCodeFixtureError.sql }
            check(try adapter.snapshot().isEmpty, "P1-06 rollback query suppresses old task state")
            check(try snapshotAt(0).isEmpty, "P1-06 cold start during small write")
        }
        // A locked index cannot be treated as a CLI-only installation.
        do {
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            guard sqlite3_open(index.path, &writer) == SQLITE_OK,
                  sqlite3_exec(writer, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK else {
                throw ZCodeFixtureError.sql
            }
            check(try adapter.snapshot() == all, "ZCode an unmodified exclusive transaction preserves the verified stable file")
        }
        try zcodeFixture(index, "UPDATE tasks SET task_status='waiting_for_input',updated_at=\(ms+3) WHERE workspace_key='w'")
        check(try item()?.phase == .question, "ZCode newer task request")
        try zcodeFixture(index, "UPDATE tasks SET task_status='pending_approval',updated_at=\(ms+4) WHERE workspace_key='w'")
        check(try item()?.phase == .approval, "ZCode newer desktop approval")
        // Copy the fixture before corrupting its WAL. The writer's own
        // database stays intact and the stale base contains an unarchived row.
        do {
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            let source = root.appendingPathComponent("wal-source")
            try fm.copyItem(at: home, to: source)
            let sql = """
                PRAGMA journal_mode=WAL;
                PRAGMA wal_checkpoint(TRUNCATE);
                UPDATE tasks SET title='WAL first commit' WHERE task_id='fork';
                UPDATE tasks SET archived=1 WHERE task_id='fork';
                """
            guard sqlite3_open(source.appendingPathComponent("v2/tasks-index.sqlite").path, &writer) == SQLITE_OK,
                  sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else { throw ZCodeFixtureError.sql }
            let replica = root.appendingPathComponent("wal-replica")
            try fm.copyItem(at: source, to: replica)
            let wal = replica.appendingPathComponent("v2/tasks-index.sqlite-wal")
            let intact = try Data(contentsOf: wal)
            guard intact.count > 32 else { throw ZCodeFixtureError.sql }
            let warm = ZCodeAdapter(home: replica, clock: { now })
            let archived = try warm.snapshot()
            check(!archived.isEmpty && !archived.contains { $0.id == "fork" }, "P1-08 committed WAL archive")
            let shm = replica.appendingPathComponent("v2/tasks-index.sqlite-shm")
            let savedIndex = try Data(contentsOf: shm)
            let pageSize = intact[8..<12].reduce(0) { ($0 << 8) | Int($1) }
            let frameSize = pageSize + 24
            guard pageSize > 0, intact.count >= 32 + 2 * frameSize,
                  (intact.count - 32) % frameSize == 0 else { throw ZCodeFixtureError.sql }
            let last = intact.count - frameSize
            func cold() throws -> [AgentSession] {
                try ZCodeAdapter(home: replica, clock: { now }).snapshot()
            }
            func reject(_ broken: Data, _ name: String) throws {
                try broken.write(to: wal)
                check(try warm.snapshot().isEmpty, "P1-08 warm \(name)")
                check(try cold().isEmpty, "P1-08 cold \(name)")
            }
            for (name, offset) in [("magic",0),("salt",16),("checksum",24),("truncated", -1)] {
                var broken = intact
                if offset < 0 { broken = Data(intact.prefix(31)) } else { broken[offset] ^= 1 }
                try reject(broken, name)
            }
            try reject(Data(), "zero WAL before committed archive is checkpointed")
            try reject(Data(intact.prefix(32)), "missing committed frames")
            try reject(Data(intact.prefix(last)), "missing entire last frame")
            guard savedIndex.count >= 96 else { throw ZCodeFixtureError.sql }
            var singleHeader = savedIndex
            singleHeader[40] ^= 1
            try singleHeader.write(to: shm)
            try reject(Data(intact.prefix(32)), "backup SHM header reports commits")
            try savedIndex.write(to: shm)
            try reject(Data(intact.dropLast()), "partial last frame")
            for bigEndian in [false, true] {
                var variant = zcodeTestWAL(intact, bigEndian: bigEndian, pageSize: pageSize)
                try variant.write(to: wal)
                let order = bigEndian ? "BE" : "LE"
                check(try cold() == archived, "P1-08 valid \(order) multi-frame WAL")
                variant[last+16] ^= 1
                try reject(variant, "\(order) frame checksum")
            }
            var damaged = intact
            damaged[last+24] ^= 1
            try reject(damaged, "page body")
            // A recycled tail has a different salt. Its old checksum is irrelevant.
            var tail = Data(intact.suffix(frameSize))
            tail[8] ^= 1
            tail[16] ^= 1
            try (intact + tail).write(to: wal)
            check(try cold() == archived, "P1-08 accept recycled tail")
            // Isolate page-size checking from both length and mxFrame checks.
            try Data(count: savedIndex.count).write(to: shm)
            let header = Data(intact.prefix(32))
            try header.write(to: wal)
            check(try cold().contains { $0.id == "fork" }, "P1-08 empty uninitialized index and header only")
            let wrongSize = pageSize == 4096 ? 8192 : 4096
            try reject(zcodeTestWAL(header, bigEndian: false, pageSize: wrongSize), "main page size mismatch")
            try savedIndex.write(to: shm)
            try intact.write(to: wal)
            check(try cold() == archived, "P1-08 restored WAL")
            check(try warm.snapshot() == archived, "P1-08 same reader retries the restored WAL")
            let largePages = """
                PRAGMA journal_mode=DELETE;
                PRAGMA page_size=65536;
                VACUUM;
                PRAGMA journal_mode=WAL;
                UPDATE tasks SET archived=0 WHERE task_id='fork';
                """
            guard sqlite3_exec(writer, largePages, nil, nil, nil) == SQLITE_OK else { throw ZCodeFixtureError.sql }
            let large = try ZCodeAdapter(home: source, clock: { now }).snapshot()
            check(large.contains { $0.id == "fork" && $0.client == .desktop }, "P1-08 64 KiB page encoded as 1")
        }
        check(try item()?.phase == .approval, "ZCode approval visible before index failure")
        let indexWAL = URL(fileURLWithPath: index.path + "-wal")
        try Data("incomplete".utf8).write(to: indexWAL)
        check(try adapter.snapshot().isEmpty && adapter.confirmedHiddenIDs.isEmpty,
              "P1-04 incomplete index exposes no old approvals or archived rows")
        check(try snapshotAt(0).isEmpty, "P1-04 incomplete index cold start")
        try fm.removeItem(at: indexWAL)
        check(try item()?.phase == .approval && adapter.snapshotIssue == nil,
              "ZCode retry immediately reopens a repaired task index")
        try fm.removeItem(at: index)
        try Data("bad".utf8).write(to: index)
        check(try adapter.snapshot().isEmpty, "P1-04 damaged index exposes no old approvals or archived rows")
        check(try snapshotAt(0).isEmpty, "P1-04 damaged index cold start")
        try fm.removeItem(at: index)
        try zcodeFixture(index, "CREATE TABLE tasks(unrecognized INTEGER)")
        check(try adapter.snapshot().isEmpty, "P1-04 unreadable schema exposes no old approvals or archived rows")
        check(try snapshotAt(0).isEmpty, "P1-04 unreadable schema cold start")
        let malformed = MultiAgentAdapter(adapters: [adapter]).snapshotDetailed(now: now)
        check(malformed.sessions.isEmpty && malformed.statuses.first?.issue == .incompatible,
              "ZCode cache cannot mask a changed task index in the monitor")
        try fm.removeItem(at: index)
        try fm.createSymbolicLink(at: index, withDestinationURL: db)
        check(try adapter.snapshot().isEmpty, "P1-04 rejected index exposes no old approvals or archived rows")
        check(try snapshotAt(0).isEmpty, "P1-04 rejected index cold start")
        try fm.removeItem(at: index)
        let unindexed = try adapter.snapshot()
        check(Set(unindexed.map(\.id)) == ["broken","workflow"] && unindexed.allSatisfy { $0.client == .cli }
              && adapter.snapshotIssue == .partial, "ZCode missing desktop index permits independent CLI only")
        check(adapter.confirmedHiddenIDs == ["arch","deleted"],
              "ZCode missing task index leaves only current main catalog withdrawals")
        try fm.removeItem(at: db)
        try Data("bad".utf8).write(to: db)
        check(try adapter.snapshot().isEmpty, "ZCode damaged source")
        try fm.removeItem(at: db)
        try zcodeFixture(db, """
            CREATE TABLE session(id TEXT,time_created INTEGER);
            CREATE TABLE message(id TEXT,session_id TEXT,data TEXT);
            CREATE TABLE part(id TEXT,message_id TEXT,data TEXT);
            INSERT INTO session VALUES('legacy',\(ms));
            INSERT INTO message VALUES('z','legacy','{"role":"user"}'),('a','legacy','{"role":"assistant","finish":"stop"}'),
                ('h','legacy','{"role":"user","visibility":"model-only"}');
            INSERT INTO part VALUES('text','a','{"type":"text","text":"legacy"}');
            """)
        let before = try Data(contentsOf: db)
        let legacy = try item("legacy")
        check(legacy?.message == "legacy" && legacy?.phase == .completed && legacy?.read == .unknown, "ZCode rowid ordering")
        check(try Data(contentsOf: db) == before, "ZCode source unchanged")
        // Read committed, uncheckpointed WAL content with the writer still open.
        do {
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            let sql = """
                PRAGMA journal_mode=WAL;
                INSERT INTO message VALUES('step','legacy','{"role":"assistant"}');
                INSERT INTO part VALUES('finish','step','{"type":"step-finish","reason":"stop"}'),
                    ('body','step','{"type":"text","text":"WAL"}');
                """
            guard sqlite3_open(db.path, &writer) == SQLITE_OK,
                  sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else { throw ZCodeFixtureError.sql }
            var desktop: OpaquePointer?
            defer { sqlite3_close(desktop) }
            let taskSQL = """
                PRAGMA journal_mode=WAL;
                CREATE TABLE tasks(task_id TEXT,title TEXT,title_overridden INTEGER);
                INSERT INTO tasks VALUES('legacy','WAL title',1);
                """
            guard sqlite3_open(index.path, &desktop) == SQLITE_OK,
                  sqlite3_exec(desktop, taskSQL, nil, nil, nil) == SQLITE_OK else { throw ZCodeFixtureError.sql }
            let files = [db, index].flatMap { file in
                ["","-wal","-shm"].map { URL(fileURLWithPath: file.path + $0) }
            }
            let original = try files.map { try Data(contentsOf: $0) }
            let wal = try item("legacy")
            check(wal?.title == "WAL title" && wal?.client == .desktop, "P0-01 uncheckpointed task visible")
            for (i,file) in files.enumerated() {
                check(try Data(contentsOf: file) == original[i], "P0-01 unchanged \(file.lastPathComponent)")
            }
            check(wal?.message == "WAL" && wal?.phase == .completed, "ZCode committed WAL and step finish")
        }
        try zcodeFixture(db, "PRAGMA wal_checkpoint(TRUNCATE)")
        for suffix in ["-wal","-shm"] where fm.fileExists(atPath: db.path + suffix) {
            try fm.removeItem(atPath: db.path + suffix)
        }
        let files = try fm.contentsOfDirectory(atPath: db.deletingLastPathComponent().path)
        let checkpointFiles = [db, index].flatMap { file in
            ["","-wal","-shm"].map { URL(fileURLWithPath: file.path + $0) }
        }.filter { fm.fileExists(atPath: $0.path) }
        let checkpoint = try checkpointFiles.map { try Data(contentsOf: $0) }
        check(try item("legacy")?.message == "WAL", "ZCode checkpointed WAL")
        check(try ZCodeAdapter(home: home, clock: { now }).snapshot().first?.title == "WAL title",
              "ZCode fully checkpointed task WAL opens without a cached desktop snapshot")
        check(try checkpointFiles.map { try Data(contentsOf: $0) } == checkpoint,
              "ZCode main files and retained WAL/SHM bytes remain unchanged after checkpointed reads")
        check(try fm.contentsOfDirectory(atPath: db.deletingLastPathComponent().path) == files,
              "ZCode no new sidecars")
        let outside = root.appendingPathComponent("outside")
        let folder = db.deletingLastPathComponent()
        try fm.moveItem(at: folder, to: outside)
        try fm.createSymbolicLink(at: folder, withDestinationURL: outside)
        check(try adapter.snapshot().isEmpty, "ZCode deny directory symlink")
        try fm.removeItem(at: folder)
        try fm.moveItem(at: outside, to: folder)
        try fm.moveItem(at: db, to: outside)
        try fm.createSymbolicLink(at: db, withDestinationURL: outside)
        check(try adapter.snapshot().isEmpty, "ZCode deny database symlink")
        try fm.removeItem(at: db)
        try fm.moveItem(at: outside, to: db)
        try fm.createSymbolicLink(at: URL(fileURLWithPath: db.path+"-wal"), withDestinationURL: outside)
        check(try adapter.snapshot().isEmpty, "ZCode deny dangling WAL symlink")
        check(try fm.contentsOfDirectory(atPath: scratch.path).isEmpty, "ZCode snapshot scratch remains empty")
    } catch { check(false, "ZCode isolated SQLite fixture") }
}
