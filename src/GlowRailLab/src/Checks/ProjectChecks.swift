import Foundation
import SQLite3

func checkLiveProjects() {
    let reader = ProjectIndexes()
    let adapter = MultiAgentAdapter(adapters: AdapterRegistry.makeLiveAdapters())
    let tracker = LocalCompletionTracker()
    for _ in 0..<2 {
        let now = Date()
        let index = reader.managers()
        let fetched = Date()
        let (snapshot, projects) = adapter.snapshotWithProjects(index) { reader.legacyProjects() }
        let rows = projects.rows(tracker.reconcile(snapshot, now: now), now: now)
        let folders = SessionFolders(rows)
        let linked = rows.filter { $0.project?.source != nil }
        let grouped = folders.rows.values.filter { Set($0.map(\.agent)).count > 1 }
        let duplicates = rows.count - Set(rows.map(\.id)).count
        for manager in ProjectManager.allCases {
            let refs = projects.managed.filter { $0.manager == manager }
            let matches = linked.filter { $0.project?.managers.contains(manager) == true }
            let joined = matches.filter { $0.live != nil }
            let participations = matches.flatMap { $0.project?.tasks ?? [] }.filter { $0.task.key.manager == manager }
            let tasks = Set(participations.map(\.task.key))
            let executions = participations.compactMap(\.executions).reduce(0,+)
            let edges = Set(matches.flatMap { $0.project?.relations.filter { $0.manager == manager } ?? [] })
            print("source=\(manager.rawValue) tasks=\(tasks.count) roles=\(participations.filter{$0.role != nil}.count) executions=\(executions) parentLinks=\(edges.filter{$0.kind == .parent}.count) delegated=\(edges.filter{$0.kind == .delegation}.count)")
            print("source=\(manager.rawValue) refs=\(refs.count) roots=\(Set(refs.map(\.root.path)).count) linked=\(matches.count) native=\(joined.count) agents=\(Set(matches.map(\.agent)).count) workflow=\(matches.filter{$0.project?.workflow == true}.count) worktrees=\(matches.filter{$0.dir != $0.project?.path}.count)")
        }
        print("rows=\(rows.count) projects=\(folders.projects.count) projectSessions=\(folders.projectForID.count) duplicateIDs=\(duplicates) mixedFolders=\(grouped.count) mixedManagedFolders=\(grouped.filter{$0.contains{$0.project?.source != nil}}.count) indexOnly=\(rows.filter(\.indexedOnly).count) assigned=\(projects.codex.assignments.count) projectless=\(projects.codex.projectless.count) indexMs=\(Int(fetched.timeIntervalSince(now)*1000)) totalMs=\(Int(Date().timeIntervalSince(now)*1000))")
        for project in folders.projects {
            let original = folders.sessions(in: project)
            let listing = FolderListing(original)
            if project.path == FileManager.default.currentDirectoryPath {
                let tasks = listing.sections.filter { $0.task != nil }
                let members = tasks.flatMap(\.rows)
                let rounds = members.compactMap { $0.primaryTask?.executions }.reduce(0,+)
                print("projectMembers=\(original.count) agents=\(listing.agents.count) tasks=\(tasks.count) members=\(members.count) executions=\(rounds) ordinary=\(original.count-members.count)")
            }
            let filtered = listing.agents.flatMap { FolderListing(original, selecting: $0).rows }
            let expected = Set(original.map(\.id))
            guard listing.rows.count == original.count, Set(listing.rows.map(\.id)) == expected,
                  filtered.count == original.count, Set(filtered.map(\.id)) == expected else {
                print("FAIL project group or filter lost a session")
                exit(3)
            }
        }
        guard duplicates == 0, rows.allSatisfy({ row in
            if let project = row.project {
                return !project.name.isEmpty && folders.projectForID[row.id] == project.root
            }
            return row.folder.isEmpty && folders.projectForID[row.id] == nil
        }),
              rows.filter(\.indexedOnly).allSatisfy({ $0.s == 8 && $0.suppressArrival == true }) else {
            print("FAIL invalid project projection")
            exit(3)
        }
    }
}

