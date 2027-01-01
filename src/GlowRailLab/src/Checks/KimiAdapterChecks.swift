import Foundation

// Synthetic excerpts following agent-hud-open's macOS approval-wire and
// conversation-wire fixtures (protocol 1.5). Never consult a real Kimi home.
func verifyKimiAdapter(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("kajo-kimi-" + UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: temp) }
    let roots = KimiAdapter.locations(home: temp, override: nil)
    let root = roots[0]
    var clock = Date(timeIntervalSince1970: 1792470020)
    let adapter = KimiAdapter(sessionRoots: roots, now: { clock })
    func snapshot() -> [AgentSession] { (try? adapter.snapshot()) ?? [] }
    func write(_ text: String, _ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }
    func append(_ text: String, _ url: URL, newline: Bool = true) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((text + (newline ? "\n" : "")).utf8))
    }
    func link(_ path: String, to target: URL) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url, withDestinationURL: target)
    }
    do {
        verifyKimiAttachmentPreview(check, now: clock)
        try verifyKimiPromptMetadata(check, now: clock)
        verifyKimiTurnIsolation(check, now: clock)
        verifyKimiStream(check)
        try verifyKimiCodeEvents(check, now: clock)
        let ignored = temp.appendingPathComponent(".kimi/sessions/retired/wire.jsonl")
        try write(#"{"type":"turn.prompt","input":"unrelated","turnId":0}"#, ignored)
        check(ManagedConfigKind.kimiHooks.apps == ["Kimi Code"] &&
              AgentDiscovery.binRoots(home: temp).contains(temp.appendingPathComponent(".kimi-code/bin")) &&
              AgentProvider.kimi.rawValue == "Kimi Code", "Kimi Code only discovery and display")
        try verifyKimiRewrites(check, root: temp.appendingPathComponent("rewrites"), now: clock)
        try verifyKimiConcurrentRead(check, root: temp.appendingPathComponent("concurrent"), now: clock)
        check(adapter.provider == .kimi && snapshot().isEmpty, "Kimi missing roots")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        check(snapshot().isEmpty, "Kimi empty roots")
        let invalid = root.appendingPathComponent("wd_test/session_bad/agents/main/wire.jsonl")
        try write("{\"future_type\":\"unknown\"}\n", invalid)
        check(snapshot().isEmpty && adapter.snapshotIssue == .partial, "Kimi incompatible wire flagged")
        try fm.removeItem(at: invalid)
        check(snapshot().isEmpty && adapter.snapshotIssue == nil, "Kimi wire recovers")
        let custom = KimiAdapter.locations(home: temp, override: temp.path)
        check(custom.map(\.path) == [temp.path + "/sessions"] && roots.map(\.path) == [temp.path + "/.kimi-code/sessions"] &&
              KimiAdapter.locations(home: temp, override: "relative") == roots, "Kimi home override")
        let folder = root.appendingPathComponent("wd_project/session_7d1e")
        let file = folder.appendingPathComponent("agents/main/wire.jsonl")
        let state = folder.appendingPathComponent("state.json")
        try write(#"""
        {"type":"metadata","protocol_version":"1.5","created_at":1792470000000}
        {"type":"prompt.accepted","agentId":"main","promptId":"msg_01","content":[{"type":"text","text":"clean build"}],"time":1792470000010}
        {"type":"turn.prompt","agentId":"main","input":[{"type":"text","text":"clean build"}],"origin":{"kind":"user","clientMetadata":{"source":"kimi_code_composer"}},"promptId":"msg_01","time":1792470000012}
        {"type":"context.append_loop_event","agentId":"main","event":{"type":"step.begin","uuid":"u1","turnId":"0","step":1},"time":1792470000020}
        {"type":"llm.request","agentId":"main","kind":"loop","model":"kimi-for-coding","turnStep":"0.1","time":1792470000025}
        {"type":"usage.record","agentId":"main","usage":{"inputOther":900,"output":40},"usageScope":"turn","time":1792470002000}

        """#, file)
        let initial = snapshot().first
        check(initial?.quotaTurns.count == 1, "Kimi prompt, steps and usage updates count as one turn")
        check(initial?.id == "session_7d1e" && initial?.title == "clean build" && initial?.phase == .running &&
              initial?.prompt == "clean build" && initial?.message.isEmpty == true &&
              initial?.client == .desktop && initial?.turnID == "0" && initial?.started == Date(timeIntervalSince1970: 1792470000.012),
              "Kimi prompt and first step")
        try append(#"{"type":"interaction.request","agentId":"main","id":"approval_a","kind":"approval","toolCallId":"tool_1","request":{"id":"approval_a","turnId":0,"toolName":"Bash","action":"Clean build","display":{"kind":"command","cwd":"/w/project"}},"time":1792470002100}"#, file)
        check(snapshot().first?.phase == .approval && snapshot().first?.cwd == "/w/project", "Kimi approval")
        let registry = root.deletingLastPathComponent().appendingPathComponent("projects.json")
        func catalog(_ kind: String, _ name: String, removed: Bool = false, schema: Int = 2) throws {
            let deleted = removed ? #"["wd_project"]"# : "[]"
            try write("""
                {"schema_version":\(schema),"projects":{
                    "wd_project":{"name":"\(name)","root":"/sample/primary","kind":"\(kind)"},
                    "other":{"name":"Same directory","root":"/w/project","kind":"managed"}
                },"deleted_project_ids":\(deleted)}
                """, registry)
        }
        try catalog("managed", "Named")
        let managed = ProjectLinks().rows(snapshot(), now: clock)
        check(SessionFolders(managed).projectForID.mapValues(\.path) == ["Kimi Code/session_7d1e":"/sample/primary"] &&
              managed.first?.folder == "Named" && managed.first?.dir == "/w/project",
              "Kimi catalog and exact storage project ID, never the current directory")
        try catalog("implicit", "Named")
        check(snapshot().first?.registeredProject == nil, "Kimi implicit project")
        try catalog("managed", "primary")
        check(snapshot().first?.registeredProject == nil, "Kimi default name")
        try catalog("managed", "Named", removed: true)
        check(snapshot().first?.registeredProject == nil, "Kimi deleted project")
        try catalog("managed", "Named", schema: 999)
        check(snapshot().first?.registeredProject == nil, "Kimi unknown catalog schema")
        try fm.removeItem(at: registry)
        clock.addTimeInterval(1801)
        check(snapshot().first?.phase == .unknown, "Kimi expires a cached approval")
        clock.addTimeInterval(-1801)
        try append(#"{"type":"interaction.resolved","id":"wrong","time":1792470002200}"#, file)
        check(snapshot().first?.phase == .approval, "Kimi mismatched response")
        try append(#"{"type":"interaction.resolved","agentId":"main","id":"approval_a","response":{"decision":"approved"},"time":1792470009000}"#, file)
        try append(#"{"type":"context.append_loop_event","agentId":"main","event":{"type":"tool.call","uuid":"u2","turnId":"0","step":1,"name":"Bash","args":{"command":"private"}},"time":1792470009001}"#, file)
        let tool = snapshot().first
        check(tool?.phase == .running && tool?.prompt == "clean build" && tool?.message.isEmpty == true &&
              tool?.row(now: clock).live?.activity == .command, "Kimi tool activity stays separate from text")
        try append(#"{"type":"interaction.request","agentId":"main","id":"question_b","kind":"question","request":{"questions":[{"question":"Clear cache?","options":[{"label":"Yes"}]}]},"time":1792470012000}"#, file)
        check(snapshot().first?.phase == .question && snapshot().first?.message == "Clear cache?", "Kimi question")
        try append(#"{"type":"turn.ended","agentId":"main","turnId":0,"reason":"cancelled","durationMs":12500,"time":1792470012500}"#, file)
        check(snapshot().first?.phase == .interrupted, "Kimi cancellation clears requests")

        try append(#"""
        {broken
        {"type":"turn.prompt","agentId":"main","input":[{"type":"text","text":"check build"}],"origin":{"kind":"user"},"promptId":"msg_02","turnId":1,"time":1792470013000}
        {"type":"context.append_message","agentId":"main","message":{"role":"user","content":[{"type":"text","text":"private"}],"origin":{"kind":"injection"}},"time":1792470013001}
        {"type":"context.append_loop_event","agentId":"main","event":{"type":"step.begin","uuid":"s1","turnId":"1","step":1},"time":1792470013002}
        {"type":"context.append_loop_event","agentId":"main","event":{"type":"content.part","uuid":"p1","turnId":"1","step":1,"stepUuid":"s1","part":{"type":"text","text":"Build ok"}},"time":1792470014000}
        {"type":"context.append_message","agentId":"main","message":{"role":"user","content":[{"type":"text","text":"Run tests"}],"origin":{"kind":"system_trigger","name":"stop_hook"}},"time":1792470014001}
        """#, file)
        let past = try historyFixture(adapter, snapshot().first)
        check(past.matches("build").count == 2 && past.matches("Build ok").first?.question == "check build" &&
              past.matches("Run tests").isEmpty && past.matches("private").isEmpty, "Kimi wire history and system filtering")
        check(snapshot().first?.message == "Build ok" && snapshot().first?.prompt == "check build" && snapshot().first?.client == .cli, "Kimi stop hook and client reset")
        try append(#"""
        {"type":"context.append_loop_event","agentId":"main","event":{"type":"step.begin","uuid":"s2","turnId":"1","step":2},"time":1792470014100}
        {"type":"turn.steer","agentId":"main","input":[{"type":"text","text":"keep cache"}],"origin":{"kind":"user"},"messageId":"msg_03","turnId":1,"time":1792470014101}
        {"type":"context.append_loop_event","event":{"type":"content.part","turnId":"1","part":{"type":"text","text":"Tests "}},"time":1792470015000}
        {"type":"context.append_loop_event","event":{"type":"content.part","turnId":"1","part":{"type":"think","text":"private"}},"time":1792470015001}
        {"type":"context.append_loop_event","event":{"type":"content.part","turnId":"1","part":{"type":"text","text":"pass"}},"time":1792470015002}
        {"type":"context.append_loop_event","event":{"type":"content.part","turnId":"1","part":{"type":"reasoning","text":"private"}},"time":1792470015003}
        {"type":"turn.ended","agentId":"child","turnId":1,"reason":"cancelled","time":1792470015100}
        {"type":"turn.ended","agentId":"main","turnId":1,"reason":"com
        """#, file, newline: false)
        check(snapshot().first?.phase == .running && snapshot().first?.message == "Tests pass", "Kimi partial line and visible text")
        check(try adapter.liveSnapshot().first?.replyStream?.messages.map(\.text) == ["Tests pass"],
              "Kimi steering clears prior messages and only exposes visible content")
        try append(#"pleted","time":1792470016000}"#, file, newline: false)
        let done = snapshot().first
        check(try adapter.liveSnapshot().first?.replyStream == nil,"Kimi drops the stream on completion")
        check(done?.phase == .completed && done?.turnID == "1" && done?.title == "clean build" &&
              done?.started == Date(timeIntervalSince1970: 1792470013) && done?.updated == Date(timeIntervalSince1970: 1792470016),
              "Kimi multi-step turn and completed tail")
        try append("\n" + #"{"type":"turn.ended","turnId":1,"reason":"completed","error":{"message":"private"},"time":1792470017000}"#, file)
        check(snapshot().first?.phase == .failed && snapshot().first?.message == "Tests pass", "Kimi error precedence")

        let sample = #"{"type":"TurnBegin","payload":{"user_input":"backup"},"timestamp":1792470000}"#
        for path in ["agents/helper/wire.jsonl", "children/nested/wire.jsonl", "subagents/other/wire.jsonl"] {
            try write(sample, folder.appendingPathComponent(path))
        }
        try write(sample, root.appendingPathComponent("credentials/hidden/wire.jsonl"))
        let outside = temp.appendingPathComponent("outside")
        try write(sample, outside.appendingPathComponent("wire.jsonl"))
        try link("escape", to: outside)
        try link("wd_project/fileLink/wire.jsonl", to: outside.appendingPathComponent("wire.jsonl"))
        try link("wd_project/agentLink/agents/main", to: outside)
        try link("wd_project/stateLink/state.json", to: outside.appendingPathComponent("wire.jsonl"))
        try write(sample, root.appendingPathComponent("wd_project/stateLink/wire.jsonl"))
        try link("rootLink", to: root)
        let linked = KimiAdapter(sessionRoots: [root.appendingPathComponent("rootLink")])
        check((try linked.snapshot()).isEmpty && snapshot().count == 1, "Kimi links, credentials and subagents excluded")
        for json in [#"{"archived":true}"#, #"{"archived":false,"archivedAt":1792470009000}"#, "{"] {
            try write(json, state)
            check(snapshot().isEmpty, "Kimi archive and malformed state")
        }
        try write(#"{"archived":false,"archivedAt":null,"title":"Custom","cwd":"/w/app"}"#, state)
        check(snapshot().first?.title == "Custom" && snapshot().first?.cwd == "/w/app", "Kimi state overrides")

        let desktopState = #"{"id":"session_7d1e","clientKind":"desktop","visibility":["desktop","cli"],"title":"QA"}"#
        try write(desktopState, state)
        guard let desktop = snapshot().first, let detail = desktop.row(now: clock).live else {
            check(false, "Kimi Code desktop state"); return
        }
        check(desktop.client == .desktop && desktop.row(now: clock).opensExactSession &&
              adapter.target(detail)?.absoluteString == "kimi-code://sessions/session_7d1e",
              "Kimi Code exact desktop navigation")
        check([".", "a.b", "a?b", "a/b", String(repeating: "a", count: 129)].allSatisfy { KimiAdapter.link($0) == nil },
              "Kimi Code rejects invalid protocol segments")
        for invalid in [#"{"id":"mismatch"}"#, #"{"parentId":"child"}"#, #"{"visibility":["internal"]}"#,
                        #"{"hidden":true}"#, #"{"archived":true}"#] {
            try write(invalid, state)
            check(adapter.target(detail) == nil && snapshot().isEmpty, "Kimi Code rejects stale or hidden targets")
        }
        try write(#"{"id":"session_7d1e","clientKind":"cli","visibility":["cli"],"title":"Custom"}"#, state)
        check(adapter.target(detail) == nil && snapshot().first?.targetURL == nil, "Kimi Code CLI cannot claim a desktop URL")

        let old = root.appendingPathComponent("hash/cli/transcript.jsonl")
        try write(sample, root.appendingPathComponent("hash/session_7d1e/wire.jsonl"))
        try write(#"""
        {"timestamp":1792470018.5,"message":{"type":"TurnBegin","payload":{"user_input":[{"type":"text","text":"CLI task"}]}}}
        {"timestamp":1792470018.6,"message":{"type":"StepBegin","payload":{"n":1}}}
        {"timestamp":1792470018.7,"message":{"type":"ApprovalRequest","payload":{"id":"req","action":"Check"}}}
        {"timestamp":1792470018.8,"message":{"type":"StatusUpdate","payload":{"token_usage":{"output":10}}}}

        """#, old)
        let merged = snapshot()
        check(merged.map(\.id) == ["cli", "session_7d1e"] && merged.last?.title == "Custom" &&
              merged.first?.phase == .approval && merged.first?.title == "CLI task", "Kimi sorted newest per ID")
        try append(#"{"timestamp":1792470019,"message":{"type":"ApprovalResponse","payload":{"request_id":"req","response":"approve"}}}"#, old)
        check(snapshot().first?.phase == .running, "Kimi CLI response")
        clock.addTimeInterval(901)
        check(snapshot().first?.phase == .unknown, "Kimi stale running even when cached")
        for (type, phase) in [("Question", AgentPhase.question), ("QuestionResponse", .running),
                              ("Interrupted", .interrupted), ("TurnBegin", .running), ("Error", .failed)] {
            try append(#"{"timestamp":1792470921,"message":{"type":"\#(type)","payload":{"id":"q"}}}"#, old)
            check(snapshot().first?.phase == phase, "Kimi CLI " + type)
        }
        try write(#"""
        {"timestamp":1792470021,"message":{"type":"TurnBegin","payload":{"user_input":"replacement"}}}
        {"timestamp":1792470022,"message":{"type":"ContentPart","payload":{"type":"text","text":"safe"}}}
        {"timestamp":1792470023,"message":{"type":"ContentPart","payload":{"type":"think","text":"private"}}}
        {"timestamp":1792470024,"message":{"type":"TurnEnd","payload":{}}}
        """#, old)
        check(snapshot().first?.message == "safe" && snapshot().first?.phase == .completed, "Kimi replaced CLI wire")
        let direct = root.appendingPathComponent("direct/wire.jsonl")
        try write(#"""
        {"type":"profile.bind","environmentDisclosure":{"cwd":"/w/direct"}}
        {"type":"turn.prompt","input":"direct","origin":{"clientMetadata":["kimi_code_composer"]},"turnId":2,"time":1792470921000}
        {"type":"interaction.request","id":"plan","kind":"approval","request":{"display":{"kind":"plan_review"}},"time":1792470921100}
        {"type":"interaction.request","id":"q","kind":"question","request":{"questions":[{"question":"Which?"}]},"time":1792470921200}
        {"type":"interaction.resolved","id":"q","time":1792470921300}

        """#, direct)
        let waiting = snapshot().first
        check(waiting?.phase == .approval && waiting?.client == .desktop && waiting?.cwd == "/w/direct",
              "Kimi parallel requests and profile cwd")
        try append(String(repeating: "x", count: 2_097_153), direct)
        try append(#"{"type":"interaction.resolved","id":"plan","time":1792470921400}"#, direct)
        check(snapshot().first?.phase == .running, "Kimi recover after oversized line")
        try fm.removeItem(at: direct)
        check(!snapshot().contains { $0.id == "direct" }, "Kimi removed session evicted")

        var lookups = [String]()
        let missing = KimiAdapter(sessionRoots: [], locateDesktop: { lookups.append($0); return nil })
        for (provider, id, link) in [(AgentProvider.codex, "abc", nil as String?), (.kimi, "../bad", nil),
                                     (.kimi, "abc", "file:///tmp"), (.kimi, "", nil)] {
            var result: Bool?
            missing.open(LiveDetail(provider: provider, nativeID: id, phase: .completed, client: .desktop,
                                    message: "", turnID: nil, read: .unknown, targetURL: link)) { result = $0 }
            check(result == false, "Kimi unsafe jump refused")
        }
        check(lookups.isEmpty, "Kimi invalid targets rejected before app lookup")
        var opened: Bool?
        missing.open(LiveDetail(provider: .kimi, nativeID: "session_7d1e", phase: .completed,
                                client: .desktop, message: "", turnID: nil, read: .unknown,
                                targetURL: "kimi-code://sessions/session_7d1e")) { opened = $0 }
        check(lookups == ["com.kimi.code.desktop"] && opened == false, "Kimi Desktop unavailable")
    } catch {
        check(false, "Kimi temporary fixture I/O")
    }
}

private func kimiProjection(_ item: AgentSession?, now: Date, state: Int) -> Bool {
    guard let item else { return false }
    let row = item.row(now: now)
    return row.s == state && item.read == .unknown && row.live?.read == .unknown
}

private func verifyKimiStream(_ check: (Bool, String) -> Void) {
    var wire = KimiWire()
    func send(_ json: String) { wire.consume(Data(json.utf8)) }
    send(#"{"type":"turn.prompt","turnId":1,"input":"check"}"#)
    send(#"{"type":"step.begin","turnId":1,"uuid":"one","step":1}"#)
    let first = #"{"type":"content.part","uuid":"p1","turnId":"1","stepUuid":"one","part":{"type":"text","text":"a"}}"#
    send(first)
    send(first)
    send(#"{"type":"content.part","uuid":"p2","turnId":1,"part":{"type":"text","text":"b"}}"#)
    send(#"{"type":"tool.call","turnId":1,"name":"Read","args":{"path":"private"}}"#)
    send(#"{"type":"content.part","turnId":1,"stepUuid":"two","part":{"type":"text","text":"c"}}"#)
    send(#"{"type":"content.part","turnId":1,"stepUuid":"two","part":{"type":"think","text":"hidden"}}"#)
    send(#"{"type":"content.part","turnId":2,"part":{"type":"text","text":"wrong"}}"#)
    check(wire.replies.messages.map(\.text) == ["ab","c"], "Kimi IDs deduplicate parts within a step and isolate turns")
    send(#"{"type":"turn.prompt","turnId":2,"input":"next"}"#)
    check(wire.replies.messages.isEmpty, "Kimi new turn does not inherit earlier replies")
    send(#"{"type":"turn.ended","turnId":2,"reason":"failed","error":{"message":"billing quota exhausted private-data"}}"#)
    let quota = wire.session(id:"test",state:[:],modified:Date(),now:Date())
    check(quota?.phase == .failed && quota?.message.contains("额度") == true && quota?.message.contains("private-data") == false,
          "Kimi quota shows fixed explanation only")
}

private func verifyKimiAttachmentPreview(_ check: (Bool, String) -> Void, now: Date) {
    var wire = KimiWire()
    wire.consume(Data(#"{"type":"turn.prompt","input":[{"type":"text","text":"检查表格\n\n<attachment>{\"type\":\"file\",\"name\":\"demo.csv\"}</attachment>"}]}"#.utf8))
    func row(_ title: String = "") -> Row? {
        wire.session(id: "attachments", state: ["title": title], modified: now, now: now)?.row(now: now)
    }
    check(row()?.title == "检查表格" && row("测试")?.live?.prompt == "检查表格" && row()?.liveMessage == "", "Kimi first prompt omits attachment metadata")
    check(row("自定义<attachment>{\"type\":\"file\"")?.title == "自定义", "Kimi truncated saved title")
    wire.consume(Data(#"{"type":"content.part","role":"user","part":{"role":"assistant","type":"text","text":"input"}}"#.utf8))
    wire.consume(Data(#"{"type":"content.part","part":{"role":"tool","type":"text","text":"raw output"}}"#.utf8))
    check(row()?.live?.activity == .processing && row()?.liveMessage == "", "Kimi rejects conflicting and tool roles")
    wire.consume(Data(#"{"type":"content.part","part":{"type":"text","text":"第一行\n第二行"}}"#.utf8))
    check(row()?.title == "检查表格" && row()?.liveMessage == "第一行\n第二行", "Kimi reply keeps its own lines")
    wire.consume(Data(#"{"type":"turn.prompt","input":"保留 <attachment>示例</attachment>"}"#.utf8))
    check(row()?.live?.prompt == "保留 <attachment>示例</attachment>" && row()?.liveMessage == "", "Kimi ordinary XML survives")
    wire = KimiWire()
    wire.consume(Data(#"{"type":"turn.prompt","input":[{"text":"<attachment>{\"type\":\"file\"}"},{"text":"核对列名"}]}"#.utf8))
    check(row()?.title == "核对列名" && row("测试")?.live?.prompt == "核对列名" && row()?.liveMessage == "", "Kimi prompt after a truncated attachment")
}

private func verifyKimiPromptMetadata(_ check: (Bool, String) -> Void, now: Date) throws {
    var wire = KimiWire()
    let header = #"<meta awareness="low" timestamp="1792470000" />"#
    func prompt(_ input: Any) throws {
        let event: KimiObject = ["type": "turn.prompt", "input": input]
        wire.consume(try JSONSerialization.data(withJSONObject: event))
    }
    func row(_ title: String = "") -> Row? {
        wire.session(id: "metadata", state: ["title": title], modified: now, now: now)?.row(now: now)
    }
    try prompt(header + "\n\n核对列名\n保留第二行")
    check(row()?.title == "核对列名" && row()?.live?.prompt == "核对列名 保留第二行" && row()?.liveMessage == "",
          "Kimi skips the composer header before choosing a title and preview")
    check(row(header)?.title == "核对列名" && row(String(header.prefix(26)))?.title == "核对列名" &&
          row("  " + header + "新标题")?.title == "新标题",
          "Kimi cleans a saved title before falling back to the first prompt")
    wire.consume(Data(#"{"type":"content.part","part":{"type":"text","text":"已核对"}}"#.utf8))
    check(row()?.title == "核对列名" && row()?.liveMessage == "已核对", "Kimi reply preserves the visible title")

    wire = KimiWire()
    try prompt(header)
    check(row()?.title == "未命名会话" && row()?.liveMessage == "", "Kimi metadata alone is not a prompt")
    try prompt([["text": header], ["text": header + "\r\n列名示例\n<attachment>{\"type\":\"file\"}</attachment>"]])
    check(row()?.title == "列名示例" && row("测试")?.live?.prompt == "列名示例" && row()?.liveMessage == "", "Kimi multipart input with metadata and attachment")
    let html = #"<meta charset="utf-8">"# + "\n示例 " + header
    try prompt("示例 " + html)
    check(row()?.live?.prompt == "示例 " + html.replacingOccurrences(of: "\n", with: " ") && row()?.liveMessage == "", "Kimi keeps ordinary HTML and inline examples")
}

private func verifyKimiTurnIsolation(_ check: (Bool, String) -> Void, now: Date) {
    // conversation-wire through the steer in turn 1, with unrelated rows omitted.
    var baseline = KimiWire()
    for line in [
        #"{"type":"turn.prompt","input":"check build","turnId":0,"time":1792470000010}"#,
        #"{"type":"turn.ended","turnId":0,"reason":"completed","time":1792470004002}"#,
        #"{"type":"turn.prompt","input":"clean up","turnId":1,"time":1792470010000}"#,
        #"{"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"1","step":1},"time":1792470010010}"#,
        #"{"type":"turn.steer","input":[{"type":"text","text":"keep cache"}],"turnId":1,"time":1792470011001}"#
    ] { baseline.consume(Data(line.utf8)) }
    func session(_ wire: KimiWire) -> AgentSession? {
        wire.session(id: "isolation", state: [:], modified: now, now: now)
    }
    let expected = session(baseline)
    check(expected?.turnID == "1" && expected?.prompt == "keep cache" && expected?.message == "" && expected?.phase == .running &&
          kimiProjection(expected, now: now, state: 6), "Kimi current turn baseline")
    // Use later timestamps so that even an otherwise invisible clock change fails.
    for (kind, line) in [
        ("turn.prompt", #"{"type":"turn.prompt","input":"old","origin":{"clientMetadata":"kimi_code_composer"},"turnId":0,"time":1792470019000}"#),
        ("step.begin", #"{"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"0","step":2},"time":1792470019000}"#),
        ("content.part", #"{"type":"context.append_loop_event","event":{"type":"content.part","turnId":"0","part":{"type":"text","text":"old"}},"time":1792470019000}"#),
        ("interaction.request", #"{"type":"interaction.request","kind":"approval","id":"a","request":{"turnId":0,"display":{"cwd":"/old"}},"time":1792470019000}"#),
        ("turn.failed", #"{"type":"turn.failed","turnId":0,"time":1792470019000}"#),
        ("turn.interrupted", #"{"type":"turn.interrupted","turnId":"0","time":1792470019000}"#),
        ("turn.ended", #"{"type":"turn.ended","turnId":0,"reason":"cancelled","time":1792470019000}"#)
    ] {
        var copy = baseline
        copy.consume(Data(line.utf8))
        let actual = session(copy)
        check(actual == expected && kimiProjection(actual, now: now, state: 6), "Kimi stale " + kind)
    }
    var waiting = baseline
    waiting.consume(Data(#"{"type":"interaction.request","kind":"approval","id":"a","request":{"turnId":1},"time":1792470012000}"#.utf8))
    let before = session(waiting)
    waiting.consume(Data(#"{"type":"interaction.resolved","turnId":1,"id":"a","response":{"turnId":0},"time":1792470019000}"#.utf8))
    check(before == session(waiting) && kimiProjection(before, now: now, state: 0), "Kimi conflicting response scope")

    var next = baseline
    next.consume(Data(#"{"type":"turn.prompt","input":"next","time":1792470013000}"#.utf8))
    let unnumbered = session(next)
    next.consume(Data(#"{"type":"step.begin","turnId":"1","time":1792470014000}"#.utf8))
    check(session(next) == unnumbered && unnumbered?.turnID == nil, "Kimi previous step after unnumbered prompt")
    next.consume(Data(#"{"type":"step.begin","turnId":"2","time":1792470015000}"#.utf8))
    check(session(next)?.turnID == "2" && session(next)?.prompt == "next" && session(next)?.message == "" &&
          kimiProjection(session(next), now: now, state: 6), "Kimi next turn accepted")

    var named = KimiWire()
    for id in ["old", "new", "old"] {
        named.consume(Data(#"{"type":"turn.prompt","turnId":"\#(id)","input":"\#(id)"}"#.utf8))
    }
    check(session(named)?.turnID == "new" && session(named)?.prompt == "new" && session(named)?.message == "", "Kimi retired opaque turn ID")
}

private func verifyKimiRewrites(_ check: (Bool, String) -> Void, root: URL, now: Date) throws {
    let fm = FileManager.default
    let folder = root.appendingPathComponent("session_rewrite/agents/main")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("wire.jsonl")
    let initial = #"""
    {"type":"turn.prompt","input":"alpha","turnId":0,"time":1792470000010}
    {"type":"interaction.request","agentId":"main","id":"approval_a","kind":"approval","request":{"id":"approval_a","turnId":0,"toolCallId":"tool_1","toolName":"Bash","action":"Clean build","display":{"kind":"command","command":"clean build","cwd":"/work/project","language":"bash"}},"time":1792470002100}

    """#
    let rewritten = initial.replacingOccurrences(of: "approval_a", with: "approval_b")
    let renamed = initial.replacingOccurrences(of: "alpha", with: "bravo")
    let response = #"{"type":"interaction.resolved","id":"approval_b","time":1792470009000}"#
    let end = #"{"type":"turn.ended","turnId":0,"reason":"completed","time":1792470010000}"#
    for (label, prefix, suffix, phase, state, title) in [
        ("approval growth", rewritten, response, AgentPhase.running, 6, "alpha"),
        ("same size and mtime", renamed, "", .approval, 0, "bravo"),
        ("title growth", renamed, end, .completed, 8, "bravo"),
        ("multi-chunk growth", rewritten, String(repeating: " ", count: 131072) + response + "\n", .running, 6, "alpha")
    ] {
        try Data(initial.utf8).write(to: file, options: .atomic)
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        let before = try fm.attributesOfItem(atPath: file.path)
        func fresh() -> KimiAdapter { KimiAdapter(sessionRoots: [root], now: { now }) }
        let cached = fresh()
        let first = try cached.snapshot()
        check(first.count == 1 && first.first?.phase == .approval && first.first?.title == "alpha" &&
              kimiProjection(first.first, now: now, state: 0), "Kimi cached approval baseline")
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data((prefix + suffix).utf8))
        try handle.close()
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        let after = try fm.attributesOfItem(atPath: file.path)
        check(before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber &&
              before[.modificationDate] as? Date == after[.modificationDate] as? Date &&
              initial.utf8.count == prefix.utf8.count && initial.utf8.suffix(128).elementsEqual(prefix.utf8.suffix(128)),
              "Kimi in-place rewrite fixture invariants")
        let incremental = try cached.snapshot()
        let full = try fresh().snapshot()
        let repeated = try cached.snapshot()
        check(repeated == full && full.count == 1 && full.first?.phase == phase && full.first?.title == title &&
              kimiProjection(full.first, now: now, state: state) && incremental == full &&
              kimiProjection(incremental.first, now: now, state: state), "Kimi rewrite " + label)
    }
}

// A sparse gap keeps the early request and final response in different reads.
// Both [a, b+a], [b, b+a] and [b, b+b] are running. Only a torn [a, b+b]
// can surface an approval. Leave the final response without a newline.
private func verifyKimiConcurrentRead(_ check: (Bool, String) -> Void, root: URL, now: Date) throws {
    let dir = root.appendingPathComponent("race")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("wire.jsonl")
    let head = #"{"type":"turn.prompt","input":"task","turnId":1,"time":1792470000010}"# + "\n"
    func request(_ id: String) -> Data {
        Data((#"{"type":"interaction.request","kind":"approval","id":"\#(id)","time":1792470000020}"# + "\n").utf8)
    }
    func response(_ id: String) -> Data {
        Data(#"{"type":"interaction.resolved","id":"\#(id)","time":1792470000030}"#.utf8)
    }
    try Data(head.utf8).write(to: file)
    let writer = try FileHandle(forWritingTo: file)
    defer { try? writer.close() }
    let start = try writer.seekToEnd()
    try writer.write(contentsOf: request("a"))
    try writer.seek(toOffset: 32 * 1024 * 1024)
    try writer.write(contentsOf: Data([10]) + response("b") + Data([10]))
    let tail = try writer.offset()
    try writer.write(contentsOf: response("a"))
    let adapter = KimiAdapter(sessionRoots: [root], now: { now })
    let initial = try autoreleasepool { try adapter.snapshot() }
    check(initial.first?.phase == .running && kimiProjection(initial.first, now: now, state: 6),
          "Kimi race baseline")
    func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    let growth = try autoreleasepool {
        let before = heap()
        let repeated = try adapter.snapshot()
        check(repeated == initial, "Kimi stable large prefix")
        return heap() - before
    }
    check(growth < 8 * 1024 * 1024, "Kimi bounded scan heap")

    let newRequest = request("b"), newResponse = response("b")
    let edit = DispatchWorkItem {
        do {
            try writer.seek(toOffset: start)
            try writer.write(contentsOf: newRequest)
            try writer.seek(toOffset: tail)
            try writer.write(contentsOf: newResponse)
        } catch { return }
    }
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(2), execute: edit)
    let result = Result { try adapter.snapshot() }
    edit.wait()
    let during = try result.get()
    let verify = try FileHandle(forReadingFrom: file)
    defer { try? verify.close() }
    try verify.seek(toOffset: start)
    let first = try verify.read(upToCount: newRequest.count)
    try verify.seek(toOffset: tail)
    let last = try verify.readToEnd()
    check(first == newRequest && last == newResponse, "Kimi both in-place edits completed")
    let after = try adapter.snapshot()
    check(during == initial && kimiProjection(during.first, now: now, state: 6), "Kimi concurrent rewrite never reports approval")
    let fresh = try KimiAdapter(sessionRoots: [root], now: { now }).snapshot()
    check(after == initial && after == fresh,
          "Kimi post-rewrite cache matches fresh snapshot")

    let stale = ProviderSnapshotStatus(provider: .kimi, count: 1, desktopCount: 1, cliCount: 0, issue: .unavailable)
    check(!KimiConnection(MultiAgentSnapshot(sessions: after, statuses: [stale])).connected &&
          !KimiConnection().connected, "Kimi stale or missing data cannot claim a connection")
}

// Kimi Code 1.9 desktop and 2.12 CLI send several different payload shapes.
// All cases below are synthetic. Never load user hooks or preferences here.
private func verifyKimiCodeEvents(_ check: (Bool, String) -> Void, now: Date) throws {
    let id = "session_fixture"
    func pulse(_ event: String, _ fields: KimiObject = [:], after: Double = 0) throws -> HookPulse? {
        var body: KimiObject = ["hook_event_name": event, "client_type": "kimi_code_desktop",
                                "session_id": id, "agent_id": "main", "turn_id": 0]
        body.merge(fields) { _, value in value }
        return ProviderHook.decode("kimi", data: try JSONSerialization.data(withJSONObject: body),
                                   now: now.addingTimeInterval(after))
    }
    let submitted = try pulse("UserPromptSubmit", ["turn_id": NSNull(),
        "prompt": [["type": "text", "text": "visible"], ["type": "image", "text": "secret"]]])
    check(submitted?.content?.prompt == "visible" && submitted?.client == .desktop, "Code desktop structured prompt")
    let cli = try pulse("TurnStarted", ["client_type": "kimi_code_cli"])
    let other = try pulse("TurnStarted", ["client_type": "unknown"])
    let closed = try pulse("SessionEnd", ["source": "archive"])
    check(cli?.client == .cli && other == nil && closed?.content == nil, "Code client and archive boundaries")
    // A and B may coexist. The file can lag the Hook that resolved one
    // request. Its stale action must never become an assistant message.
    var wireWait = KimiWire()
    wireWait.consume(Data(#"{"type":"turn.prompt","turnId":0,"input":"visible"}"#.utf8))
    let asked = Int(now.timeIntervalSince1970 * 1000)
    wireWait.consume(Data(#"{"type":"interaction.request","kind":"approval","id":"a","request":{"action":"action-A","turnId":0},"time":\#(asked)}"#.utf8))
    guard let waiting = wireWait.session(id: id, state: ["clientKind": "desktop"], modified: now, now: now),
          let started = try pulse("TurnStarted", ["prompt":"visible"]),
          let bDone = try pulse("PermissionResult", ["id":"b"], after: 1),
          let aDone = try pulse("PermissionResult", ["id":"a"], after: 2)
    else { check(false, "Kimi Code release fixture"); return }
    var joining = HookSessions()
    joining.receive([started, bDone], now: now.addingTimeInterval(1))
    let stillWaiting = joining.project([waiting], provider:.kimi, now:now.addingTimeInterval(1), reliable:true).first
    check(stillWaiting?.phase == .approval && stillWaiting?.message == "action-A", "B does not clear A")
    joining.receive([aDone], now: now.addingTimeInterval(2))
    let working = joining.project([waiting], provider:.kimi, now:now.addingTimeInterval(2), reliable:true).first
    check(working?.phase == .running && working?.message.isEmpty == true && working?.waitingSince == nil,
          "resolved approval and its label cannot survive a stale native snapshot")
    let unscoped = try pulse("StopFailure", ["turn_id": NSNull()])
    let steering = try pulse("UserPromptSubmit", ["is_steer": true])
    check(unscoped?.content == nil && steering?.content == nil, "Code unscoped failure and steering only wake")
    let full = String(repeating: "一二三四五六七八九十", count: 641) + "DONE"
    let long = try pulse("Stop", ["response_text": full])
    check(long?.content?.reply == String(full.suffix(4000)), "Code Stop preserves the Wire tail across UTF-8 limits")
    let adapter = MultiAgentAdapter(adapters: [KimiAdapter(sessionRoots: [])])
    func send(_ event: String, _ fields: KimiObject = [:], _ t: Double) throws -> AgentSession? {
        let at = now.addingTimeInterval(t)
        guard let signal = try pulse(event, fields, after: t) else { throw SourceIssue.incompatible }
        adapter.receive([signal], now: at)
        return adapter.snapshotDetailed(now: at).sessions.first
    }
    let start = try send("TurnStarted", ["prompt": "visible"], 0)
    let a: KimiObject = ["id": "approval-a", "tool_call_id": "same", "tool_name": "Bash"]
    let b: KimiObject = ["id": "approval-b", "tool_call_id": "same", "tool_name": "Write"]
    let first = try send("PermissionRequest", a, 1)
    _ = try send("PermissionRequest", b, 2)
    let partial = try send("PermissionResult", a, 3)
    let resumed = try send("PermissionResult", b.merging(["decision": "rejected"]) { _, value in value }, 4)
    let stop = try send("Stop", ["response_text": "done", "finish_reason": "completed"], 5)
    check(start?.phase == .running && first?.phase == .approval && partial?.phase == .approval &&
          resumed?.phase == .running && stop?.phase == .completed && stop?.message == "done",
          "Code permission IDs are independent of the tool, rejection does not fail the turn")
    var primary = HookSessions()
    if let event = try pulse("Stop", ["response_text": "done", "session_title": "old"]), var renamed = stop {
        primary.receive([event], now: now)
        renamed.title = "renamed"
        let visible = primary.project([renamed], provider: .kimi, now: now, reliable: true)
        check(visible.first?.title == "renamed", "Code state title supersedes obsolete Stop title")
        let archived = primary.project([], provider: .kimi, now: now.addingTimeInterval(6), reliable: true)
        check(archived.isEmpty, "Code archive withdraws a previously joined hook")
    } else { check(false, "Code title fixture") }
    let correction = try send("PermissionRequest", ["id": "approval-c"], 6)
    let failure = try send("StopFailure", [:], 7)
    var fromBlue = HookSessions()
    if let done = try pulse("Stop", ["response_text": "done"]),
       let failed = try pulse("StopFailure", after: 1) {
        fromBlue.receive([done, failed], now: now.addingTimeInterval(1))
        check(fromBlue.project([], provider: .kimi, now: now.addingTimeInterval(1), reliable: false).first?.phase == .failed,
              "Code identified failure can correct completion")
    } else { check(false, "Code completion fixture") }
    check(correction?.phase == .approval && failure?.phase == .failed, "Code confirmed late corrections")
    var wire = KimiWire()
    wire.consume(Data(#"{"type":"turn.prompt","turnId":0,"input":"prompt","origin":{"clientMetadata":[{"kimi_code_composer":{"version":1}}]}}"#.utf8))
    wire.consume(Data(#"{"type":"turn.ended","turnId":0,"reason":"failed","error":{"code":"provider.api_error","message":"sensitive"}}"#.utf8))
    let error = wire.session(id: id, state: [:], modified: now, now: now)
    check(error?.client == .desktop && error?.phase == .failed && error?.message.contains("请求失败") == true &&
          error?.message.contains("sensitive") == false, "Code failed turns have a safe explanation")
}
