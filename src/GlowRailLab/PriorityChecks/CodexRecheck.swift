import Foundation

private typealias Page = [String: Any]

// A live status read between two turn reads can observe a wait that has
// already ended. The final result, not the first read, determines cacheability.
func codexRecheck(_ dir: URL) throws {
    let thread = UUID().uuidString.lowercased()
    let now = Int(Date().timeIntervalSince1970) - 120
    let file = dir.appendingPathComponent("thread_history_1.sqlite")
    try writeSQL(file, """
        CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO thread_turns VALUES('\(thread)','new',1,'completed',\(now),\(now));
        INSERT INTO thread_items VALUES('\(thread)','new','agentMessage','{"text":"local"}',1,\(now*1000));
        """)
    var reads = 0
    var failTurn = false
    var changedTurn = false
    let api = CodexAppServer(home: dir) { method, args in
        switch method {
        case "thread/list":
            if args["attachedToThreadId"] != nil { return ["data": []] }
            let row: Page = ["id": thread, "name": "fixture", "source": "vscode", "originator": "Codex Desktop",
                             "threadSource": "user", "updatedAt": now, "status": ["type": "idle"]]
            let mark: Page = ["revision": "fixed", "firstUnread": ["type": "turn", "turnId": "new"]]
            return ["data": [row], "readStates": [thread: mark]]
        case "thread/turns/list":
            reads += 1
            if reads == 2 && failTurn { throw SourceIssue.unavailable }
            let id = reads == 2 && changedTurn ? "next" : "new"
            let phase = reads == 1 || changedTurn ? "inProgress" : "completed"
            return ["data": [["id": id, "status": phase, "startedAt": now, "items": []] as Page]]
        case "thread/items/list":
            if reads == 2 { throw SourceIssue.unavailable }
            let reply: Page = ["type": "agentMessage", "id": "m", "text": reads == 1 ? "progress" : "official"]
            return ["data": [["turnId": "new", "item": reply] as Page]]
        default: throw SourceIssue.unavailable
        }
    }
    func reader() -> CodexAdapter {
        CodexAdapter(home: dir, status: { _ in [thread: .approval] }, server: api)
    }
    let first = reader()
    let completed = try first.snapshot().first
    expect(reads == 2 && completed?.phase == .completed && completed?.turnID == "new",
           "recheck observes completion after a transient wait")
    expect(completed?.message == "local" && completed?.read == .unread,
           "missing terminal body uses only the same local turn and preserves native receipt")
    let recovered = try first.snapshot().first
    expect(reads == 3 && recovered?.message == "official",
           "a successful first read cannot make a partial recheck cacheable")
    expect(try first.snapshot().first?.message == "official" && reads == 3,
           "the fully recovered terminal page is cacheable")
    try writeSQL(file, "UPDATE thread_turns SET turn_id='old';UPDATE thread_items SET turn_id='old'")
    reads = 0
    failTurn = true
    let second = reader()
    let retained = try second.snapshot().first
    expect(reads == 2 && retained?.turnID == "new" && retained?.message == "progress" && retained?.phase == .running,
           "failed second turn read cannot demote the confirmed first turn to a stale local turn")
    expect(try second.snapshot().first?.message == "official" && reads == 3,
           "failed recheck does not suppress the next read")
    reads = 0
    failTurn = false
    changedTurn = true
    let next = try reader().snapshot().first
    expect(reads == 2 && next?.turnID == "next" && next?.phase == .running && next?.message.isEmpty == true,
           "a different server turn cannot inherit the first response or its approval")
}

// No turn/steer request is made. A real, matching local question is deliberately
// left open to ensure it cannot override a newer negative server observation.
func codexPreflight(_ dir: URL) throws {
    let thread = UUID().uuidString.lowercased()
    let turn = UUID().uuidString.lowercased()
    let now = Int(Date().timeIntervalSince1970) - 10
    try writeSQL(dir.appendingPathComponent("state_1.sqlite"), """
        CREATE TABLE threads(id,source,originator,rollout_path,updated_at,title,thread_source,archived);
        INSERT INTO threads VALUES('\(thread)','vscode','Codex Desktop','sessions/qa.jsonl',\(now),'task','user',0);
        """)
    try writeSQL(dir.appendingPathComponent("thread_history_1.sqlite"), """
        CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO thread_turns VALUES('\(thread)','\(turn)',1,'inProgress',\(now),NULL);
        INSERT INTO thread_items VALUES('\(thread)','\(turn)','agentMessage','{"id":"q","delivery":"async","questions":[{"title":"Q","options":["A"]}]}',1,\(now*1000));
        """)
    let fields: Page = ["title": "Q", "options": ["A"]]
    var forms = CodexQuestions()
    forms.add(id: "q", items: [fields], at: Date())
    let card = AgentSession(provider: .codex, id: thread, client: .desktop, title: "task", cwd: "", turnID: turn,
        phase: .running, message: "", read: .read, started: Date(), updated: Date(), asyncQuestion: forms.pending(at: Date()))
    guard let target = CodexAnswerTarget(card.row(now: Date())), let answer = CodexAnswer(target, .option(0))
        else { throw SourceIssue.unavailable }
    var id = turn, phase = "inProgress"
    var turnAvailable = false, itemsAvailable = false, present = true
    var unexpected = 0
    let request: CodexAppServer.Request = { method, _ in
        switch method {
        case "thread/list":
            let status: Page = ["type":"active", "activeFlags": [String]()]
            let row: Page = ["id": thread, "name": "fixture", "source": "vscode", "originator": "Codex Desktop",
                             "threadSource": "user", "updatedAt": now, "status": status]
            return ["data": present ? [row] : []]
        case "thread/turns/list":
            guard turnAvailable else { throw SourceIssue.unavailable }
            return ["data": [["id": id, "status": phase, "startedAt": now, "items": []] as Page]]
        case "thread/items/list":
            guard itemsAvailable else { throw SourceIssue.unavailable }
            let question: Page = ["id": "q", "type": "agentMessage", "delivery": "async", "questions": [fields]]
            return ["data": [["turnId": id, "item": question, "startedAtMs": now*1000] as Page]]
        default: unexpected += 1; throw SourceIssue.incompatible
        }
    }
    func current() throws -> Bool { try answer.current(in: dir, request: request) }
    expect(try current(), "control: a matching open form is present in the local fallback")
    turnAvailable = true
    id = "next"
    expect(try !current(), "a missing items page cannot bypass a confirmed change of turn")
    id = turn
    phase = "completed"
    expect(try !current(), "a missing items page cannot bypass a confirmed completion")
    phase = "inProgress"
    expect(try !current(), "a partial page alone cannot establish an actionable form")
    itemsAvailable = true
    expect(try current(), "a complete current form works immediately after recovery")
    present = false
    expect(try !current(), "explicit exclusion beats local history")
    expect(unexpected == 0, "preflight performs only read requests")
}

