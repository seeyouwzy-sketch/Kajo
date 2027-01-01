import Foundation
import SQLite3

func verifyStatusReliability(_ check: (Bool, String) -> Void) {
    let now = Date()
    let past = now.addingTimeInterval(-3600)
    for provider in AgentProvider.allCases {
        let name = provider.rawValue
        func item(_ phase: AgentPhase, _ id: String? = "a", start: Date? = nil,
                  updated: Date? = nil, read: ReadState = .unknown) -> AgentSession {
            AgentSession(provider: provider, id: "session", client: .desktop, title: "", cwd: "",
                         turnID: id, phase: phase, message: "", read: read,
                         started: start ?? past, updated: updated ?? past.addingTimeInterval(1))
        }
        let tracker = LocalCompletionTracker()
        _ = tracker.reconcile([], now: now)
        let hist = tracker.reconcile([item(.completed)], now: now)
        check(hist.first?.read == .unknown, "\(name) late history after empty poll")
        let edit = tracker.reconcile([item(.completed, updated: now)], now: now)
        check(edit.first?.read == .unknown, "\(name) touch is not a turn")
        let active = item(.running, "b", start: now, updated: now)
        let t1 = now.addingTimeInterval(1)
        let t2 = now.addingTimeInterval(2)
        let done = item(.completed, "b", start: now, updated: t1)
        _ = tracker.reconcile([active], now: now)
        let result = tracker.reconcile([done], now: t1)
        check(result.first?.read == .unread, "\(name) same-turn completion")
        let changed = item(.completed, "b", start: now, updated: t2)
        if let detail = result.first?.row(now: t1).live {
            tracker.acknowledge(detail)
            check(tracker.reconcile([changed], now: t2).first?.read == .read, "\(name) acknowledged touch")
        }
        _ = tracker.reconcile([active], now: t2)
        check(tracker.reconcile([item(.completed)], now: t2).first?.read == .read, "\(name) no earlier turn replay")
        let short = item(.completed, "c", start: t2.addingTimeInterval(0.2), updated: t2.addingTimeInterval(0.4))
        check(tracker.reconcile([short], now: t2.addingTimeInterval(1)).first?.read == .unread, "\(name) short new turn")
        _ = tracker.reconcile([], now: t2.addingTimeInterval(2))
        check(tracker.reconcile([short], now: t2.addingTimeInterval(3)).first?.read == .unknown, "\(name) no outage replay")
        let restored = LocalCompletionTracker()
        _ = restored.reconcile([active], now: now)
        _ = restored.reconcile([active], now: t1, failed: [provider])
        let recovered = restored.reconcile([done], now: t2)
        check(recovered.first?.read == .unknown, "\(name) first healthy poll is a baseline")
        let native = item(.completed, read: .unread)
        let fresh = LocalCompletionTracker()
        _ = fresh.reconcile([], now: now)
        let restoredRows = fresh.reconcile([native], now: t1).map { $0.row(now: t1) }
        check(restoredRows.first?.s == 4 && Arrival.changed(from: [], to: restoredRows) == nil,
              "\(name) preserve native unread without announcing history")
        let readRows = fresh.reconcile([item(.completed, read: .read)], now: t1).map { $0.row(now: t1) }
        let unreadAgain = fresh.reconcile([native], now: t1).map { $0.row(now: t1) }
        check(unreadAgain.first?.s == 4 && Arrival.changed(from: readRows, to: unreadAgain) == nil,
              "\(name) repeated receipt does not announce completion")
        let oldChange = item(.completed, "old2", start: past.addingTimeInterval(90), updated: now)
        check(fresh.reconcile([oldChange], now: t2).first?.read == .unknown, "\(name) delayed historic turn is not new")
        let cancelled = LocalCompletionTracker()
        _ = cancelled.reconcile([active], now: now)
        _ = cancelled.reconcile([item(.interrupted, "b", start: now, updated: t1)], now: t1)
        check(cancelled.reconcile([changed], now: t2).first?.read == .unknown, "\(name) cancelled turn cannot announce a late completion")
        let anonymous = LocalCompletionTracker()
        _ = anonymous.reconcile([item(.completed,nil)], now: now)
        check(anonymous.reconcile([item(.completed,nil,updated:t1)], now: t1).first?.read == .unknown,
              "\(name) anonymous history touch")
        for phase in [AgentPhase.approval, .question] {
            let old = item(phase)
            check(!old.row(now: now).urgent && old.row(now: now).live?.phase == .unknown,
                  "\(name) waiting expires")
            check(item(phase, updated: now).row(now: now).urgent, "\(name) recent waiting is urgent")
        }
    }
    verifyLocalReadReceipts(check)
    verifyCodexReliability(check)
    verifyRequestLifecycle(check)
    print("PASS status reliability, \(AgentProvider.allCases.count) providers, recovery and request expiry")
}

