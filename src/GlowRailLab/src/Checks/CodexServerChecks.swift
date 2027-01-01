import Foundation
import SQLite3

func verifyCodexServer(_ check: @escaping (Bool, String) -> Void) {
    verifyCodexAdmission(check)
    typealias JSON = [String: Any]
    let temp = FileManager.default.temporaryDirectory.path
    let root = URL(fileURLWithPath: temp.hasPrefix("/var/") ? "/private" + temp : temp).appendingPathComponent(
        UUID().uuidString)
    let home = root.appendingPathComponent(".codex")
    defer {
        try? FileManager.default.removeItem(at: root)
    }
    let thread = UUID().uuidString.lowercased()
    let child = UUID().uuidString.lowercased()
    let turn = UUID().uuidString.lowercased()
    do {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let target = home.appendingPathComponent("hooks.json")
        let initial = Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"other"}]}]}}"#.utf8)
        try initial.write(to: target)
        let manager = ConfigPatchManager(
            home: root, supportRoot: root.appendingPathComponent("Kajo"), executablePath: "/fixture/Kajo")
        let entry = try manager.apply(.codexHooks)
        let again = try manager.apply(.codexHooks)
        let result = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? JSON
        let hooks = result?["hooks"] as? [String: [JSON]]
        check(result?["version"] == nil && entry.afterSHA256 == again.afterSHA256, "idempotent Codex config")
        for event in CodexHook.events {
            let actions = hooks?[event]?.flatMap { $0["hooks"] as? [JSON] ?? [] } ?? []
            check(
                actions.filter {
                    ($0["command"] as? String)?.hasSuffix("--record-hook codex") == true && $0["async"] as? Bool == true
                }.count == 1, "one async command per event")
            var fired = false
            let body = try JSONSerialization.data(withJSONObject: [
                "hook_event_name": event, "session_id": thread, "prompt": "fixture",
            ])
            check(CodexHook.receive(body) { fired = true } && fired, "valid hook wakes reader")
        }
        check(!CodexHook.receive(Data("{}".utf8)) { check(false, "invalid hook notified") }, "reject malformed hook")
        _ = try manager.revert(.codexHooks)
        check((try? Data(contentsOf: target)) == initial, "Codex configuration restored byte for byte")
        _ = try manager.apply(.codexHooks)
        var changed = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as! JSON
        changed["description"] = "retained"
        var external = changed["hooks"] as! [String: [JSON]]
        external["Stop", default: []].append(["hooks": [["type": "command", "command": "other --record-hook codex"]]])
        changed["hooks"] = external
        try JSONSerialization.data(withJSONObject: changed).write(to: target)
        _ = try manager.revert(.codexHooks)
        let edited = try String(contentsOf: target, encoding: .utf8)
        check(
            edited.contains("retained") && edited.contains("other --record-hook codex")
                && !edited.contains("/fixture/Kajo"), "keep unrelated hooks and edits")
        let now = Int(Date().timeIntervalSince1970)
        var pending = true
        var queued = false
        var flag: AgentPhase? = .running
        var calls = [String]()
        let api = CodexAppServer(home: home) { method, args in
            calls.append(method)
            switch method {
            case "thread/list":
                check(args["currentAccountOnly"] as? Bool == true, "scoped list")
                let attached = args["attachedToThreadId"] as? String
                let id = attached == nil ? thread : child
                var row: JSON = [
                    "id": id, "source": "vscode", "name": "fixture", "originator": "Codex Desktop",
                    "updatedAt": now, "threadSource": "user", "projectId": "proj", "status": ["type": "active"],
                ]
                if let attached { row["attachedToThreadId"] = attached }
                let mark: JSON = ["revision": "r", "firstUnread": ["type": "turn", "turnId": turn]]
                var memory = row
                memory["id"] = UUID().uuidString.lowercased()
                memory["preview"] = "## Memory Writing Agent: Phase 2 (Consolidation)"
                var review = row
                review["id"] = UUID().uuidString.lowercased()
                review["threadSource"] = "guardian_review"
                return ["data": attached == nil ? [row] : [row, memory, review], "readStates": [id: mark]]
            case "project/list":
                return ["data": [["id": "proj", "name": "Named", "roots": [["path": "/fixture/root"]]] as JSON]]
            case "thread/turns/list":
                return [
                    "data": [
                        ["id": turn, "status": pending ? "inProgress" : "completed", "startedAt": now, "items": []]
                            as JSON
                    ]
                ]
            case "thread/items/list":
                let question: JSON = [
                    "id": "form", "type": "agentMessage", "delivery": "async",
                    "questions": [["title": "Q", "options": ["A"]]],
                ]
                let first: JSON = ["type": "userMessage", "content": [["type": "text", "text": "hello"]]]
                let text: JSON = ["type": "agentMessage", "id": "m", "text": "world"]
                let hidden: JSON = ["type": "commandExecution", "text": "private"]
                let items: [JSON] = args["cursor"] == nil ? [first, hidden] : [text, question]
                var page: JSON = [
                    "data": items.map { ["turnId": turn, "item": $0, "startedAtMs": now * 1000] as JSON }
                ]
                if args["cursor"] == nil { page["nextCursor"] = "next" }
                return page
            case "thread/queue/list":
                let reply =
                    CodexQuestions.replyTag
                    + #"[{"questionItemId":"[\"request_user_input_async\",\"form\",0]","question":"Q","answer":"A"}]</send_user_message_question_reply>"#
                return ["data": queued ? [["input": [["type": "text", "text": reply]]]] : []]
            default:
                check(false, "unexpected API call")
                throw SourceIssue.incompatible
            }
        }
        let dbFile = home.appendingPathComponent("state_1.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(dbFile.path, &db) == SQLITE_OK else { throw SourceIssue.unavailable }
        sqlite3_exec(db, "CREATE TABLE threads(id)", nil, nil, nil)
        sqlite3_close(db)
        let adapter = CodexAdapter(home: home, status: { _ in flag.map { [thread: $0] } ?? [:] }, server: api)
        func poll() throws -> AgentSession {
            let sessions = try adapter.snapshot()
            guard sessions.count == 2, let record = sessions.first(where: { $0.id == thread }) else {
                throw SourceIssue.unavailable
            }
            return record
        }
        let first = try poll()
        check(
            calls.first == "thread/list" && adapter.snapshotIssue == .partial && adapter.serverTurns >= 2 && adapter.fallbackTurns == 0,
            "public API takes priority and survives failed legacy import")
        check(
            first.prompt == "hello" && first.message == "Q" && first.asyncQuestion?.form?.title == "Q"
                && first.registeredProject?.name == "Named", "API prompt, public reply, question and project")
        queued = true
        let waiting = try poll()
        check(waiting.asyncQuestion == nil && waiting.message == "world", "queue hides exact form on this poll")
        queued = false
        let restored = try poll()
        check(restored.asyncQuestion != nil, "withdrawal restores async question")
        flag = .approval
        let approval = try poll()
        check(approval.phase == .approval && approval.asyncQuestion == nil, "approval takes priority")
        flag = .question
        let blocking = try poll()
        check(blocking.phase == .question && blocking.asyncQuestion == nil, "blocking input takes priority")
        flag = nil
        pending = false
        let done = try poll()
        check(done.phase == .completed && done.read == .unread, "terminal receipts work without SQLite")
        let doc = try api.history(thread, cancelled: { false })
        check(doc.matches("world").count == 1 && doc.matches("private").isEmpty, "paged public history only")
        let expanded = try api.replies(thread, turn: turn, cancelled: { false })
        check(expanded.text == "world", "expanded answer uses one turn")
        do {
            _ = try api.history(thread, cancelled: { true })
            check(false, "cancelled query ran")
        } catch is CancellationError {}
        print(
            "PASS Codex opt-in hooks, rollback, API paging, attached threads, projects, waits, queue, unread and independent SQL fallback"
        )
    } catch { check(false, "Codex App Server fixture: \(error)") }
}

