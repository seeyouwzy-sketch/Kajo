import Foundation
import SQLite3

func verifyCodexLiveStatus(_ check: @escaping (Bool,String) -> Void) {
    typealias JSON = [String:Any]
    let ids = (0..<67).map { _ in UUID().uuidString.lowercased() }.sorted()
    let targets = Dictionary(uniqueKeysWithValues:ids.map { ($0,"turn") })
    let approval = "waitingOnApproval", input = "waitingOnUserInput"
    func item(_ id: String, _ flags: Any, type: String = "active", turn: String = "turn") -> JSON {
        ["id":id, "status":["type":type,"activeFlags":flags,"turnId":turn] as JSON]
    }
    let now = Date()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    do {
        var batches = [[String]]()
        let parsed = try CodexLiveStatus.read(targets) { method, args in
            let batch = args["includedThreadIds"] as? [String] ?? []
            check(method == "thread/list" && args["useStateDbOnly"] as? Bool == true &&
                  args["sourceKinds"] as? [String] == ["vscode"] && args["limit"] as? Int == batch.count &&
                  args["modelProviders"] as? [String] == [] && args["currentAccountOnly"] as? Bool == true && args.count == 6, "read-only scoped list only")
            batches.append(batch)
            if batches.count == 1 {
                return ["data":[item(ids[0],[approval,input]), item(ids[1],[input]), item(ids[2],[] as [String]),
                                item(ids[3],[approval],type:"idle"), item(ids[4],[input],turn:"old"),
                                item(ids[5],[approval]),item(ids[5],[input]),item(ids[6],approval),
                                item(ids[7],["future"]),item(ids[65],[approval]),item("other",[input])]]
            }
            if batches.count == 2 { return ["data":[item(ids[33],[approval])]] }
            throw JumpIssue.timeout
        }
        check(batches.map(\.count) == [32,32,3] && batches.flatMap({$0}) == ids &&
              parsed == [ids[0]:.approval,ids[1]:.question,ids[2]:.running,ids[33]:.approval],
              "bounded batches, simultaneous flags, timeouts, unexpected identity, duplicate and malformed state")
        let id = ids[0]
        var signal: AgentPhase? = .approval
        var timer = CodexLiveStatus(query: { _ in
            guard let signal else { throw JumpIssue.timeout }
            return [id:signal]
        })
        func at(_ seconds:TimeInterval, turn:String = "turn") -> Date? {
            let page = CodexTurn(id:turn,phase:.running,message:"",started:now,updated:now)
            let live = timer.poll([id:turn])[id]
            return timer.resolve(id,before:page,current:page,live:live,at:now.addingTimeInterval(seconds)).1
        }
        check(at(0) == now && at(60) == now, "live approval uses first observation")
        signal = nil
        check(at(90) == nil, "query failure does not invent a request")
        signal = .approval
        check(AgentPhase.approval.verifiedWait(since:at(1800),now:now.addingTimeInterval(1800)) == .unknown,
              "the failed query cannot renew an expired wait")
        check(at(1801,turn:"next") == now.addingTimeInterval(1801), "wait belongs to a single turn")
        signal = .running
        _ = at(1802,turn:"next")
        signal = .approval
        check(at(1803,turn:"next") == now.addingTimeInterval(1803), "confirmed release permits another request")

        let fm = FileManager.default
        let directory = root.appendingPathComponent("app-server-control")
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try Data().write(to:directory.appendingPathComponent("app-server-control.sock"))
        check((try? CodexLiveStatus.desktop(home:root)([id:"turn"])) == nil, "regular file is not a private socket")
        try fm.createDirectory(at:root.appendingPathComponent("sessions"),withIntermediateDirectories:true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(root.appendingPathComponent("state_1.sqlite").path,&db) == SQLITE_OK
        else { throw SourceIssue.unavailable }
        func sql(_ text:String) {
            check(sqlite3_exec(db,text,nil,nil,nil) == SQLITE_OK,"Codex live status fixture SQL")
        }
        let t = Int(now.timeIntervalSince1970)
        sql("""
        CREATE TABLE threads(id,originator,creator_user_id,creator_account_id,updated_at,rollout_path,source DEFAULT 'vscode',thread_source DEFAULT 'user');
        INSERT INTO threads(id,originator,creator_user_id,creator_account_id,updated_at) VALUES
          ('\(id)','Codex Desktop','u','a',\(t)),
          ('\(ids[1])','codex-tui','u','a',\(t)),
          ('\(ids[2])','Codex Desktop','u','b',\(t-30)),
          ('\(ids[3])','Kettu','u','a',\(t)),
          ('\(ids[4])','Codex Desktop','u','a',\(t-20));
        UPDATE threads SET rollout_path='sessions/'||id||'.jsonl';
        ATTACH DATABASE '\(root.appendingPathComponent("thread_history_1.sqlite").path)' AS history;
        CREATE TABLE history.thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE history.thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO history.thread_turns SELECT id,'turn',1,'inProgress',\(t-40),NULL FROM threads;
        INSERT INTO history.thread_turns VALUES ('\(id)','previous',0,'completed',\(t-90),\(t-80));
        UPDATE history.thread_turns SET status='completed' WHERE thread_id='\(ids[4])';
        INSERT INTO history.thread_items VALUES
          ('\(id)','turn','agentMessage','{"id":"q","delivery":"async","questions":[{"title":"async"}]}',1,\((t-30)*1000));
        """)
        var action: (() -> Void)?
        let starts = try CodexHistory(home:root)?.quotaTurns(id, since:now.addingTimeInterval(-120))
        check(starts?.map(\.key) == ["turn","previous"].map(HookPulse.digest),
              "Codex quota history is ordered and scoped to one visible thread")
        var calls = 0
        let adapter = CodexAdapter(home:root,status: { requested in
            calls += 1
            check(requested == [id:"turn"], "only visible, active native desktop IDs are queried")
            action?()
            action = nil
            guard let signal else { throw JumpIssue.timeout }
            return [id:signal,ids[1]:.question,ids[4]:.approval]
        })
        adapter.projectManagers = [ids[3]:["kettu"]]
        let multi = MultiAgentAdapter(adapters:[adapter])
        func row() throws -> Row {
            let snapshot = multi.snapshotDetailed()
            guard snapshot.sessions.count == 4, let focus = snapshot.sessions.first(where:{$0.id == id})
            else { throw SourceIssue.unavailable }
            check(snapshot.sessions.allSatisfy { $0.id == id || !$0.phase.isWaiting }, "no foreign overlays")
            return focus.row(now:Date())
        }
        // Reproduce a lagging local approval and the still-unanswered async
        // question behind it. A normal progress report is not a new request.
        func progress(_ time: Int) {
            sql("""
            INSERT INTO history.thread_items VALUES
              ('\(id)','turn','agentMessage','{"phase":"commentary","text":"progress"}',2,\(time*1000));
            """)
        }
        sql("UPDATE history.thread_turns SET status='awaitingApproval',started_at=\(t-640) WHERE thread_id='\(id)'")
        check(try row().wait == 10, "first local request clock")
        progress(t-10)
        check(try row().wait == 10, "ordinary text must not restart the wait clock")
        signal = .running
        check(try row().live?.asyncQuestion?.title == "async", "explicit release overrides lagging history")
        signal = nil
        check(try row().live?.asyncQuestion?.title == "async", "short outage cannot resurrect a released request")
        sql("DELETE FROM history.thread_items WHERE rollout_ordinal=2")
        sql("UPDATE history.thread_turns SET status='inProgress' WHERE thread_id='\(id)'")
        _ = try row()
        signal = .approval
        sql("UPDATE history.thread_turns SET status='awaitingApproval',started_at=\(t-1860) WHERE thread_id='\(id)'")
        check(try row().live?.phase == .unknown, "expired local wait")
        progress(t-9)
        check(try row().live?.phase == .unknown, "an expired wait stays expired after progress")
        sql("DELETE FROM history.thread_items WHERE rollout_ordinal=2")
        sql("UPDATE history.thread_turns SET status='inProgress',started_at=\(t-40) WHERE thread_id='\(id)'")
        signal = .running
        _ = try row()
        signal = .approval
        let first = try row()
        check(first.s == 0 && first.urgent && first.live?.asyncQuestion == nil &&
              first.stamp(liveMode:true).hasPrefix("待审批") && DotGrid([first]).running == 0,
              "live approval overrides an open async question without double counting")
        signal = .question
        let blocked = try row()
        check(blocked.s == 2 && blocked.live?.asyncQuestion == nil &&
              blocked.stamp(liveMode:true).hasPrefix("待回答"), "blocking input takes priority over async")
        signal = .running
        let remaining = try row()
        check(remaining.s == 2 && remaining.live?.asyncQuestion?.title == "async",
              "releasing a blocker reveals the unanswered async question")
        // The user operates the original desktop, without ever opening a card.
        func json(_ value: Any) throws -> String {
            String(decoding:try JSONSerialization.data(withJSONObject:value),as:UTF8.self)
        }
        func envelope(_ index:Int = 0, title:String = "async") throws -> String {
            let ref = try json(["request_user_input_async","q",index])
            let body = try json([["questionItemId":ref,"question":title,"answer":"A"]])
            return "<send_user_message_question_reply>\n\(body)\n</send_user_message_question_reply>"
        }
        let answer = try envelope()
        sql("""
            ATTACH DATABASE '\(root.appendingPathComponent("queue_1.sqlite").path)' AS queue;
            CREATE TABLE queue.queued_items(thread_id TEXT,payload_json TEXT,created_at_ms INTEGER);
            """)
        func enqueue(_ text:String, thread:String, at:Int) throws {
            let payload = try json(["UserInput":["client_id":"client","content":[["type":"text","text":text]]] as JSON])
                .replacingOccurrences(of:"'",with:"''")
            sql("INSERT INTO queue.queued_items VALUES ('\(thread)','\(payload)',\(at*1000))")
        }
        try enqueue(answer,thread:ids[1],at:t-4)
        try enqueue(answer,thread:id,at:t-35)
        try enqueue(envelope(1),thread:id,at:t-4)
        try enqueue(envelope(title:"different"),thread:id,at:t-4)
        try enqueue("ordinary text",thread:id,at:t-4)
        check(try row().live?.asyncQuestion != nil, "unrelated queued messages cannot dismiss an open question")
        try enqueue(answer,thread:id,at:t-3)
        check(try row().s == 6, "a matching desktop submission silences the question while queued")
        signal = .approval
        check(try row().s == 0, "an async submission never releases a blocking approval")
        signal = .running
        sql("DELETE FROM queue.queued_items")
        check(try row().live?.asyncQuestion != nil, "withdrawn submission restores the unanswered question")
        let reply = try json(["content":[["type":"text","text":answer]]]).replacingOccurrences(of:"'",with:"''")
        action = {
            sql("INSERT INTO history.thread_items VALUES ('\(id)','turn','userMessage','\(reply)',3,\((t-2)*1000))")
        }
        let answered = try row()
        check(answered.live?.phase == .running && SignalMix(Row.attentionRows([answered])).total == 0 &&
              Arrival.changed(from:[remaining],to:[answered]) == nil,
              "an answer during a running-to-running desktop query immediately removes the old light")
        sql("DELETE FROM history.thread_items WHERE item_type='userMessage'")
        check(try row().s == 6, "a stale question page cannot revive a confirmed answer")
        sql("DELETE FROM history.thread_items")
        let active = try row()
        check(active.s == 6 && DotGrid([active]).running == 1 &&
              Arrival.changed(from:[first],to:[active]) == nil, "resume without replaying a new task")
        sql("UPDATE history.thread_turns SET status='awaitingApproval' WHERE thread_id='\(id)'")
        signal = nil
        check(try row().s == 0, "server timeout preserves local approval")
        signal = .question
        check(try row().s == 0, "local approval before live question")
        signal = .running
        action = { sql("UPDATE history.thread_turns SET status='awaitingUserInput' WHERE thread_id='\(id)'") }
        check(try row().s == 2, "release cannot clear a different local request arriving during the query")
        let newInput = CodexTurn(id:"turn",phase:.question,message:"",started:now,updated:now,
                                 requestedAt:now,requestID:"new")
        var oldInput = newInput
        oldInput.requestID = "old"
        check(timer.resolve(id,before:oldInput,current:newInput,live:.running,at:now).0 == .question,
              "release cannot clear a new named request of the same kind at the same timestamp")
        sql("UPDATE history.thread_turns SET status='inProgress' WHERE thread_id='\(id)'")
        signal = .approval
        action = { sql("UPDATE history.thread_turns SET turn_id='next' WHERE thread_id='\(id)'") }
        let changed = try row()
        check(!changed.urgent && changed.live?.turnID == "next", "turn replaced during request")
        sql("UPDATE history.thread_turns SET turn_id='turn' WHERE thread_id='\(id)'")
        action = { sql("UPDATE history.thread_turns SET status='completed' WHERE thread_id='\(id)'") }
        check(try row().live?.phase == .completed, "terminal wins during live query")
        let before = calls
        check(try row().live?.phase == .completed && calls == before, "no requests when target set is empty")
        print("PASS Codex desktop live requests, local fallback, deadlines, priority and turn isolation")
    } catch { check(false,"Codex live status fixture") }
}