private func verifyCodexReliability(_ check: (Bool, String) -> Void) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let log = root.appendingPathComponent("sessions/test.jsonl")
    do {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(root.appendingPathComponent("state_5.sqlite").path, &db) == SQLITE_OK else {
            check(false, "status test database"); return
        }
        let t = Int(Date().timeIntervalSince1970)
        func sql(_ command: String) {
            check(sqlite3_exec(db, command, nil, nil, nil) == SQLITE_OK, "status test SQL")
        }
        sql("""
        CREATE TABLE threads(id,source,originator,rollout_path,updated_at,thread_source);
        INSERT INTO threads VALUES ('test','cli','codex-tui','sessions/test.jsonl',\(t),'user');
        ATTACH DATABASE '\(root.appendingPathComponent("thread_history_1.sqlite").path)' AS history;
        CREATE TABLE history.thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE history.thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO history.thread_turns VALUES ('test','a',1,'awaitingApproval',\(t-3600),NULL);
        """)
        let adapter = CodexAdapter(home: root)
        let multi = MultiAgentAdapter(adapters: [adapter])
        func phase() throws -> AgentPhase? { try adapter.snapshot().first?.phase }
        for status in ["awaitingApproval", "awaitingUserInput"] {
            sql("UPDATE history.thread_turns SET status='\(status)'")
            check(try phase() == .unknown, "Codex old request unaffected by recent title edit")
        }
        sql("UPDATE history.thread_turns SET status='awaitingApproval',started_at=\(t-10)")
        let precise = #"{"type":"event_msg","timestamp":\#(t-10).450,"payload":{"type":"task_started","turn_id":"a"}}"#
        try (precise + "\n").write(to: log, atomically: true, encoding: .utf8)
        check(try phase() == .approval, "Codex fractional start does not resolve pending approval")
        sql("UPDATE history.thread_turns SET status='inProgress',started_at=\(t-10)")
        let start = #"{"type":"event_msg","timestamp":\#(t-10),"payload":{"type":"task_started","turn_id":"a"}}"#
        let pending = #"{"type":"response_item","timestamp":\#(t-9),"payload":{"type":"message","role":"assistant","phase":"awaiting_approval"}}"#
        let progress = #"{"type":"response_item","timestamp":\#(t-8),"payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"ok"}]}}"#
        try (start + "\n" + pending + "\n").write(to: log, atomically: true, encoding: .utf8)
        check(try phase() == .approval, "Codex recent pending rollout")
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((progress + "\n").utf8))
        try handle.close()
        check(try phase() == .running, "Codex newer progress supersedes anonymous pending")
        try (start + "\n" + pending + "\n").write(to: log, atomically: true, encoding: .utf8)
        sql("UPDATE history.thread_turns SET status='completed',completed_at=\(t)")
        check(multi.snapshotDetailed().sessions.first?.phase == .completed, "Codex terminal index wins")
        sql("ALTER TABLE history.thread_turns RENAME COLUMN status TO status_v2")
        let broken = multi.snapshotDetailed()
        check(broken.statuses.first?.summary == nil && broken.sessions.isEmpty,
              "Codex bad turn schema quietly skips unverifiable rows without reviving old requests")
        sql("ALTER TABLE history.thread_turns RENAME COLUMN status_v2 TO status")
        check(multi.snapshotDetailed().sessions.first?.phase == .completed, "Codex retries automatically after repair")
        sql("UPDATE history.thread_turns SET status='future-state',completed_at=NULL")
        let unknown = multi.snapshotDetailed()
        check(unknown.sessions.first?.phase == .unknown && unknown.statuses.first?.issue == .partial,
              "Codex future status cannot inherit pending rollout")
        sql("""
            UPDATE history.thread_turns SET status='completed', completed_at=\(t);
            INSERT INTO history.thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms)
            VALUES ('test','a','agentMessage','{"text":"answer"}',2,\(t * 1000));
            ALTER TABLE history.thread_items RENAME COLUMN item_json TO items;
            """)
        let noText = multi.snapshotDetailed().sessions.first
        check(noText?.turnID == "a" && noText?.phase == .completed && noText?.message.isEmpty == true,
              "Codex broken item table preserves independently verified turn")
        sql("ALTER TABLE history.thread_items RENAME COLUMN items TO item_json")
        sql("CREATE TABLE thread_read_receipts(thread_id,first_unread_v2,last_published_turn)")
        let noReceipt = multi.snapshotDetailed().sessions.first
        check(noReceipt?.phase == .completed && noReceipt?.message == "answer" && noReceipt?.read == .unknown,
              "Codex missing receipt column cannot imply read or suppress a recovered answer")
        sql("ALTER TABLE thread_read_receipts RENAME COLUMN first_unread_v2 TO first_unread")
        sql("INSERT INTO thread_read_receipts VALUES ('test','a','a')")
        check(multi.snapshotDetailed().sessions.first?.read == .unread, "Codex next poll reads repaired receipts")
    } catch { check(false, "Codex reliability fixture") }
}

