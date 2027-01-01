import Foundation

func enhancement() throws {
    let src = Fixed(.kimi)
    let repo = MultiAgentAdapter(adapters: [src])
    let tracker = LocalCompletionTracker()
    func row(_ t: Double) -> Row? {
        let now = stampAt(t)
        let snap = repo.snapshotDetailed(now: now)
        return tracker.reconcile(snap, now: now).first?.row(now: now)
    }
    repo.receive([try makePulse("TurnStarted", 0)], now: stamp)
    expect(row(0)?.live?.phase == .running, "hook independent start")
    repo.receive([try makePulse("Stop", 1)], now: stampAt(1))
    expect(row(1)?.blue == true, "hook completion goes unread")
    src.items = [item(.kimi, .approval, 2, body: "approval")]
    let enhanced = row(2)
    expect(enhanced?.live?.phase == .approval, "new valid native approval supersedes completed hook")
    src.sourceIssue = .unavailable
    let lost = row(3)
    expect(
        lost?.live?.phase == .completed, "first failed enhancement uses completed hook",
        String(describing: lost?.live?.phase))
    expect(lost?.liveMessage == "approved-response", "failed enhancement cannot replace public answer")
    expect(lost?.blue == true, "first failed enhancement keeps unread")
    expect(lost?.suppressArrival == true, "failed enhancement must not replay completed alert")
    _ = row(4)
    let prolonged = row(5)
    expect(
        prolonged?.blue == true, "prolonged failure preserves unacknowledged hook reply",
        String(describing: prolonged?.live?.read))
    src.sourceIssue = nil
    src.items = [item(.kimi, .question, 6, body: "question")]
    expect(row(6)?.live?.phase == .question, "recovered evidence re-enhances hook")
    src.sourceIssue = .incompatible
    let malformed = row(7)
    expect(
        malformed?.live?.phase == .completed && malformed?.blue == true,
        "schema failure does not erase the unread hook")
    src.sourceIssue = nil
    src.items = []
    expect(row(8) == nil, "verified removal retires previously joined hook")
    let other = Fixed(.kimi)
    let live = MultiAgentAdapter(adapters: [other])
    live.receive(
        [try makePulse("TurnStarted", 0), try makePulse("PermissionRequest", 0.5, fields: ["id": "req"])],
        now: stampAt(1))
    other.items = [item(.kimi, .approval, 0.5)]
    let started = live.snapshotDetailed(now: stampAt(1))
    expect(started.sessions.first?.phase == .approval, "permission pending control")
    other.sourceIssue = .unavailable
    live.receive(
        [try makePulse("PermissionResult", 2, fields: ["id": "req", "decision": "approved"])], now: stampAt(2))
    expect(
        live.snapshotDetailed(now: stampAt(2)).sessions.first?.phase == .running,
        "stale native approval cannot revert confirmed resolution during outage")
    live.receive([try makePulse("StopFailure", 3)], now: stampAt(3))
    expect(
        live.snapshotDetailed(now: stampAt(3)).sessions.first?.phase == .failed, "real task failure remains visible")
    for issue in [SourceIssue.unavailable, .incompatible, .partial] {
        let status = ProviderSnapshotStatus(
            provider: .workbuddy, count: 1, desktopCount: 1, cliCount: 0, issue: issue)
        let text = status.summary ?? ""
        expect(
            !["不可用", "读取失败", "格式不兼容", "缓存", "错误", "暂停", "重试"].contains(where: text.contains),
            "menu silent on \(issue)")
    }
}

