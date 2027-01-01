import Foundation
import SQLite3

// Exercise the projection, not just the parser. No real home, client or UI.
func verifyCodexQuestions(_ check: (Bool, String) -> Void) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let log = root.appendingPathComponent("sessions/events.jsonl")
    let now = Int(Date().timeIntervalSince1970)
    let clock = Date(timeIntervalSince1970: Double(now))
    func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }
    func replies(_ answers: [(String,Int,String)]) throws -> String {
        let body = try json(answers.map { id, index, answer in
            ["questionItemId":try json(["request_user_input_async",id,index]),"answer":answer]
        })
        return "<send_user_message_question_reply>\n\(body)\n</send_user_message_question_reply>"
    }
    func reply(_ id: String, _ index: Int, _ answer: String = "ok") throws -> String {
        try replies([(id,index,answer)])
    }
    func user(_ text: String) -> [String: Any] {
        ["type":"userMessage","content":[["type":"text","text":text]]]
    }
    func question(_ id: String, _ titles: [String]) -> [String: Any] {
        ["type":"agentMessage","id":id,"phase":"final_answer","delivery":"async","text":"notice",
         "questions":titles.map { ["title":$0, "options":["A","B","C"]] }]
    }
    func event(_ at: Int, _ type: String, _ payload: [String: Any]) throws -> Data {
        Data((try json(["timestamp":at, "type":type, "payload":payload]) + "\n").utf8)
    }
    func completed(_ at: Int, _ fields: [String:Any], turn: String = "turn") throws -> Data {
        var item = fields
        item["type"] = fields["type"] as? String == "userMessage" ? "UserMessage" : "AgentMessage"
        if let text = item.removeValue(forKey:"text") {
            item["content"] = [["type":"Text","text":text]]
        }
        return try event(at,"event_msg",["type":"item_completed","turn_id":turn,"item":item])
    }
    do {
        try FileManager.default.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(root.appendingPathComponent("state_5.sqlite").path,&db) == SQLITE_OK else {
            check(false,"Codex questions database"); return
        }
        func sql(_ text: String) {
            check(sqlite3_exec(db,text,nil,nil,nil) == SQLITE_OK,"Codex questions fixture SQL")
        }
        sql("""
        CREATE TABLE threads(id,source,originator,rollout_path,updated_at,title,thread_source);
        INSERT INTO threads VALUES ('sample','vscode','Codex Desktop','sessions/events.jsonl',\(now),'sample','user');
        ATTACH DATABASE '\(root.appendingPathComponent("thread_history_1.sqlite").path)' AS history;
        CREATE TABLE history.thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE history.thread_items(thread_id,turn_id,item_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO history.thread_turns VALUES ('sample','turn',1,'inProgress',\(now-5000),NULL);
        """)
        var order = 0
        func insert(_ item: [String: Any], _ at: Int, turn: String = "turn") throws {
            order += 1
            let id = item["id"] as? String ?? "m\(order)"
            guard let type = item["type"] as? String else { throw SourceIssue.incompatible }
            let value = try json(item).replacingOccurrences(of:"'",with:"''")
            sql("INSERT INTO history.thread_items VALUES ('sample','\(turn)','\(id)','\(type)','\(value)',\(order),\(at*1000))")
        }
        let adapter = CodexAdapter(home:root)
        func row(_ source: CodexAdapter = adapter) throws -> Row {
            let sessions = try source.snapshot()
            guard sessions.count == 1, let session = sessions.first else { throw SourceIssue.unavailable }
            return session.row(now:clock)
        }
        let progress: [String:Any] = ["type":"agentMessage","phase":"commentary","text":"work continues"]
        try insert(question("older",["older turn"]),now-500,turn:"other")
        try insert(question("expired",["expired"]),now-3600)
        try insert(user("original request"),now-480)
        try insert(question("notice",[]),now-470)
        try insert(["type":"reasoning","summary":["after notice"]],now-469)
        let notification = try row()
        check(!notification.urgent && notification.live?.progress == .reasoningSummary("after notice"),
              "async notice without questions is not a final result or a reminder")
        try insert(progress,now-460)
        let running = try row()
        check(running.s == 5 && !running.urgent, "notification, other turn and expired question ignored")
        let first = question("one",["first","second"])
        try insert(first,now-300)
        let asking = try row()
        check(asking.s == 2 && asking.urgent && asking.liveMessage == "first" && asking.wait == 5 &&
              asking.live?.prompt == "original request" && asking.live?.progress == nil,
              "paged async final_answer overrides running with the real question and original wait")
        check(Arrival.changed(from:[running],to:[asking]) != nil && DotGrid([asking]).running == 0,
              "question enters attention once, not also counted as running")
        try insert(progress,now-240)
        try insert(["type":"reasoning","summary":["new progress"]],now-230)
        try insert(question("two",["third"]),now-220)
        try insert(user(reply("missing",0)),now-215)
        try insert(user(reply("one",0)),now-214,turn:"other")
        try insert(user("plain text?"),now-213)
        let stillAsking = try row(CodexAdapter(home:root))
        check(stillAsking.liveMessage == "first" && stillAsking.wait == asking.wait &&
              Arrival.changed(from:[asking],to:[stillAsking]) == nil,
              "restart, newer activity and unrelated replies leave the first question pending")
        var folded = Fold([stillAsking],first:0)
        try insert(user(" \n" + reply("one",0,"# My request: reply-envelope-only")),now-210)
        let second = try row()
        check(second.liveMessage == "second" && second.live?.prompt == "plain text?" &&
              Arrival.changed(from:[stillAsking],to:[second]) != nil && folded.newAttention(in:[second]) == 0,
              "same turn advances by exact message ID and question index, without replacing human prompt")
        let history = try historyFixture(adapter,adapter.snapshot().first)
        check(history.matches("reply-envelope-only").isEmpty && history.matches("original request").count == 1,
              "async response envelope stays out of prompt and history search")
        try insert(user(reply("two",0)),now-209)
        check(try row().liveMessage == "second","answering a parallel request preserves other questions")
        try insert(user(reply("one",1,"")),now-208)
        let resumed = try row()
        check(resumed.s == 5 && resumed.liveMessage == "work continues" &&
              Arrival.changed(from:[second],to:[resumed]) == nil, "last matching reply resumes without a new start")

        // One reply envelope may answer parts of different batches. Both
        // batches start at index zero and can even have identical titles.
        try insert(question("batch-a",["same"]),now-207)
        try insert(question("batch-b",["same","left"]),now-206)
        let before = try row()
        try insert(user(replies([("batch-a",0,"A"),("batch-b",0,"B")])),now-205)
        let remaining = try row(CodexAdapter(home:root))
        check(before.liveMessage == "same" && remaining.liveMessage == "left" &&
              remaining.live?.asyncQuestion?.id == "batch-b/1" &&
              remaining.live?.asyncQuestion?.askedAt == clock.addingTimeInterval(-206),
              "one cross-batch reply resolves exactly two of three questions")
        try insert(user(reply("batch-b",1)),now-204)
        check(try row().s == 5,"cross-batch final reply restores the original activity")

        // Real order: tool call, structured question, immediate acceptance,
        // then more work. Neither acceptance nor newer text is a user answer.
        let start = try event(now-200,"event_msg",["type":"task_started","turn_id":"turn"])
        let call = try event(now-199,"response_item",
            ["type":"function_call","name":"request_user_input_async","call_id":"fast"])
        let ask = question("fast",["live question"])
        let ack = try event(now-198,"response_item",
            ["type":"function_call_output","call_id":"fast","output":"{\"accepted\":true}"])
        let stream = try start + call + completed(now-199,ask) + ack + completed(now-190,progress)
        try stream.write(to:log)
        let live = try row()
        check(live.s == 2 && live.liveMessage == "live question" && live.wait == 3,
              "rollout question survives tool ack and subsequent work before page catches up")
        let multi = MultiAgentAdapter(adapters:[adapter])
        let aged = multi.snapshotDetailed(now:clock.addingTimeInterval(AgentPhase.waitWindow-198))
        check(aged.sessions.first?.phase == .unknown,"a fresh title edit cannot extend the async reminder")
        try insert(ask,now-199)
        try insert(progress,now-189)
        let duplicate = try row()
        check(duplicate.liveMessage == live.liveMessage && Arrival.changed(from:[live],to:[duplicate]) == nil,
              "same question from page and rollout does not alert twice")
        sql("UPDATE history.thread_turns SET status='awaitingApproval'")
        let approval = try row()
        check(approval.s == 0 && Row.attentionRows([live,approval]).first?.s == 0,
              "blocking approval takes priority over async question")
        let later = try completed(now-188,progress)
        try (stream + later).write(to:log,options:.atomic)
        check(try row().s == 0,"newer work cannot hide page approval behind an async question")
        sql("UPDATE history.thread_turns SET status='inProgress'")
        check(try row().liveMessage == "live question","async question remains after approval")
        try insert(user(reply("fast",0)),now-188)
        check(try row().s == 5,"page answer closes rollout question despite stale log")

        try insert(question("paged",["before tail"]),now-170)
        let padding = Data(repeating:65,count:300_000) + Data([10])
        let tail = try padding + completed(now-169,progress)
        try tail.write(to:log,options:.atomic)
        check(try row(CodexAdapter(home:root)).liveMessage == "before tail",
              "paged question predating cold rollout tail survives restart")
        let answerOnly = try completed(now-168,user(reply("paged",0)))
        try (tail + answerOnly).write(to:log,options:.atomic)
        check(try row(CodexAdapter(home:root)).s == 5, "tail-only user item answers a page-only question")
        check(try row().s == 5, "running reader sees tail answer")
        try tail.write(to:log,options:.atomic)
        check(try row().s == 5, "rollout rotation before the page catches up cannot revive a closed question")
        try insert(user(reply("paged",0)),now-167)
        try insert(question("fresh",["current"]),now-165)
        sql("UPDATE history.thread_turns SET status='completed', completed_at=\(now-160)")
        check(try row().live?.phase == .completed,"terminal page clears questions")
        sql("UPDATE history.thread_turns SET status='inProgress', completed_at=NULL")
        let aborted = try event(now-159,"event_msg",["type":"turn_aborted","turn_id":"turn"])
        try (stream + aborted).write(to:log,options:.atomic)
        check(try row().live?.phase == .interrupted, "terminal rollout clears page questions")
        sql("INSERT INTO history.thread_turns VALUES ('sample','new',2,'inProgress',\(now-100),NULL)")
        check(try row().live?.phase == .running, "old question never transfers to a new turn")

        // A provider without a paginated store must work from events alone.
        let legacy = root.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at:legacy.appendingPathComponent("sessions"),withIntermediateDirectories:true)
        let legacyFile = legacy.appendingPathComponent("sessions/events.jsonl")
        let stateFile = root.appendingPathComponent("state_5.sqlite")
        try FileManager.default.copyItem(at:stateFile,to:legacy.appendingPathComponent("state_5.sqlite"))
        let onlyLog = CodexAdapter(home:legacy)
        try (start + call + ack).write(to:legacyFile)
        check(try row(onlyLog).s == 6,"no request inferred from a bare tool name")
        try stream.write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).liveMessage == "live question","rollout-only async question")
        let started = try event(now-181,"event_msg",
            ["type":"item_started","turn_id":"turn","item":user(reply("fast",0))])
        let foreign = try event(now-181,"event_msg",
            ["type":"item_started","turn_id":"other","item":user(reply("fast",0))])
        try (stream + foreign).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).liveMessage == "live question","foreign user input cannot select a new turn")
        try (stream + started).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).s == 5,"a full structured answer at item start needs no later assistant text")
        let input = try event(now-180,"response_item",
            ["type":"message","role":"user","content":[["type":"input_text","text":reply("fast",0)]]])
        try (stream + input).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).s == 5,"role-scoped input_text reply in rollout")
        let invalid = try completed(now-179,user("prefix " + reply("fast",0)))
        let blocked = try event(now-178,"response_item",
            ["type":"message","role":"assistant","phase":"awaiting_approval","request_id":"block"])
        let resolve = try event(now-177,"event_msg",
            ["type":"serverRequest/resolved","turn_id":"turn","request_id":"block"])
        try (stream + invalid + blocked).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).s == 0,"explicit rollout approval before async question")
        try (stream + invalid + blocked + resolve).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).s == 2,"pasted reply and unrelated resolution do not clear question")
        let done = try event(now-176,"event_msg",["type":"task_complete","turn_id":"turn"])
        try (stream + done).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).live?.phase == .completed,"rollout task completion wins")
        let next = try event(now-170,"event_msg",["type":"task_started","turn_id":"next"])
        let sameID = try completed(now-169,ask,turn:"next")
        try (stream + input + next + sameID).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).s == 2,"answer never transfers to a successor reusing the same ID")
        let answerEvent = try event(now-168,"event_msg",
            ["type":"user_message","turn_id":"next","message":reply("fast",0)])
        try (stream + input + next + sameID + answerEvent).write(to:legacyFile,options:.atomic)
        check(try row(onlyLog).s == 6,"user_message event clears its own question only")

        // Exercise the same serial reader as the live monitor, without a
        // timer, a running desktop or any Kajo interaction.
        try stream.write(to:legacyFile,options:.atomic)
        guard let path = try FileManager.default.contentsOfDirectory(at:legacyFile.deletingLastPathComponent(),
                includingPropertiesForKeys:nil).first(where:{$0.lastPathComponent==legacyFile.lastPathComponent}),
              let current = live.live?.asyncQuestion else { throw SourceIssue.unavailable }
        let queue=DispatchQueue(label:"Kajo.TestAnswer")
        let wake=DispatchSemaphore(value:0)
        let reader=CodexRollout()
        queue.sync {
            _ = reader.read(path)
            reader.watchAnswer(in:path,turn:"turn",question:current,on:queue) { wake.signal() }
        }
        let writer=try FileHandle(forWritingTo:path)
        try writer.seekToEnd()
        try writer.write(contentsOf:completed(now-180,user(reply("other",0))) + input.dropLast())
        check(wake.wait(timeout:.now() + .milliseconds(40)) == .timedOut,
              "unrelated and partial input never wake the answer monitor")
        try writer.write(contentsOf:Data([10]))
        try writer.close()
        check(wake.wait(timeout:.now() + .seconds(2)) == .success &&
              queue.sync { reader.read(path).asyncQuestions.pending(at:clock) == nil },
              "external response triggers immediate refresh before the next poll")

        var questions = CodexQuestions()
        questions.add(id:"id",items:[["title":""],["title":"valid"]],at:clock)
        questions.answer(try reply("id",0),at:clock)
        questions.answer(try reply("id",1),at:clock.addingTimeInterval(-1))
        check(questions.pending(at:clock)?.id == "id/1" &&
              questions.pending(at:clock.addingTimeInterval(AgentPhase.waitWindow)) == nil,
              "invalid titles retain original indices, prior answers ignored and wait expires")
        print("PASS Codex async questions, matched replies, rollout/page merge, timers and attention")
    } catch { check(false,"Codex async question fixture") }
}
