import AppKit
import SQLite3

// Only aggregate counters may leave the integration check.
func checkLive(providerFilter: String? = nil) {
    if providerFilter == "projects" { checkLiveProjects(); return }
    if providerFilter == "all" {
        let adapters = MultiAgentAdapter(adapters: AdapterRegistry.makeLiveAdapters())
        let tracker = LocalCompletionTracker()
        for _ in 0..<2 {
            let now = Date()
            let snapshot = adapters.snapshotDetailed(now: now)
            let sessions = tracker.reconcile(snapshot, now: now)
            for status in snapshot.statuses {
                let health = status.issue.map { String(describing: $0) } ?? (status.count == 0 ? "empty" : "ok")
                print("provider=\(status.provider.rawValue) sessions=\(status.count) health=\(health)")
            }
            let rows = sessions.map { $0.row(now: now) }
            guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ $0.live != nil }) else {
                print("FAIL invalid projection"); exit(3)
            }
            print("total=\(rows.count) running=\(DotGrid(rows).running) blue=\(DotGrid(rows).unread) urgent=\(rows.filter(\.urgent).count) ms=\(Int(Date().timeIntervalSince(now)*1000))")
            if snapshot.statuses.contains(where: { $0.issue != nil }) { exit(3) }
        }
        return
    }
    if let filter = providerFilter, !filter.isEmpty {
        guard let adapter = AdapterRegistry.makeAdapter(named: filter) else {
            print("FAIL unknown provider: \(filter)"); exit(3)
        }
        do {
            let start = Date()
            let sessions = try adapter.snapshot()
            if let issue = adapter.snapshotIssue {
                print("FAIL provider=\(adapter.provider.rawValue) health=\(issue)"); exit(3)
            }
            let rows = sessions.map { $0.row(now: start) }
            let grid = DotGrid(rows)
            let count = Set(sessions.map(\.id)).count
            guard count == sessions.count, rows.allSatisfy({ $0.live != nil }) else {
                print("FAIL duplicate IDs or invalid projection for \(filter)"); exit(3)
            }
            let cli = sessions.filter { $0.client == .cli }.count
            if adapter.provider == .workbuddy {
                let links = rows.compactMap { $0.live?.targetURL }.compactMap(URL.init(string:))
                let handler = links.first.flatMap(WorkBuddyAdapter.handler) != nil
                print("read=\(sessions.filter { $0.read == .read }.count) links=\(links.count) handler=\(handler)")
            }
            print("provider=\(adapter.provider.rawValue) sessions=\(count) desktop=\(count-cli) cli=\(cli) running=\(grid.running) blue=\(grid.unread) urgent=\(rows.filter(\.urgent).count) recent=\(rows.filter{$0.s==8}.count) messages=\(sessions.filter{!$0.message.isEmpty}.count) prompts=\(rows.filter{$0.live?.prompt != nil}.count) projects=\(rows.filter{!$0.folder.isEmpty}.count) ms=\(Int(Date().timeIntervalSince(start)*1000))")
            return
        } catch {
            print("FAIL provider unavailable: \(filter)"); exit(3)
        }
    }
    let adapter = CodexAdapter.live()
    do {
        for _ in 0..<2 {
            let start = Date()
            let sessions = try adapter.snapshot()
            let status = adapter.liveStatus
            print("statusRequested=\(status.requested) activeMatched=\(status.matched) approvals=\(sessions.filter{$0.phase == .approval}.count) blockingQuestions=\(sessions.filter{$0.phase == .question && $0.asyncQuestion == nil}.count)")
            let rows = sessions.map { $0.row(now:start) }
            let grid = DotGrid(rows)
            let current = ProcessInfo.processInfo.environment["CODEX_THREAD_ID"]
            let cli = sessions.filter { $0.client == .cli }
            let matches = sessions.filter { $0.id == current && $0.phase == .running }.count
            let count = Set(sessions.map(\.id)).count
            let links = rows.compactMap { $0.live.flatMap { codexLink($0.nativeID) } }
            guard count == sessions.count, count > 0, links.count == count,
                  rows.allSatisfy({ $0.live != nil }), let url = links.first else {
                print("FAIL empty source, duplicate IDs or invalid projection"); exit(3)
            }
            print("sessions=\(count) desktop=\(count-cli.count) cli=\(cli.count) cliTurns=\(cli.filter{$0.turnID != nil}.count) cliMessages=\(cli.filter{!$0.message.isEmpty}.count) running=\(grid.running) currentRunning=\(matches) blue=\(grid.unread) urgent=\(rows.filter(\.urgent).count) recent=\(rows.filter{$0.s==8}.count) read=\(sessions.filter{$0.read == .read}.count) messages=\(sessions.filter{!$0.message.isEmpty}.count) prompts=\(rows.filter{$0.live?.prompt != nil}.count) projects=\(rows.filter{!$0.folder.isEmpty}.count) handler=\(codexHandler(url) != nil) ms=\(Int(Date().timeIntervalSince(start)*1000))")
        }
    } catch { print("FAIL Codex index unavailable"); exit(3) }
}