func receipt() throws {
    let src = Fixed(.kimi)
    let noDb = Fixed(.trae)
    let first = MultiAgentAdapter(adapters: [src, noDb])
    let proj = LiveProjection()
    var dark = false
    func row(_ t: Double) -> Row? {
        dark.toggle()
        return proj.feed(
            first.snapshotDetailed(now: stampAt(t)), projects: ProjectLinks(), dark: dark, now: stampAt(t))?.visible
            .first { $0.live?.provider == .kimi }
    }
    src.sourceIssue = .unavailable
    first.receive([try makePulse("TurnStarted", 0)], now: stamp)
    expect(row(0)?.live?.phase == .running, "hook independent of unreadable store")
    first.receive([try makePulse("Stop", 1)], now: stampAt(1))
    let completed = row(1)
    expect(completed?.blue == true, "outage completion unread")
    guard let completed else { throw SourceIssue.unavailable }
    proj.recordJump(completed, issue: .unavailable)
    expect(row(2)?.blue == true && proj.receipts.receipt(for: completed.id) == nil, "failed jump cannot mark read")
    proj.markViewed(completed)
    expect(row(3)?.live?.read == .read, "manual local read during outage")
    first.receive([try makePulse("TurnStarted", 4, turn: "2")], now: stampAt(4))
    let green = row(4)
    expect(green?.live?.turnID == "2" && green?.liveMessage == "", "new turn clears previous reply")
    first.receive([try makePulse("Stop", 5, turn: "2")], now: stampAt(5))
    expect(row(5)?.blue == true, "new reply after outage acknowledgement returns blue")
    src.sourceIssue = nil
    src.items = [item(.kimi, .completed, 1, turn: "1", read: .read, body: "old")]
    let late = row(6)
    expect(late?.live?.turnID == "2" && late?.blue == true, "older turn cannot clear new unread")
    let auth = Fixed(.codex)
    auth.sourceIssue = .unavailable
    let codex = MultiAgentAdapter(adapters: [auth])
    let validUUID = UUID().uuidString.lowercased()
    codex.receive([try makePulse("UserPromptSubmit", 0, id: validUUID, source: "codex")], now: stamp)
    expect(codex.snapshotDetailed(now: stamp).sessions.isEmpty, "unlisted Codex turn stays hidden")
    let index = Fixed(.grok)
    index.sourceIssue = .incompatible
    let cli = MultiAgentAdapter(adapters: [index])
    cli.updateIndex(.grok, ["g1": ACPIndex.Entry(id: "g1", cwd: "/fixture", title: "CLI", updated: stamp)])
    expect(
        cli.snapshotDetailed(now: stamp).sessions.first?.title == "CLI",
        "official ACP stays available despite local failure")
}

func history() throws {
    let a = Fixed(.workbuddy)
    let b = Fixed(.kimi)
    let unaccounted = "session_fallback"
    let primary = "session_healthy"
    let rows = [
        item(.workbuddy, .completed, 0, id: unaccounted, read: .read).row(now: stamp),
        item(.kimi, .completed, 0, id: primary, read: .read).row(now: stamp),
    ]
    HookHistory.live.update(.workbuddy, unaccounted, turn: "1", prompt: "synthetic", answer: "needle", time: stamp)
    defer { HookHistory.live.remove(.workbuddy, unaccounted) }
    a.sourceIssue = .unavailable
    b.oldAnswer = "needle"
    let search = HistoryWorker(makeReaders: { [a, b] })
    var changes = [String: HistoryResult]()
    func run() {
        changes.removeAll()
        search.search(rows: rows, term: "needle", cancelled: { false }) { delta, done in
            changes.merge(delta) { _, v in v }
        }
    }
    run()
    expect(changes[rows[0].id]?.hits.count == 1, "history failure falls back to known hook")
    expect(changes[rows[1].id]?.hits.count == 1, "unrelated history remains searchable")
    a.sourceIssue = nil
    a.oldAnswer = "needle recovered"
    run()
    expect(changes[rows[0].id]?.hits.first?.key == "0", "history recovers next search")
}

