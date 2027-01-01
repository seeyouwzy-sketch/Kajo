import Foundation
import SQLite3

func verifyWorkBuddyAdapter(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let adapter = WorkBuddyAdapter(home: root)
    let id = UUID().uuidString.lowercased()
    let other = UUID().uuidString.lowercased()
    let folder = root.appendingPathComponent("projects/Users-test-演示")
    let log = folder.appendingPathComponent(id + ".jsonl")
    let dbURL = root.appendingPathComponent("workbuddy.db")
    let now = Int64(Date().timeIntervalSince1970 * 1000)

    do {
        check(AdapterRegistry.makeAdapter(named: "WorkBuddy")?.provider == .workbuddy, "WorkBuddy registry")
        let absent = try adapter.snapshot()
        check(absent.isEmpty && !fm.fileExists(atPath: root.path), "WorkBuddy absent leaves home untouched")
        check(WorkBuddyTranscript.projectKey("/Users/test--演示/") == "Users-test-演示" &&
              WorkBuddyTranscript.projectKey("/Users/" + String(repeating: "测", count: 100)) ==
                "Users-" + String(repeating: "测", count: 58) + "-1hf5slm" &&
              WorkBuddyTranscript.projectKey("/../escape") == nil, "WorkBuddy project path encoding")
        try verifyWorkBuddyWithdrawal(check, home: root.appendingPathComponent("withdrawal"))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var pointer: OpaquePointer?
        guard sqlite3_open(dbURL.path, &pointer) == SQLITE_OK, let db = pointer else {
            check(false, "WorkBuddy fixture database"); return
        }
        defer { sqlite3_close(db) }
        func run(_ sql: String) {
            check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "WorkBuddy fixture SQL")
        }
        func only() throws -> AgentSession {
            let items = try adapter.snapshot()
            guard items.count == 1, let item = items.first, item.id == id else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return item
        }
        run("""
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE spaces(id PRIMARY KEY, name, status, deleted_at);
            CREATE TABLE sessions(id PRIMARY KEY,cwd,title,custom_title,status,unread,
                created_at,updated_at,last_activity_at,deleted_at,transport,visibility,session_settings,space_id,user_id);
            INSERT INTO spaces VALUES('one','测试空间','active',-1);
            INSERT INTO sessions VALUES('\(id)','/Users/test/演示','标题','自定义标题','working',0,
                \(now-5000),\(now),\(now-2000),NULL,'local',NULL,NULL,'one','owner');
            INSERT INTO sessions VALUES('\(other)','/Users/test/演示','云任务',NULL,'completed',1,
                0,0,0,NULL,'cloud',NULL,NULL,NULL,'other');
            INSERT INTO sessions(id,status,transport) VALUES('../escape','working','local');
            """)
        func event(_ role: String, _ content: String, _ key: String, sid: String = id,
                   meta: [String: Any] = [:], delta: Int64 = -1000, status: String = "completed") throws -> Data {
            let block = role == "user" ? "input_text" : "output_text"
            let row: [String: Any] = ["id":key, "type":"message", "role":role, "sessionId":sid,
                "timestamp":now+delta, "providerData":meta, "status":status,
                "content":[["type":block,"text":content],["type":"reasoning","text":"hidden"]]]
            return try JSONSerialization.data(withJSONObject: row) + Data([10])
        }
        let user = try event("user","<system-reminder>内部</system-reminder><user_query>第一问</user_query>",
                             "u1", meta: ["conversationRequestId":"request-1"], delta: -2000)
        let reply = try event("assistant","<think>思考</think>公开回复","a1")
        let untrusted = try event("assistant","跨会话","a2", sid: other)
        let internalUser = try event("user","<user_query>通知</user_query>","meta",meta:["isMeta":true])
        let internalReply = try event("assistant","压缩摘要","a3",meta:["isSummary":true])
        let tools = Data(("{\"type\":\"function_call_result\",\"text\":\"" +
                          String(repeating:"x", count: 83_001) + "\"}\n").utf8)
        var history = user + tools + reply + untrusted + internalUser + internalReply
        try history.write(to: log)
        func files() throws -> [Data] {
            try [dbURL, URL(fileURLWithPath: dbURL.path+"-wal"),
                 URL(fileURLWithPath: dbURL.path+"-shm"), log].map { try Data(contentsOf: $0) }
        }
        let earlier = try event("user", "<user_query>旧问题</user_query>", "earlier", meta:["conversationRequestId":"old"])
        let answer = try event("assistant", "早期答复", "reply", meta:["conversationRequestId":"old"])
        var beyondTail = earlier + answer
        for _ in 0..<28 { beyondTail += tools }
        try (beyondTail + history).write(to: log)
        let searchable = try historyFixture(adapter, only())
        check(searchable.matches("旧问题").first?.reply == "早期答复" && searchable.matches("问").count == 2 &&
              ["hidden","跨会话","思考","压缩摘要","通知","内部"].allSatisfy {searchable.matches($0).isEmpty},
              "WorkBuddy match beyond 2MiB, no metadata, summaries, cross-session or tools")
        try history.write(to: log)
        let before = try files()
        let first = try only()
        let row = first.row(now: Date())
        check(first.title == "自定义标题" && first.cwd == "/Users/test/演示" && row.folder.isEmpty &&
              first.prompt == "第一问" && first.message == "公开回复" && first.turnID == "request-1" &&
              row.agent == "WorkBuddy" && row.s == 5, "WorkBuddy visible messages and running card")
        guard let detail = row.live else { check(false, "WorkBuddy detail"); return }
        check(adapter.target(detail)?.absoluteString == "workbuddy://chat/\(id)" &&
              WorkBuddyAdapter.link(id + "?send=1") == nil && WorkBuddyAdapter.link("../other") == nil,
              "WorkBuddy native link and ID validation")
        let forged = LiveDetail(provider: .workbuddy, nativeID: id, phase: .running, client: .desktop,
            message: "", turnID: nil, read: .unknown, targetURL: "workbuddy://chat/\(other)")
        check(adapter.target(forged) == nil, "WorkBuddy mismatched target rejected")
        let repeatPoll = try only()
        let after = try files()
        check(first == repeatPoll && before == after, "WorkBuddy WAL, SHM, database and transcript unchanged")

        func tool(_ kind: String, _ name: String = "Read", _ request: String = "request-1",
                  call: String = "call", delta: Int64 = -300) throws -> Data {
            let row: [String: Any] = ["type":kind, "sessionId":id, "name":name, "timestamp":now+delta,
                "callId":call, "arguments":"private", "output":"private", "providerData":["conversationRequestId":request]]
            return try JSONSerialization.data(withJSONObject: row) + Data([10])
        }
        func project(_ data: Data) throws -> AgentSession {
            try data.write(to: log, options: .atomic)
            return try only()
        }
        // A complete JSON record can carry unfinished text. A torn write cannot.
        let partialText = try event("assistant", "正在", "a1", status: "in_progress")
        let moreText = try event("assistant", "正在更新", "a1", status: "streaming")
        let initial = try project(user + partialText)
        let torn = try project(user + partialText + moreText.prefix(moreText.count / 2))
        let growing = try project(user + partialText + moreText)
        check(initial.phase == .running && initial.message == "正在" && torn.message == initial.message &&
              growing.phase == .running && growing.turnID == initial.turnID &&
              growing.row(now: Date()).liveMessage == "正在更新",
              "WorkBuddy displays valid mid-reply snapshots without duplicating prefixes")

        let malformed = Data(("{\"type\":\"message\",\"sessionId\":\""+id+"\",\"role\":\"assistant\",\"timestamp\":1,\"content\":false}\n").utf8)
        let refused=try project(user+malformed+reply)
        check(refused.message.isEmpty && refused.prompt==nil && adapter.snapshotIssue == .partial,
              "WorkBuddy invalid record cannot publish a partial turn")
        let repaired=try project(user+reply)
        check(repaired.message=="公开回复" && adapter.snapshotIssue==nil,"WorkBuddy repairs a bad log without stale cache")
        let reading = try tool("function_call")
        let result = try tool("function_call_result", delta: -100)
        let open = try project(history + reading)
        check(open.progress == .activity(.reading) && open.message == "公开回复" &&
              open.row(now:Date()).live?.activity == .reading, "WorkBuddy new call takes temporary precedence")
        let unrelated = try tool("function_call_result", call:"other")
        let stillReading = try project(history + reading + unrelated)
        check(stillReading.progress == .activity(.reading), "WorkBuddy only matching call ID closes a tool")
        let recent = try project(history + reading + result)
        check(recent.progress == .recentTool(.reading) && recent.message == "公开回复",
              "WorkBuddy immediate result shows a recent action, never its payload")
        let past = Date(timeIntervalSince1970:Double(now)/1000-7)
        let expired = WorkBuddyTranscript.Tool(activity:.reading, started:past, ended:past)
        check(expired.progress(at:Date()) == nil, "WorkBuddy bounded recent action expires without a log change")
        let newer = try event("assistant","新回复","new",delta:0)
        let answered = try project(history + reading + result + newer)
        check(answered.progress == nil && answered.message == "新回复","WorkBuddy reply supersedes activity")
        let unknown = try project(history + tool("function_call","private"))
        check(unknown.progress == nil && unknown.message == "公开回复","unknown tool names never replace a reply")
        let legacy = try event("user","<user_query>旧格式</user_query>","legacy",delta:-2000)
        let witness = try event("assistant","","empty",meta:["conversationRequestId":"request-1"])
        let corroborated = try project(legacy + witness + reading)
        check(corroborated.progress == .activity(.reading) && corroborated.message.isEmpty,
              "WorkBuddy legacy prompt accepts a matching assistant envelope")
        let noWitness = try project(legacy + reading)
        check(noWitness.progress == nil,"WorkBuddy unscoped calls cannot select their own request")
        let ask: [String:Any] = ["type":"function_call", "sessionId":id, "timestamp":now,
            "name":"AskUserQuestion", "callId":"ask", "arguments":#"{"questions":[{"question":"choose"}]}"#]
        let asking = try JSONSerialization.data(withJSONObject:ask) + Data([10])
        run("UPDATE sessions SET status='pending' WHERE id='\(id)'")
        let pendingQuestion = try project(user + asking)
        let resumed = try project(user + asking + reply)
        check(pendingQuestion.phase == .question && resumed.phase == .unknown, "WorkBuddy pending requires a current question")
        run("UPDATE sessions SET status='waiting_permission' WHERE id='\(id)'")
        let approval = try project(history + reading)
        check(approval.progress == nil && approval.phase == .approval,"WorkBuddy pending approval hides activity")
        run("UPDATE sessions SET status='working' WHERE id='\(id)'")

        history += try event("user", "<user_query>第二问</user_query>", "u2",
                             meta:["conversationRequestId":"request-2"], delta: 0)
        history += try event("assistant", "迟到的旧回复", "a4", meta:["conversationRequestId":"request-1"])
        history += reading
        try history.write(to: log)
        let next = try only()
        check(next.turnID == "request-2" && next.message.isEmpty && next.prompt == "第二问" && next.progress == nil &&
              next.row(now: Date()).s == 6, "WorkBuddy new turn never reuses prior reply")
        for (status, phase) in [("planning", AgentPhase.running), ("waiting_permission", .approval),
                                ("waiting_question", .question), ("pending", .unknown), ("paused", .unknown),
                                ("terminated", .interrupted), ("error", .failed), ("other", .unknown)] {
            run("UPDATE sessions SET status='\(status)' WHERE id='\(id)'")
            let item = try only()
            check(item.phase == phase, "WorkBuddy phase \(status)")
        }
        history += try event("assistant","完成","answer",meta:["conversationRequestId":"request-2"], delta: 1)
        try history.write(to: log, options: .atomic)
        run("UPDATE sessions SET status='completed', unread=1, custom_title=NULL WHERE id='\(id)'")
        let done = try only()
        let blue = done.row(now: Date())
        check(done.message == "完成" && done.title == "标题" && done.read == .unread && blue.s == 4 &&
              Arrival.changed(from:[next.row(now: Date())], to:[blue])?.row.id == blue.id,
              "WorkBuddy native unread and completion")
        run("UPDATE sessions SET unread=0 WHERE id='\(id)'")
        let read = try only()
        check(read.read == .read && read.row(now: Date()).s == 8, "WorkBuddy native read clears blue")
        run("ALTER TABLE sessions RENAME COLUMN unread TO receipt_v2")
        let withoutReceipt = try only()
        check(withoutReceipt.phase == .completed && withoutReceipt.read == .unknown && withoutReceipt.message == "完成"
              && adapter.target(detail) != nil, "WorkBuddy receipt loss leaves state, text and visibility intact")
        run("ALTER TABLE sessions RENAME COLUMN receipt_v2 TO unread")
        check(try only().read == .read, "WorkBuddy next read immediately restores the receipt")
        run("ALTER TABLE spaces RENAME COLUMN deleted_at TO removed")
        check(try adapter.snapshot().isEmpty && adapter.target(detail) == nil,
              "WorkBuddy cannot surface or open a task with unverified membership")
        run("UPDATE sessions SET space_id=NULL WHERE id='\(id)'")
        check(try only().message == "完成" && adapter.snapshotIssue == .partial,
              "WorkBuddy unscoped tasks survive unavailable space metadata")
        run("ALTER TABLE spaces RENAME COLUMN removed TO deleted_at; UPDATE sessions SET space_id='one' WHERE id='\(id)'")
        check(try only().read == .read && adapter.snapshotIssue == nil,
              "WorkBuddy space verification resumes without restart")
        run("UPDATE sessions SET unread=NULL WHERE id='\(id)'")
        let missing = try only()
        check(missing.read == .unknown, "WorkBuddy missing receipt stays unknown")

        // A bounded tail may begin inside a very large tool result. Keep the
        // latest reply, never read an older prompt through that boundary.
        let oversized = Data(repeating: 120, count: 2_100_000)
        try (user + oversized + Data([10]) + reply).write(to: log)
        let longTurn = try only()
        check(longTurn.prompt == nil && longTurn.message == "公开回复", "WorkBuddy bounded tail")
        let contextOnly = try event("user","<system-reminder>内部</system-reminder>","context")
        try (reply + contextOnly + Data("{\"type\":".utf8)).write(to: log, options: .atomic)
        let partial = try only()
        check(partial.prompt == nil && partial.message.isEmpty && partial.turnID == "context",
              "WorkBuddy context and incomplete writes stay private")

        run("UPDATE sessions SET transport='local' WHERE id='\(other)'")
        let mixed = try adapter.snapshot()
        check(mixed.isEmpty && adapter.target(detail) == nil, "WorkBuddy ambiguous local accounts isolated")
        run("UPDATE sessions SET transport='cloud' WHERE id='\(other)'")
        for change in ["deleted_at=0", "status='archived'", "visibility='hidden'", "space_id='missing'",
                       "session_settings='{\"conversationTags\":{\"wbQuickAsk\":\"1\"}}'",
                       "session_settings='{\"conversationTags\":{\"wbHomeTaskPrewarm\":\"1\"}}'",
                       "session_settings='{\"conversationTags\":{\"wbBtwParent\":\"parent\"}}'"] {
            // The reader uses a separate connection and sees committed changes only.
            run("UPDATE sessions SET \(change) WHERE id='\(id)'")
            let hidden = try adapter.snapshot()
            check(hidden.isEmpty && adapter.target(detail) == nil, "WorkBuddy hidden task cannot reappear or open")
            run("""
                UPDATE sessions SET deleted_at=-1, status='completed', visibility=NULL,
                    space_id='one', session_settings=NULL WHERE id='\(id)'
                """)
        }
        try fm.removeItem(at: log)
        run("UPDATE sessions SET status='working',last_activity_at=\(now-1_000_000) WHERE id='\(id)'")
        let empty = try only()
        check(empty.message.isEmpty && empty.prompt == nil && empty.phase == .unknown,
              "WorkBuddy absent transcript keeps index and expires stale activity")
        let outside = root.appendingPathComponent("outside")
        try history.write(to: outside)
        try fm.createSymbolicLink(at: log, withDestinationURL: outside)
        let linked = try only()
        check(linked.message.isEmpty, "WorkBuddy never follows a linked transcript")
        for status in ["waiting_permission", "waiting_question"] {
            run("UPDATE sessions SET status='\(status)',last_activity_at=\(now-1_900_000) WHERE id='\(id)'")
            check(try only().phase == .unknown, "WorkBuddy expired request")
        }
        run("ALTER TABLE sessions RENAME COLUMN status TO status_v2")
        let incompatible = MultiAgentAdapter(adapters: [adapter]).snapshotDetailed()
        check(incompatible.sessions.isEmpty && incompatible.statuses.first?.issue == .incompatible && adapter.target(detail) == nil,
              "WorkBuddy incompatible index fails closed")
        run("ALTER TABLE sessions RENAME COLUMN status_v2 TO status; UPDATE sessions SET status='completed' WHERE id='\(id)'")
        check(try only().phase == .completed && adapter.target(detail) != nil, "WorkBuddy failed index retries on next operation")
        print("PASS WorkBuddy index, visible turn, status, receipts, links and read-only isolation")
    } catch {
        check(false, "WorkBuddy fixture")
    }
}

