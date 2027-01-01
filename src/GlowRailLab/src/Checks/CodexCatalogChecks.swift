import Foundation
import SQLite3

func verifyCodexCatalog(_ check:(Bool,String)->Void) {
  verifyCodexAccounts(check)
  let root=FileManager.default.temporaryDirectory.appendingPathComponent("codex-catalog-check-\(UUID().uuidString)",isDirectory:true)
  do {
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    let sessions=root.appendingPathComponent("sessions",isDirectory:true)
    try FileManager.default.createDirectory(at:sessions,withIntermediateDirectories:true)
    let dbURL=root.appendingPathComponent("state_1.sqlite")
    var db:OpaquePointer?
    guard sqlite3_open(dbURL.path,&db)==SQLITE_OK, let db else { check(false,"synthetic sqlite open"); return }
    defer { sqlite3_close(db) }
    let sql="""
      CREATE TABLE threads(id TEXT, rollout_path TEXT, updated_at REAL, title TEXT, cwd TEXT, source TEXT, originator TEXT, archived_at TEXT, parent_thread_id TEXT, attached_thread_parent_id TEXT, thread_source TEXT);
      CREATE TABLE thread_read_receipts(thread_id TEXT, first_unread_turn TEXT, last_published_turn TEXT);
      """
    guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else { check(false,"synthetic schema"); return }
    func add(_ id:String,_ source:String,_ originator:String,_ firstUnread:String?,_ archived:Bool=false,_ child:Bool=false) throws {
      let rollout=sessions.appendingPathComponent("\(id).jsonl")
      let metaOriginator=id=="desktop" ? "Codex Desktop":originator
      let meta="{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\",\"cwd\":\"/tmp/project\",\"originator\":\"\(metaOriginator)\",\"title\":\"fixture\"}}\n"
      try meta.write(to:rollout,atomically:true,encoding:.utf8)
      let archive=archived ? "'yes'":"NULL", parent=child ? "'parent'":"NULL"
      let unread=firstUnread.map{"'\($0)'"} ?? "NULL"
      let attached=id=="desktop" ? "'attached'":"NULL"
      let insert="INSERT INTO threads VALUES ('\(id)','\(rollout.path)',1700000000,'title','/tmp/project','\(source)','\(originator)',\(archive),\(parent),\(attached),'user'); INSERT INTO thread_read_receipts VALUES ('\(id)',\(unread),'sent');"
      guard sqlite3_exec(db,insert,nil,nil,nil)==SQLITE_OK else { throw NSError(domain:"CodexCatalogChecks",code:1) }
    }
    try add("desktop","vscode","","")
    try add("cli","exec","",nil)
    try add("third","web","Some Other App",nil)
    try add("managed","vscode","Kettu",nil)
    try add("unknown","vscode","Kettu",nil)
    try add("mismatch","vscode","Orca",nil)
    try add("archived","vscode","Codex Desktop",nil,true)
    try add("child","vscode","Codex Desktop",nil,false,true)
    try add("fork","vscode","Codex Desktop",nil)
    try add("worker","subagent","Codex Desktop",nil)
    try add("memory","vscode","Codex Desktop",nil)
    for kind in ["agent_created_thread","agent_forked_thread","automation","unknown","future_kind","none","temp"] {
      try add(kind,"vscode","Codex Desktop",nil)
    }
    let flags = """
      ALTER TABLE threads ADD COLUMN ephemeral INTEGER;
      UPDATE threads SET thread_source=id WHERE id IN ('agent_created_thread','agent_forked_thread','automation','unknown','future_kind');
      UPDATE threads SET thread_source=NULL WHERE id='none';
      UPDATE threads SET ephemeral=1 WHERE id='temp';
      """
    check(sqlite3_exec(db,flags,nil,nil,nil) == SQLITE_OK,"SQL admission fixture")
    check(!CodexSessionAdmission.internalHeading("讨论 ## Memory Writing Agent: Phase 2"), "keep user discussion")
    let forkSQL="UPDATE threads SET title='## Memory Writing Agent: Phase 2 (Consolidation)' WHERE id='memory'; ALTER TABLE threads ADD COLUMN forked_from_thread_id TEXT; UPDATE threads SET forked_from_thread_id='desktop' WHERE id IN ('fork','worker','child');"
    guard sqlite3_exec(db,forkSQL,nil,nil,nil)==SQLITE_OK else {check(false,"fork fixture");return}
    let records=try CodexCatalog(home:root).load()
    check(Set(records.map(\.id))==["desktop","cli","fork"],"keeps independent forks, excludes archived, third party and subagents")
    let indexed = try CodexCatalog(home:root).load(managers:[
        "managed":["kettu"], "mismatch":["kettu"], "third":["kettu"], "archived":["orca"], "child":["orca"]
    ])
    check(Set(indexed.map(\.id)) == ["desktop","cli","fork","managed"], "only exact originator and ID may enter the managed catalog")
    let desktop=records.first{$0.id=="desktop"}
    let cli=records.first{$0.id=="cli"}
    check(desktop != nil && desktop?.firstUnread=="","empty unread value is preserved")
    check(cli != nil && cli?.firstUnread==nil,"null unread value is preserved")
    check(desktop?.title=="title" && desktop?.cwd=="/tmp/project","thread fields load")
    check(records.first?.updated ?? .distantPast >= records.last?.updated ?? .distantFuture,"newest first")
    if let desktop {
      switch desktop.client { case .desktop: check(true,"desktop classification"); case .cli: check(false,"desktop classification") }
    } else { check(false,"desktop classification") }
    if let cli {
      switch cli.client { case .cli: check(true,"cli classification"); case .desktop: check(false,"cli classification") }
    } else { check(false,"cli classification") }
  } catch { check(false,"synthetic catalog error") }
}