private func verifyRequestLifecycle(_ check: (Bool, String) -> Void) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let t = Int(Date().timeIntervalSince1970) - 30
    let reader = CodexRollout()
    do {
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        func send(_ at: Int, _ type: String, _ payload: [String: Any]) throws -> AgentPhase {
            let data = try JSONSerialization.data(withJSONObject: ["timestamp":t+at,"type":type,"payload":payload])
            try file.write(contentsOf: data + Data([10]))
            return reader.read(url).phase
        }
        let a = ["type":"message","role":"assistant","phase":"awaiting_approval","request_id":"a"]
        let b = ["type":"message","role":"assistant","phase":"awaiting_user_input","request_id":"b"]
        func close(_ request: String, turn: String = "turn") -> [String:String] {
            ["type":"serverRequest/resolved","request_id":request,"turn_id":turn]
        }
        _ = try send(0,"event_msg",["type":"task_started","turn_id":"turn"])
        check(try send(1,"response_item",a) == .approval, "approval A")
        check(try send(2,"response_item",b) == .question, "question B")
        check(try send(3,"event_msg",close("b",turn:"other")) == .question, "foreign close ignored")
        check(try send(4,"event_msg",close("b")) == .approval, "closing B preserves A")
        check(try send(5,"response_item",b) == .approval, "duplicate request B cannot reopen")
        check(try send(6,"event_msg",close("a")) == .running, "all requests closed")
        check(try send(7,"event_msg",["type":"task_complete","turn_id":"turn"]) == .completed, "terminal wins")
        check(try send(8,"response_item",a) == .completed, "late request never reopens terminal")
        _ = try send(9,"event_msg",["type":"task_started","turn_id":"next"])
        check(try send(10,"response_item",a) == .approval, "request IDs scoped to turn")
        check(try send(11,"event_msg",["type":"turn_aborted","turn_id":"next"]) == .interrupted,
              "cancellation clears pending request")
        check(try send(12,"event_msg",["type":"task_started"]) == .running && reader.read(url).id == nil,
              "anonymous new turn does not inherit previous ID")
        check(try send(13,"event_msg",["type":"task_complete","turn_id":"next"]) == .running,
              "late terminal cannot close anonymous successor")
    } catch { check(false,"request lifecycle I/O") }
}