// Opt-in comparison only. Do not print identities, paths, prompts, or replies.
// Keep the baseline isolated from the new reader and never acknowledge a click.
func compareCodexSources() {
    let home = codexHome()
    let legacy = CodexAdapter(home: home, status: CodexLiveStatus.desktop(home: home))
    let current = CodexAdapter.live(home: home)
    do {
        let original = try legacy.snapshot()
        let start = Date()
        _ = try current.snapshot()
        let warm = Date()
        let migrated = try current.snapshot()
        let finish = Date()
        let map = Dictionary(migrated.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pairs = original.compactMap { old in map[old.id].map { (old, $0) } }
        let same = pairs.filter { $0.turnID == $1.turnID }
        let newer = pairs.filter {
            $0.turnID != $1.turnID && ($0.started ?? .distantFuture) < ($1.started ?? .distantPast)
        }
        let missing = original.count - pairs.count
        let lost = same.filter { !$0.message.isEmpty && $1.message.isEmpty }
        let promptLost = same.filter { !($0.prompt ?? "").isEmpty && ($1.prompt ?? "").isEmpty }
        let conflicts = same.filter { $0.read != .unknown && $0.read != $1.read }
        let promptDiff = same.filter { $0.prompt != $1.prompt }
        let textDiff = same.filter { sanitizeVisibleText($0.message) != sanitizeVisibleText($1.message) }
        print(
            "sameTurn promptDiff=\(promptDiff.count) publicReplyDiff=\(textDiff.count) newerStatusChanges=\(newer.filter{$0.phase != $1.phase}.count)"
        )
        let routes = pairs.filter { $0.client != $1.client }
        let titles = pairs.filter { $0.title != $1.title }
        let projectIndex = ProjectIndexes(codex: home, adapters: []).snapshot()
        let before = SessionFolders(projectIndex.rows(original, now: start)).projectForID
        let after = SessionFolders(projectIndex.rows(migrated, now: finish)).projectForID
        let projectLoss = before.filter { after[$0.key]?.path != $0.value.path }
        print(
            "Codex baseline=\(original.count) migrated=\(migrated.count) shared=\(pairs.count) missing=\(missing) routeDiff=\(routes.count) titleDiff=\(titles.count)"
        )
        print(
            "coldMs=\(Int(warm.timeIntervalSince(start)*1000)) warmMs=\(Int(finish.timeIntervalSince(warm)*1000)) APIOrCache=\(current.serverTurns) fallback=\(current.fallbackTurns)"
        )
        print(
            "sameTurn=\(same.count) newer=\(newer.count) statusDiffSameTurn=\(same.filter{$0.phase != $1.phase}.count) promptLoss=\(promptLost.count) replyLoss=\(lost.count) readConflicts=\(conflicts.count) resolvedUnknown=\(same.filter{$0.read == .unknown && $1.read != .unknown}.count)"
        )
        print(
            "projectBefore=\(before.count) projectAfter=\(after.count) projectLoss=\(projectLoss.count)"
        )
        let isolated = CodexAdapter.live(home: home, serverOnly: true)
        let degraded = try isolated.snapshot()
        print(
            "APIOnly sessions=\(degraded.count) publicReplies=\(degraded.filter{!$0.message.isEmpty}.count) unknown=\(degraded.filter{$0.phase == .unknown}.count)"
        )
        guard !original.isEmpty, !degraded.isEmpty, missing == 0, map.count == migrated.count,
            routes.isEmpty, titles.isEmpty, projectLoss.isEmpty, lost.isEmpty, promptLost.isEmpty,
            conflicts.isEmpty, same.allSatisfy({ $0.phase == $1.phase }), same.count + newer.count == pairs.count
        else {
            print("REVIEW differences or concurrent changes")
            exit(3)
        }
    } catch {
        print("FAIL Codex source comparison")
        exit(3)
    }
}
