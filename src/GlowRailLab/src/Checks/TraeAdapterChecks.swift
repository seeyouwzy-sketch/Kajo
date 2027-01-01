import Foundation

func verifyTraeAdapter(_ check: (Bool, String) -> Void) {
    verifyTraeRegressions(check)
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    lazy var adapter = TraeAdapter(home: root, now: { time })
    func write(_ path: String, _ content: String) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
    }
    func detail(_ id: String, _ url: String? = nil, provider: AgentProvider = .trae) -> LiveDetail {
        LiveDetail(provider: provider, nativeID: id, phase: .unknown, client: .desktop,
                   message: "", turnID: nil, read: .unknown, targetURL: url)
    }
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        check(try adapter.snapshot().isEmpty, "TRAE empty home")
        let cn = ".trae-cn/hooks/events.jsonl"
        try write(cn, #"{"kindV2":"pending","idV2":"test"}"#)
        check(try adapter.snapshot().isEmpty && adapter.snapshotIssue == .partial, "TRAE unreadable log format reported")
        var log = "broken\n[]\n{}\n"
        var tick = 1_799_999_900
        func step(_ event: String, _ phase: AgentPhase, _ fields: [String: Any] = [:]) throws {
            tick += 1
            var object = fields
            object["session_id"] = "same"
            object["hook_event_name"] = event
            object["timestamp"] = tick
            log += String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
            try write(cn, log + "{")
            let rows = try adapter.snapshot()
            check(rows.count == 1 && rows.first?.phase == phase, "TRAE \(event) -> \(phase.rawValue)")
        }
        try step("SessionStart", .unknown, ["title": "placeholder"])
        try step("UserPromptSubmit", .running, ["prompt": "first", "cwd": "/fallback",
                                                  "workspace_roots": ["/fixture"], "turn_id": "one"])
        let inputOnly = try adapter.snapshot().first
        check(inputOnly?.prompt == "first" && inputOnly?.message == "" && inputOnly?.row(now: time).live?.activity == .processing,
              "TRAE input is not a reply")
        try step("PreToolUse", .running, ["tool_name": "Read", "message": "raw tool details"])
        let reading = try adapter.snapshot().first
        check(reading?.message == "" && reading?.row(now: time).live?.activity == .reading, "TRAE safe tool description")
        try step("PermissionRequest", .approval)
        try step("PermissionResponse", .running)
        try step("Notification", .approval, ["notification_type": "permission_prompt"])
        try step("PostToolUse", .running)
        try step("Notification", .question, ["notification_type": "question"])
        try step("UserPromptAnswer", .running)
        try step("PreToolUse", .question, ["tool_name": "AskUserQuestion"])
        try step("UserPromptAnswer", .running)
        try step("Stop", .completed, ["last_assistant_message": "done"])
        try step("SessionEnd", .completed)
        let result = try adapter.snapshot().first
        check(result?.message == "done" && result?.title == "first" && result?.turnID == "one" &&
              result?.cwd == "/fixture" && result?.read == .unknown, "TRAE metadata and final reply")
        try step("UserPromptSubmit", .running, ["prompt": "second"])
        try step("Stop", .failed, ["status": "failed", "message": "failed"])
        let second = try adapter.snapshot().first
        let past = try historyFixture(adapter, second)
        check(past.fragments && past.turns.count == 3 && past.matches("done").first?.question == nil &&
              past.matches("first").first?.reply == "" && past.matches("raw tool").isEmpty && past.matches("failed").isEmpty,
              "TRAE only retained prompts and explicit assistant fragments, no guessed pairs")
        check(second?.title == "first" && second?.prompt == "second", "TRAE stable name and current question")
        try step("SessionEnd", .failed)
        try step("UserPromptSubmit", .running)
        try step("Stop", .interrupted, ["stop_reason": "cancelled"])
        try step("UserPromptSubmit", .running)
        try step("SessionEnd", .interrupted)
        try step("UserPromptSubmit", .running)
        try write(".trae/hooks/events.jsonl", """
        {"session_id":"same","hook_event_name":"Stop","timestamp":1799999999,"message":"ok"}
        {"session_id":"same","hook_event_name":"UserPromptSubmit","prompt":"global","timestamp":1799999901}
        {"session_id":"other","source":"claude","hook_event_name":"Stop"}
        {"session_id":"bad","hook_event_name":"Stop","time":"invalid"}
        """)
        let dual = try adapter.snapshot()
        check(dual.first?.quotaTurns.isEmpty == true && (dual.last?.quotaTurns.count ?? 0) >= 2,
              "only TRAE China submissions count towards the credit pool")
        check(dual.map(\.id) == ["trae:same", "trae-cn:same"] && dual.map(\.title) == ["global", "first"] &&
              dual.first?.phase == .completed && dual.last?.turnID == nil, "TRAE editions, chronology and first prompt")
        time.addTimeInterval(1800)
        check(try adapter.snapshot().last?.phase == .unknown, "TRAE stale running expires without file change")
        time.addTimeInterval(-1800)
        let support = "Library/Application Support/"
        let inbox = support + "app.agenthud.mac/hooks/inbox/"
        func hud(_ digit: String, _ event: String) throws {
            try write(inbox + String(repeating: digit, count: 64) + ".json", event)
        }
        try hud("a", #"{"source":"trae-cn","sessionId":"trae-cn:h","atMs":1799999997000,"kind":"session-observation","data":{"state":"running","workspace":"/hud","title":"hud","turnId":"h"}}"#)
        try hud("b", #"{"source":"trae-cn","sessionId":"trae-cn:h","atMs":1799999998000,"kind":"attention","data":{"message":"wait"}}"#)
        try hud("c", #"{"source":"other","sessionId":"other","atMs":1799999999000,"kind":"completion","data":{}}"#)
        let waiting = try adapter.snapshot()
        let hudRow = waiting.first { $0.id == "trae-cn:h" }
        check(waiting.count == 3 && hudRow?.phase == .approval && hudRow?.message == "wait" &&
              hudRow?.title == "hud" && hudRow?.cwd == "/hud", "TRAE HUD source and attention")
        time.addTimeInterval(1800)
        check(try adapter.snapshot().first { $0.id == "trae-cn:h" }?.phase == .unknown, "TRAE expired attention")
        time.addTimeInterval(-1800)
        try hud("d", #"{"source":"trae-cn","sessionId":"trae-cn:h","atMs":1800000000000,"kind":"completion","data":{}}"#)
        check(try adapter.snapshot().first?.phase == .completed, "TRAE HUD completion")
        try write(support + "Kajo/hooks/events.jsonl", """
        {"agent":{"id":"trae"},"session_id":"trae:s","type":"session.turn.started","time":"2027-01-15T07:59:50.000Z","prompt":"standard","event_id":"1"}
        {"agent":{"id":"trae"},"native_session_id":"s","type":"session.turn.failed","time":"2027-01-15T07:59:51Z","event_id":"2"}
        {"agent":{"id":"trae"},"session_id":"trae:s","type":"session.turn.started","timestamp":1799999999,"event_id":"1"}
        {"session_id":"anonymous","type":"session.turn.completed"}
        """)
        let standard = try adapter.snapshot()
        check(standard.count == 4 && standard.first { $0.id == "trae:s" }?.phase == .failed,
              "TRAE standard events, deduplication and source isolation")
        try write(support + "TRAE SOLO CN/hooks/events.jsonl", #"{"session_id":"solo","event":"Stop","timestamp":1799999999}"#)
        check(try adapter.snapshot().contains { $0.id == "trae-cn:solo" }, "TRAE SOLO CN discovery")
        let idleStart = #"{"session_id":"hint","hook_event_name":"UserPromptSubmit","turn_id":"one","timestamp":1799999900}"#
        let idle = #"{"session_id":"hint","hook_event_name":"Notification","notification_type":"idle_prompt","message":"notice","turn_id":"one","timestamp":1799999902}"#
        let pending = #"{"session_id":"hint","hook_event_name":"PermissionRequest","turn_id":"one","tool_use_id":"a","timestamp":1799999901}"#
        let stop = #"{"session_id":"hint","hook_event_name":"Stop","turn_id":"one","last_assistant_message":"real","timestamp":1799999903}"#
        func readIdle(_ lines:[String]) throws -> AgentSession? {
            try write(cn,lines.joined(separator:"\n")+"\n")
            return try adapter.snapshot().first {$0.id=="trae-cn:hint"}
        }
        let hint=try readIdle([idleStart,idle])
        check(hint?.phase == .completed && hint?.message.isEmpty == true,"TRAE CN idle is a completion hint, not a question")
        check(try readIdle([idleStart,pending,idle])?.phase == .approval,"idle cannot dismiss pending approval")
        check(try readIdle([idleStart,idle,stop])?.message=="real","real Stop enriches idle hint")
        check(try readIdle([idleStart,idle.replacingOccurrences(of:"one",with:"other")])?.phase == .running,
              "late idle from another turn")
        check(try readIdle([idleStart,#"{"session_id":"hint","hook_event_name":"Notification"}"#,stop])==nil,
              "incompatible notification discards batch")
        check(try readIdle([idleStart,stop])?.phase == .completed,"TRAE recovers on valid replacement")
        try fm.removeItem(at: root.appendingPathComponent(cn))
        try fm.createSymbolicLink(at: root.appendingPathComponent(cn),
                                  withDestinationURL: root.appendingPathComponent(".trae/hooks/events.jsonl"))
        check(try !adapter.snapshot().contains { $0.id == "trae-cn:same" }, "TRAE invalidates removed log and rejects symlink")
    } catch { check(false, "TRAE temporary fixture") }

    let cnApp = URL(fileURLWithPath: "/Applications/Trae CN.app")
    check(TraeEdition.china.accepts(cnApp, identifier: "cn.trae.app") &&
          !TraeEdition.china.accepts(cnApp, identifier: "com.trae.app") &&
          !TraeEdition.china.accepts(root.appendingPathComponent("Trae CN.app"), identifier: "cn.trae.app") &&
          TraeEdition.destination(detail("trae-cn:h")) == .china &&
          TraeEdition.destination(detail("trae:h")) == .international, "TRAE app allowlist")
    for invalid in [detail("trae:../a"), detail("trae:"), detail("other:1"), detail("trae:x", "file:///"),
                    detail("trae:x", provider: .codex)] {
        var opened: Bool?
        adapter.open(invalid) { opened = $0 }
        check(opened == false, "TRAE reject invalid activation")
    }
}

// Replay from disk through the public adapter, including the real rail projection.
private func verifyTraeRegressions(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let log = root.appendingPathComponent(".trae/hooks/events.jsonl")
    let inbox = root.appendingPathComponent("Library/Application Support/app.agenthud.mac/hooks/inbox")
    var failures = [String]()
    func expect(_ passed: Bool, _ label: String) {
        if !passed { failures.append(label) }
    }
    let base = 1_800_000_000
    var now = Date(timeIntervalSince1970: Double(base))
    func projected(_ item: AgentSession?, _ phase: AgentPhase, _ state: Int) -> Bool {
        guard let item, item.phase == phase else { return false }
        let row = item.row(now: now)
        let grid = DotGrid([row])
        let running = phase == .running
        return row.live?.phase == phase && row.live?.nativeID == item.id &&
            row.live?.turnID == item.turnID && row.dir == item.cwd && row.s == state &&
            row.urgent == (state < 4) && grid.unread == 0 && grid.blue == 0 &&
            grid.running == (running ? 1 : 0) && grid.green == grid.running &&
            grid.slots[row.id] == (running ? DotGrid.Slot(.running, 0) : nil)
    }
    do {
        try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let adapter = TraeAdapter(home: root, now: { now })
        func replay(_ body: String) throws -> [AgentSession] {
            try Data(body.utf8).write(to: log, options: .atomic)
            try fm.setAttributes([.modificationDate: now], ofItemAtPath: log.path)
            return try adapter.snapshot()
        }
        func hud(_ digit: String, _ session: String, _ event: String, _ age: Int, _ data: String = "{}") throws {
            let file = inbox.appendingPathComponent(String(repeating: digit, count: 64) + ".json")
            let json = #"{"source":"trae","sessionId":"trae:\#(session)","atMs":\#((base-age)*1000),"kind":"\#(event)","data":\#(data)}"#
            try Data(json.utf8).write(to: file, options: .atomic)
        }

        // P1-01: late events cannot switch identity, including an ambiguous unkeyed stop.
        let turns = """
        {"session_id":"s","type":"session.turn.started","turn_id":"A","timestamp":1799999990}
        {"session_id":"s","type":"session.turn.started","turn_id":"B","timestamp":1799999991,"cwd":"/b"}
        """
        let late = try replay(turns + """

        {"session_id":"s","type":"session.turn.completed","turn_id":"A","timestamp":1799999992,"cwd":"/old"}
        """).first
        expect(projected(late, .running, 6) && late?.turnID == "B" && late?.cwd == "/b", "P1-01 delayed A")
        let ambiguous = try replay(turns + "\n" + #"{"session_id":"s","event":"Stop","timestamp":1799999993}"#).first
        expect(projected(ambiguous, .running, 6) && ambiguous?.turnID == "B", "P1-01 ambiguous stop")

        let matching = try replay(turns + """

        {"session_id":"s","type":"session.turn.failed","turn_id":"B","timestamp":1799999994,"message":"failure"}
        {"session_id":"s","type":"session.turn.interrupted","turn_id":"A","timestamp":1799999995}
        """).first
        expect(projected(matching, .failed, 3) && matching?.turnID == "B", "P1-01 keep B outcome")

        // P1-02: requests have separate lifetimes and cleanup is not a heartbeat.
        let requests = """
        {"session_id":"s","type":"session.turn.started","turn_id":"A","timestamp":1799999990}
        {"session_id":"s","type":"session.request.opened","request_id":"R1","kind":"permission","timestamp":1799999991}
        {"session_id":"s","type":"session.request.opened","request_id":"R2","kind":"question","message":"ask","timestamp":1799999992}
        """
        let close1 = #"{"session_id":"s","type":"session.request.closed","request_id":"R1","timestamp":1799999995}"#
        let close2 = #"{"session_id":"s","type":"session.request.closed","request_id":"R2","timestamp":1799999996}"#
        let pending = try replay([requests, close1].joined(separator: "\n")).first
        expect(projected(pending, .question, 2) && pending?.message == "ask", "P1-02 retain R2")
        expect(try projected(replay([requests, close2].joined(separator: "\n")).first, .approval, 0), "P1-02 retain R1")
        expect(try projected(replay([requests, close1, close2].joined(separator: "\n")).first, .running, 6), "P1-02 all closed")
        let done = #"{"session_id":"s","type":"session.turn.completed","turn_id":"A","message":"ok","timestamp":1799999994}"#
        let cleanup = try replay([requests, done, close1, close2].joined(separator: "\n")).first
        expect(projected(cleanup, .completed, 8) && cleanup?.message == "ok", "P1-02 cleanup after completion")

        for (outcome, phase, state) in [("failed", AgentPhase.failed, 3), ("interrupted", .interrupted, 8)] {
            let terminal = done.replacingOccurrences(of: "completed", with: outcome)
            let item = try replay([requests, terminal, close2].joined(separator: "\n")).first
            expect(projected(item, phase, state), "P1-02 cleanup after " + outcome)
        }
        let unknownClose = try replay(requests + """

        {"session_id":"s","type":"session.request.closed","request_id":"other","timestamp":1799999996,"cwd":"/bad"}
        """).first
        expect(projected(unknownClose, .question, 2) && unknownClose?.cwd == "", "P2-03 unknown close")
        let answered = try replay("""
        {"session_id":"s","event":"PermissionRequest","request_id":"R","timestamp":1799999994}
        {"session_id":"s","event":"PermissionResponse","request_id":"R","timestamp":1799999995}
        """).first
        expect(projected(answered, .running, 6), "P1-02 keyed native response")

        let partial = try replay("""
        {"session_id":"s","type":"session.request.opened","request_id":"old","kind":"permission","timestamp":1799998200}
        {"session_id":"s","type":"session.request.opened","request_id":"new","kind":"question","timestamp":1799999990}
        {"session_id":"s","type":"session.request.closed","request_id":"new","timestamp":1799999999}
        """).first
        expect(projected(partial, .unknown, 8), "P1-02 partial cleanup cannot refresh expired wait")

        // P1-03: cached snapshots must expire at the actual boundaries.
        let heartbeat = """
        {"session_id":"s","event":"UserPromptSubmit","timestamp":1800000000}
        {"session_id":"w","event":"PermissionRequest","timestamp":1800000000}
        {"session_id":"q","event":"PreToolUse","tool_name":"AskUserQuestion","timestamp":1800000000}
        """
        _ = try replay(heartbeat)
        for age in [119, 120, 121, 1799, 1800] {
            now = Date(timeIntervalSince1970: Double(base + age))
            let rows = try adapter.snapshot()
            let grid = DotGrid(rows.map { $0.row(now: now) })
            expect(projected(rows.first { $0.id == "trae:s" }, age < 120 ? .running : .unknown, age < 120 ? 6 : 8) &&
                   projected(rows.first { $0.id == "trae:w" }, age < 1800 ? .approval : .unknown, age < 1800 ? 0 : 8) &&
                   projected(rows.first { $0.id == "trae:q" }, age < 1800 ? .question : .unknown, age < 1800 ? 2 : 8) &&
                   grid.green == (age < 120 ? 1 : 0), "P1-03 age \(age)")
        }
        now = Date(timeIntervalSince1970: Double(base))

        // P1-04: a filesystem timestamp never supplies activity evidence.
        let missing = #"{"session_id":"s","event":"UserPromptSubmit","prompt":"early"}"#
        let mixed = try replay(missing + "\n" + #"{"session_id":"s","event":"Stop","timestamp":1799999995}"#).first
        expect(projected(mixed, .completed, 8) && mixed?.title == "early", "P1-04 mixed time")
        let undated = try replay(missing).first
        now.addTimeInterval(3600)
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: log.path)
        let touched = try adapter.snapshot().first
        expect(projected(undated, .unknown, 8) && projected(touched, .unknown, 8) &&
               touched?.updated == undated?.updated, "P1-04 touch")
        now = Date(timeIntervalSince1970: Double(base))

        let timedCopy = try replay("""
        {"session_id":"s","type":"session.turn.started","event_id":"start","prompt":"first"}
        {"session_id":"s","type":"session.turn.started","event_id":"start","prompt":"first","timestamp":1799999999}
        """).first
        expect(projected(timedCopy, .running, 6), "P1-04 prefer timed duplicate")
        let noLabel = try replay(#"{"session_id":"s","event":"UserPromptSubmit"}"#).first
        expect(projected(noLabel, .unknown, 8), "P1-04 no time or label")

        // P2-01: only transport IDs carry a removable source prefix.
        let native = try replay("""
        {"native_session_id":"x","type":"session.turn.started","timestamp":1799999990}
        {"native_session_id":"trae:x","type":"session.turn.started","timestamp":1799999991}
        """)
        expect(native.count == 2 && DotGrid(native.map { $0.row(now: now) }).green == 2, "P2-01 distinct native IDs")
        let ids = try replay("""
        {"native_session_id":"x","type":"session.turn.started","timestamp":1799999990}
        {"native_session_id":"trae:x","type":"session.turn.started","timestamp":1799999991}
        {"session_id":"trae:trae:x","type":"session.turn.completed","timestamp":1799999992}
        """)
        expect(ids.map(\.id) == ["trae:trae:x", "trae:x"] && projected(ids.first, .completed, 8) &&
               projected(ids.last, .running, 6), "P2-01 native prefix")
        let raw = try replay("""
        {"session_id":"x","hook_event_name":"UserPromptSubmit","timestamp":1799999990}
        {"session_id":"trae:x","hook_event_name":"Stop","timestamp":1799999991}
        """)
        expect(raw.count == 2 && DotGrid(raw.map { $0.row(now: now) }).green == 1, "P2-01 raw IDs")

        // P2-03: an ignored end cannot change metadata or end time.
        let ignored = try replay("""
        {"session_id":"s","event":"Stop","timestamp":1799999990,"cwd":"/good","message":"done"}
        {"session_id":"s","event":"SessionEnd","timestamp":1799999999,"cwd":"/bad","title":"bad"}
        """).first
        expect(projected(ignored, .completed, 8) && ignored?.cwd == "/good" && ignored?.title == "" &&
               ignored?.updated.timeIntervalSince1970 == 1799999990 && ignored?.message == "done", "P2-03 ignored metadata")

        // P1-R01: both transports use stop-{event milliseconds}, not a real identity.
        let standardStart = #"{"session_id":"std","type":"session.turn.started","turn_id":"std","timestamp":1799999990}"#
        let standardStop = #"{"session_id":"std","type":"session.turn.completed","turn_id":"stop-1799999997000","time":"2027-01-15T07:59:57.000Z","message":"ok"}"#
        let standardDone = try replay([standardStart, standardStop].joined(separator: "\n")).first
        expect(projected(standardDone, .completed, 8) && standardDone?.message == "ok" &&
               standardDone?.updated.timeIntervalSince1970 == 1799999997, "P1-R01 standard synthetic stop")
        let mismatched = standardStop.replacingOccurrences(of: "stop-1799999997000", with: "stop-1799999996000")
        expect(try projected(replay([standardStart, mismatched].joined(separator: "\n")).first, .running, 6),
               "P1-R01 mismatched stop timestamp")

        let fractional = standardStop.replacingOccurrences(of: "57.000Z", with: "57.123Z")
            .replacingOccurrences(of: "stop-1799999997000", with: "stop-1799999997123")
        let fractionalDone = try replay([standardStart, fractional].joined(separator: "\n")).first
        expect(projected(fractionalDone, .completed, 8) && fractionalDone?.turnID == "std",
               "P1-R01 fractional time")
        let secondStart = standardStart.replacingOccurrences(of: "1799999990", with: "1799999998")
        let reordered = try replay([standardStart, secondStart, fractional].joined(separator: "\n")).first
        expect(projected(reordered, .running, 6) && reordered?.started?.timeIntervalSince1970 == 1799999998,
               "P1-R03 late synthetic outcome precedes next start")

        // P1-R02: selected subscriptions may deliver only outcomes or only activity.
        let onlyEnds = try replay("""
        {"session_id":"s","type":"session.turn.completed","turn_id":"A","timestamp":1799999900,"message":"old"}
        {"session_id":"s","type":"session.turn.completed","turn_id":"B","timestamp":1799999999,"message":"new"}
        """).first
        expect(projected(onlyEnds, .completed, 8) && onlyEnds?.turnID == "B" && onlyEnds?.message == "new" &&
               onlyEnds?.updated.timeIntervalSince1970 == 1799999999, "P1-R02 completion only")
        let repeated = try replay("""
        {"session_id":"s","type":"session.turn.completed","timestamp":1799999900,"message":"old"}
        {"session_id":"s","type":"session.turn.completed","timestamp":1799999999,"message":"new"}
        """).first
        expect(projected(repeated, .completed, 8) && repeated?.message == "new", "P1-R02 anonymous outcomes")
        let activity = try replay("""
        {"session_id":"s","event":"Stop","timestamp":1799999100}
        {"session_id":"s","event":"PostToolUse","timestamp":1799999999}
        """).first
        expect(projected(activity, .running, 6) && activity?.started?.timeIntervalSince1970 == 1799999999,
               "P1-R02 later tool heartbeat")

        // P1-R03: the same native token may identify consecutive time intervals.
        let reuse = try replay("""
        {"session_id":"reuse","type":"session.turn.started","turn_id":"reuse","timestamp":1799999900}
        {"session_id":"reuse","event":"Stop","timestamp":1799999990}
        {"session_id":"reuse","type":"session.turn.started","turn_id":"reuse","timestamp":1799999999}
        {"session_id":"reuse","type":"session.turn.completed","turn_id":"reuse","timestamp":1799999990}
        """).first
        expect(projected(reuse, .running, 6) && reuse?.turnID == "reuse" &&
               reuse?.started?.timeIntervalSince1970 == 1799999999 && reuse?.updated == reuse?.started,
               "P1-R03 reuse after end")
        let aba = try replay(turns + """

        {"session_id":"s","type":"session.turn.completed","turn_id":"B","timestamp":1799999994}
        {"session_id":"s","type":"session.turn.started","turn_id":"A","timestamp":1799999998}
        {"session_id":"s","type":"session.turn.failed","turn_id":"B","timestamp":1799999999}
        """).first
        expect(projected(aba, .running, 6) && aba?.turnID == "A", "P1-R03 explicit reuse after B")

        // P2-R04: standard close only removes a request, regardless of reason.
        for reason in ["cleared", "disconnected", "answered"] {
            for age in [119, 120, 600] {
                let closed = try replay("""
                {"session_id":"s","type":"session.turn.started","timestamp":\(base-age)}
                {"session_id":"s","type":"session.request.opened","request_id":"R","kind":"permission","timestamp":\(base-age+100)}
                {"session_id":"s","type":"session.request.closed","request_id":"R","reason":"\(reason)","timestamp":1799999999,"cwd":"/bad"}
                """).first
                expect(projected(closed, age < 120 ? .running : .unknown, age < 120 ? 6 : 8) &&
                       closed?.updated.timeIntervalSince1970 == Double(base-age) && closed?.cwd == "",
                       "P2-R04 \(reason) heartbeat \(age)")
            }
        }
        let noBeat = try replay("""
        {"session_id":"s","type":"session.request.opened","request_id":"R","kind":"question","timestamp":1799999990}
        {"session_id":"s","type":"session.request.closed","request_id":"R","timestamp":1799999999}
        """).first
        expect(projected(noBeat, .unknown, 8), "P2-R04 no heartbeat")

        let duringWait = try replay("""
        {"session_id":"s","type":"session.turn.started","timestamp":1799999400}
        {"session_id":"s","type":"session.request.opened","request_id":"R","timestamp":1799999500}
        {"session_id":"s","event":"PostToolUse","timestamp":1799999881,"tool_name":"Read"}
        {"session_id":"s","type":"session.request.closed","request_id":"R","timestamp":1799999999}
        """).first
        expect(projected(duringWait, .running, 6) && duringWait?.message == "" && duringWait?.activity == nil &&
               duringWait?.updated.timeIntervalSince1970 == 1799999881, "P2-R04 preserve latest tool heartbeat")
        now.addTimeInterval(1)
        expect(try projected(adapter.snapshot().first, .unknown, 8), "P2-R04 close cannot extend heartbeat")
        now.addTimeInterval(-1)

        // P1-R05: a start may be reported by session ID and by the eventual Stop ID.
        let bothStarts = [
            #"{"session_id":"bothstarts","type":"session.turn.started","turn_id":"bothstarts","time":"2027-01-15T07:59:40.000Z"}"#,
            #"{"session_id":"bothstarts","type":"session.turn.started","turn_id":"stop-1799999990000","time":"2027-01-15T07:59:40.000Z"}"#,
            #"{"session_id":"bothstarts","type":"session.turn.completed","turn_id":"stop-1799999990000","time":"2027-01-15T07:59:50.000Z","message":"final reply"}"#
        ]
        let startOrders = [[0,1,2], [1,0,2], [0,2,1], [1,2,0], [2,0,1], [2,1,0]]
        for order in startOrders {
            let items = try replay(order.map { bothStarts[$0] }.joined(separator: "\n"))
            let item = items.first
            expect(items.count == 1 && projected(item, .completed, 8) && item?.message == "final reply" &&
                   item?.updated.timeIntervalSince1970 == 1799999990 && item?.turnID == "bothstarts" &&
                   DotGrid(items.map { $0.row(now: now) }).green == 0, "P1-R05 permutation \(order)")
        }
        let reverseNames = try replay(bothStarts.joined(separator: "\n")
            .replacingOccurrences(of: "bothstarts", with: "z-last")).first
        expect(projected(reverseNames, .completed, 8) && reverseNames?.turnID == "z-last", "P1-R05 token sort order")
        let laterStart = #"{"session_id":"bothstarts","type":"session.turn.started","turn_id":"B","timestamp":1799999985}"#
        let overlap = try replay([bothStarts[0], bothStarts[1], laterStart, bothStarts[2]].joined(separator: "\n")).first
        expect(projected(overlap, .running, 6) && overlap?.turnID == "B", "P1-R05 displaced synthetic stop")
        let wrongEnd = bothStarts[2].replacingOccurrences(of: "50.000Z", with: "51.000Z")
        let invalid = try replay([bothStarts[0], bothStarts[1], wrongEnd].joined(separator: "\n")).first
        expect(projected(invalid, .running, 6), "P1-R05 invalid alias timestamp")

        let earlier = #"{"session_id":"bothstarts","type":"session.turn.started","turn_id":"A","timestamp":1799999975}"#
        let bound = try replay(([earlier] + bothStarts).joined(separator: "\n")).first
        expect(projected(bound, .completed, 8) && bound?.turnID == "bothstarts", "P1-R05 explicit alias during overlap")
        let unbound = try replay([earlier, bothStarts[0], bothStarts[2]].joined(separator: "\n")).first
        expect(projected(unbound, .running, 6) && unbound?.turnID == "bothstarts", "P1-R05 unbound stop during overlap")

        // A stale synthetic ID cannot replace an already accepted outcome.
        let validEnd = #"{"session_id":"bothstarts","type":"session.turn.completed","turn_id":"stop-1799999990000","time":"2027-01-15T07:59:50.000Z","message":"correct","cwd":"/good"}"#
        let staleEnd = #"{"session_id":"bothstarts","type":"session.turn.completed","turn_id":"stop-1799999990000","time":"2027-01-15T07:59:51.000Z","message":"wrong","cwd":"/bad"}"#
        let events = [bothStarts[0], bothStarts[1], validEnd, staleEnd]
        for order in startOrders {
            for index in 0...3 {
                var permutation = order
                permutation.insert(3, at: index)
                let items = try replay(permutation.map { events[$0] }.joined(separator: "\n"))
                let item = items.first
                expect(items.count == 1 && projected(item, .completed, 8) && item?.turnID == "bothstarts" &&
                       item?.message == "correct" && item?.cwd == "/good" &&
                       item?.updated.timeIntervalSince1970 == 1799999990, "P1-R05 stale Stop \(permutation)")
            }
        }
        let nextEnd = staleEnd.replacingOccurrences(of: "stop-1799999990000", with: "stop-1799999991000")
        let next = try replay([validEnd, nextEnd].joined(separator: "\n")).first
        expect(projected(next, .completed, 8) && next?.turnID == "stop-1799999991000" &&
               next?.updated.timeIntervalSince1970 == 1799999991, "P1-R02 valid later synthetic Stop")
        let noStart = try replay([validEnd, staleEnd].joined(separator: "\n")).first
        expect(noStart?.message == "correct" && noStart?.cwd == "/good", "P1-R05 stale Stop without starts")

        // P1-05: reverse the filenames while keeping the same millisecond.
        let observation = #"{"state":"running","turnId":"t","title":"title"}"#
        let completion = #"{"turnId":"t","message":"done"}"#
        try hud("a", "one", "session-observation", 1, observation)
        try hud("b", "one", "completion", 1, completion)
        try hud("c", "two", "completion", 1, completion)
        try hud("d", "two", "session-observation", 1, observation)
        let equal = try replay("")
        expect(equal.count == 2 && equal.allSatisfy { projected($0, .completed, 8) && $0.title == "title" } &&
               DotGrid(equal.map { $0.row(now: now) }).green == 0, "P1-05 equal time")

        // The real HUD Stop carries a generated stop-{milliseconds}, not a native turn.
        try hud("5", "three", "session-observation", 4, #"{"state":"running","turnId":"three"}"#)
        try hud("6", "three", "completion", 3, #"{"turnId":"stop-1799999997000"}"#)
        expect(try projected(adapter.snapshot().first { $0.id == "trae:three" }, .completed, 8), "P1-01 synthetic HUD stop")

        // P2-02: HUD attention is an overlay, not standalone session evidence.
        try hud("e", "orphan", "attention", 1)
        try hud("f", "expired", "completion", 31 * 86400)
        try hud("0", "old", "session-observation", 30 * 86400, observation)
        try hud("1", "old", "attention", 1)
        try hud("2", "one", "attention", 0)
        try hud("3", "valid", "session-observation", 3, observation)
        try hud("4", "valid", "attention", 2)
        let filtered = try adapter.snapshot()
        expect(filtered.count == 4 && projected(filtered.first { $0.id == "trae:valid" }, .approval, 0) &&
               projected(filtered.first { $0.id == "trae:one" }, .completed, 8) &&
               filtered.map { $0.row(now: now) }.filter(\.urgent).count == 1, "P2-02 association and retention")
        now.addTimeInterval(30 * 86400)
        expect(try adapter.snapshot().isEmpty, "P2-02 cached HUD expiry")

        // Verify ask_user_question mapping, tool_use_id approval correlation, and late Stop after cancel.
        now = Date(timeIntervalSince1970: 1_800_000_000)
        let askEvents = [
            #"{"session_id":"ask1","hook_event_name":"UserPromptSubmit","turn_id":"t1","timestamp":1799999980}"#,
            #"{"session_id":"ask1","hook_event_name":"Notification","notification_type":"ask_user_question","turn_id":"t1","message":"请选择方案","timestamp":1799999985}"#
        ].joined(separator: "\n")
        let askRow = try replay(askEvents).first { $0.id == "trae:ask1" }
        expect(askRow?.phase == .question && askRow?.message == "请选择方案", "TRAE CN ask_user_question maps to question")

        let toolEvents = [
            #"{"session_id":"tool1","hook_event_name":"UserPromptSubmit","turn_id":"t1","timestamp":1799999980}"#,
            #"{"session_id":"tool1","hook_event_name":"Notification","notification_type":"permission_prompt","tool_use_id":"tool-A","turn_id":"t1","timestamp":1799999982}"#,
            #"{"session_id":"tool1","hook_event_name":"PostToolUse","tool_use_id":"tool-B","turn_id":"t1","timestamp":1799999984}"#
        ].joined(separator: "\n")
        expect(try replay(toolEvents).first { $0.id == "trae:tool1" }?.phase == .approval,
               "TRAE unrelated PostToolUse tool_use_id does not clear active approval")
        let toolResolved = toolEvents + "\n" + #"{"session_id":"tool1","hook_event_name":"PostToolUse","tool_use_id":"tool-A","turn_id":"t1","timestamp":1799999986}"#
        expect(try replay(toolResolved).first { $0.id == "trae:tool1" }?.phase == .running,
               "TRAE matching PostToolUse tool_use_id resolves active approval")

        let lateAfterCancel = [
            #"{"session_id":"ret1","hook_event_name":"UserPromptSubmit","turn_id":"t1","timestamp":1799999980}"#,
            #"{"session_id":"ret1","hook_event_name":"UserPromptSubmit","turn_id":"t2","timestamp":1799999985}"#,
            #"{"session_id":"ret1","hook_event_name":"Stop","stop_reason":"cancelled","turn_id":"t2","timestamp":1799999988}"#,
            #"{"session_id":"ret1","hook_event_name":"Stop","turn_id":"t1","timestamp":1799999992}"#
        ].joined(separator: "\n")
        expect(try replay(lateAfterCancel).first { $0.id == "trae:ret1" }?.phase == .interrupted,
               "TRAE late Stop for retired turn cannot overwrite newer cancelled turn")

        // Real-world dual-hook race: Agent HUD session-observation (turnId=sid) arrives 1ms
        // before Kajo raw UserPromptSubmit (turnId=nil), then completion + Stop arrive 7s later.
        try hud("7", "dual1", "session-observation", 10, #"{"state":"running","turnId":"dual1","title":"你好"}"#)
        try hud("8", "dual1", "completion", 3, #"{"turnId":"stop-1799999997000","message":"OK2"}"#)
        let dualRaw = [
            #"{"session_id":"dual1","hook_event_name":"UserPromptSubmit","prompt":"你好","atMs":1799999990001}"#,
            #"{"session_id":"dual1","hook_event_name":"Stop","last_assistant_message":"OK2","atMs":1799999997001}"#
        ].joined(separator: "\n")
        let dualSession = try replay(dualRaw).first { $0.id == "trae:dual1" }
        expect(dualSession?.phase == .completed && dualSession?.message == "OK2" && dualSession?.prompt == "你好",
               "TRAE dual-hook race (HUD session-observation 1ms before Kajo UserPromptSubmit) completes cleanly with message")
        let reverse = [
            #"{"session_id":"dual1","hook_event_name":"UserPromptSubmit","prompt":"第一轮问题","atMs":1799999980000}"#,
            #"{"session_id":"dual1","hook_event_name":"UserPromptSubmit","prompt":"第二轮问题","atMs":1799999989988}"#,
            #"{"session_id":"dual1","hook_event_name":"Stop","last_assistant_message":"OK2","atMs":1799999996989}"#
        ].joined(separator: "\n")
        let received = try replay(reverse).first { $0.id == "trae:dual1" }
        expect(received?.title == "第一轮问题" && received?.prompt == "第二轮问题",
               "TRAE a second delivery of the same completion keeps this turn's question")
        let unrelated = reverse + "\n" + #"{"session_id":"dual1","hook_event_name":"Stop","last_assistant_message":"Other","atMs":1799999998500}"#
        let unpaired = try replay(unrelated).first { $0.id == "trae:dual1" }
        expect(unpaired?.prompt == nil, "TRAE a later outcome without a start must not reuse an old question")
    } catch { failures.append("fixture IO") }
    check(failures.isEmpty, "TRAE regressions " + failures.joined(separator: ", "))
}