// Kimi Code emits both approval and question events in the wire. The
// permission hook knows only approval A. Resolving A must preserve B.
func parallelWaits() throws {
    let src = Fixed(.kimi)
    let multi = MultiAgentAdapter(adapters: [src])
    var wire = KimiWire()
    func emit(_ fields: [String: Any], _ at: Double) throws {
        let base: [String: Any] = ["time": Int(stampAt(at).timeIntervalSince1970 * 1000), "agentId": "main"]
        wire.consume(try JSONSerialization.data(withJSONObject: fields.merging(base) { a, _ in a }))
    }
    func sample(_ delta: Double) -> AgentSession? {
        wire.session(
            id: "session_probe", state: ["clientKind": "desktop"], modified: stampAt(delta), now: stampAt(delta))
    }
    try emit(["type": "turn.prompt", "turnId": 1, "input": "synthetic"], 0)
    try emit(
        [
            "type": "interaction.request", "kind": "approval", "id": "a",
            "request": ["turnId": 1, "toolName": "Bash", "action": "A"],
        ], 1)
    try emit(
        [
            "type": "interaction.request", "kind": "question", "id": "b",
            "request": ["turnId": 1, "questions": [["question": "B"]]],
        ], 1.5)
    try emit(["type": "interaction.resolved", "id": "a", "response": ["decision": "approved"]], 2)
    guard let waiting = sample(2) else { throw SourceIssue.unavailable }
    expect(waiting.phase == .question && waiting.message == "B", "wire confirms valid independent pending B")
    src.items = [waiting]
    multi.receive(
        [
            try makePulse("TurnStarted", 0), try makePulse("PermissionRequest", 1, fields: ["id": "a"]),
            try makePulse("PermissionResult", 2, fields: ["id": "a", "decision": "approved"]),
        ], now: stampAt(2))
    let task = multi.snapshotDetailed(now: stampAt(2)).sessions.first
    expect(
        task?.phase == .question && task?.message == "B", "releasing A leaves independently verified B waiting",
        String(describing: task?.phase))
    try emit(["type": "interaction.resolved", "id": "b", "response": ["answers": ["blue"]]], 3)
    src.items = [sample(3)].compactMap { $0 }
    expect(
        multi.snapshotDetailed(now: stampAt(3)).sessions.first?.phase == .running, "resolving B returns to running")
}

func supersede() throws {
    let local = Fixed(.kimi)
    let multi = MultiAgentAdapter(adapters: [local])
    let tracker = LocalCompletionTracker()
    func row(_ t: Double) -> Row? {
        let now = stampAt(t)
        return tracker.reconcile(multi.snapshotDetailed(now: now), now: now).first?.row(now: now)
    }
    multi.receive([try makePulse("TurnStarted", 0)], now: stamp)
    _ = row(0)
    multi.receive([try makePulse("Stop", 1)], now: stampAt(1))
    expect(row(1)?.blue == true, "first live reply is unread")
    local.items = [item(.kimi, .approval, 2)]
    expect(row(2)?.live?.phase == .approval, "first live reply gets enhanced")
    multi.receive([try makePulse("TurnStarted", 3, turn: "2", fields: ["prompt": "next"])], now: stampAt(3))
    local.sourceIssue = .unavailable
    let next = row(3)
    expect(
        next?.live?.turnID == "2" && next?.live?.phase == .running && next?.liveMessage.isEmpty == true,
        "new turn during outage does not inherit prior wait")
    multi.receive([try makePulse("Stop", 4, turn: "2", fields: ["response_text": "final2"])], now: stampAt(4))
    let blue = row(4)
    expect(blue?.blue == true && blue?.liveMessage == "final2", "second turn completes independently")
    multi.receive(
        [
            try makePulse("PermissionRequest", 5, turn: "1", fields: ["id": "old-on-first"]),
            try makePulse("StopFailure", 5.1, turn: "1"),
        ], now: stampAt(5.1))
    local.sourceIssue = nil
    let stale = row(5.1)
    expect(
        stale?.blue == true && stale?.liveMessage == "final2" && stale?.live?.turnID == "2",
        "late first-turn events and supplemental rows cannot roll back second turn")
    multi.receive([try makePulse("Stop", 5.2, turn: "2", fields: ["response_text": "final2"])], now: stampAt(5.2))
    expect(row(5.2)?.suppressArrival == true, "duplicate stop never replays notification")
    local.items = [item(.kimi, .approval, 6, turn: "2")]
    expect(row(6)?.live?.phase == .approval, "second turn fresh enhancement remains possible")
    local.sourceIssue = .incompatible
    let fallback = row(7)
    expect(
        fallback?.blue == true && fallback?.liveMessage == "final2" && fallback?.suppressArrival == true,
        "second return from failed enhancement restores unread without duplicate alert")
}

