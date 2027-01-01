import Foundation
import SQLite3

struct CodexRecord {
  let id:String
  let client:AgentClient
  let title:String
  let cwd:String
  let rollout:URL
  let updated:Date
  var firstUnread:String?
  var lastPublished:String?
  var nativeDesktop = false
  var projectID:String? = nil
  var apiRead:ReadState? = nil
  var revision:String? = nil
}

final class CodexCatalog {
  private let home:URL
  private var metadata=[URL:FirstMetadata]()
  private var knownStore = false
  private(set) var inputQueueURL:URL?
  // Do not let a manager-only card resurrect a thread hidden by the native catalog.
  private(set) var excludedIDs = Set<String>()
  init(home:URL) { self.home=home }

  func load(managers:[String:Set<String>] = [:], legacyOnly:Bool = false, excluding:Set<String> = []) throws -> [CodexRecord] {
    inputQueueURL=nil
    let urls:[URL]
    do {
      urls = try FileManager.default.contentsOfDirectory(at:home,includingPropertiesForKeys:[.contentModificationDateKey],options:[.skipsHiddenFiles])
    } catch CocoaError.fileReadNoSuchFile where !knownStore { return [] }
    let dbs=urls.filter{$0.lastPathComponent.range(of:#"^state_[0-9]+\.sqlite$"#,options:.regularExpression) != nil}
      .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    if dbs.isEmpty && !knownStore { return [] }
    knownStore = true
    guard let db=dbs.first, db.resolvingSymlinksInPath().deletingLastPathComponent().path == home.resolvingSymlinksInPath().path else { throw SourceIssue.unavailable }
    inputQueueURL=urls.first{$0.lastPathComponent=="queue_1.sqlite"}
    guard let connection=ReadOnlySQLiteConnection(url:db,busyTimeoutMs:250) else { throw SourceIssue.unavailable }
    defer { connection.close() }
    let handle=connection.handle
    try SQLitePolicy.verify(handle,.catalog,db)
    let threadCols = SQLitePolicy.columns(handle, "threads")
    // A missing or incompatible receipt is unknown, never proof of a view.
    let receipts: [String: Receipt]
    if !legacyOnly, SQLitePolicy.hasTable(handle, "thread_read_receipts") {
      let fields = SQLitePolicy.columns(handle, "thread_read_receipts")
      receipts = (try? readReceipts(handle, columns: fields)) ?? [:]
    } else { receipts = [:] }
    let wanted=["id","creator_user_id","creator_account_id","attached_thread_parent_id","project_id","first_user_message","rollout_path","updated_at_ms","updated_at","updatedAt","created_at","title","name","cwd","source","thread_source","ephemeral","is_ephemeral","originator","archived_at","archived","is_archived","parent_thread_id","parent_id","is_subagent","is_sub_agent","thread_kind","kind"].filter { threadCols.contains($0.lowercased()) }
    let selectCols=wanted.map {
      $0 == "first_user_message" ? "substr(first_user_message,1,4096) AS first_user_message" : "\"\($0)\""
    }.joined(separator:",")
    // Fork history alone does not make an independent thread a delegated agent.
    let parentCols=["parent_thread_id","parent_id"].filter { threadCols.contains($0.lowercased()) }
    var filters=parentCols.map { "\"\($0)\" IS NULL" }
    if threadCols.contains("archived") {filters.append("coalesce(archived,0)=0")}
    if threadCols.contains("source") {filters.append("coalesce(source,'') NOT LIKE '%subagent%'")}
    if legacyOnly {
      // Old imported conversations with neither creator field can be absent even
      // in currentAccountOnly + attached listings. Never widen to other accounts.
      guard threadCols.isSuperset(of:["creator_user_id","creator_account_id"]) else {return []}
      filters += ["creator_user_id IS NULL", "creator_account_id IS NULL"]
    }
    let filter=filters.joined(separator:" AND ")
    let rows=try query(handle,"SELECT \(selectCols) FROM threads"+(filter.isEmpty ? "":" WHERE \(filter)"))
    // Both native assignments and managers can outlive an archived thread.
    // They must not supply a foreign project name via a shared directory.
    var omitted = [DBRow]()
    if !legacyOnly, !filter.isEmpty, threadCols.isSuperset(of:["creator_user_id","creator_account_id"]) {
      omitted = try query(handle,"""
        SELECT id,creator_user_id,creator_account_id FROM threads WHERE NOT (\(filter))
          AND (creator_user_id IS NOT NULL OR creator_account_id IS NOT NULL)
        """)
    }
    let safeHome=home.standardizedFileURL.resolvingSymlinksInPath()
    let safeSessions=safeHome.appendingPathComponent("sessions",isDirectory:true).resolvingSymlinksInPath()
    guard safeSessions.path.hasPrefix(safeHome.path.hasSuffix("/") ? safeHome.path : safeHome.path+"/") else { throw SourceIssue.incompatible }
    var result=[CodexRecord]()
    var scope = DesktopScope()
    for row in rows {
      guard let id=row["id"]?.string, !id.isEmpty, !excluding.contains(id) else { continue }
      if isArchived(row) || isChild(row) { continue }
      let source=lower(row["source"]?.string ?? "")
      guard CodexSessionAdmission.userCreated(row["thread_source"]?.string),
            !["ephemeral","is_ephemeral"].contains(where: { key in
              guard let flag = row[key] else { return false }
              return (flag.number ?? 0) != 0 || !["","false","0"].contains(lower(flag.string ?? ""))
            }) else { continue }
      let rowOriginator=row["originator"]?.string
      var originator=lower((rowOriginator?.isEmpty == false ? rowOriginator : nil) ?? "")
      let sourceKind=sourceKind(source)
      if sourceKind.contains("subagent") || sourceKind.contains("sub_agent") { continue }
      let needsMetadata=originator.isEmpty && (sourceKind=="vscode" || sourceKind.isEmpty)
      func clientForOrigin() -> AgentClient? {
        if (originator == "kettu" || originator == "orca"),
           managers[id.lowercased()]?.contains(originator) == true { return .desktop }
        return classify(source:sourceKind,originator:originator)
      }
      if !needsMetadata, clientForOrigin()==nil { continue }
      guard let rolloutText=row["rollout_path"]?.string, !rolloutText.isEmpty else { continue }
      let rollout=URL(fileURLWithPath:rolloutText.hasPrefix("/") ? rolloutText : home.appendingPathComponent(rolloutText).path)
      // Resolve relative references against the same canonical root used
      // above. macOS folds /private/var into /var only for existing paths;
      // a yet-to-be-created log must not invalidate a verified catalog row.
      let candidate = rolloutText.hasPrefix("/") ? rollout : safeHome.appendingPathComponent(rolloutText)
      let safeRollout = candidate.standardizedFileURL.resolvingSymlinksInPath()
      guard safeRollout.path.hasPrefix(safeSessions.path.hasSuffix("/") ? safeSessions.path : safeSessions.path+"/") else { continue }
      let first=needsMetadata ? (metadata[safeRollout] ?? readFirstMetadata(safeRollout)) : nil
      if let first { metadata[safeRollout]=first }
      if originator.isEmpty { originator=lower(first?.originator ?? "") }
      guard let client=clientForOrigin() else { continue }
      let indexed = parseDate(row["updated_at_ms"]) ?? parseDate(row["updated_at"]) ?? parseDate(row["updatedAt"]) ?? parseDate(row["created_at"])
      let desktop = client == .desktop && ["codex desktop","codex_work_desktop"].contains(originator)
        && (sourceKind.isEmpty || sourceKind == "vscode")
        && valueString(row["attached_thread_parent_id"])?.isEmpty != false
      if desktop, let indexed {
        scope.observe(row, at:indexed)
      }
      let updated=indexed ?? (try? rollout.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
      let receipt=receipts[id]
      let name=CardContent.sessionTitle(row["name"]?.string)
      let title=name ?? CardContent.sessionTitle(row["title"]?.string) ?? CardContent.sessionTitle(first?.title)
        ?? CardContent.firstRequest(row["first_user_message"]?.string) ?? ""
      if CodexSessionAdmission.internalHeading(title, row["title"]?.string, row["first_user_message"]?.string) { continue }
      let projectID=valueString(row["project_id"])
      result.append(CodexRecord(id:id,client:client,title:title,cwd:row["cwd"]?.string ?? first?.cwd ?? "",rollout:rollout,updated:updated,firstUnread:receipt?.firstUnread,lastPublished:receipt?.lastPublished,nativeDesktop:desktop,projectID:projectID))
    }
    if legacyOnly {return result}
    excludedIDs = Set((rows + omitted).compactMap { scope.excludes($0) ? $0["id"]?.string?.lowercased() : nil })
    result.removeAll { excludedIDs.contains($0.id.lowercased()) }
    return result.sorted { $0.updated > $1.updated }
  }
}

private struct DBValue { let string:String?; let number:Double? }
private typealias DBRow=[String:DBValue]
private struct FirstMetadata { let originator:String?; let title:String?; let cwd:String? }
private struct Receipt { let firstUnread:String?; let lastPublished:String? }

// The thread index has creator IDs, not a login session. Use the newest
// complete native desktop evidence in this snapshot only. A timestamp tie
// across accounts must not pick a winner by incidental SQLite row order.
private struct DesktopScope {
  private struct Identity: Equatable {
    let user: String?
    let account: String?

    init(_ row: DBRow) {
      func field(_ key: String) -> String? {
        guard let id = valueString(row[key])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else { return nil }
        return id
      }
      user = field("creator_user_id")
      account = field("creator_account_id")
    }
  }

  private var newest: Date?
  private var current: Identity?

  mutating func observe(_ row: DBRow, at date: Date) {
    guard date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 > 0,
          date >= (newest ?? .distantPast) else { return }
    let identity = Identity(row)
    guard identity.user != nil, identity.account != nil else { return }
    if newest != date {
      newest = date
      current = identity
    } else if current != identity {
      current = nil
    }
  }

  func excludes(_ row: DBRow) -> Bool {
    guard newest != nil else { return false }
    let identity = Identity(row)
    return (identity.user != nil && identity.user != current?.user) ||
           (identity.account != nil && identity.account != current?.account)
  }
}

private func query(_ db:OpaquePointer,_ sql:String) throws -> [DBRow] {
  var statement:OpaquePointer?
  guard SQLitePolicy.prepare(db,sql,-1,&statement,nil)==SQLITE_OK, let statement else { throw SourceIssue.sqlite(db) }
  defer { sqlite3_finalize(statement) }
  var rows=[DBRow]()
  var step=SQLitePolicy.step(statement)
  while step==SQLITE_ROW {
    var row=DBRow()
    for i in 0..<sqlite3_column_count(statement) {
      let name=String(cString:sqlite3_column_name(statement,i))
      switch sqlite3_column_type(statement,i) {
      case SQLITE_TEXT: row[name]=DBValue(string:String(cString:sqlite3_column_text(statement,i)),number:nil)
      case SQLITE_INTEGER,SQLITE_FLOAT: row[name]=DBValue(string:nil,number:sqlite3_column_double(statement,i))
      default: row[name]=DBValue(string:nil,number:nil)
      }
    }
    rows.append(row)
    step=SQLitePolicy.step(statement)
  }
  guard step==SQLITE_DONE else { throw SourceIssue.sqlite(db) }
  return rows
}
private func lower(_ value:String)->String { value.lowercased() }
private func isArchived(_ row:DBRow)->Bool {
  for key in ["archived_at","archive_at"] { if row[key]?.string?.isEmpty == false || (row[key]?.number.map{$0 != 0} ?? false) { return true } }
  for key in ["archived","is_archived"] { if row[key]?.number == 1 || row[key]?.string == "1" || row[key]?.string?.lowercased()=="true" { return true } }
  return false
}
private func isChild(_ row:DBRow)->Bool {
  for key in ["parent_thread_id","parent_id"] {
    if let s=row[key]?.string, !s.isEmpty { return true }
    if row[key]?.number != nil { return true }
  }
  for key in ["is_subagent","is_sub_agent"] where row[key]?.number == 1 || row[key]?.string?.lowercased()=="true" { return true }
  for key in ["thread_kind","kind"] where row[key]?.string?.lowercased().contains("subagent")==true { return true }
  return false
}
private func sourceKind(_ source:String)->String {
  if let data=source.data(using:.utf8), let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
    return lower((object["kind"] as? String) ?? (object["type"] as? String) ?? source)
  }
  return source
}
private func classify(source:String,originator:String) -> AgentClient? {
  if originator=="codex-tui" { return .cli }
  if originator=="codex desktop" || originator=="codex_work_desktop" { return .desktop }
  if source=="exec" || source=="cli" { return .cli }
  return nil
}
private func readFirstMetadata(_ url:URL)->FirstMetadata? {
  guard let data=metadataPrefix(url),let line=data.split(separator:10,maxSplits:1).first,
        let json=try? JSONSerialization.jsonObject(with:Data(line)) as? [String:Any],
        json["type"] as? String == "session_meta" else {return nil}
  let payload=(json["payload"] as? [String:Any]) ?? json
  let originator=payload["originator"] as? String ?? payload["source"] as? String
  return FirstMetadata(originator:originator,title:payload["title"] as? String,cwd:payload["cwd"] as? String)
}
private func parseDate(_ value:DBValue?)->Date? {
  if let n=value?.number { return Date(timeIntervalSince1970:n > 10_000_000_000 ? n/1000:n) }
  guard let s=value?.string else{return nil}
  if let n=Double(s) { return Date(timeIntervalSince1970:n > 10_000_000_000 ? n/1000:n) }
  let f=ISO8601DateFormatter(); return f.date(from:s)
}
private func readReceipts(_ db:OpaquePointer,columns:Set<String>) throws -> [String:Receipt] {
  guard columns.contains("thread_id") else{throw SourceIssue.incompatible}
  let aliases:[String:[String]]=["firstUnread":["first_unread_turn","first_unread","first_unread_id","first_unread_message_id","first_unread_event_id"],"lastPublished":["last_published_turn","last_published","last_published_id","last_published_message_id","last_published_event_id"]]
  let first=aliases["firstUnread"]!.first(where:columns.contains), last=aliases["lastPublished"]!.first(where:columns.contains)
  guard first != nil else{throw SourceIssue.incompatible}
  let selected=( ["thread_id"] + [first,last].compactMap{$0} ).map{"\"\($0)\""}.joined(separator:",")
  var output=[String:Receipt]()
  for row in try query(db,"SELECT \(selected) FROM thread_read_receipts") {
    guard let id=row["thread_id"]?.string else{continue}
    output[id]=Receipt(firstUnread:first.flatMap{valueString(row[$0])},lastPublished:last.flatMap{valueString(row[$0])})
  }
  return output
}
private func valueString(_ value:DBValue?)->String? { value?.string ?? value?.number.map{String($0)} }
