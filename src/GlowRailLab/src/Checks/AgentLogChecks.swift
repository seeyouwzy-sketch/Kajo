import Foundation

func verifyAgentLogFormats(_ check: (Bool, String) -> Void) {
    let fixtures: [(AgentLogFormat, String, String)] = [
        (
            .antigravity, #"{"type":"PLANNER_RESPONSE","timestamp":1740000000,"content":"ok","new_flag":42}"#,
            #"{"type":"PLANNER_RESPONSE","content":false,"timestamp":1740000000}"#
        ),
        (
            .kimi,
            #"{"type":"context.append_loop_event","event":{"type":"content.part","part":{"type":"text","text":"x"}}}"#,
            #"{"type":"context.append_loop_event","event":{"type":"content.part","part":{"type":"text","text":3}}}"#
        ),
        (
            .miniMax, #"{"message":{"role":"assistant","timestamp":1740000000000}}"#,
            #"{"message":{"role":"assistant","timestamp":true}}"#
        ),
        (
            .grok,
            #"{"method":"session/update","params":{"sessionId":"one","update":{"sessionUpdate":"turn_started"},"_meta":{"agentTimestampMs":1740000000000}}}"#,
            #"{"method":"session/update","params":{"sessionId":"one","update":{"sessionUpdate":"turn_started"}}}"#
        ),
        (
            .grokWindow, #"{"type":"turn_ended","status":"success","future":true}"#,
            #"{"role":"assistant","message":{"content":[{"type":"text","text":42}]}}"#
        ),
        (
            .grokActivity, #"{"msg":"shell.turn.inference_done","ctx":{},"sid":"a","ts":1740000000}"#,
            #"{"msg":"shell.turn.inference_done","sid":"a","ts":1740000000}"#
        ),
        (
            .workBuddy("a"),
            #"{"sessionId":"a","timestamp":1740000000000,"type":"message","role":"user","content":[]}"#,
            #"{"sessionId":"a","timestamp":1740000000000,"type":"message","role":false,"content":[]}"#
        ),
        (
            .trae, #"{"session_id":"a","hook_event_name":"UserPromptSubmit","new":true}"#,
            #"{"hook_event_name":"UserPromptSubmit","id":"a"}"#
        ),
    ]
    for (format, valid, invalid) in fixtures {
        check((try? format.decode(Data(valid.utf8))) != nil, "compatible log layout")
        do {
            _ = try format.decode(Data(invalid.utf8))
            check(false, "damaged log accepted")
        } catch {}
        do {
            _ = try format.decode(Data(#"{"schema_version":404}"#.utf8))
            check(false, "unknown version accepted")
        } catch {}
        do {
            let tail = try format.decode(Data(#"{"type":"#.utf8), final: true)
            check(tail == nil, "torn log acquired state")
        } catch { check(false, "pending line treated as malformed") }
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    do {
        func write(_ suffix: String, _ lines: [String]) throws {
            let path = root.appendingPathComponent(suffix)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: path, options: .atomic)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let agy = AntigravityAdapter(home: root, temporaryDirectory: root)
        let kimi = KimiAdapter(sessionRoots: [root.appendingPathComponent("sessions")], now: { now })
        let mini = MiniMaxAdapter(home: root, now: { now })
        let grok = GrokAdapter(home: root, now: { now })
        try write("sessions/sample/manifest.json", [#"{"sessionId":"sample","source":"cli"}"#])
        let paths: [(AgentAdapter, String, String, String)] = [
            (
                agy, "antigravity-cli/brain/sample/.system_generated/logs/transcript.jsonl",
                #"{"type":"PLANNER_RESPONSE","timestamp":1799999990,"status":"DONE","content":"ok"}"#,
                #"{"type":"PLANNER_RESPONSE","status":"DONE","content":"no time"}"#
            ),
            (
                kimi, "sessions/sample/wire.jsonl",
                #"{"type":"turn.prompt","turnId":1,"time":1799999990000,"input":"q"}"#,
                #"{"type":"context.append_loop_event","turnId":1,"event":{"type":"turn.ended","turnId":2}}"#
            ),
            (
                mini, "sessions/sample/messages.jsonl",
                #"{"message":{"role":"assistant","timestamp":1799999990000,"stopReason":"stop","content":"ok"}}"#,
                #"{"message":{"timestamp":1799999990000,"content":"no role"}}"#
            ),
            (
                grok, "sessions/sample/updates.jsonl",
                #"{"method":"session/update","params":{"sessionId":"sample","update":{"sessionUpdate":"turn_started"},"_meta":{"agentTimestampMs":1799999990000}}}"#,
                #"{"method":"session/update","params":{"sessionId":"sample","update":false}}"#
            ),
        ]
        for (adapter, path, first, bad) in paths {
            try write(path, [first])
            let before = try adapter.liveSnapshot()
            check(before.count == 1, "valid log baseline " + adapter.provider.rawValue)
            try write(path, [first, bad, first])
            let invalid = try adapter.liveSnapshot()
            check(
                invalid.isEmpty && adapter.snapshotIssue != nil,
                "broken log cannot replay cache " + adapter.provider.rawValue)
            try write(path, [first])
            let fixed = try adapter.liveSnapshot()
            check(fixed.count == 1 && adapter.snapshotIssue == nil, "repaired log reopens " + adapter.provider.rawValue)
        }
    } catch { check(false, "log fixture failed") }
    print("PASS log preflight, known variants, additional fields, schema drift and unfinished tails")
}