func sameTypeWaits() throws {
    let src = Fixed(.kimi)
    let multi = MultiAgentAdapter(adapters: [src])
    var wire = KimiWire()
    func emit(_ fields: [String: Any], _ at: Double) throws {
        let base: [String: Any] = ["time": Int(stampAt(at).timeIntervalSince1970 * 1000), "agentId": "main"]
        wire.consume(try JSONSerialization.data(withJSONObject: fields.merging(base) { a, _ in a }))
    }
    func sample(_ delta: Double) -> AgentSession? {
        wire.session(
            id: "session_probe", state: ["clientKind": "desktop"], modified: stampAt(delta), now: stampAt(delta))
    }
    try emit(["type": "turn.prompt", "turnId": 1, "input": "synthetic"], 0)
    for (i, name) in ["A", "B"].enumerated() {
        try emit(
            [
                "type": "interaction.request", "kind": "approval", "id": name,
                "request": ["turnId": 1, "toolName": "Write", "action": "requires-" + name],
            ], 1 + Double(i) / 2)
    }
    try emit(["type": "interaction.resolved", "id": "B", "response": ["decision": "approved"]], 2)
    guard let waiting = sample(2) else { throw SourceIssue.unavailable }
    expect(
        waiting.phase == .approval && waiting.message == "requires-A", "wire confirms distinct concurrent approval A")
    src.items = [waiting]
    multi.receive(
        [
            try makePulse("TurnStarted", 0), try makePulse("PermissionRequest", 1.5, fields: ["id": "B"]),
            try makePulse("PermissionResult", 2, fields: ["id": "B", "decision": "approved"]),
        ], now: stampAt(2))
    let a = multi.snapshotDetailed(now: stampAt(2)).sessions.first
    expect(
        a?.phase == .approval && a?.message == "requires-A", "releasing B preserves independent wire-only approval A")
    multi.receive(
        [try makePulse("PermissionResult", 3, fields: ["id": "A", "decision": "rejected"])], now: stampAt(3))
    let b = multi.snapshotDetailed(now: stampAt(3)).sessions.first
    expect(b?.phase == .running, "release A supersedes stale wire-only approval A")
    expect(b?.message != "requires-A", "released request text does not masquerade as live answer")
    multi.receive([try makePulse("Stop", 4)], now: stampAt(4))
    let stop = multi.snapshotDetailed(now: stampAt(4)).sessions.first
    expect(
        stop?.phase == .completed && stop?.message == "approved-response", "stop stays terminal over stale approval")
    try emit(["type": "interaction.resolved", "id": "A", "response": ["decision": "rejected"]], 3)
    try emit(
        [
            "type": "interaction.request", "kind": "approval", "id": "C",
            "request": ["turnId": 1, "toolName": "Write", "action": "requires-C"],
        ], 5)
    src.items = [sample(5)].compactMap { $0 }
    let c = multi.snapshotDetailed(now: stampAt(5)).sessions.first
    expect(c?.phase == .approval, "later verified approval C can refine prior stop")
    src.sourceIssue = .unavailable
    let fallback = multi.snapshotDetailed(now: stampAt(6)).sessions.first
    expect(
        fallback?.phase == .completed && fallback?.message == "approved-response",
        "failure after independent approval restores Stop text")
}

func batchCompletion() throws {
    for (name, issue) in [
        ("healthy", nil), ("failed", SourceIssue.unavailable), ("mismatch", SourceIssue.incompatible),
        ("partial", SourceIssue.partial),
    ] {
        let source = Fixed(.kimi)
        source.sourceIssue = issue
        let multi = MultiAgentAdapter(adapters: [source])
        let tracker = LocalCompletionTracker()
        _ = tracker.reconcile(multi.snapshotDetailed(now: stamp), now: stamp)
        multi.receive([try makePulse("TurnStarted", 1), try makePulse("Stop", 1.2)], now: stampAt(1.2))
        let complete = tracker.reconcile(multi.snapshotDetailed(now: stampAt(1.2)), now: stampAt(1.2)).first
        expect(
            complete?.phase == .completed && complete?.read == .unread && complete?.suppressArrival == false,
            "batch hook fast completion after " + name + " should be blue with one alert",
            "read=\(String(describing:complete?.read)) suppress=\(String(describing:complete?.suppressArrival))")
        let again = tracker.reconcile(multi.snapshotDetailed(now: stampAt(2)), now: stampAt(2)).first
        expect(
            again?.read == .unread && again?.suppressArrival == true,
            "batch hook second sample after " + name + " should remain unread without repeat")
    }
}
