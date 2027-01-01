import Foundation

func verifyGrokAdapter(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("kajo-grok-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let home = root.appendingPathComponent("cli")
    let ms: Int64 = 1_800_000_000_000
    var now = Date(timeIntervalSince1970: Double(ms) / 1000)
    let adapter = GrokAdapter(home: home, now: { now })
    func write(_ value: String, _ file: URL) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: file, options: .atomic)
    }
    func encode(_ row: GrokJSON) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys), as: UTF8.self)
    }
    func event(_ id: String, _ kind: String, _ delta: Int64, _ extra: GrokJSON = [:],
               prompt: String = "prompt", eventID: String? = nil, method: String = "session/update") throws -> String {
        var update = extra
        update["sessionUpdate"] = kind
        let meta: GrokJSON = ["agentTimestampMs": ms + delta, "eventId": eventID ?? "e\(delta)",
                              "promptId": prompt, "turnStartMs": ms + delta - 10]
        return try encode(["method": method, "params": ["sessionId": id, "_meta": meta, "update": update] as GrokJSON])
    }
    func updates(_ name: String) -> URL {
        home.appendingPathComponent("sessions/%2Fw%2Fgrok/\(name)/updates.jsonl")
    }
    func find(_ id: String) throws -> AgentSession? { try adapter.snapshot().first { $0.id == id } }
    do {
        check(GrokAdapter().provider == .grok, "grok provider registered")
        check(try adapter.snapshot().isEmpty, "grok absent")
        try fm.createDirectory(at: home.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        check(try adapter.snapshot().isEmpty, "grok empty directories")

        let main = updates("alpha")
        let summary = main.deletingLastPathComponent().appendingPathComponent("summary.json")
        try write(#"{"generated_title":"Generated","title":"Pinned","session_summary":"Short","unread":true}"#, summary)
        let chunk = try event("alpha", "agent_message_chunk", -3000, ["content": ["type": "text", "text": "Hello "]])
        let lines = try [
            event("alpha", "user_message_chunk", -5000, ["content": "check layout"]),
            "{broken", chunk, chunk,
            event("alpha", "agent_message_chunk", -2500, ["content": ["text": "world"]]),
            event("alpha", "agent_thought_chunk", -2300, ["content": "hidden"]),
            event("alpha", "turn_completed", -2000, ["prompt_id": "prompt", "stop_reason": "end_turn"],
                  method: "_x.ai/session/update")
        ]
        try write(lines.joined(separator: "\n") + "\n{", main)
        try write(try event("alpha", "user_message_chunk", -10000), updates("duplicate"))
        let log = home.appendingPathComponent("logs/2026/unified.jsonl")
        func inference(_ id: String, _ delta: Int64) throws -> String {
            try encode(["msg": "shell.turn.inference_done", "ts": ms + delta, "sid": id,
                        "ctx": ["prompt_tokens": 5, "completion_tokens": 1, "cached_prompt_tokens": 2]])
        }
        try write(try [inference("alpha", -1000), inference("log-only-123", -9000),
                       inference("archived", -1), "{", #"{"msg":"model changed","sid":"ignore"}"#].joined(separator: "\n"), log)
        let cases: [(String, String, String, AgentPhase)] = [
            ("live", "user_message_chunk", "", .running), ("permission", "request_permission", "", .approval),
            ("ask", "ask_user_question", "", .question), ("error", "turn_completed", "error", .failed),
            ("cancel", "turn_completed", "cancelled", .interrupted), ("other", "turn_completed", "other", .unknown)
        ]
        for (id, kind, reason, _) in cases {
            try write(try event(id, kind, -6000, ["stop_reason": reason]), updates(id))
        }
        try write(try event("stale", "user_message_chunk", -901000), updates("stale"))
        try write(try event("child", "user_message_chunk", -10, ["parentSessionId": "alpha"]), updates("child"))
        try write(try event("archived", "user_message_chunk", -10), updates("archived"))
        try write(#"{"archived":true}"#, updates("archived").deletingLastPathComponent().appendingPathComponent("summary.json"))
        try write(try event("../escape", "user_message_chunk", -5), updates("bad"))
        let outside = root.appendingPathComponent("outside/updates.jsonl")
        try write(try event("escape", "user_message_chunk", -5), outside)
        let link = updates("link")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try fm.createSymbolicLink(at: home.appendingPathComponent("sessions/redirect"), withDestinationURL: outside.deletingLastPathComponent())
        let cli = try adapter.snapshot()
        check(cli.count == cases.count + 3 && cli.allSatisfy { $0.client == .cli }, "grok cli filter archives, child, invalid and linked logs")
        let alpha = cli.first
        check(alpha?.id == "alpha" && alpha?.title == "Pinned" && alpha?.prompt == "check layout" && alpha?.cwd == "/w/grok", "grok summary and encoded workspace")
        check(alpha?.message == "Hello world" && alpha?.phase == .completed && alpha?.turnID == "prompt" && alpha?.read == .unread,
              "grok visible chunks, duplicate, completion and receipt")
        check(alpha?.updated == now.addingTimeInterval(-1) && alpha?.started == now.addingTimeInterval(-5.01),
              "grok unified activity and turn start")
        for (id, _, _, phase) in cases {
            check(cli.first { $0.id == id }?.phase == phase, "grok cli \(id) phase")
        }
        check(cli.last?.id == "stale" && cli.last?.phase == .unknown, "grok stale cli")
        check(try find("log-only-123")?.title == "Grok · log-only", "grok unified-only fallback")
        check(try find("live")?.title == "Grok CLI", "Grok does not reuse a directory as a title")
        try write(#"{"title":"Rename","read":true}"#, summary)
        check(try find("alpha")?.read == .read, "grok changed summary receipt")
        try write("{", summary)
        check(try find("alpha")?.title == "check layout", "grok missing name uses the first question before the folder")
        let clipped = String(repeating: "测", count: 59) + "…"
        try write(try encode(["session_summary": String(repeating: "测", count: 65) + "\nnext"]), summary)
        check(try find("alpha")?.title == clipped, "grok first line clipped to 60 characters")
        let append = updates("live")
        try write(try event("live", "user_message_chunk", -9000) + "\n", append)
        _ = try adapter.snapshot()
        let end = try event("live", "turn_completed", -8000, ["stop_reason": "end_turn"])
        let handle = try FileHandle(forWritingTo: append)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(end.prefix(40).utf8))
        check(try find("live")?.phase == .running, "grok incomplete append")
        try handle.write(contentsOf: Data((String(end.dropFirst(40)) + "\n").utf8))
        check(try find("live")?.phase == .completed, "grok resumed append")
        try write(try event("live", "user_message_chunk", -500, prompt: "second"), append)
        check(try find("live")?.turnID == "second", "grok rotation")

        let delayed = try [
            event("live", "user_message_chunk", -9000, prompt: "first"),
            event("live", "agent_message_chunk", -8500, ["content": "old"], prompt: "first"),
            event("live", "user_message_chunk", -500, prompt: "second"),
            event("live", "turn_completed", -400, ["prompt_id": "first", "stop_reason": "end_turn"]),
            event("live", "agent_thought_chunk", -300, ["content": "hidden"], prompt: "second")
        ]
        try write(delayed.joined(separator: "\n"), append)
        try write(#"{"turnId":"first","read":true}"#, append.deletingLastPathComponent().appendingPathComponent("summary.json"))
        let second = try find("live")
        check(second?.turnID == "second" && second?.read == .unknown && second?.message == "" && second?.phase == .running,
              "grok stale completion and receipt cannot affect a later prompt")
        let fallback = updates("fallback")
        let first = #"{"method":"session/update","params":{"sessionId":"fallback","_meta":{"eventId":"event","agentTimestampMs":1799999980000},"update":{"sessionUpdate":"user_message_chunk"}}}"#
        let part = try event("fallback","agent_message_chunk",-19000,["content":"甲"],prompt:"real")
        let steps = try [
            first, part, part,
            event("fallback","assistant_message_chunk",-18999,["content":"一"],prompt:"real"),
            event("fallback","tool_call",-18998,["status":"running"],prompt:"real"),
            event("fallback","agent_thought_chunk",-18997,["content":"hidden"],prompt:"real"),
            event("fallback","agent_message_chunk",-18996,["content":"乙"],prompt:"real")
        ]
        try write(steps.joined(separator:"\n"),fallback)
        let live = try adapter.liveSnapshot().first { $0.id == "fallback" }
        check(live?.turnID == "real" && live?.replyStream?.provisionalTurnID == "event" &&
              live?.replyStream?.messages.map(\.text) == ["甲一","乙"] && live?.message == "乙",
              "Grok CLI joins chunks once, separates tool steps and preserves provisional identity")
        try write(steps.joined(separator:"\n") + "\n",fallback)
        check(try adapter.liveSnapshot().first { $0.id == "fallback" }?.replyStream == live?.replyStream,
              "Grok CLI unterminated record and rescan never duplicate an item")
        try write(String(repeating: "x", count: 2_100_000) + "\n" + first + "\n" +
                  event("fallback", "turn_completed", -15000, ["prompt_id": "real", "stop_reason": "end_turn"]), fallback)
        let renamed = try find("fallback")
        check(renamed?.turnID == "real" && renamed?.started == now.addingTimeInterval(-20) && renamed?.phase == .completed,
              "grok oversized line skipped and event rekeyed")
        try fm.removeItem(at: fallback)

        let all = try adapter.snapshot()
        let oldCLI = try historyFixture(adapter, all.first { $0.id == "alpha" })
        check(oldCLI.matches("check layout").count == 1 && oldCLI.matches("hidden").isEmpty,
              "Grok CLI searchable turns without thought or duplicate chunks")
        check(all.allSatisfy { $0.client == .cli && $0.targetURL == nil } && Set(all.map(\.id)).count == all.count,
              "Grok exposes only unique CLI sessions without desktop links")
        check(zip(all, all.dropFirst()).allSatisfy { $0.updated > $1.updated || ($0.updated == $1.updated && $0.id < $1.id) },
              "grok stable ordering")
        try fm.removeItem(at: home)
        check(try adapter.snapshot().isEmpty, "grok deleted sources evicted")

        // Collect independent failures so a broken reducer cannot mask other regressions.
        var failures = [String]()
        func expect(_ passed: Bool, _ label: String) {
            if !passed { failures.append(label) }
        }
        func transcript(_ name: String, _ lines: [String]) throws {
            try write(lines.joined(separator: "\n") + "\n", updates(name))
        }
        let done: GrokJSON = ["stop_reason": "end_turn", "unread": true]
        try transcript("turns", [
            event("turns", "user_message_chunk", -9000, prompt: "A"),
            event("turns", "turn_completed", -8000, done, prompt: "A"),
            event("turns", "user_message_chunk", -7000, prompt: "B"),
            event("turns", "agent_message_chunk", -6000, ["text": "B body"], prompt: "B"),
            event("turns", "turn_completed", -5000, done, prompt: "B"),
            event("turns", "turn_completed", -1000, ["stop_reason": "error", "read": true], prompt: "A")
        ])
        let current = try find("turns")
        expect(current?.turnID == "B" && current?.phase == .completed && current?.read == .unread &&
               current?.message == "B body" && current?.updated == now.addingTimeInterval(-5), "P1-01 retired prompt")

        // Partial transcripts can start with a sequence of completion records.
        try transcript("stops", [
            event("stops", "turn_completed", -8000, done, prompt: "A"),
            event("stops", "turn_completed", -5000, done, prompt: "B"),
            event("stops", "turn_completed", -2000, ["stop_reason": "error"], prompt: "A")
        ])
        let stops = try find("stops")
        expect(stops?.turnID == "B" && stops?.phase == .completed && stops?.read == .unread, "P1-01 completion-only history")
        try transcript("read-later", [
            event("read-later", "turn_completed", -3000, done),
            event("read-later", "read_state_update", -1000, ["read": true])
        ])
        let later = try find("read-later")
        expect(later?.phase == .completed && later?.read == .read, "P2-04 matching receipt after completion")

        try transcript("empty", [
            event("empty", "turn_completed", -5000, done),
            event("empty", "agent_message_chunk", -4000, ["content": ""]),
            event("empty", "assistant_message_chunk", -3000, ["content": ["type": "image"]]),
            event("empty", "agent_message_chunk", -2000, ["text": "   ", "read": true])
        ])
        let empty = try find("empty")
        expect(empty?.phase == .completed && empty?.read == .unread && empty?.updated == now.addingTimeInterval(-5),
               "P1-02 empty assistant")
        try transcript("tie", [
            event("tie", "user_message_chunk", -6000),
            event("tie", "agent_message_chunk", -5000, ["text": "one"], eventID: "one"),
            event("tie", "turn_completed", -5000, done, eventID: "done"),
            event("tie", "agent_message_chunk", -5000, ["text": " two"], eventID: "two")
        ])
        let tie = try find("tie")
        expect(tie?.phase == .completed && tie?.message == "one two" && tie?.read == .unread, "P1-02 independent equal-time events")

        // A retired start cannot revive A after B closes. Check this on the warm reader too.
        let next = try FileHandle(forWritingTo: updates("turns"))
        try next.seekToEnd()
        try next.write(contentsOf: Data((event("turns", "user_message_chunk", -900, prompt: "A") + "\n").utf8))
        expect(try find("turns") == current, "P1-01 late start")
        try next.close()
        let future: Int64 = 86_400_000
        try transcript("clock", [
            event("clock", "user_message_chunk", -5000),
            event("clock", "agent_message_chunk", 365 * future, ["content": "future"]),
            event("clock", "turn_completed", -3000, done)
        ])
        try write(try inference("clock", future), log)
        let cliClock = try find("clock")
        expect(cliClock?.phase == .completed && cliClock?.message == "" && cliClock?.updated == now.addingTimeInterval(-3),
               "P1-04 future CLI and unified")

        try transcript("skew", [
            event("skew", "user_message_chunk", -1000),
            event("skew", "turn_completed", 301000, done)
        ])
        for seconds in [0, 1, 0] {
            now = Date(timeIntervalSince1970: Double(ms) / 1000 + Double(seconds))
            let skew = try find("skew")
            expect(skew?.phase == (seconds == 1 ? .completed : .running), "P1-04 cached clock boundary")
            let fresh = GrokAdapter(home: home, now: { now })
            expect(try fresh.snapshot() == adapter.snapshot(), "P1-04 cold clock boundary")
        }

        let rewrite = updates("rewrite")
        let padding = String(repeating: " ", count: 131072) + "\n"
        let old = try event("old", "user_message_chunk", -7000) + "\n" + padding
        let new = try event("new", "user_message_chunk", -7000) + "\n" + padding
        try write(old, rewrite)
        let warm = GrokAdapter(home: home, now: { now })
        expect(try warm.snapshot().contains { $0.id == "old" }, "P2-01 initial read")
        let replacement = try new + event("add", "user_message_chunk", -6000) + "\n"
        let writer = try FileHandle(forWritingTo: rewrite)
        try writer.write(contentsOf: Data(replacement.utf8))
        try writer.close()
        let hot = try warm.snapshot()
        let cold = try GrokAdapter(home: home, now: { now }).snapshot()
        expect(hot == cold && Set(hot.map(\.id)).isSuperset(of: ["new", "add"]) && !hot.contains { $0.id == "old" },
               "P2-01 in-place rewrite same suffix")

        let more = try FileHandle(forWritingTo: rewrite)
        try more.seekToEnd()
        for n in 1...2 {
            let line = try event("append-\(n)", "user_message_chunk", Int64(n))
            try more.write(contentsOf: Data((line + "\n").utf8))
            expect(try warm.snapshot() == GrokAdapter(home: home, now: { now }).snapshot(), "P2-01 repeated append")
        }
        try more.seek(toOffset: 0)
        try more.write(contentsOf: Data(old.utf8))
        try more.close()
        expect(try warm.snapshot() == GrokAdapter(home: home, now: { now }).snapshot(), "P2-01 same-size rewrite")

        let adjacent = root.appendingPathComponent("adjacent")
        let siblings = adjacent.appendingPathComponent("sessions")
        let names = ["first", "middle", "last"]
        for name in names {
            try write(try event(name, "user_message_chunk", -4000), siblings.appendingPathComponent(name + "/updates.jsonl"))
        }
        let scan = GrokAdapter(home: adjacent, now: { now })
        let baseline = try scan.snapshot()
        for name in ["000", "aaa", "link", "zzz", "updates.jsonl"] {
            try fm.createSymbolicLink(at: siblings.appendingPathComponent(name), withDestinationURL: outside)
        }
        expect(try Set(baseline.map(\.id)) == Set(names) && scan.snapshot() == baseline, "P2-02 sibling directories")

        func counts(_ id: String, _ input: Any, _ output: Any, _ cached: Any) throws -> String {
            try encode(["msg": "shell.turn.inference_done", "ts": ms - 1000, "sid": id,
                        "ctx": ["prompt_tokens": input, "completion_tokens": output, "cached_prompt_tokens": cached]])
        }
        try transcript("aged", [event("aged", "user_message_chunk", -950000)])
        try write(try [counts("digits", "10", "0", "2"), counts("aged", 10, 0, "bad"),
                       counts("bool", true, 0, 0), counts("negative", 10, 0, "-1"),
                       counts("fraction", 1, 0, 0.5), counts("over", 1, 0, "2")].joined(separator: "\n"), log)
        let numbers = try adapter.snapshot()
        expect(numbers.contains { $0.id == "digits" }, "P2-03 valid string counters")
        expect(numbers.first { $0.id == "aged" }?.phase == .unknown &&
               numbers.allSatisfy { !["bool", "negative", "fraction", "over"].contains($0.id) }, "P2-03 invalid counters")
        try transcript("receipt", [event("receipt", "turn_completed", -2000, ["stop_reason": "end_turn", "unreadCount": true])])
        expect(try find("receipt")?.read == .unknown, "P2-04 boolean count")
        try write(#"{"promptId":"B","turn_id":"A","read":true}"#,
                  updates("turns").deletingLastPathComponent().appendingPathComponent("summary.json"))
        try transcript("owner", [event("owner", "turn_completed", -2000,
                                      ["stop_reason": "end_turn", "turnId": "other", "read": true])])
        expect(try find("turns")?.read == .unread && find("owner")?.read == .unknown, "P2-04 conflicting receipt owners")
        try transcript("next-turn", [
            event("next-turn", "user_message_chunk", -3000, prompt: "B"),
            event("next-turn", "turn_completed", -2000, done, prompt: "B"),
            event("next-turn", "user_message_chunk", -1000, prompt: "C"),
            event("next-turn", "turn_completed", -500, ["stop_reason": "end_turn", "turn_id": "C", "read": true], prompt: "C")
        ])
        let nextTurn = try find("next-turn")
        expect(nextTurn?.turnID == "C" && nextTurn?.phase == .completed && nextTurn?.read == .read,
               "P1-01 and P2-04 valid next prompt and receipt")
        expect(GrokData.receipt(["read": NSNumber(value: 1)], turn: "C") == .unknown &&
               GrokData.receipt(["turn_id": "C", "requestId": "D", "unreadCount": 1], turn: "C") == .unknown &&
               GrokData.receipt(["turnId": "C", "unreadCount": 0], turn: "C") == .read, "P2-04 strict flag and count")

        // Session visibility is independent of the order in which turn events arrive.
        for (id, flag) in [("late-child", ["parentSessionId": "parent"] as GrokJSON),
                           ("late-archive", ["archived": true] as GrokJSON)] {
            let text = try event(id, "agent_message_chunk", -1000, ["text": "visible"])
            let mark = try event(id, "user_message_chunk", -2000, flag)
            try transcript(id, [text])
            expect(try find(id)?.phase == .running, "P1-R01 baseline " + id)
            let file = try FileHandle(forWritingTo: updates(id))
            try file.seekToEnd()
            try file.write(contentsOf: Data((mark + "\n").utf8))
            try file.close()
            expect(try find(id) == nil, "P1-R01 " + id)
            try transcript(id, [mark, text])
            expect(try find(id) == nil, "P1-R01 ordered " + id)
        }

        try transcript("read-order", [
            event("read-order", "turn_completed", -1500, done),
            event("read-order", "read_state_update", -200, ["read": true]),
            event("read-order", "read_state_update", -900, ["unread": true])
        ])
        let receiptOrder = try find("read-order")
        expect(receiptOrder?.read == .read && receiptOrder?.row(now: now).s == 8 &&
               receiptOrder?.updated == now.addingTimeInterval(-1.5), "P2-R03 receipt chronology")

        let pieces = ["one", " ", "two", "\n", "three"]
        try transcript("spacing", pieces.enumerated().map { index, text in
            try event("spacing", "agent_message_chunk", -5000 + Int64(index), ["content": ["type": "text", "text": text]])
        })
        let spaced = try find("spacing")
        expect(spaced?.message == "one two\nthree" && spaced?.phase == .running, "P2-R04 whitespace chunks")
        try transcript("unknown-end", [
            event("unknown-end", "turn_completed", -5000, ["stop_reason": "unrecognized"], eventID: "stop"),
            event("unknown-end", "agent_message_chunk", -5000, ["text": "final"], eventID: "body")
        ])
        let closed = try find("unknown-end")
        expect(closed?.phase == .unknown && closed?.message == "final", "CLI unknown stop stays closed")

        try transcript("resume", [
            event("resume", "turn_completed", -8000, ["stop_reason": "approval"]),
            event("resume", "turn_completed", -5000, done)
        ])
        expect(try find("resume")?.phase == .completed, "CLI explicit pending state can finish")
        try transcript("spacing-tail", [
            event("spacing-tail", "agent_message_chunk", -5000, ["text": "body"]),
            event("spacing-tail", "agent_message_chunk", -3000, ["text": String(repeating: " ", count: 2048)])
        ])
        let tail = try find("spacing-tail")
        expect(tail?.message == "body" && tail?.updated == now.addingTimeInterval(-5), "CLI trailing whitespace preserves body")
        let fresh = GrokAdapter(home: home, now: { now })
        expect(try adapter.snapshot() == fresh.snapshot(), "Grok CLI final hot and cold snapshots")
        check(failures.isEmpty, "grok regressions: " + failures.joined(separator: ", "))
    } catch {
        check(false, "grok temporary fixture I/O")
    }
}