func verifyProjectLinks(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.path
    let directory = URL(fileURLWithPath: tmp.hasPrefix("/var/") || tmp.hasPrefix("/tmp/") ? "/private" + tmp : tmp)
    verifyCodexProjectConflicts(directory,check)
    let base = directory.appendingPathComponent("kajo-projects-\(UUID())")
    let kettu = base.appendingPathComponent("Kettu/state")
    let orca = base.appendingPathComponent("orca")
    let profile = orca.appendingPathComponent("profiles/one")
    let native = "aaaaaaaa-1234-4500-8100-000000000001"
    let host = UUID().uuidString
    let path = "/sample/ios/App"
    let tree = "/sample/branches/feature"
    let now = Date(timeIntervalSince1970: 1800000000)
    func agent(_ provider: AgentProvider, _ id: String, _ cwd: String) -> AgentSession {
        AgentSession(provider: provider, id: id, client: .desktop, title: "同一标题", cwd: cwd,
                     turnID: "turn", phase: .running, message: "最新正文", read: .unknown, started: now, updated: now)
    }
    func db(_ url: URL, _ sql: String) throws {
        var raw: OpaquePointer?
        guard sqlite3_open(url.path, &raw) == SQLITE_OK, let raw else { throw SourceIssue.unavailable }
        defer { sqlite3_close(raw) }
        guard sqlite3_exec(raw, sql, nil, nil, nil) == SQLITE_OK else { throw SourceIssue.sqlite(raw) }
    }
    do {
        try fm.createDirectory(at: kettu, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: profile, withIntermediateDirectories: true)
        let projects = kettu.appendingPathComponent("projects.json")
        let index = kettu.appendingPathComponent("sessions.json")
        try """
            {"projects":[{"path":"\(path)/","name":"演示项目"}]}
            """.write(to: projects, atomically: true, encoding: .utf8)
        let record: [String:Any] = ["id":host, "agentId":"codex", "acpSessionId":native.uppercased(),
            "title":"索引标题", "projectPath":path, "updatedAt":1800000000000,
            "task":["taskId":"task","stepId":"dev","stepName":"开发实现","taskTitle":"离线任务"],
            "worktree":["path":tree]]
        let exclusions: [[String:Any]] = [["archivedAt":1700000000000], ["scratch":true],
            ["projectPath":"/other/App"], ["origin":"subagent","id":UUID().uuidString,"parentId":host,
                "acpSessionId":UUID().uuidString], ["projectPath":path+"/.."]]
        let fork: [String:Any] = ["id":UUID().uuidString,"agentId":"antigravity","parentId":host,
            "projectPath":path,"acpSessionId":native,"origin":"user","updatedAt":1800000000000]
        let entries = [record,fork] + exclusions.map { record.merging($0) { _, rhs in rhs } }
        try JSONSerialization.data(withJSONObject: ["sessions":entries]).write(to: index)
        let threads = kettu.appendingPathComponent("threads.db")
        try db(threads, """
            CREATE TABLE workflow_tasks(task_id,project_path,json,updated_at);
            INSERT INTO workflow_tasks VALUES ('task','\(path)','{"title":"构建验收","rounds":[
              {"sessionId":"\(host)","stepId":"dev","by":{"agentId":"codex"}},
              {"sessionId":"\(host)","stepId":"dev","by":{"agentId":"antigravity"}},
              {"sessionId":"\(host)","stepId":"dev","by":{"agentId":"codex"}}]}',1),
              ('other','/sample/other','{"rounds":[{"sessionId":"\(host)"}]}',2);
            """)
        let profileDB = profile.appendingPathComponent("profile-state.db")
        try db(profileDB, """
            CREATE TABLE profile_state_documents(domain,payload);
            INSERT INTO profile_state_documents VALUES
              ('projects','[{"id":"p","displayName":"演示项目"}]'),
              ('projectHostSetups','[{"id":"s","hostId":"local","projectId":"p","path":"\(path)"}]'),
              ('worktreeMeta','{"ws":{"hostId":"local","projectHostSetupId":"s","projectId":"p"},
                                "bad":{"hostId":"local","projectHostSetupId":"s","projectId":"other"}}');
            """)
        let orcaDB = orca.appendingPathComponent("agent-session-domain.db")
        let coordinator = UUID().uuidString, assignee = UUID().uuidString
        func insert(_ provider: String, _ handle: String, id: String = UUID().uuidString,
                    workspace: String = "ws", owner: String = "local") -> String {
            """
            INSERT INTO agent_session_records VALUES ('\(id)','{"provider":"\(provider)",
                "location":{"executionHostId":"\(owner)","workspaceKind":"git-worktree","workspaceId":"\(workspace)"},
                "providerHandleChain":[{"handle":\(handle)},{"handle":\(handle)}],
                "updatedAt":1799999990000, "conversationName":"同一标题"}');
            """
        }
        try db(orcaDB, "CREATE TABLE agent_session_records(session_id,record_json);" +
               insert("codex", "{\"threadId\":\"\(native)\"}", id:coordinator) +
               insert("claude", "{\"sessionId\":\"\(native)\"}", id:assignee) +
               insert("pi", "{\"nativeId\":\"/sample/opaque/file\"}") +
               insert("codex", "{}") + insert("codex", "{}") +
               insert("codex", "{}", workspace:"bad") + insert("codex", "{}", owner:"remote"))
        let orchestration = orca.appendingPathComponent("orchestration.db")
        // Both managers have a task called "task", and the two Orca dispatches reuse one worker.
        try db(orchestration, """
            CREATE TABLE runs(id,coordinator_orca_session_id);
            CREATE TABLE tasks(id,run_id,task_title,display_name,created_at);
            CREATE TABLE dispatch_contexts(id,run_id,task_id,assignee_orca_session_id,creator_orca_session_id,created_at);
            INSERT INTO runs VALUES ('run','\(coordinator)');
            INSERT INTO tasks VALUES ('task','run','Orca 测试',NULL,1);
            INSERT INTO dispatch_contexts VALUES ('d1','run','task','\(assignee)','\(coordinator)',1),
              ('d2','run','task','\(assignee)','\(coordinator)',2),
              ('d3','run','task','unknown-session',NULL,3),
              ('d4','other-run','task','\(assignee)',NULL,4);
            """)
        try db(base.appendingPathComponent(".codex-global-state.sqlite"), """
            CREATE TABLE settings(scope,key,value);
            INSERT INTO settings VALUES
            ('global','local-projects','{"pk":{"name":"演示项目","rootPaths":["\(path)"]}}'),
            ('global','thread-project-assignments','{"moved":{"projectKind":"local","projectId":"pk"}}'),
            ('global','projectless-thread-ids','["no-project","\(native)"]');
            """)
        let reader = ProjectIndexes(support: base, codex: base)
        let links = reader.snapshot(uptime: 10)
        check(links.managed.count == 7 && links.codexManagers[native] == ["kettu","orca"],
              "manager index validation and host checks")
        let sessions = [agent(.codex, native, tree), agent(.codex, native.uppercased(), tree),
                        agent(.antigravity, native, tree), agent(.workbuddy, "plain", path),
                        agent(.grok, "other", "/sample/android/App"), agent(.codex, "moved", "/sample/elsewhere"),
                        agent(.codex, "no-project", "/sample/dated/fallback")]
        let project = ProjectRoot(path,name:"演示项目")!
        let rows = links.rows(sessions, now: now)
        let folders = SessionFolders(rows)
        check(rows.count == 8 && Set(rows.map(\.id)).count == 8 && folders.sessions(in: project).count == 5,
              "deduplicate native and both hosts, never by provider-independent ID, title or cwd")
        let match = rows.first { $0.id == "Codex/"+native }
        check(match?.s == 5 && match?.live?.message == "最新正文" && match?.dir == tree &&
              match?.folder == "演示项目" && match?.project?.workflow == true &&
              match?.kettuLink?.absoluteString == "kettu://session/"+host.lowercased(),
              "preserve native state, worktree, exact route and workflow label")
        check(folders.projectForID["Codex/no-project"] == nil && folders.projectForID["Codex/moved"] == project &&
              folders.projectForID["Grok/other"] == nil && folders.projectForID["WorkBuddy/plain"] == nil &&
              rows.first { $0.id == "WorkBuddy/plain" }?.folder == "",
              "no assignment through a cwd, even at an explicitly registered root")
        let participations = match?.project?.tasks ?? []
        check(participations.count == 2 && participations.first?.role == "开发实现" &&
              participations.first?.executions == 2 && participations.first?.order == 0 &&
              Set(participations.map(\.task.key)).count == 2,
              "task scope, step order and retry count from exact Kettu rounds")
        let worker = rows.first { $0.agent == "Claude" }
        check(worker?.primaryTask?.task.key.manager == .orca && worker?.primaryTask?.executions == 2 &&
              worker?.project?.relations.first?.kind == .delegation, "Orca dispatch IDs with worker reuse")
        check(rows.first { $0.agent == "Antigravity" }?.relationshipLabel == "派生自 Codex" &&
              match?.project?.relations.filter { $0.kind == .delegation }.count == 2, "parent links independent of delegated tasks")
        let page = FolderListing(folders.sessions(in: project))
        check(page.sections.count == 3 && page.rows.count == 5 &&
              Set(page.rows.map(\.id)).count == 5, "a shared task never creates duplicate rows")
        check(FolderListing(page.rows, selecting: "Claude").rows.map(\.id) == [worker?.id].compactMap { $0 },
              "filter tasks by provider")
        check(FolderListing(page.rows, selecting: "missing").selected == nil,
              "removed provider resets selection")
        let only = rows.filter(\.indexedOnly)
        check(only.count == 2 && only.allSatisfy { $0.s == 8 && $0.suppressArrival == true &&
              $0.projectAction == "打开 Orca" && !$0.id.contains("/sample/") && $0.preview.1.contains("仅有会话索引") },
              "unmatched handles stay searchable, silent and separate")
        check(SessionPreferences().recentRows(in: rows, query: "Orca").count == 2, "search manager source")
        check(SessionPreferences().recentRows(in: rows, query: "Orca 测试").map(\.agent) == ["Claude"] &&
              SessionPreferences().recentRows(in: rows, query: "执行").map(\.agent) == ["Claude"], "task and role search")
        check(links.managed.first { $0.localID == assignee.lowercased() }?.workspace.id == "ws", "Orca workspace ID retained")
        let first = links.rows([], now: now)
        check(!first.contains { $0.agent == "Codex" }, "no Codex card from a manager index alone")
        check(try fm.contentsOfDirectory(atPath: profile.path).count == 1, "read only profile without sidecars")
        let conflict = orca.appendingPathComponent("profiles/two")
        try fm.createDirectory(at: conflict, withIntermediateDirectories: true)
        try db(conflict.appendingPathComponent("profile-state.db"), """
            CREATE TABLE profile_state_documents(domain,payload);
            INSERT INTO profile_state_documents VALUES ('projects','[{"id":"p","displayName":"其他"}]'),
              ('projectHostSetups','[{"id":"s","hostId":"local","projectId":"p","path":"/sample/other"}]'),
              ('worktreeMeta','{"ws":{"hostId":"local","projectHostSetupId":"s","projectId":"p"}}');
            """)
        check(reader.snapshot(uptime: 14).managed.count == 2, "ambiguous workspaces isolated across profiles")
        try fm.removeItem(at: threads)
        let fallback = reader.snapshot(uptime: 17).managed.first?.tasks.first
        check(fallback?.role == "开发实现" && fallback?.task.title == "离线任务" && fallback?.executions == nil,
              "keep explicit membership without inventing a round count")
        let original = kettu.appendingPathComponent("real.json")
        try fm.moveItem(at: index, to: original)
        try fm.createSymbolicLink(at: index, withDestinationURL: original)
        check(reader.snapshot(uptime: 21).managed.isEmpty, "reject linked indexes, retire missing memberships")
        print("PASS KETTU and Orca joins, provider identities, worktrees, projectless, conflicts and isolation")
    } catch { check(false, "project index fixture failed") }
}
