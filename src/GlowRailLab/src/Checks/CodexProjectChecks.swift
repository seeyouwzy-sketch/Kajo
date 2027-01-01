import Foundation
import SQLite3

func verifyCodexProjectConflicts(_ directory: URL, _ check: (Bool,String) -> Void) {
    let fm = FileManager.default
    let root = directory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at:root) }
    let file = root.appendingPathComponent(".codex-global-state.sqlite")
    let legacy = root.appendingPathComponent(".codex-global-state.json")
    let first = "/sample/shared", second = "/sample/second", tree = "/sample/tree"
    let now = Date()
    let local = "local:" + root.path
    func sql(_ db: OpaquePointer?, _ statement: String) {
        check(sqlite3_exec(db,statement,nil,nil,nil) == SQLITE_OK,"Codex project SQL")
    }
    func assignment(_ id:String) -> [String:String] { ["projectId":id,"projectKind":"local"] }
    do {
        try fm.createDirectory(at:root.appendingPathComponent("sessions"),withIntermediateDirectories:true)
        let supported = ["mapped","legacy","missing-native","server","native-only"]
        let blocked = ["plain","remote","ordinary","mismatch","wrong-host","nonlocal","deleted","bad","many",
                       "host-only","invalid","worktree","same-path","two-managers","same-alias"]
        let all = supported + blocked + ["managed"]
        var assignments = [String:Any]()
        for id in all where !["native-only","plain","host-only"].contains(id) {
            assignments[id] = assignment("old")
        }
        assignments["server"] = assignment("new")
        assignments["nonlocal"] = ["projectKind":"remote","projectId":"old"]
        assignments["deleted"] = assignment("absent")
        assignments["bad"] = assignment("bad")
        assignments["many"] = assignment("many")
        assignments["invalid"] = 42
        assignments["same-alias"] = assignment("old-x")
        let docs: [String:Any] = [
            "local-projects":[
                "old":["id":"old","name":"Shared","rootPaths":[first]],
                "b":["id":"b","name":"Shared","rootPaths":[second]],
                "same":["rootPaths":[first]],
                "bad":["id":"other","rootPaths":[first]],
                "many":["rootPaths":[first,second]],
                "old-x":["rootPaths":[first]], "old-y":["rootPaths":[second]]
            ],
            "thread-project-assignments":assignments,
            "thread-project-membership-host-ids":["mapped":"local","REMOTE":"another","host-only":"other"],
            "projectless-thread-ids":["ordinary","worktree","managed"],
            "app-server-project-id-by-legacy-project-id-by-host":[
                local:["old":"new","old-x":"colliding","old-y":"colliding"],
                "elsewhere":["old":"foreign"]
            ]
        ]
        try JSONSerialization.data(withJSONObject:docs).write(to:legacy)
        let reader = ProjectIndexes(codex:root,adapters:[])
        let migrated = reader.snapshot(uptime:0)
        check(migrated.codex.assignments["mapped"]?.path == first &&
              migrated.codex.link("remote",native:nil) == .ordinary, "legacy settings only if SQLite absent")

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file.path,&db) == SQLITE_OK else { throw SourceIssue.unavailable }
        sql(db,"CREATE TABLE settings(scope,key,value)")
        for (key, value) in docs {
            let json = String(decoding:try JSONSerialization.data(withJSONObject:value),as:UTF8.self)
                .replacingOccurrences(of:"'",with:"''")
            sql(db,"INSERT INTO settings VALUES('global','\(key)','\(json)')")
        }
        sql(db,"""
            ATTACH DATABASE '\(root.appendingPathComponent("state_1.sqlite").path)' AS state;
            CREATE TABLE state.threads(id,project_id,cwd,title,source,originator,rollout_path,updated_at,thread_source);
            CREATE TABLE state.projects(id,name);
            INSERT INTO state.projects VALUES ('new','NativeLabel'),('b','NativeLabel');
            """)
        for id in all {
            try Data().write(to:root.appendingPathComponent("sessions/\(id).jsonl"))
            let native = ["mapped":"new","legacy":"old","server":"old","native-only":"new","remote":"old",
                          "ordinary":"new","mismatch":"b","wrong-host":"foreign","same-path":"same",
                          "host-only":"new","same-alias":"colliding"][id] ?? ""
            let cwd = id == "worktree" ? tree : supported.contains(id) ? second : first
            sql(db,"""
                INSERT INTO state.threads VALUES ('\(id)','\(native)','\(cwd)','Sample','vscode','Codex Desktop',
                  'sessions/\(id).jsonl',1700000000,'user')
                """)
        }
        sql(db,"DETACH DATABASE state")
        let sessions = try CodexAdapter(home:root).snapshot()
        check(sessions.count == all.count && sessions.first { $0.id == "mismatch" }?.nativeProjectID == "b",
              "pass native ID through the real catalog and adapter")
        let projects = reader.snapshot(uptime:4)
        check(projects.codex == migrated.codex, "same evidence from settings table and migration file")
        if var conflict = sessions.first(where:{$0.id=="ordinary"}) {
            conflict.registeredProject=ProjectRoot(first,name:"Server")
            check(projects.rows([conflict],now:Date()).first?.project == nil,
                  "server project cannot restore an explicitly removed assignment")
        }
        var links = projects
        func manager(_ kind: ProjectManager, _ id: String, _ path:String, worktree:String? = nil) -> SessionBinding? {
            guard let project = ProjectRoot(path,name:"Managed") else { return nil }
            return SessionBinding(manager:kind,localID:UUID().uuidString,provider:"codex",nativeID:id,
                                  root:project,worktree:worktree ?? tree,title:nil,updated:1)
        }
        links.managed = [manager(.kettu,"managed",second),manager(.orca,"managed",second),
                         manager(.orca,"two-managers",first),manager(.kettu,"two-managers",second)].compactMap { $0 }
        let rows = links.rows(sessions,now:now)
        let folders = SessionFolders(rows)
        let cards = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
        check(rows.count == all.count && blocked.allSatisfy { id in
            let key = "Codex/" + id
            return cards[key]?.folder == "" && cards[key]?.live != nil && folders.projectForID[key] == nil
        }, "explicitly conflicting memberships stay visible, never inferred from a cwd or worktree")
        check(supported.allSatisfy { folders.projectForID["Codex/"+$0]?.path == first } &&
              cards["Codex/managed"]?.project?.managers == [.kettu,.orca] &&
              folders.projectForID["Codex/managed"]?.path == second,
              "host alias, either direction, native only, and unambiguous manager precedence")
        check(SessionPreferences().recentRows(in:rows,query:"NativeLabel").isEmpty,
              "stale native labels do not appear in project search")
        let other = AgentSession(provider:.grok,id:"test",client:.desktop,title:"Sample",cwd:first,
                                 turnID:nil,phase:.completed,message:"",read:.read,started:nil,updated:now)
        let conflicted = sessions.filter { $0.id == "mismatch" }
        let isolated = projects.rows(conflicted + [other],now:now)
        check(isolated.first { $0.id == "Grok/test" }?.project == nil, "rejected project cannot seed another agent")
        var managed = projects
        managed.managed = [manager(.kettu,"mapped",second)].compactMap { $0 }
        let claimed = managed.rows(sessions.filter { $0.id == "mapped" } + [other],now:now)
        check(claimed.count == 2 && claimed.allSatisfy { $0.project == nil && $0.folder.isEmpty } &&
              SessionFolders(claimed).projects.isEmpty, "conflicting manager and native assignments stay ungrouped")

        check(managed.rows([],now:now).isEmpty, "a missing native row cannot revive a disputed index-only project")
        managed.managed = [manager(.kettu,"mapped",first)].compactMap { $0 }
        let mistitled = managed.rows(sessions.filter { $0.id == "mapped" },now:now)
        check(mistitled.count == 1 && mistitled.first?.project == nil,
              "same root with different names cannot settle a project conflict")

        let alternate = "/sample/other-tree"
        var disputed = ProjectLinks(managed:[manager(.kettu,"two-managers",first),
            manager(.orca,"two-managers",second,worktree:alternate)].compactMap { $0 })
        let nearby = sessions.filter { $0.id == "two-managers" } + [other,
            AgentSession(provider:.codex,id:"passing",client:.desktop,title:"A",cwd:tree,
                         turnID:nil,phase:.completed,message:"",read:.read,started:nil,updated:now),
            AgentSession(provider:.grok,id:"passing",client:.desktop,title:"B",cwd:alternate,
                         turnID:nil,phase:.completed,message:"",read:.read,started:nil,updated:now)]
        let before = disputed.rows(nearby,now:now)
        check(before.count == 4 && before.allSatisfy { $0.folder != "Managed" } &&
              before.first { $0.id == "Codex/two-managers" }?.folder == "" &&
              SessionFolders(before).projects.isEmpty,
              "disputed roots and worktrees cannot redirect unrelated sessions")
        if let independent = manager(.kettu,"independent",first) { disputed.managed.append(independent) }
        check(disputed.rows(nearby,now:now) == before, "manager membership cannot create a Codex session")
        let independent = AgentSession(provider:.codex,id:"independent",client:.desktop,title:"C",cwd:tree,
            turnID:"verified",phase:.completed,message:"",read:.read,started:nil,updated:now)
        let after = SessionFolders(disputed.rows(nearby + [independent],now:now))
        check(after.projectForID["Codex/two-managers"] == nil && after.projectForID.mapValues(\.path) == ["Codex/independent":first],
              "an independent record does not assign other sessions in its worktree")

        sql(db,"UPDATE settings SET value='[\"mapped\"]' WHERE key='projectless-thread-ids'")
        check(reader.snapshot(uptime:8).codex.link("mapped",native:"new") == .ordinary,
              "an explicit move out takes effect at index refresh")
        sql(db,"UPDATE settings SET value='invalid' WHERE key='projectless-thread-ids'")
        let broken = reader.snapshot(uptime:12)
        check(broken.codex.link("mapped",native:"new") == .ordinary &&
              broken.codex.link("plain",native:nil) == .ordinary, "damaged settings never revive stale JSON or cwd")
        sql(db,"UPDATE settings SET value='[]' WHERE key='projectless-thread-ids'")
        check(reader.snapshot(uptime:16).codex.assignments["mapped"]?.path == first, "settings recovery")
        print("PASS Codex project conflicts, host-scoped IDs, reassignments, legacy and manager isolation")
    } catch { check(false,"Codex project conflicts fixture") }
}