// A disappearing database, a failed space check and an explicit archive
// carry different meanings even when the visible index is empty in all three.
private func verifyWorkBuddyWithdrawal(_ check: (Bool, String) -> Void, home: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    let file = home.appendingPathComponent("workbuddy.db")
    let id = UUID().uuidString.lowercased()
    let now = Date()
    let ms = Int(now.timeIntervalSince1970 * 1000)
    func write(_ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK,
              sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw SourceIssue.unavailable }
    }
    let source = WorkBuddyAdapter(home: home)
    let feed = MultiAgentAdapter(adapters: [source])
    check(try source.snapshot().isEmpty && source.snapshotIssue == nil, "WorkBuddy uninstalled profile is healthy and empty")
    try write("""
        CREATE TABLE spaces(id PRIMARY KEY,status,deleted_at);
        CREATE TABLE sessions(id PRIMARY KEY,cwd,status,created_at,deleted_at,transport,visibility,session_settings,space_id,user_id,unread);
        INSERT INTO sessions VALUES('\(id)','/fixture','completed',\(ms),NULL,'local',NULL,NULL,NULL,'account',1);
        """)
    let transcript = home.appendingPathComponent("projects/fixture/\(id).jsonl")
    try fm.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
    let lines = """
        {"id":"user","type":"message","role":"user","sessionId":"\(id)","timestamp":\(ms-1000),"providerData":{"conversationRequestId":"turn"},"content":[{"type":"input_text","text":"sample"}]}
        {"id":"result","type":"message","status":"completed","role":"assistant","sessionId":"\(id)","timestamp":\(ms),"providerData":{"conversationRequestId":"turn"},"content":[{"type":"output_text","text":"index"}]}

        """
    try Data(lines.utf8).write(to: transcript)
    let pulses = try ["UserPromptSubmit", "Stop"].map { event -> HookPulse in
        let payload = ["hook_event_name":event, "session_id":id, "generation_id":"turn",
                       "prompt":"sample", "last_assistant_message":"from-hook"]
        guard let pulse = try ProviderHook.decode("workbuddy", data: JSONSerialization.data(withJSONObject: payload), now: now)
        else { throw SourceIssue.incompatible }
        return pulse
    }
    feed.receive(pulses, now: now)
    let joined = feed.snapshotDetailed(now: now).sessions.first
    check(joined?.message == "from-hook" && joined?.read == .unread && joined?.historyTurnID == "turn",
          "WorkBuddy index enriches the admitted hook")
    guard let detail = joined?.row(now: now).live else { throw SourceIssue.unavailable }
    let moved = home.appendingPathComponent("removed.db")
    try fm.moveItem(at: file, to: moved)
    let absent = feed.snapshotDetailed(now: now.addingTimeInterval(9)).sessions.first
    check(absent?.message == "from-hook" && absent?.phase == .completed && absent?.read == .unknown &&
          source.target(detail) == nil && source.confirmedHiddenIDs.isEmpty,
          "WorkBuddy index outage neither erases a Hook nor repeats a stale receipt or jump")
    try fm.moveItem(at: moved, to: file)
    let restored = feed.snapshotDetailed(now: now.addingTimeInterval(10)).sessions.first
    check(restored?.message == "from-hook" && restored?.read == .unread && source.target(detail) != nil,
          "WorkBuddy original hook is enriched as soon as the file returns")
    try write("ALTER TABLE spaces RENAME COLUMN status TO unreadable; UPDATE sessions SET status='archived'")
    let archived = feed.snapshotDetailed(now: now.addingTimeInterval(11))
    check(archived.sessions.isEmpty && source.confirmedHiddenIDs == [id] && source.target(detail) == nil,
          "WorkBuddy damaged spaces cannot suppress a confirmed archive")
    try write("UPDATE sessions SET status='completed',unread=0")
    let visible = feed.snapshotDetailed(now: now.addingTimeInterval(12)).sessions.first
    check(visible?.read == .read && visible?.message == "index" && source.confirmedHiddenIDs.isEmpty,
          "WorkBuddy explicit unarchive does not restore a discarded hook")
}
