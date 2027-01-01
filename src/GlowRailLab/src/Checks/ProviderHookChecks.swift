import Foundation

func verifyProviderHooks(_ check: (Bool, String) -> Void) {
    let now = Date()
    let id = UUID().uuidString.lowercased()
    typealias Fields = [String: Any]
    func data(_ fields: Fields) -> Data { try! JSONSerialization.data(withJSONObject: fields) }
    func pulse(_ source: String, _ event: String, _ extra: Fields = [:], _ when: Double = 0) -> HookPulse? {
        var body: Fields = ["hook_event_name": event, "session_id": id, "turn_id": "1", "prompt": "private"]
        for (k, v) in extra { body[k] = v }
        return ProviderHook.decode(source, data: data(body), now: now.addingTimeInterval(when))
    }
    let sources = ["agy", "grok", "kimi", "zcode", "minimax", "workbuddy", "trae-cn", "trae"]
    var count = 0
    for source in sources {
        for event in ProviderHook.events(source) {
            var body: Fields = [
                "hook_event_name": event, "session_id": id, "turn_id": "1", "tool_input": ["anything": "private"],
            ]
            if source == "agy" { body = ["hookEventName": event, "conversationId": id, "rootConversationId": id] }
            if source == "grok" { body = ["sessionId": id, "hookEventName": event, "promptId": "1"] }
            if event.contains(".") {
                body = ["hook_event_name": event, "sessionId": id, "turnId": "1", "status": "completed"]
            }
            if event == "Notification" { body["notification_type"] = "permission_prompt" }
            guard let signal = ProviderHook.decode(source, data: data(body), now: now) else {
                check(false, "cannot decode " + source + " " + event)
                return
            }
            let raw = String(decoding: try! JSONEncoder().encode(signal), as: UTF8.self)
            check(
                !raw.contains(id) && !raw.contains("private") && raw.utf8.count < 512,
                "no direct identifiers or prompt on IPC")
            count += 1
        }
    }
    check(
        pulse("kimi", "TurnStarted", ["agent_id": "child"]) == nil
            && pulse("kimi", "TurnStarted", ["turnId": "2"]) == nil && pulse("workbuddy", "Other") == nil
            && pulse("grok", "Stop", ["sessionId": id, "hookEventName": "post_tool_use"]) == nil
            && pulse("zcode", "Stop", ["timestamp": now.timeIntervalSince1970 - 1000]) == nil
            && pulse("kimi", "Stop", ["turn_id": true]) == nil,
        "reject bad event, subagent, mixed identity, timestamp and typed ID")
    check(
        pulse("kimi", "Stop", ["schemaVersion": 17]) == nil && pulse("trae-cn", "Notification") == nil,
        "unsupported protocol and missing notification subtype do not wake")
    check(
        ProviderHook.decode(
            "grok",
            data: data(["sessionId": id, "hookEventName": "stop_cancelled", "hook_event_name": "StopCancelled"]),
            now: now)?.phase == nil, "non-final cancellation is only a wakeup")
    check(
        ProviderHook.decode(
            "agy", data: data(["conversationId": id, "hookEventName": "Stop", "fullyIdle": false]), now: now)?.phase
            == nil, "background work can outlive Stop")
    check(
        ProviderHook.decode("kimi", data: Data(repeating: 65, count: (1 << 20) + 1), now: now) == nil, "bounded input")
    final class Source: AgentAdapter {
        let provider: AgentProvider
        var rows: [AgentSession]
        var count = 0
        init(_ provider: AgentProvider, _ rows: [AgentSession]) {
            self.provider = provider
            self.rows = rows
        }
        func snapshot() throws -> [AgentSession] {
            count += 1
            return rows
        }
    }
    func session(_ key: String, _ provider: AgentProvider = .kimi) -> AgentSession {
        AgentSession(
            provider: provider, id: id, client: .desktop, title: "t", cwd: "", turnID: key, phase: .running,
            message: "visible", read: .unknown, started: now.addingTimeInterval(-6), updated: now.addingTimeInterval(-2)
        )
    }
    let k = Source(.kimi, [session("1")])
    let m = Source(.minimax, [session("1", .minimax)])
    let multi = MultiAgentAdapter(adapters: [k, m])
    _ = multi.snapshotDetailed(now: now)
    func state() -> AgentPhase? {
        multi.snapshotDetailed(now: now, only: [.kimi]).sessions.first { $0.provider == .kimi }?.phase
    }
    let one = pulse("kimi", "PermissionRequest", ["tool_use_id": "req1"])!
    let two = pulse("kimi", "PermissionRequest", ["tool_use_id": "req2"])!
    multi.receive([one, two, one], now: now)
    check(state() == .approval && k.count == 2 && m.count == 1, "selective wake, no second source scan")
    multi.receive([pulse("kimi", "PermissionResult", ["tool_use_id": "req2"])!], now: now)
    check(state() == .approval, "one resolved permission cannot erase another")
    multi.receive([pulse("kimi", "PermissionResult", ["tool_use_id": "req1"])!, one], now: now)
    check(state() == .running, "resolved duplicate does not revive")
    multi.receive([pulse("kimi", "Interrupt")!], now: now)
    check(state() == .interrupted, "explicit interruption of exact turn")
    k.rows = [session("2")]
    check(state() == .running, "old hook cannot end a new turn")
    k.rows = []
    check(state() == nil, "no ghost rows from hooks")
    let tracker = LocalCompletionTracker()
    _ = tracker.reconcile(MultiAgentSnapshot(sessions: [], statuses: []), now: now)
    _ = tracker.reconcile(
        MultiAgentSnapshot(sessions: [], statuses: [], sampled: [.kimi]), now: now.addingTimeInterval(1))
    let quick = AgentSession(
        provider: .minimax, id: id, client: .desktop, title: "short", cwd: "", turnID: "quick",
        phase: .completed, message: "ok", read: .unknown, started: now.addingTimeInterval(0.3),
        updated: now.addingTimeInterval(0.6))
    check(
        tracker.reconcile([quick], now: now.addingTimeInterval(2)).first?.read == .unread,
        "a scoped hook cannot move the sampling boundary of another source")
    let terminal = pulse("minimax", "turn.complete", ["sessionId": id, "status": "completed"])!
    multi.receive([terminal], now: now)
    check(
        multi.snapshotDetailed(now: now, only: [.minimax]).sessions.first?.phase == .completed,
        "MiniMax extension can complete an exact turn")
    m.rows = [session("next", .minimax)]
    check(
        multi.snapshotDetailed(now: now, only: [.minimax]).sessions.first?.phase == .running,
        "MiniMax completion never follows into next turn")

    let path = FileManager.default.temporaryDirectory.path
    let root = URL(fileURLWithPath: path.hasPrefix("/var/") ? "/private" + path : path).appendingPathComponent(
        UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let done = DispatchSemaphore(value: 0)
    let q = DispatchQueue(label: "Kajo.check-hook-ipc")
    guard
        let source = ProviderHook.observe(
            root: root, queue: q,
            accept: { batch in
                if batch.first?.identity == one.identity { done.signal() }
            })
    else {
        check(false, "create private event pipe")
        return
    }
    defer { source.cancel() }
    check(ProviderHook.send(one, root: root) && done.wait(timeout: .now() + 2) == .success, "validated pipe delivery")
    check(
        ProviderHook.lastSeen("kimi", root: root) != nil && ProviderHook.lastSeen("trae-cn", root: root) == nil,
        "independent delivery markers")
    let marker = root.appendingPathComponent("hook-receipts/kimi")
    check((try? Data(contentsOf: marker).isEmpty) == true, "zero-byte receipt only")
    verifySourcePriority(check)
    print("PASS \(count) provider events, private wake-ups, exact turn and permission binding, scoped refresh")
}
