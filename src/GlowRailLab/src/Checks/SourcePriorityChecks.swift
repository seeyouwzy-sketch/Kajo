import Foundation
import SQLite3

func verifySourcePriority(_ check: (Bool, String) -> Void) {
  typealias Fields = [String: Any]
  final class Reader: AgentAdapter {
    let provider: AgentProvider
    var failure: SourceIssue? = .incompatible
    var rows = [AgentSession]()
    init(_ provider: AgentProvider) { self.provider = provider }
    func snapshot() throws -> [AgentSession] {
      if let failure { throw failure }
      return rows
    }
  }
  let now = Date()
  let id = UUID().uuidString.lowercased()
  let prompt = "tier-one prompt"
  let reply = "tier-one answer"
  let cases = [
    ("agy", "PreInvocation", "Stop"),
    ("grok-window", "beforeSubmitPrompt", "stop"), ("grok", "UserPromptSubmit", "Stop"),
    ("kimi", "TurnStarted", "Stop"), ("minimax", "turn.start", "turn.complete"),
    ("minimax", "UserPromptSubmit", "Stop"), ("workbuddy", "UserPromptSubmit", "Stop"),
    ("trae", "UserPromptSubmit", "Stop"), ("trae-cn", "UserPromptSubmit", "Stop"),
    ("zcode", "UserPromptSubmit", "Stop"),
  ]
  func fields(_ name: String, _ e: String, _ key: String = "turn1") -> Fields {
    var f: Fields = ["hook_event_name": e, "session_id": id, "cwd": "/fixture"]
    switch name {
    case "agy":
      f = [
        "hookEventName": e, "conversationId": id, "rootConversationId": id, "lastUserInput": prompt,
        "invocationNum": 0, "fullyIdle": true, "terminationReason": "NO_TOOL_CALL",
      ]
    case "grok-window":
      f = [
        "hook_event_name": e, "conversation_id": id, "generation_id": key, "status": "completed",
      ]
    case "grok": f = ["hookEventName": e, "sessionId": id, "promptId": key]
    case "minimax" where e.contains("."):
      f = ["hook_event_name": e, "sessionId": id, "turnId": key, "status": "completed"]
    case "workbuddy": f["generation_id"] = key
    case "codex", "kimi": f["turn_id"] = key
    default: break
    }
    if ["UserPromptSubmit", "TurnStarted", "beforeSubmitPrompt", "turn.start"].contains(e) {
      f["prompt"] = prompt
    }
    if e == "Stop" {
      if name == "kimi" { f["response_text"] = reply }
      if ["codex", "trae", "trae-cn", "zcode"].contains(name) {
        f["last_assistant_message"] = "<think>secret</think>" + reply
      }
    }
    if e == "afterAgentResponse" { f["text"] = reply }
    f["tool_input"] = "secret"
    f["tool_response"] = "secret"
    return f
  }
  func pulse(_ source: String, _ e: String, _ seconds: Double, _ key: String = "turn1") throws
    -> HookPulse
  {
    let bytes = try JSONSerialization.data(withJSONObject: fields(source, e, key))
    guard let p = ProviderHook.decode(source, data: bytes, now: now.addingTimeInterval(seconds))
    else { throw SourceIssue.incompatible }
    return p
  }
  let tmp = FileManager.default.temporaryDirectory.path
  let root = URL(fileURLWithPath: tmp.hasPrefix("/var/") ? "/private" + tmp : tmp)
    .appendingPathComponent(UUID().uuidString)
  defer {
    try? FileManager.default.removeItem(at: root)
  }
  do {
    var handle: OpaquePointer?
    guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let handle else {
      throw SourceIssue.unavailable
    }
    defer { SQLitePolicy.close(handle) }
    do {
      try SQLitePolicy.verify(handle, .history, root)
      check(false, "reject incompatible synthetic history")
    } catch SourceIssue.incompatible {}
    for (name, begin, end) in cases {
      let start = try pulse(name, begin, 0)
      guard let provider = start.provider else { throw SourceIssue.incompatible }
      let source = Reader(provider)
      let multi = MultiAgentAdapter(adapters: [source])
      let tracker = LocalCompletionTracker()
      func rows(_ delta: Double) -> [AgentSession] {
        let at = now.addingTimeInterval(delta)
        return tracker.reconcile(multi.snapshotDetailed(now: at), now: at)
      }
      multi.receive([start], now: now)
      let live = rows(0)
      check(
        live.count == 1 && live[0].phase == .running && live[0].prompt == prompt
          && live[0].message.isEmpty && DotGrid(live.map { $0.row(now: now) }).running == 1,
        "\(name) \(begin) independent green card with failed reader")
      if name == "grok-window" {
        multi.receive([try pulse(name, "afterAgentResponse", 1)], now: now.addingTimeInterval(1))
        check(
          rows(1).first?.message == reply && rows(1).first?.phase == .running,
          "Grok answer before confirmed stop")
      }
      source.failure = .unavailable
      multi.receive([try pulse(name, end, 2)], now: now.addingTimeInterval(2))
      let done = rows(2)
      let text = ["grok-window", "codex", "trae", "trae-cn", "kimi", "zcode"].contains(name)
      check(
        done.count == 1 && done[0].phase == .completed && live[0].turnID == done[0].turnID
          && done[0].message == (text ? reply : "") && done[0].read == .unread
          && DotGrid(done.map { $0.row(now: now) }).unread == 1,
        "\(name) hook-only finish and public text")
      multi.receive([try pulse(name, end, 3)], now: now.addingTimeInterval(3))
      check(rows(3).first?.suppressArrival == true, "\(name) repeated stop quiet")
      if let detail = done.first?.row(now: now).live { tracker.acknowledge(detail) }
      check(rows(4).first?.read == .read, "\(name) local read survives outage")
      source.failure = nil
      source.rows = [
        AgentSession(
          provider: provider, id: live[0].id, client: live[0].client,
          title: "official title", cwd: "/fixture", turnID: live[0].turnID, phase: .completed,
          message: "supplement", read: .read, started: now, updated: now.addingTimeInterval(2),
          prompt: "supplement")
      ]
      let combined = rows(5)
      check(
        combined.count == 1 && combined.first?.prompt == prompt
          && combined.first?.message == (text ? reply : "supplement")
          && combined.first?.read == .read, "\(name) same-turn priority and native receipt")
      multi.receive([try pulse(name, begin, 6, "turn2")], now: now.addingTimeInterval(6))
      let next = rows(6)
      check(
        next.count == 1 && next.first?.phase == .running && next.first?.message == "",
        "\(name) no old answer on next turn")
      if start.content?.turn != nil {
        multi.receive([try pulse(name, end, 7)], now: now.addingTimeInterval(7))
        check(rows(7).first?.phase == .running, "\(name) stale completion ignored")
      }
      print("PASS priority \(name) \(begin) / \(end) independent, receipt, fallback and recovery")
    }
    // A valid third-level observation can refine Stop for this sample only.
    // Losing that observation must recover the exact answer and unread bit,
    // without generating a duplicate arrival or mistaking an outage for removal.
    let supplement = Reader(.kimi)
    let combined = MultiAgentAdapter(adapters: [supplement])
    let receipts = LocalCompletionTracker()
    func current(_ delta: Double) -> Row? {
      let at = now.addingTimeInterval(delta)
      return receipts.reconcile(combined.snapshotDetailed(now: at), now: at).first?.row(now: at)
    }
    combined.receive([try pulse("kimi", "TurnStarted", 0)], now: now)
    check(current(0)?.s == 6, "standalone Hook start")
    combined.receive([try pulse("kimi", "Stop", 1)], now: now.addingTimeInterval(1))
    check(current(1)?.blue == true, "standalone completion")
    for (i, issue) in [SourceIssue.unavailable, .incompatible, .partial].enumerated() {
      let t = Double(2 + i * 4)
      supplement.failure = nil
      supplement.rows = [AgentSession(provider: .kimi, id: id, client: .desktop, title: "fixture", cwd: "",
        turnID: "turn1", phase: .approval, message: "", read: .unknown,
        started: now, updated: now.addingTimeInterval(t))]
      let approval = current(t)
      check(approval?.s == 0, "valid same-turn approval refines completion")
      supplement.failure = issue
      let restored = current(t+1)
      check(restored?.blue == true && restored?.liveMessage == reply &&
            restored?.suppressArrival == true, "failed enhancement restores unread answer silently")
      check(current(t+2)?.blue == true, "failed read is not evidence of archive")
    }
    if let viewed = current(13)?.live { receipts.acknowledge(viewed) }
    check(current(14)?.live?.read == .read, "local receipt still works without a supplement")
    supplement.failure = nil
    supplement.rows = []
    check(current(15) == nil, "confirmed empty snapshot withdraws the joined Hook")
    check(JumpIssue.sourceUnavailable.silent && !JumpIssue.permission.silent, "data failure is silent, real permission failure is actionable")
    print("PASS same-turn enrichment, silent fallback, stable unread and confirmed withdrawal")
    for provider in [AgentProvider.antigravity, .kimi, .grok, .minimax] {
      let cli = Reader(provider)
      let multi = MultiAgentAdapter(adapters: [cli])
      multi.updateIndex(
        provider, [id: ACPIndex.Entry(id: id, cwd: "/work", title: "ACP session", updated: now)])
      let item = multi.snapshotDetailed(now: now)
      check(
        item.sessions.count == 1 && item.sessions.first?.title == "ACP session"
          && item.sessions.first?.client == .cli && item.sessions.first?.phase == .unknown,
        "\(provider) ACP creates independent, quiet CLI row despite SQL outage")
      multi.updateIndex(provider, [:])
      check(multi.snapshotDetailed(now: now).sessions.isEmpty, "ACP removal retires row")
    }
    // A real desktop turn had step times 925 ms before PreInvocation.
    let floorTime = Date(timeIntervalSince1970:floor(now.timeIntervalSince1970))
    let lag = floorTime.timeIntervalSince(now) + 0.925
    let agy = Reader(.antigravity)
    agy.failure = nil
    let agyFeed = MultiAgentAdapter(adapters:[agy])
    let early = try pulse("agy","PreInvocation",lag)
    let stopA = try pulse("agy","Stop",lag+4)
    agyFeed.receive([early],now:early.at)
    var native = AgentSession(provider:.antigravity,id:id,client:.desktop,title:"task",cwd:"",
      turnID:"step-7",phase:.running,message:"",read:.read,started:floorTime,updated:floorTime,prompt:prompt)
    native.nativeViewedAt = early.at
    agy.rows = [native]
    _ = agyFeed.snapshotDetailed(now:early.at)
    agyFeed.receive([stopA],now:stopA.at)
    check(agyFeed.snapshotDetailed(now:stopA.at).sessions.first?.phase == .running,"no empty card on early stop")
    func agyAnswer(_ viewed:Date) -> AgentSession {
      var turn = AgentSession(provider:.antigravity,id:id,client:.desktop,title:"task",cwd:"",
        turnID:"step-7",phase:.completed,message:reply,read:.read,started:floorTime,updated:floorTime,prompt:prompt)
      turn.nativeViewedAt=viewed
      return turn
    }
    agy.rows=[agyAnswer(early.at)]
    let final = agyFeed.snapshotDetailed(now:stopA.at).sessions.first
    check(final?.message == reply && final?.read == .unread && final?.historyTurnID=="step-7",
      "rounded terminal transcript survives with original reader key")
    agy.rows=[agyAnswer(stopA.at.addingTimeInterval(1))]
    check(agyFeed.snapshotDetailed(now:stopA.at.addingTimeInterval(1)).sessions.first?.read == .read,"native view after completion clears blue")
    let agyNext = try pulse("agy","PreInvocation",lag+6)
    agyFeed.receive([agyNext],now:agyNext.at)
    check(agyFeed.snapshotDetailed(now:agyNext.at).sessions.first?.message == "", "repeated question must not reuse the prior step")
    let mini = MultiAgentAdapter(adapters:[Reader(.minimax)])
    var command=fields("minimax","UserPromptSubmit")
    command["turn_id"]=nil
    var result=fields("minimax","Stop")
    result["last_assistant_message"]=reply
    let invoke=try ProviderHook.decode("minimax",data:JSONSerialization.data(withJSONObject:command),now:now)!
    let finish=try ProviderHook.decode("minimax",data:JSONSerialization.data(withJSONObject:result),now:now.addingTimeInterval(1))!
    mini.receive([invoke,try pulse("minimax","turn.start",0.1),finish,try pulse("minimax","turn.complete",1.1)],now:now.addingTimeInterval(2))
    let merged=mini.snapshotDetailed(now:now.addingTimeInterval(2)).sessions
    check(merged.count==1 && merged.first?.client == .desktop && merged.first?.phase == .completed &&
      merged.first?.message==reply, "MiniMax desktop and command events retain the matching final answer")
    let correction=MultiAgentAdapter(adapters:[Reader(.workbuddy)])
    correction.receive([try pulse("workbuddy","UserPromptSubmit",0),try pulse("workbuddy","Stop",1)],now:now.addingTimeInterval(1))
    let late=try pulse("workbuddy","StopFailure",2)
    correction.receive([late],now:late.at)
    check(correction.snapshotDetailed(now:late.at).sessions.first?.phase == .failed,"verified same-generation failure can correct completion")
    print("PASS rounded Antigravity time, view receipt, MiniMax dual delivery, late failure")
    let archive = HookHistory()
    var immediate = OfficialSessions(history: archive)
    let base = MultiAgentSnapshot(
      sessions: [],
      statuses: [
        ProviderSnapshotStatus(
          provider: .grok, count: 0, desktopCount: 0, cliCount: 0, issue: .incompatible)
      ])
    let liveStart = try pulse("grok-window", "beforeSubmitPrompt", 0)
    immediate.receive([liveStart], now: now)
    let independent = immediate.merge(base, now: now, immediate: [.grok])
    check(
      independent.sessions.first?.phase == .running && independent.statuses.first?.failed == false,
      "immediate hook without polling the broken reader")
    immediate.receive(
      [try pulse("grok-window", "afterAgentResponse", 1), try pulse("grok-window", "stop", 2)],
      now: now.addingTimeInterval(2))
    immediate.receive(
      [try pulse("grok-window", "beforeSubmitPrompt", 3, "new")], now: now.addingTimeInterval(3))
    let followup = immediate.merge(base, now: now.addingTimeInterval(3), immediate: [.grok])
    guard let current = followup.sessions.first?.row(now: now).live else {
      throw SourceIssue.incompatible
    }
    check(
      archive.document(current)?.matches(reply).count == 1 && current.message.isEmpty,
      "previous public answer searchable without reusing it as live text")
    let privateSource = Reader(.codex)
    let privateLive = MultiAgentAdapter(adapters: [privateSource])
    var child = fields("codex", "UserPromptSubmit")
    child["agent_id"] = "child"
    if let p = ProviderHook.decode(
      "codex", data: try JSONSerialization.data(withJSONObject: child), now: now)
    {
      privateLive.receive([p], now: now)
    }
    check(privateLive.snapshotDetailed(now: now).sessions.isEmpty, "no child row during outage")
    // Unlisted Codex events cannot independently create a row, even with no
    // identifying prefix or internal flag and even during a source outage.
    for (index, text) in ["# Overview Generate 0 to 3 hyperpersonalized suggestions",
                         "You are an expert at upholding safety and compliance standards",
                         "Previously unseen job"].enumerated() {
      let key = "unknown-\(index)"
      var start = fields("codex", "UserPromptSubmit", key)
      start["prompt"] = text
      let orphan = Reader(.codex)
      orphan.failure = nil
      let feed = MultiAgentAdapter(adapters:[orphan])
      let event = try ProviderHook.decode("codex", data:JSONSerialization.data(withJSONObject:start), now:now)!
      feed.receive([event],now:now)
      check(feed.snapshotDetailed(now:now).sessions.isEmpty,"no standalone Codex hook start")
      feed.receive([try pulse("codex","PermissionRequest",1,key)],now:now.addingTimeInterval(1))
      check(feed.snapshotDetailed(now:now.addingTimeInterval(1)).sessions.isEmpty,"no orphan approval")
      orphan.failure = .unavailable
      feed.receive([try pulse("codex","Stop",2,key)],now:now.addingTimeInterval(2))
      let result = feed.snapshotDetailed(now:now.addingTimeInterval(2))
      check(result.sessions.isEmpty && result.statuses.first?.count == 0,"no orphan reply or count")
      check(feed.snapshotDetailed(now:now.addingTimeInterval(1320)).sessions.isEmpty,"no delayed background unread")
    }
    // Internal Codex jobs can fire ordinary user hooks without a public thread.
    // Exercise the same pipe serialization as the installed command.
    let marker = "This is an app-generated request for a summary."
    let hiddenChat = UUID().uuidString.lowercased()
    let hiddenTurn = "auto-1"
    var background = fields("codex", "UserPromptSubmit", hiddenTurn)
    background["prompt"] = "  " + marker
    func deliver(_ body: Fields, _ delta: Double) throws {
      let t = now.addingTimeInterval(delta)
      guard
        var event = ProviderHook.decode(
          "codex", data: try JSONSerialization.data(withJSONObject: body), now: t)
      else { throw SourceIssue.incompatible }
      if event.ignoredCodexSession != nil {
        let data = try JSONEncoder().encode(event)
        check(
          event.content == nil && !String(decoding: data, as: UTF8.self).contains(marker),
          "internal prompt stays out of transport")
        event = try JSONDecoder().decode(HookPulse.self, from: data)
      }
      privateLive.receive([event], now: t)
    }
    try deliver(background, 0)
    var second = background
    second["session_id"] = hiddenChat
    second["turn_id"] = nil
    try deliver(second, 0)
    check(
      privateLive.snapshotDetailed(now: now).sessions.isEmpty,
      "Codex background requests do not create green cards")
    try deliver(fields("codex", "PermissionRequest", hiddenTurn), 1)
    var stop = fields("codex", "Stop", hiddenTurn)
    try deliver(stop, 2)
    stop["session_id"] = hiddenChat
    stop["turn_id"] = nil
    try deliver(stop, 2)
    check(
      privateLive.snapshotDetailed(now: now.addingTimeInterval(2)).sessions.isEmpty,
      "Codex background replies never reappear")
    var real = fields("codex", "UserPromptSubmit", "real")
    real["prompt"] = "Please explain: " + marker
    try deliver(real, 3)
    check(privateLive.snapshotDetailed(now:now.addingTimeInterval(3)).sessions.isEmpty,
          "real submission waits for admission")
    privateSource.failure = nil
    privateSource.rows = [AgentSession(provider:.codex,id:id,client:.desktop,title:"user",cwd:"/fixture",
      turnID:"real",phase:.running,message:"",read:.unknown,started:now,updated:now)]
    try deliver(fields("codex", "Stop", hiddenTurn), 4)
    let standing = privateLive.snapshotDetailed(now: now.addingTimeInterval(4)).sessions
    check(
      standing.count == 1 && standing.first?.phase == .running && standing.first?.turnID == "real",
      "keep user quotes and ignore late background stop")
    try deliver(fields("codex", "Stop", "real"), 5)
    check(
      privateLive.snapshotDetailed(now: now.addingTimeInterval(5)).sessions.first?.message == reply,
      "Codex real answer survives filtering")
    second["ephemeral"] = true
    second["prompt"] = "temporary"
    try deliver(second, 6)
    check(
      privateLive.snapshotDetailed(now: now.addingTimeInterval(6)).sessions.count == 1,
      "explicitly ephemeral requests stay hidden")
    try deliver(fields("codex","UserPromptSubmit","other-turn"),7)
    try deliver(fields("codex","Stop","other-turn"),8)
    let stable = privateLive.snapshotDetailed(now:now.addingTimeInterval(8)).sessions
    check(stable.count == 1 && stable[0].turnID == "real" && stable[0].message.isEmpty,
          "same thread, unverified turn cannot change the native row")
    print("PASS Codex orphan hooks, untagged stops, index lag, late background events and real quotes")
    let window = Reader(.grok)
    let live = MultiAgentAdapter(adapters: [window])
    live.receive([try pulse("grok-window", "beforeSubmitPrompt", 0)], now: now)
    live.receive([try pulse("grok-window", "stop", 1, "other")], now: now.addingTimeInterval(1))
    check(
      live.snapshotDetailed(now: now.addingTimeInterval(1)).sessions.first?.phase == .running,
      "unrelated stop cannot finish window")
    var hidden = fields("kimi", "TurnStarted")
    hidden["agent_id"] = "sub"
    check(
      try ProviderHook.decode(
        "kimi", data: JSONSerialization.data(withJSONObject: hidden), now: now) == nil,
      "subagent blocked")
    let sem = DispatchSemaphore(value: 0)
    let expected = String(repeating: "正文🙂", count: 1300)
    guard
      let listener = ProviderHook.observe(
        root: root, queue: DispatchQueue(label: "Kajo.TestPipe"),
        accept: { batch in
          if batch.contains(where: {
            $0.content?.reply == expected && $0.content?.session == GrokWindow.key(id)
          }) {
            sem.signal()
          }
        })
    else { throw SourceIssue.unavailable }
    defer { listener.cancel() }
    var body = fields("grok-window", "afterAgentResponse")
    body["text"] = expected
    let sent = ProviderHook.receive(
      "grok-window", data: try JSONSerialization.data(withJSONObject: body), root: root)
    check(
      sent && sem.wait(timeout: .now() + 2) == .success, "multi-frame UTF-8 visible reply delivery")
    guard sqlite3_exec(handle, "CREATE TABLE settings(scope,key,value)", nil, nil, nil) == SQLITE_OK
    else { throw SourceIssue.unavailable }
    try SQLitePolicy.verify(handle, .projects, root)
    print("PASS priority 4 ACP providers and private multi-frame transport")
  } catch { check(false, "source priority fixture \(error)") }
}