// An explicit approval can trigger a second look at a still-running turn.
// The first response remains better evidence than either a gap or lagging SQL.
func codexActive(_ dir: URL, previews: Bool = false) throws {
    let modes = previews
        ? ["opening", "opening-local", "stale-reply", "new-reply", "ended", "ended-empty"]
        : ["absent", "older", "missing-prompt", "api-only"]
    for mode in modes {
        let root = dir.appendingPathComponent(mode)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let thread = UUID().uuidString.lowercased()
        let now = Int(Date().timeIntervalSince1970) - 20
        if mode != "absent" && mode != "opening" {
            try writeSQL(root.appendingPathComponent("thread_history_1.sqlite"), """
                CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
                CREATE TABLE thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
                INSERT INTO thread_turns VALUES('\(thread)','T',1,'inProgress',\(now),NULL);
                INSERT INTO thread_items VALUES('\(thread)','T','userMessage','{"content":[{"type":"text","text":"local-prompt"}]}',1,\(now*1000));
                INSERT INTO thread_items VALUES('\(thread)','T','agentMessage','{"id":"lagging","text":"old"}',2,\(now*1000));
                """)
        }
        var count = 0
        var live = AgentPhase.approval
        let terminal = mode == "ended" || mode == "ended-empty"
        let newReply = mode == "new-reply" || mode == "ended"
        let opening: Page = ["type": "userMessage", "id": "u1", "startedAtMs": now*1000,
                             "content": [["type": "text", "text": "opening"]]]
        let api = CodexAppServer(home: root) { method, args in
            switch method {
            case "thread/list":
                if args["attachedToThreadId"] != nil { return ["data": []] }
                let row: Page = ["id": thread, "source": "vscode", "name": "task", "originator": "Codex Desktop",
                                 "threadSource": "user", "updatedAt": now, "status": ["type": "active"]]
                let mark: Page = ["revision": "fixed", "firstUnread": NSNull()]
                return ["data": [row], "readStates": [thread: mark]]
            case "thread/turns/list":
                count += 1
                var summary: [Page] = previews ? [opening] : []
                if count == 2 && (newReply || mode == "stale-reply") {
                    summary.append(["type": "agentMessage", "id": newReply ? "m2" : "m0",
                        "startedAtMs": (now + (newReply ? 7 : 1))*1000, "text": newReply ? "later" : "earlier"])
                }
                let status = count == 2 && terminal ? "completed" : "inProgress"
                return ["data": [["id": "T", "status": status, "startedAt": now, "items": summary] as Page]]
            case "thread/items/list":
                if count == 2 { throw SourceIssue.unavailable }
                let prompt: Page = ["type": "userMessage", "id": "u2", "content": [["type": "text", "text": "api-prompt"]]]
                let body: Page = ["type": "agentMessage", "id": "progress", "text": count == 1 ? "new" : "recovered"]
                let visible = mode == "missing-prompt" && count == 1 ? [body] : [prompt, body]
                var data = visible.map { ["turnId": "T", "item": $0, "startedAtMs": (now+5)*1000] as Page }
                if previews { data.insert(["turnId": "T", "item": opening, "startedAtMs": now*1000], at: 0) }
                return ["data": data]
            default: throw SourceIssue.unavailable
            }
        }
        let adapter = CodexAdapter(home: root, status: { _ in [thread: live] }, server: api, serverOnly: mode == "api-only")
        let value = try adapter.snapshot().first
        expect(count == 2 && value?.turnID == "T" && value?.phase == (terminal ? .completed : .approval),
               "\(mode) preserves the current state")
        expect(value?.prompt == (mode == "missing-prompt" ? "local-prompt" : "api-prompt"),
               "\(mode) only a genuinely missing prompt can be filled from SQL")
        let text = newReply ? "later" : mode == "ended-empty" ? "" : "new"
        let identity: String? = newReply ? "m2" : mode == "ended-empty" ? nil : "progress"
        expect(value?.message == text && value?.messageID == identity, "\(mode) uses the best verified public item and identity")
        if previews {
            let update = Date(timeIntervalSince1970: Double(now + (newReply ? 7 : 5)))
            expect(value?.updated == update, "\(mode) a partial summary cannot rewind the last confirmed time")
        }
        expect(adapter.fallbackTurns == (mode == "missing-prompt" || mode == "ended-empty" ? 1 : 0),
               "\(mode) no redundant local turn read for an already complete display")
        live = .running
        let next = try adapter.snapshot().first
        expect(count == 3 && next?.message == "recovered" && next?.prompt == "api-prompt",
               "\(mode) recovery supersedes the partial item page on the next poll")
    }
}
