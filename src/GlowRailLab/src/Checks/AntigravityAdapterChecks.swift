import Foundation
import SQLite3
import Darwin

func verifyAntigravityAdapter(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let home = temp.appendingPathComponent(".gemini")
    let now = Int(Date().timeIntervalSince1970) - 10
    let desktop = "antigravity"
    let cli = "antigravity-cli"
    func write(_ relative: String, _ text: String) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func log(_ id: String, _ folder: String = "antigravity-cli", full: Bool = false) -> String {
        "\(folder)/brain/\(id)/.system_generated/logs/transcript" + (full ? "_full" : "") + ".jsonl"
    }
    func database(_ id: String, _ hex: String) throws {
        let dir = home.appendingPathComponent("\(cli)/conversations")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE trajectory_metadata_blob(data BLOB);
        INSERT INTO trajectory_metadata_blob VALUES(X'\(hex)');
        CREATE TABLE steps(idx INTEGER PRIMARY KEY,step_type INTEGER,metadata BLOB,status INTEGER);
        INSERT INTO steps VALUES(7,14,X'0A060880E2CFAA06',3);
        """
        guard sqlite3_open(dir.appendingPathComponent(id + ".db").path, &db) == SQLITE_OK,
              sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
    let prompt = """
    {"type":"USER_INPUT","step_index":3,"created_at":\(now-2),"content":"<USER_REQUEST>Hello</USER_REQUEST><ADDITIONAL_METADATA>hidden</ADDITIONAL_METADATA>"}
    """
    func planner(_ status: String, _ extra: String = "") -> String {
        """
        {"type":"PLANNER_RESPONSE","step_index":4,"timestamp":\(now),"status":"\(status)","content":"<think>private</think>Visible","thinking":"secret"\(extra)}
        """
    }
    let done = planner("DONE")
    let tool = planner("DONE", #","tool_calls":[{"name":"run_command","args":"secret"}]"#)
    do {
        defer { try? fm.removeItem(at: temp) }
        let scratch = temp.appendingPathComponent("scratch")
        let dead: pid_t = 999999
        guard kill(dead, 0) != 0 && errno == ESRCH else { throw CocoaError(.fileReadUnknown) }
        func clone(_ pid: pid_t) -> URL {
            scratch.appendingPathComponent("kajo-agy-wal-\(pid)-\(UUID().uuidString)")
        }
        let stale = clone(dead), active = clone(getpid()), linkDir = clone(dead)
        let unrelated = scratch.appendingPathComponent("other-\(dead)-\(UUID().uuidString)")
        let malformed = scratch.appendingPathComponent("kajo-agy-wal-\(dead)-not-a-uuid")
        let foreign = clone(dead), innerLink = clone(dead)
        for dir in [stale, active, unrelated, malformed, foreign] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data([1]).write(to: dir.appendingPathComponent("session.db"))
        }
        try Data([2]).write(to: stale.appendingPathComponent("session.db-wal"))
        try Data([3]).write(to: foreign.appendingPathComponent("unrelated"))
        try fm.createSymbolicLink(at: linkDir, withDestinationURL: unrelated)
        try fm.createDirectory(at: innerLink, withIntermediateDirectories: true)
        let linkedFile = innerLink.appendingPathComponent("session.db")
        try fm.createSymbolicLink(at: linkedFile, withDestinationURL: unrelated.appendingPathComponent("session.db"))
        let adapter = AntigravityAdapter(home: home, temporaryDirectory: scratch)
        check(adapter.provider == .antigravity && (try? adapter.snapshot().isEmpty) == true, "agy missing root")
        // Real desktop waits live in the next DB step before the transcript catches up.
        let probe = temp.appendingPathComponent("waiting.jsonl")
        for name in ["run_command", "write_file", "edit_file", "read_file"] {
            try (prompt + "\n" + tool.replacingOccurrences(of: "run_command", with: name) + "\n")
                .write(to: probe, atomically: true, encoding: .utf8)
            let handle = try FileHandle(forReadingFrom: probe)
            defer { try? handle.close() }
            var turn = try AntigravityTurn(file: handle, id: "test", managed: false)
            let time = Date(timeIntervalSince1970: Double(now))
            turn.reconcileWait(stepIndex: 6, updatedAt: time)
            check(turn.phase == .running, "unrelated waiting step ignored")
            turn.reconcileWait(stepIndex: 5, updatedAt: time)
            check(turn.phase == (name == "read_file" ? .running : .approval), "matched permission tool only")
        }
        check(!fm.fileExists(atPath: stale.path), "P2-03 remove abandoned WAL snapshot")
        check([active, unrelated, malformed, foreign, linkDir, innerLink].allSatisfy {
            fm.fileExists(atPath: $0.appendingPathComponent("session.db").path)
        } && (try? fm.destinationOfSymbolicLink(atPath: linkDir.path)) == unrelated.path,
              "P2-03 preserve live, foreign and linked directories")
        let retained = try fm.contentsOfDirectory(atPath: scratch.path).sorted()
        // Live metadata can refine a valid transcript, but an unavailable
        // approval field cannot retain an old yellow card or lose its reply.
        do {
            let dir = home.appendingPathComponent("\(desktop)/conversations")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let path = dir.appendingPathComponent("permission.db")
            try write(log("permission", desktop), prompt + "\n" + tool)
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            guard sqlite3_open(path.path, &writer) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            func change(_ sql: String) throws {
                guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            }
            func permission() throws -> AgentSession? {
                try adapter.snapshot().first { $0.id == "permission" }
            }
            var n = now
            var timestamp = [UInt8(8)]
            while n >= 128 { timestamp.append(UInt8(n & 127) | 128); n >>= 7 }
            timestamp.append(UInt8(n))
            let metadata = ([10, UInt8(timestamp.count)] + timestamp).map { String(format: "%02x", $0) }.joined()
            try change("""
                CREATE TABLE steps(idx INTEGER,step_type INTEGER,metadata BLOB,status INTEGER);
                CREATE TABLE trajectory_metadata_blob(data BLOB);
                INSERT INTO steps VALUES(5,132,X'\(metadata)',9);
                """)
            check(try permission()?.phase == .approval, "Antigravity authorized wait from matching desktop step")
            try change("ALTER TABLE steps RENAME COLUMN status TO status_v2")
            let plain = try permission()
            check(plain?.phase == .running && plain?.message == "Visible" && plain?.prompt == "Hello",
                  "Antigravity stale approval removed, transcript and prompt preserved")
            try change("ALTER TABLE steps RENAME COLUMN status_v2 TO status")
            check(try permission()?.phase == .approval, "Antigravity approval retries on the next query")
            try change("ALTER TABLE trajectory_metadata_blob RENAME COLUMN data TO other")
            check(try permission() == nil, "Antigravity unverified parentage fails closed")
            try change("ALTER TABLE trajectory_metadata_blob RENAME COLUMN other TO data")
            check(try permission()?.phase == .approval, "Antigravity identity revalidated after repair")
        }
        try write(log("past"), [prompt, done, prompt.replacingOccurrences(of: "index\":3", with: "index\":5"), done].joined(separator: "\n"))
        let past = try historyFixture(adapter, adapter.snapshot().first { $0.id == "past" })
        check(past.matches("Hello").count == 2 && past.matches("Visible").count == 2 &&
              past.matches("private").isEmpty && past.matches("hidden").isEmpty, "agy main transcript history isolation")
        try fm.removeItem(at: home.appendingPathComponent("\(cli)/brain/past"))
        func stream(_ id: String, _ fragments: [String]) throws {
            let events = try fragments.map { fragment -> String in
                let event: [String: Any] = ["type":"PLANNER_RESPONSE", "status":"DONE",
                                             "created_at":now, "content":fragment]
                return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
            }
            try write(log(id), ([prompt] + events).joined(separator: "\n"))
        }
        // Publish each prefix separately: checking only the final row misses transient leaks.
        func verifyFragments(_ fragments: [String]) throws {
            var seen = [String]()
            for fragment in fragments + ["Visible"] {
                seen.append(fragment)
                try stream("fragment", seen)
                let session = try adapter.snapshot().first { $0.id == "fragment" }
                let expected = seen.count > fragments.count ? "Visible" : ""
                check(session?.message == expected && session?.row(now: Date()).liveMessage == expected,
                      "P1-01 private tag fragment in session or row")
            }
        }
        for (prefix, suffix, expected) in [("SENTINEL</thinking", ">", ""),
                                           ("SENTINEL</", "thinking>VISIBLE", "VISIBLE")] {
            for (events, value) in [([prefix], ""), ([prefix, suffix], expected)] {
                try stream("fragment", events)
                let item = try adapter.snapshot().first { $0.id == "fragment" }
                check(item?.message == value && item?.row(now: Date()).liveMessage == value,
                      "P1-01 orphan closing fragment in session or row")
            }
        }
        try stream("fragment", ["previous", "SENTINEL</thinking", ">"])
        let cleared = try adapter.snapshot().first { $0.id == "fragment" }
        check(cleared?.message == "" && cleared?.row(now: Date()).liveMessage == "",
              "P1-01 orphan closing clears prior preview")
        let span = "<thinking>SENTINEL</thinking>"
        for cut in span.indices.dropFirst() {
            try verifyFragments([String(span[..<cut]), String(span[cut...])])
        }
        try verifyFragments(["<thin", "king>SENTINEL", "</thinking>"])
        try verifyFragments(span.map { String($0) })
        try verifyFragments(["<think mode='a>", "b'>SENTINEL</th", "ink>"])
        try stream("fragment", ["<thin", "gs>"])
        let ordinary = try adapter.snapshot().first { $0.id == "fragment" }
        check(ordinary?.message == "<things>", "P1-01 release ordinary markup")
        try write(log("fragment"), """
        \(prompt)
        {"type":"PLANNER_RESPONSE","created_at":\(now),"content":"<thin"}
        \(prompt)
        \(done)
        """)
        let reset = try adapter.snapshot().first { $0.id == "fragment" }
        check(reset?.message == "Visible", "P1-01 clear pending tag at turn boundary")
        try stream("split", ["<thinking>secret", "private</thinking>Visible"])
        try stream("orphan", ["secret</thinking>Visible"])
        try stream("nested", ["<think mode='x'>secret<thinking>", "private</thinking>", "hidden</think>Visible"])
        try stream("unfinished", ["Visible<thinking>secret", "private"])
        try write(log("resetstack"), """
        \(prompt)
        {"type":"PLANNER_RESPONSE","created_at":\(now),"content":"<thinking>secret"}
        \(prompt)
        \(done)
        """)
        try write(log("desktop", desktop), prompt)
        try write(log("desktop", desktop, full: true), [prompt,done,"{broken"].joined(separator: "\n"))
        try write("\(desktop)/annotations/desktop.pbtxt",
                  #"title:"\344\275\240\345\245\275 archived:true" last_user_view_time:{seconds:"# + "\(now) nanos:1}")
        try write(log("cli"), prompt + "\n" + done)
        try database("cli", "0A0D0A0B66696C653A2F2F2F746D70")
        try database("dbonly", "3A0B66696C653A2F2F2F746D70")
        try write(log("unread", desktop), done)
        try write("\(desktop)/annotations/unread.pbtxt", "last_user_view_time < seconds: \(now-1) >")
        try write(log("archived"), done)
        try write("\(cli)/annotations/archived.pbtxt", "archived: true")
        try write(log("child"), done)
        try database("child", "2A0178")
        try write(log("bad"), "not json\n{}")
        try write("\(cli)/conversations/bad.db", "invalid")
        try write(log("fallback", full: true), "{")
        try write(log("fallback"), done)
        try write(log("stale"), #"{"type":"USER_INPUT","created_at":"2020-01-01T00:00:00.000Z"}"#)
        try write(log("running"), prompt + "\n" + tool)
        try write(log("approval"), prompt + "\n" + planner("WAITING", #","requestedInteraction":{"permission":{"resource":{"action":"write","target":"secret"}}}"#))
        try write(log("question"), planner("DONE", #","tool_calls":[{"name":"ask_question","args":{"questions":[{"question":"secret"}]}}]"#))
        try write(log("expired-request"), #"{"type":"GENERIC","status":9,"requestedInteraction":{"askQuestion":{"questions":[{"question":"test"}]}},"created_at":\#(now-1801)}"#)
        try write(log("failed"), planner("ERROR"))
        try write(log("stop"), planner("CANCELED"))
        try write(log("reset"), done + "\n" + prompt)
        try write(log("background"), """
        \(prompt)
        {"type":"GENERIC","status":"RUNNING","created_at":\(now),"content":"Tool is running as a background task with task id: background/task-1"}
        \(done)
        """)
        try write(log("wakeup"), """
        \(prompt)
        {"type":"GENERIC","status":"RUNNING","created_at":\(now),"content":"Tool is running as a background task with task id: wakeup/task-2"}
        {"type":"SYSTEM_MESSAGE","source":"SYSTEM","created_at":\(now),"content":"[Message] sender=wakeup/task-2 content=Task id \\"wakeup/task-2\\" finished with result: secret"}
        \(done)
        """)
        try write(log("system"), """
        \(done)
        {"type":"USER_INPUT","source":"SYSTEM","content":"secret","created_at":\(now)}
        """)
        try write(log("asked"), """
        \(prompt)
        {"type":"GENERIC","status":9,"requestedInteraction":{"askQuestion":{"questions":[{"question":"secret"}]}},"created_at":\(now)}
        """)
        try write(log("answered"), """
        \(prompt)
        \(planner("DONE", #","tool_calls":["ask_question"]"#))
        {"type":"TOOL_RESPONSE","status":"DONE","content":"secret","created_at":\(now)}
        """)
        try write(log("private"), """
        \(prompt)
        {"type":"PLANNER_RESPONSE","status":"DONE","thinking":"secret","tool_calls":[{"name":"run_command","args":"secret"}],"created_at":\(now)}
        """)
        try write(log("childflag"), #"{"is_subagent":true}"# + "\n" + done)
        try write(log("cli", "antigravity-agent-hud"), #"{"type":"USER_INPUT","created_at":"2018-01-01T00:00:00Z"}"#)
        let override = AntigravityAdapter.profile(base: temp, override: temp.path)
        check(override.lastPathComponent == ".gemini" && AntigravityAdapter.profile(base: temp, override: home.path).path == override.path,
              "agy profile override")
        let outside = temp.appendingPathComponent("outside")
        try Data(done.utf8).write(to: outside)
        let link = home.appendingPathComponent(log("escape"))
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try fm.createSymbolicLink(at: home.appendingPathComponent("\(cli)/brain/alias"),
                                  withDestinationURL: home.appendingPathComponent("\(cli)/brain/cli"))
        let hidden = "<think mode='a>b'>private</think><tool_call id='1'>secret</tool_call><thinking>x<thinking>y</thinking>z</thinking>"
        try write(log("redact"), """
        {"type":"USER_INPUT","created_at":\(now),"content":"\(hidden)Public<think x='x'>secret"}
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":\(now),"content":"\(hidden)Visible<tool_call id='2'>secret</tool_call"}
        """)
        try write(log("caption"), done)
        try write("\(cli)/annotations/caption.pbtxt", "title:\"\(hidden)Public\"")
        try write(log("walchild"), done)
        let main = home.appendingPathComponent("\(cli)/conversations/walchild.db").path
        var writer: OpaquePointer?
        defer { sqlite3_close(writer) }
        func execute(_ sql: String) throws {
            guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
        guard sqlite3_open(main, &writer) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        try execute("""
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE parent_references(idx INTEGER PRIMARY KEY, data BLOB);
        PRAGMA wal_checkpoint(TRUNCATE);
        INSERT INTO parent_references VALUES(1,X'01');
        """)
        let sources = [main,main+"-wal",main+"-shm"].map { URL(fileURLWithPath: $0) }
        let before = try sources.map { try Data(contentsOf: $0) }
        try write(log("shortescape"), done)
        try write("\(cli)/annotations/shortescape.pbtxt", #"archived:true title:"A\1x\12z""#)
        try write(log("comment"), done)
        try write("\(cli)/annotations/comment.pbtxt", #"""
        # archived: true title:"wrong"
        title:'A\7X\40\102 # archived:true' # last_user_view_time:{seconds:1}
        """#)
        try write(log("timer"), """
        {"type":"GENERIC","step_index":7,"status":"RUNNING","created_at":\(now-1),"content":"Tool is running as a background task with task id: timer/task-1\\nTask Description: Timer: wait"}
        \(done)
        {"type":"SYSTEM_MESSAGE","source":"SYSTEM","created_at":\(now+1),"content":"[Message] sender=other/task-1 content=sender=timer/task-1"}
        \(done)
        """)
        for (folder, id) in [(desktop,"denydesk"),(cli,"denycli"),("antigravity-agent-hud","denyacp")] {
            try write(log(id,folder), """
            \(prompt)
            \(tool)
            {"type":"GENERIC","status":"ERROR","error":"user denied permission","created_at":\(now)}
            """)
        }
        let invalid = ["emptyperm": #"{"permission":{}}"#, "emptyask": #"{"askQuestion":{}}"#,
                       "partial": #"{"permission":{"resource":{"action":"write","target":" "}}}"#,
                       "blank": #"{"ask_question":{"questions":[{"question":" "}]}}"#]
        for (id, request) in invalid {
            try write(log(id), """
            \(prompt)
            {"type":"GENERIC","status":9,"requestedInteraction":\(request),"created_at":\(now)}
            """)
        }
        try write(log("noise"), """
        {"type":"USER_INPUT","created_at":\(now-3600)}
        {"type":"SYSTEM_MESSAGE","source":"SYSTEM","created_at":\(now),"content":"unrelated"}
        """)
        try write(log("match"), """
        {"type":"GENERIC","status":"RUNNING","created_at":\(now-3600),"content":"Tool is running as a background task with task id: match/task-1\\nTask Description: Timer: wait"}
        {"type":"SYSTEM_MESSAGE","source":"SYSTEM","created_at":\(now),"content":"[Message] sender=match/task-1 content=tick"}
        """)
        try write(log("emptycall"), planner("DONE", #","tool_calls":[{"name":"ask_question","args":{}}]"#))
        try write(log("forged"), """
        {"type":"USER_INPUT","created_at":\(now),"content":"<THINK><USER_REQUEST>private</USER_REQUEST></THINK><USER_REQUEST>Public</USER_REQUEST>"}
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":\(now),"content":"Visible<THINKING>private<tool_call id='3'>secret</tool_call></thinking"}
        """)
        try database("linkwal", "3A0B66696C653A2F2F2F746D70")
        try write(log("linkwal"), done)
        try fm.createSymbolicLink(at: home.appendingPathComponent("\(cli)/conversations/linkwal.db-wal"),
                                  withDestinationURL: outside)
        let items = try adapter.snapshot()
        check(adapter.confirmedHiddenIDs.isSuperset(of: ["archived","child","walchild"]) &&
              !adapter.confirmedHiddenIDs.contains("bad") && !adapter.confirmedHiddenIDs.contains("linkwal"),
              "Antigravity only verified ownership or explicit archive can withdraw a row")
        let childDB = home.appendingPathComponent("\(cli)/conversations/child.db")
        let noteFile = home.appendingPathComponent("\(cli)/annotations/archived.pbtxt")
        let heldDB = temp.appendingPathComponent("rotating.db")
        let heldNote = temp.appendingPathComponent("rotating.pbtxt")
        try fm.moveItem(at: childDB, to: heldDB)
        try fm.moveItem(at: noteFile, to: heldNote)
        let rotating = try adapter.snapshot()
        check(!rotating.contains { ["child","archived"].contains($0.id) } &&
              rotating.contains { $0.id == "running" && $0.phase == .running },
              "Antigravity missing ownership metadata cannot expose children or archives, independent logs remain")
        try fm.moveItem(at: heldDB, to: childDB)
        try fm.moveItem(at: heldNote, to: noteFile)
        check((try? fm.contentsOfDirectory(atPath: scratch.path).sorted()) == retained, "P2-03 no new WAL residue")
        let byID = Dictionary(items.map { ($0.id,$0) }, uniquingKeysWith: { a,_ in a })
        let clock = Date(timeIntervalSince1970: Double(now+10))
        func expect(_ id: String, _ phase: AgentPhase, _ state: Int, _ issue: String) {
            let session = byID[id]
            check(session?.phase == phase && session?.row(now: clock).s == state, "\(issue) \(id) Row \(state)")
        }
        for id in ["split", "orphan", "nested", "unfinished", "resetstack"] {
            let row = byID[id]?.row(now: clock)
            check(byID[id]?.message == "Visible" && row?.liveMessage == "Visible" && row?.s == 8,
                  "P1-01 private stream \(id)")
        }
        let preview = byID["redact"]?.row(now: clock)
        check(preview?.title == "Public" && preview?.liveMessage == "Visible" && preview?.s == 8 &&
              byID["caption"]?.title == "Public", "P1-01 nested and unfinished private tags")
        check(byID["forged"]?.title == "Public" && byID["forged"]?.message == "Visible", "P1-01 forged request")
        check(byID["linkwal"] == nil, "P1-02 reject symlink WAL")
        let after = try sources.map { try Data(contentsOf: $0) }
        check(!before[1].isEmpty && before == after && byID["walchild"] == nil, "P1-02 live WAL parent and unchanged sources")
        try execute("DELETE FROM parent_references")
        let parent = try adapter.snapshot().first { $0.id == "walchild" }
        check(parent?.row(now: clock).s == 8 && !adapter.confirmedHiddenIDs.contains("walchild"),
              "P1-02 WAL parent removal restores row")
        check(byID["shortescape"] == nil && byID["comment"]?.title == "A\u{7}X B # archived:true" &&
              byID["comment"]?.read == .unknown, "P1-03 pbtxt comments and octal escapes")
        expect("comment", .completed, 8, "P1-03")
        expect("timer", .running, 5, "P1-04")
        check(byID["timer"]?.turnID == "step-7" && byID["timer"]?.updated == clock.addingTimeInterval(-10), "P1-04 task identity")
        expect("match", .running, 6, "P1-04")
        check(byID["match"]?.updated == clock.addingTimeInterval(-10), "P2-01 matching notice advances time")
        expect("denydesk", .running, 5, "P1-05")
        expect("denycli", .running, 5, "P1-05")
        expect("denyacp", .interrupted, 8, "P1-05")
        for id in invalid.keys { expect(id, .running, 6, "P1-06") }
        expect("emptycall", .running, 5, "P1-06")
        expect("approval", .approval, 0, "P1-06")
        expect("expired-request", .unknown, 8, "expired Antigravity approval")
        check(adapter.snapshotIssue == .partial, "Antigravity damaged DB reported alongside healthy sessions")
        expect("asked", .question, 2, "P1-06")
        expect("noise", .unknown, 8, "P2-01")
        check(byID["noise"]?.updated == clock.addingTimeInterval(-3610), "P2-01 ignore unrelated activity")
        if let cliDetail = byID["cli"]?.row(now: clock).live {
            let acceptsCLI = AntigravityAdapter.accepts(cliDetail, bundleID: "com.google.antigravity")
            check(!acceptsCLI, "P2-02 reject CLI target")
            if !acceptsCLI {
                var opened: Bool?
                adapter.open(cliDetail) { opened = $0 }
                check(opened == false, "P2-02 CLI completion")
            }
        } else { check(false, "P2-02 missing CLI projection") }
        check(items.count == byID.count, "agy unique IDs")
        for id in ["child","childflag","archived","bad","escape","alias"] {
            check(byID[id] == nil, "agy excludes \(id)")
        }
        let app = byID["desktop"]
        check(app?.client == .desktop && app?.title == "你好 archived:true" && app?.read == .read, "agy annotation")
        check(app?.phase == .completed && app?.message == "Visible" && app?.turnID == "step-3", "agy full transcript preferred")
        check(app?.started?.timeIntervalSince1970 == Double(now-2) && app?.updated.timeIntervalSince1970 == Double(now), "agy dates")
        let shell = byID["cli"]
        check(shell?.client == .cli && shell?.title == "Hello" && shell?.cwd == "/tmp" && shell?.read == .unknown, "agy CLI metadata")
        check(byID["dbonly"]?.phase == .unknown && byID["dbonly"]?.turnID == "step-7", "agy database fallback")
        check(byID["unread"]?.read == .unread, "agy unread")
        check(byID["private"]?.message == "" && byID["reset"]?.message == "", "agy clear prior answer")
        let phases: [String: AgentPhase] = ["fallback":.completed,"running":.running,"stale":.unknown,
            "approval":.approval,"question":.question,"failed":.failed,"stop":.interrupted,"background":.running,
            "asked":.question,"answered":.running,"system":.completed,"wakeup":.completed]
        for (id, phase) in phases { check(byID[id]?.phase == phase, "agy phase \(id)") }
        check(items.allSatisfy { $0.message.isEmpty || $0.message == "Visible" }, "agy private fields discarded")
        try write(log("running"), prompt + "\n" + done)
        try write("\(desktop)/annotations/unread.pbtxt", "last_user_view_time:{seconds:\(now+1)}")
        let refreshed = try adapter.snapshot()
        check(refreshed.first { $0.id == "unread" }?.read == .read, "agy receipt changes without new log")
        check(refreshed.first { $0.id == "running" }?.phase == .completed, "agy cache refresh")
        func detail(_ provider: AgentProvider, _ id: String) -> LiveDetail {
            LiveDetail(provider: provider, nativeID: id, phase: .completed, client: .desktop,
                       message: "", turnID: nil, read: .unknown)
        }
        let bundle = "com.google.antigravity"
        check(AntigravityAdapter.accepts(detail(.antigravity,"ok"), bundleID: bundle) &&
              !AntigravityAdapter.accepts(detail(.codex,"ok"), bundleID: bundle) &&
              !AntigravityAdapter.accepts(detail(.antigravity,"../evil"), bundleID: bundle) &&
              !AntigravityAdapter.accepts(detail(.antigravity,"ok"), bundleID: "other"), "agy target validation")
        print("PASS Antigravity read-only fixtures")
    } catch {
        check(false, "agy offline fixture error \(error)")
    }
}