// Drive the complete adapter through two disposable databases. No live home or GUI.
func verifyAgentData(_ check:@escaping (Bool,String)->Void) {
    verifyCodexLiveStatus(check)
    verifyStatusReliability(check)
    verifyCodexJumps(check)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    do {
        try FileManager.default.createDirectory(at:root.appendingPathComponent("sessions"),withIntermediateDirectories:true)
        var stateDB: OpaquePointer?, pageDB: OpaquePointer?
        defer { sqlite3_close(stateDB); sqlite3_close(pageDB) }
        guard sqlite3_open(root.appendingPathComponent("state_5.sqlite").path,&stateDB) == SQLITE_OK,
              sqlite3_open(root.appendingPathComponent("thread_history_1.sqlite").path,&pageDB) == SQLITE_OK else {
            check(false,"fixture databases"); return
        }
        let key = UUID().uuidString
        let now = Int(Date().timeIntervalSince1970)
        func run(_ db:OpaquePointer?,_ sql:String) {
            check(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK,"fixture SQL")
        }
        run(stateDB,"""
            CREATE TABLE threads(id,source,originator,rollout_path,updated_at,title,name,cwd,archived,thread_source);
            CREATE TABLE thread_read_receipts(thread_id,first_unread_turn,last_published_turn);
            INSERT INTO threads VALUES ('\(key)','vscode','codex-tui','sessions/no-original.jsonl',\(now),'old','renamed','/test/project',0,'user');
            INSERT INTO thread_read_receipts VALUES ('\(key)',NULL,'older');
            """)
        run(pageDB,"""
            CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
            CREATE TABLE thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
            INSERT INTO thread_turns VALUES ('\(key)','older',0,'completed',10,20),('\(key)','new',1,'inProgress',\(now),NULL);
            INSERT INTO thread_items VALUES ('\(key)','older','userMessage','{"content":[{"type":"text","text":"previous question"}]}',0,10000),
              ('\(key)','new','userMessage','{"content":[{"type":"text","text":"# AGENTS.md instructions for test"},{"type":"text","text":"current question"},{"type":"image","text":"not a question"}]}',0,\(now*1000)),
              ('\(key)','new','agentMessage','{"id":"comment-1","text":"progress","phase":"commentary"}',1,\(now*1000)),
              ('\(key)','new','agentMessage','{"text":"hidden","phase":"analysis"}',2,\(now*1000)),
              ('\(key)','new','commandExecution','{"text":"private"}',3,\(now*1000));
            """)
        let adapter = CodexAdapter(home:root)
        func snapshot() throws -> Row {
            let sessions = try adapter.snapshot()
            guard sessions.count == 1, let session = sessions.first else { throw CocoaError(.fileReadCorruptFile) }
            return session.row(now:Date())
        }
        let running = try snapshot()
        check(running.s == 5 && running.title == "renamed" && running.folder.isEmpty,"paged title and running state without a project")
        check(running.live?.client == .cli && running.liveMessage == "progress" &&
              running.live?.messageID=="comment-1","only visible CLI text and its own item ID")
        check(running.live?.prompt == "current question","only user text from this turn is shown")
        let rollout = root.appendingPathComponent("sessions/no-original.jsonl")
        func writeRollout(_ items: [(String,String)]) throws {
            var lines = [#"{"timestamp":\#(now*1000),"type":"event_msg","payload":{"type":"task_started","turn_id":"new"}}"#]
            for (id,text) in items {
                lines.append(#"{"timestamp":\#(now*1000),"type":"response_item","payload":{"type":"message","id":"\#(id)","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"\#(text)"}]}}"#)
            }
            try Data((lines.joined(separator:"\n") + "\n").utf8).write(to:rollout,options:.atomic)
        }
        try writeRollout([("comment-1","progress"),("second","乙"),("third","丙")])
        let ahead = try adapter.liveSnapshot().first
        check(ahead?.message == "丙" && ahead?.replyStream?.messages.map(\.text) == ["progress","乙","丙"],
              "Codex rollout ahead of the index at equal timestamps")
        run(pageDB,"""
            INSERT INTO thread_items VALUES
              ('\(key)','new','agentMessage','{"id":"third","text":"丙","phase":"commentary"}',9,\(now*1000)),
              ('\(key)','new','agentMessage','{"id":"second","text":"乙","phase":"commentary"}',8,\(now*1000));
            """)
        check(try adapter.liveSnapshot().first?.replyStream == ahead?.replyStream,
              "Codex index catch-up is ordered and idempotent")
        let wal = root.appendingPathComponent("thread_history_1.sqlite-wal")
        let shm = root.appendingPathComponent("thread_history_1.sqlite-shm")
        try Data().write(to:wal)
        do {
            let file = try FileHandle(forWritingTo:rollout)
            defer { try? file.close() }
            try file.seekToEnd()
            let stop = #"{"timestamp":\#(now*1000+1),"type":"event_msg","payload":{"type":"task_complete","turn_id":"new","last_agent_message":"done"}}"#
            try file.write(contentsOf:Data((stop+"\n").utf8))
        }
        let exit = try adapter.liveSnapshot().first
        check(exit?.phase == .completed && exit?.message == "done" && exit?.replyStream == nil &&
              adapter.snapshotIssue == .partial && !FileManager.default.fileExists(atPath:shm.path),
              "Codex can confirm an observed turn ended without creating the missing SHM")
        let foreign = #"{"timestamp":\#(now*1000+2),"type":"event_msg","payload":{"type":"task_complete","turn_id":"different","last_agent_message":"unrelated"}}"#
        try Data((foreign+"\n").utf8).write(to:rollout,options:.atomic)
        check((try? adapter.liveSnapshot()) == nil, "Codex recovery cannot bind a different turn")
        try FileManager.default.removeItem(at:wal)
        try FileManager.default.removeItem(at:rollout)
        run(pageDB,"DELETE FROM thread_items WHERE rollout_ordinal>=8")
        run(pageDB,"""
            INSERT INTO thread_items VALUES
              ('\(key)','older','reasoning','{"summary":["other turn"]}',20,\(now*1000)),
              ('\(key)','new','reasoning','{"summary":["step 1","step 2"],"content":["private"]}',4,\(now*1000)),
              ('\(key)','new','reasoning','{"summary":[],"content":["private"]}',5,\(now*1000)),
              ('\(key)','new','reasoning','{"summary":{"text":"private"}}',6,\(now*1000));
            """)
        let history = try historyFixture(CodexAdapter(home: root), adapter.snapshot().first)
        check(history.matches("question").map(\.key) == ["new", "older"] &&
              history.matches("progress").count == 1 &&
              ["private", "hidden", "not a question", "instructions for", "step 2"].allSatisfy { history.matches($0).isEmpty },
              "Codex history across turns excludes tools, system inputs, image metadata and reasoning")
        let summarizing = try snapshot()
        check(summarizing.live?.progress == .reasoningSummary("step 2") && summarizing.liveMessage == "progress" &&
              summarizing.live?.prompt == running.live?.prompt && summarizing.s == running.s,
              "paged summary respects event order, same millisecond and turn boundary")
        run(pageDB,"""
            INSERT INTO thread_items VALUES
              ('\(key)','new','agentMessage','{"text":"answer","phase":"final_answer"}',7,\(now*1000)),
              ('\(key)','new','reasoning','{"summary":["late"]}',8,\(now*1000));
            """)
        let final = try snapshot()
        check(final.live?.progress == nil && final.liveMessage == "answer","late summary cannot hide final reply")
        let streamed = try adapter.liveSnapshot().first
        check(streamed?.replyStream?.messages.map(\.text) == ["progress","answer"] &&
              streamed?.message == final.liveMessage && final.replyStream == nil,
              "Codex stream orders equal-time public items, legacy snapshot keeps only the latest")
        run(pageDB,"DELETE FROM thread_items WHERE rollout_ordinal>=4")
        run(stateDB,"""
            CREATE TABLE projects(id,name);
            INSERT INTO projects VALUES ('active','Explicit project'),('other','Wrong project');
            ALTER TABLE threads ADD COLUMN project_id;
            UPDATE threads SET project_id='active';
            """)
        let named = try snapshot()
        check(named.folder.isEmpty && named.dir == "/test/project","unresolved project ID and working directory do not create a project")
        run(pageDB,"DELETE FROM thread_items WHERE turn_id='new' AND item_type='userMessage'")
        let missing = try snapshot()
        check(missing.live?.prompt == nil,"missing question never borrows a previous turn")
        check(running.live?.read == .unknown && running.live?.turnID == "new","old receipt cannot mark a new turn")
        run(stateDB,"UPDATE thread_read_receipts SET first_unread_turn=''")
        check(try snapshot().live?.read == .unknown,"old manual unread cannot light a different turn")
        run(pageDB,"UPDATE thread_turns SET status='completed',completed_at=\(now) WHERE turn_id='new'")
        run(stateDB,"UPDATE thread_read_receipts SET first_unread_turn='new',last_published_turn='new'")
        let blue = try snapshot()
        check(try adapter.liveSnapshot().first?.replyStream == nil,"completion drops running stream")
        check(blue.s == 4 && Arrival.changed(from:[running],to:[blue])?.row.id == running.id,"ring to blue arrival")
        let restart = try CodexAdapter(home:root).snapshot().map{$0.row(now:Date())}
        check(Arrival.changed(from:[blue],to:restart) == nil,"restart and repeat do not duplicate completion")
        run(stateDB,"UPDATE thread_read_receipts SET first_unread_turn=NULL")
        let read = try snapshot()
        check(read.s == 8 && read.live?.read == .read,"external read receipt moves to recent")
        run(stateDB,"UPDATE thread_read_receipts SET first_unread_turn=''")
        let unread = try snapshot()
        check(unread.s == 4,"manual unread is preserved")
        run(pageDB,"UPDATE thread_turns SET status='interrupted' WHERE turn_id='new'")
        let stopped = try snapshot()
        check(stopped.s == 8 && stopped.live?.phase == .interrupted,"interrupted is neither complete nor running")
        run(stateDB,"UPDATE threads SET archived=1")
        let archived = try adapter.snapshot()
        check(archived.isEmpty,"archive removes cached session")
        check(codexLink(key)?.absoluteString == "codex://threads/\(key)" && codexLink("../other") == nil,"validated deep link")
        let burst = (0..<35).map { Row(id:String($0),title:"test",dir:"",s:6,a:0,wait:0) }
        check(DotGrid(burst).running == 35,"no real count truncation")
        // Verify that a failed poll cannot replay old approvals or disable the next poll.
        final class FlakyAdapter: AgentAdapter {
            let provider: AgentProvider = .grok
            var fail = false
            let items: [AgentSession]
            init(items: [AgentSession]) { self.items = items }
            func snapshot() throws -> [AgentSession] {
                if fail { throw CocoaError(.fileReadNoSuchFile) }
                return items
            }
        }
        struct EmptyAdapter: AgentAdapter {
            let provider: AgentProvider = .kimi
            func snapshot() throws -> [AgentSession] { [] }
        }
        let grokItem = AgentSession(provider:.grok,id:"g1",client:.desktop,title:"demo",cwd:"/tmp/demo",
            turnID:"t1",phase:.approval,message:"approve?",read:.unknown,started:Date(),updated:Date())
        let flaky = FlakyAdapter(items: [grokItem])
        let multi = MultiAgentAdapter(adapters: [flaky, EmptyAdapter()])
        let firstSnap = multi.snapshotDetailed()
        check(firstSnap.anySucceeded && firstSnap.sessions.count == 1, "multi-provider initial snapshot")
        flaky.fail = true
        let transientFail = multi.snapshotDetailed()
        check(transientFail.anySucceeded && transientFail.sessions.isEmpty &&
              transientFail.statuses.first(where:{$0.provider == .grok})?.failed == true &&
              transientFail.statuses.allSatisfy { $0.summary == nil },
              "failed scan has no cached approvals or user-facing error")
        flaky.fail = false
        check(multi.snapshotDetailed().sessions.first?.phase == .approval, "immediate retry on the next poll")
        let expired = multi.snapshotDetailed(now: grokItem.updated.addingTimeInterval(1800))
        check(expired.sessions.first?.phase == .unknown, "expired requests are no longer urgent")
        flaky.fail = true
        check(multi.snapshotDetailed().sessions.isEmpty, "no stale result after a later failure")

        // Verify LocalCompletionTracker: cold start produces zero fake blue dots,
        // live running -> completed (read=unknown) enters blue, click clears it.
        let tracker = LocalCompletionTracker()
        let tBase = Date()
        let histDone = AgentSession(provider:.kimi,id:"old",client:.desktop,title:"hist",cwd:"",
            turnID:"t0",phase:.completed,message:"done",read:.unknown,started:tBase,updated:tBase)
        let activeRun = AgentSession(provider:.kimi,id:"live",client:.desktop,title:"work",cwd:"",
            turnID:"t1",phase:.running,message:"",read:.unknown,started:tBase,updated:tBase)
        let baselineOut = tracker.reconcile([histDone, activeRun])
        check(baselineOut.first(where:{$0.id == "old"})?.read == .unknown, "cold start unknown stays out of blue")
        let finishedLive = AgentSession(provider:.kimi,id:"live",client:.desktop,title:"work",cwd:"",
            turnID:"t1",phase:.completed,message:"OK",read:.unknown,started:tBase,updated:tBase.addingTimeInterval(2))
        let afterFinish = tracker.reconcile([histDone, finishedLive])
        check(afterFinish.first(where:{$0.id == "old"})?.read == .unknown &&
              afterFinish.first(where:{$0.id == "live"})?.read == .unread,
              "live completion without native receipt triggers local blue unread")
        if let detail = afterFinish.first(where:{$0.id == "live"})?.row(now:tBase).live {
            tracker.acknowledge(detail)
        }
        let afterClick = tracker.reconcile([histDone, finishedLive])
        check(afterClick.first(where:{$0.id == "live"})?.read == .read, "successful jump acknowledges local unread")
        let native = LocalCompletionTracker()
        func codexSession(_ phase: AgentPhase) -> AgentSession {
            AgentSession(provider:.codex,id:"live",client:.desktop,title:"work",cwd:"",
                         turnID:"t1",phase:phase,message:"",read:.read,started:tBase,updated:tBase)
        }
        _ = native.reconcile([codexSession(.running)])
        check(native.reconcile([codexSession(.completed)]).first?.read == .read,
              "Codex read receipt remains authoritative after a live completion")

        // Verify same-state new turnID triggers Arrival and Fold alerts.
        let appr1 = AgentSession(provider:.trae,id:"s1",client:.desktop,title:"T",cwd:"",
            turnID:"turn-1",phase:.approval,message:"A",read:.unknown,started:tBase,updated:tBase).row(now:tBase)
        let appr2 = AgentSession(provider:.trae,id:"s1",client:.desktop,title:"T",cwd:"",
            turnID:"turn-2",phase:.approval,message:"B",read:.unknown,started:tBase,updated:tBase.addingTimeInterval(5)).row(now:tBase)
        check(Arrival.changed(from:[appr1],to:[appr2])?.row.id == appr2.id, "same-state new turnID triggers Arrival")
        var fold = Fold([appr1], first: 0)
        check(fold.newAttention(in:[appr2]) == 0, "same-state new turnID triggers Fold attention")

        // Verify unified safe preview sanitization strips private wrappers but keeps code/XML.
        check(sanitizeVisibleText("<think>secret</think>Visible <div>ok</div>") == "Visible <div>ok</div>" &&
              sanitizeVisibleText("<system-reminder>internal</system-reminder>Answer") == "Answer" &&
              sanitizeVisibleText("a < b && c > d") == "a < b && c > d",
              "unified preview sanitizer strips known private wrappers without breaking code")

        // Verify Codex active WAL read leaves SHM/WAL/DB byte-identical and handles closed WAL DB.
        let walDir = root.appendingPathComponent("wal-check", isDirectory: true)
        try FileManager.default.createDirectory(at: walDir.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        let walStatePath = walDir.appendingPathComponent("state_9.sqlite").path
        var walDB: OpaquePointer?
        if sqlite3_open(walStatePath, &walDB) == SQLITE_OK, let walDB {
            _ = sqlite3_exec(walDB, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE threads(id,source,originator,rollout_path,updated_at_ms,updated_at,title,cwd,archived,thread_source); INSERT INTO threads VALUES ('\(key)','exec','codex-tui','sessions/r.jsonl',\(now*1000+500),\(now),'wal-test','/tmp',0,'user');", nil, nil, nil)
            let beforeMain = try? Data(contentsOf: URL(fileURLWithPath: walStatePath))
            let beforeWal = try? Data(contentsOf: URL(fileURLWithPath: walStatePath + "-wal"))
            let beforeShm = try? Data(contentsOf: URL(fileURLWithPath: walStatePath + "-shm"))
            let walAdapter = CodexAdapter(home: walDir)
            let walSessions = try walAdapter.snapshot()
            let afterMain = try? Data(contentsOf: URL(fileURLWithPath: walStatePath))
            let afterWal = try? Data(contentsOf: URL(fileURLWithPath: walStatePath + "-wal"))
            let afterShm = try? Data(contentsOf: URL(fileURLWithPath: walStatePath + "-shm"))
            check(walSessions.count == 1 && beforeMain == afterMain && beforeWal == afterWal && beforeShm == afterShm,
                  "Codex active WAL read leaves DB, WAL, and SHM byte-identical")
            sqlite3_close(walDB)
            // Cleanly closed WAL DB with no sidecar files must still open cleanly.
            try? FileManager.default.removeItem(atPath: walStatePath + "-wal")
            try? FileManager.default.removeItem(atPath: walStatePath + "-shm")
            let closedSessions = try CodexAdapter(home: walDir).snapshot()
            check(closedSessions.count == 1, "Codex cleanly closed WAL DB without sidecars opens read-only")
        }
        let registered=AdapterRegistry.providers
        check(Set(registered)==Set(AgentProvider.allCases) && registered.count==AgentProvider.allCases.count,
              "registry must contain each supported provider exactly once")
        check(Set(AgentProvider.allCases.map(\.iconIndex)) == Set(AgentMark.names.indices),
              "each live provider has its own icon")
        check(AgentProvider.allCases.allSatisfy {
            Row.agentNames[$0.iconIndex] == $0.rawValue && AgentMark.names[$0.iconIndex] == ($0 == .kimi ? "kimi" : $0.rawValue.lowercased())
        }, "provider, display label and glyph stay aligned")
    } catch { check(false,"adapter fixture") }
}

extension Lab {
    func verifyLiveWindows() {
        check(isLive && control == nil && web == nil && active == nil,"independent real mode")
        check(rail.isVisible && data.visible.count > 0,"real rail available")
        let rows = entry.groups.prefix(3).flatMap{$0}
        let expected = data.visible.filter { $0.s != 8 || sessions.recentRange.includes($0) }
        check(rows.count == expected.count && Set(rows.map(\.id)) == Set(expected.map(\.id)),"live grouping")
        check(marked.items.map(\.id) == sessions.markedRows(in:data.visible).map(\.id),"independent live bookmarks")
        check(rows.allSatisfy { row in
            row.live != nil || (row.indexedOnly && row.s == 8 && row.suppressArrival == true &&
                row.project?.source != nil && folders.projectForID[row.id] == row.project?.root)
        },"live cards or verified project indexes only")
        for lane in Lane.allCases where !entry.groups[lane.rawValue].isEmpty {
            show(lane,pin:true)
            check(panel.isVisible && deck.shown && deck.current != nil,"real card window")
            let cards = deck
            if lane == .current {
                for group in [false,true] where !(group ? cards.running:cards.pending).isEmpty {
                    cards.selectGroup(group)
                    check(cards.green == group && cards.current?.live != nil,"real rail group")
                }
            }
            if let index = cards.items.firstIndex(where:{$0.live?.client == .cli}) {
                cards.aim(CGFloat(index),immediate:true)
                check(cards.current?.live?.client == .cli,"CLI card reachable")
            }
            if let row = cards.current {
                // Active tool and progress text is rendered by RunningReply, not the static layer.
                let layout = PreviewLayout(row,liveMode:true)
                let lines = layout.running
                    ? RunningReply(row,layout:layout,pose:DeckPose(0,anchor:280),dark:data.dark).lines
                    : layout.lines
                check(lines.contains { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty },"real preview")
                cards.dragSwipe(row.id,100)
                cards.finishSwipe()
                check(cards.swipeID == nil && cards.waiting.isEmpty,"swipe only browses")
            }
            panel.displayIfNeeded()
            show(nil)
        }
        check(rows.map(\.id) == entry.groups.prefix(3).flatMap{$0}.map(\.id),"preview keeps order")
        print("PASS live rail, panels, read-only gestures, unique cards=\(rows.count), cli=\(rows.filter{$0.live?.client == .cli}.count)")
        fflush(stdout)
        exit(0)
    }
}