private func verifyCodexAccounts(_ check: (Bool,String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let history = root.appendingPathComponent("thread_history_1.sqlite")
    let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
    let host = UUID().uuidString.lowercased(), retired = UUID().uuidString.lowercased()
    do {
        try fm.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(root.appendingPathComponent("state_5.sqlite").path,&db) == SQLITE_OK
        else { throw SourceIssue.unavailable }
        func sql(_ text: String) {
            check(sqlite3_exec(db,text,nil,nil,nil) == SQLITE_OK,"Codex account fixture SQL")
        }
        sql("""
        CREATE TABLE threads(id,originator,creator_user_id,creator_account_id,updated_at_ms,cwd,
          source DEFAULT 'vscode',rollout_path,archived DEFAULT 0,parent_thread_id,attached_thread_parent_id,forked_from_thread_id,thread_source DEFAULT 'user');
        INSERT INTO threads(id,originator,creator_user_id,creator_account_id,updated_at_ms) VALUES
          ('\(a)','Codex Desktop','u1','a',1700000000100),
          ('\(b)','codex_work_desktop','u1','b',1700000000000),
          ('other-user','Codex Desktop','u2','a',1699999999000),
          ('fork','Codex Desktop','u1','a',1700000000099),
          ('legacy','Codex Desktop',NULL,NULL,1800000000000),
          ('incomplete','Codex Desktop','u2',' ',1800000000000),
          ('cli','codex-tui',NULL,NULL,1800000000000),
          ('cli-b','codex-tui','u1','b',1800000000000),
          ('\(host)','Kettu','u1','b',1800000000000),
          ('\(retired)','Codex Desktop','u1','b',1800000000000),
          ('archived-b','Codex Desktop','u1','b',1800000000000),
          ('child','Codex Desktop','u1','b',1800000000000),
          ('attached','Codex Desktop','u1','b',1800000000000);
        UPDATE threads SET rollout_path='sessions/'||id||'.jsonl';
        UPDATE threads SET archived=1 WHERE id IN ('\(retired)','archived-b');
        UPDATE threads SET cwd='/fixture/shared' WHERE id='\(a)';
        UPDATE threads SET cwd='/fixture/shared-archive' WHERE id='legacy';
        UPDATE threads SET parent_thread_id='parent' WHERE id='child';
        UPDATE threads SET attached_thread_parent_id='parent' WHERE id='attached';
        UPDATE threads SET forked_from_thread_id='parent' WHERE id='fork';
        ATTACH DATABASE '\(history.path)' AS history;
        CREATE TABLE history.thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
        CREATE TABLE history.thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
        INSERT INTO history.thread_turns SELECT id,'turn',1,'completed',1,2 FROM threads;
        INSERT INTO history.thread_items SELECT id,'turn','agentMessage','{"text":"match"}',1,2000 FROM threads;
        DETACH DATABASE history;
        """)
        guard let folder = ProjectRoot("/fixture/root",name:"fixture") else { throw SourceIssue.incompatible }
        let branch = String(repeating:"分支标题",count:1025) + "（12）"
        sql("ALTER TABLE threads ADD COLUMN title TEXT; UPDATE threads SET title='\(branch)' WHERE id='fork'")
        var links = ProjectLinks(managed: [host,retired].compactMap {
            SessionBinding(manager:.kettu, localID:UUID().uuidString, provider:"codex",nativeID:$0.uppercased(),
                           root:folder,title:"fixture",updated:1)
        })
        let adapter = CodexAdapter(home:root)
        let multi = MultiAgentAdapter(adapters:[adapter])
        links.codex.assignments[b] = ProjectRoot("/fixture/shared",name:"HiddenAccountProject")
        links.codex.assignments["archived-b"] = ProjectRoot("/fixture/shared-archive",name:"HiddenAccountProject")
        links.codex.projectless.insert("cli-b")
        let (plain, scoped) = multi.snapshotWithProjects(ProjectLinks(codex:links.codex))
        let cards = scoped.rows(plain.sessions,now:Date())
        check(cards.first(where: { $0.live?.nativeID == "fork" })?.title == branch,
              "catalog, adapter and row retain a long branch name")
        check(scoped.codex == CodexProjects() && cards.count == 4 &&
              cards.allSatisfy { $0.folder != "HiddenAccountProject" } &&
              SessionPreferences().recentRows(in:cards,query:"HiddenAccountProject").isEmpty,
              "foreign native project names never reach shared folders or search, even without a manager")
        let (first, filtered) = multi.snapshotWithProjects(links)
        check(Set(first.sessions.map(\.id)) == [a,"legacy","cli","fork"] && filtered.managed.isEmpty &&
              filtered.codex == CodexProjects(),
              "both creator IDs, no secondary host cards, only native desktop can anchor scope")
        guard let previous = first.sessions.first(where: { $0.id == a }) else { throw SourceIssue.unavailable }
        let past = try historyFixture(adapter, previous)
        check(past.turns.count == 1, "active account history remains searchable")
        sql("UPDATE threads SET updated_at_ms=1700000000101 WHERE id='\(b)'")
        let temp = root.appendingPathComponent("absent")
        try fm.moveItem(at:history, to:temp)
        let (failed, _) = multi.snapshotWithProjects(links)
        check(failed.statuses.first?.issue == .unavailable && failed.sessions.isEmpty,
              "stale history cannot resurrect a previous account")
        try fm.moveItem(at:temp, to:history)
        let (second, restored) = multi.snapshotWithProjects(links)
        check(Set(second.sessions.map(\.id)) == [b,"cli","cli-b","legacy",host,"attached"] &&
              restored == links, "same-process switch restores current CLI and both indexes")
        var found = Set<String>()
        let requested = (second.sessions + [previous]).compactMap { $0.row(now:Date()).live }
        try adapter.readHistory(HistoryBatch(sessions: Dictionary(uniqueKeysWithValues: requested.map { ($0.nativeID,$0) }),
            cancelled:{ false }) { id,_ in found.insert(id) })
        check(found == Set(second.sessions.map(\.id)), "history rechecks stale requests against current scope")
        sql("UPDATE threads SET updated_at_ms=1700000000100 WHERE id='\(b)'")
        check(Set(try adapter.snapshot().map(\.id)) == ["legacy","cli"],"ambiguous latest desktop identity")
        sql("UPDATE threads SET creator_user_id=NULL WHERE originator IN ('Codex Desktop','codex_work_desktop')")
        check(try adapter.snapshot().contains { $0.id == "cli-b" }, "no desktop identity preserves compatible sources")
        print("PASS Codex account switching, manager-only entries, history isolation and fallback")
    } catch { check(false,"Codex account isolation fixture") }
}
