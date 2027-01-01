import Foundation
import SQLite3

func verifyGrokWindow(_ check: (Bool, String) -> Void) {
  let fm = FileManager.default
  let tmp = fm.temporaryDirectory.path
  let home = URL(fileURLWithPath: tmp.hasPrefix("/var/") ? "/private" + tmp : tmp)
    .appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: home) }
  do {
    let kind = ManagedConfigKind.grokWindowHooks
    let path = kind.targetURL(home: home)
    let existing = Data(
      #"{"version":1,"hooks":{"stop":[{"command":"user command"}],"sessionEnd":[]},"extra":42}"#
        .utf8)
    try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    try existing.write(to: path)
    let manager = ConfigPatchManager(
      home: home, supportRoot: home.appendingPathComponent("support"),
      executablePath: "/fixture/Kajo")
    let install = manager.connect([kind])
    let merged = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? GrokJSON
    let hooks = merged?["hooks"] as? [String: [GrokJSON]]
    check(
      install.issues.isEmpty && kind.hookName == "grok-window" && hooks?["stop"]?.count == 2
        && hooks?["stop"]?.first?["command"] as? String == "user command"
        && kind.events.allSatisfy {
          (hooks?[$0]?.last?["command"] as? String)?.hasSuffix("--record-hook grok-window") == true
        } && manager.connect([kind]).changed.isEmpty
        && !fm.fileExists(atPath: ManagedConfigKind.grokHooks.targetURL(home: home).path),
      "Grok desktop direct handlers are separate from CLI, preserve user settings and install once")
    try manager.revert(kind)
    check((try Data(contentsOf: path)) == existing, "Grok desktop exact rollback")
    let id = UUID().uuidString.lowercased()
    let generation = UUID().uuidString.lowercased()
    let dbFile = home.appendingPathComponent(
      "Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    try fm.createDirectory(
      at: dbFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Each mutation owns its connection. The simulated renderer can be
    // moved away and back between writes without reusing a stale vnode.
    func run(_ sql: String) throws {
      var pointer: OpaquePointer?
      defer { sqlite3_close(pointer) }
      guard sqlite3_open(dbFile.path, &pointer) == SQLITE_OK, let db = pointer else {
        throw SourceIssue.unavailable
      }
      guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw SourceIssue.unavailable }
    }
    try run("CREATE TABLE cursorDiskKV(key TEXT PRIMARY KEY,value TEXT,extra TEXT)")
    let now = Date()
    let ms = Int64(now.timeIntervalSince1970 * 1000)
    func put(_ phase: String, _ read: Bool, _ archived: Bool = false) throws {
      let data: GrokJSON = [
        "_v": 18, "composerId": id, "latestChatGenerationUUID": generation, "isNAL": true,
        "isDraft": false, "isArchived": archived, "name": "task", "status": phase,
        "hasUnreadMessages": !read,
        "createdAt": ms - 3000, "lastUpdatedAt": ms - 1000,
      ]
      let value = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
      try run(
        "INSERT OR REPLACE INTO cursorDiskKV(key,value) VALUES('composerData:\(id)','\(value)')")
    }
    try put("running", true)
    let root = home.appendingPathComponent(".cursor/projects/demo/agent-transcripts/" + id)
    let file = root.appendingPathComponent(id + ".jsonl")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let adapter = GrokAdapter(
      home: home.appendingPathComponent(".grok"), window: GrokWindow(home: home), now: { now })
    let loading = try adapter.snapshot()
    check(
      loading.count == 1 && loading.first?.phase == .running && loading.first?.client == .desktop,
      "Grok desktop before transcript flush")
    func signal(_ name: String, _ gen: String = generation) throws -> HookPulse {
      let data = try JSONSerialization.data(withJSONObject: [
        "hook_event_name": name, "conversation_id": id, "generation_id": gen, "status": "completed",
      ])
      guard let pulse = ProviderHook.decode(kind.hookName, data: data, now: now) else {
        throw SourceIssue.incompatible
      }
      return pulse
    }
    var state = HookState()
    state.receive([try signal("stop", UUID().uuidString)], now: now)
    check(
      state.project(loading, provider: .grok, now: now).first?.phase == .running,
      "Grok ignores foreign turn")
    state.receive(
      [try signal("beforeSubmitPrompt"), try signal("afterAgentResponse"), try signal("stop")],
      now: now)
    check(
      state.project(loading, provider: .grok, now: now).first?.phase == .completed,
      "Grok official stop matches desktop generation")
    let user =
      #"{"role":"user","message":{"content":[{"type":"text","text":"hidden<user_query>hello</user_query>"}]}}"#
    let reply =
      #"{"role":"assistant","message":{"content":[{"type":"thinking","text":"hidden"},{"type":"text","text":"answer"}]}}"#
    let end = #"{"type":"turn_ended","status":"success"}"#
    func write(_ lines: [String]) throws {
      try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    }
    try write([user, reply, end])
    try put("completed", false)
    let rows = try adapter.snapshot()
    let history = try historyFixture(adapter, rows.first)
    check(
      rows.count == 1 && rows[0].title == "task" && rows[0].prompt == "hello"
        && rows[0].message == "answer" && rows[0].row(now: now).blue
        && history.matches("hidden").isEmpty && history.matches("answer").count == 1,
      "Grok desktop indexed, one public reply, native unread and history")
    try put("completed", true)
    check(try adapter.snapshot().first?.row(now: now).s == 8, "Grok desktop native read")
    try put("completed", true, true)
    check(try adapter.snapshot().isEmpty, "Grok archived disappears")
    try put("completed", true)
    try write([user, #"{"role":"assistant","message":false}"#, end])
    check(
      try adapter.snapshot().isEmpty && adapter.snapshotIssue == .partial,
      "Grok malformed transcript isolated")
    try write([user, reply, end])
    let host = home.appendingPathComponent(".grok/agent-host-daemon")
    let newID = UUID().uuidString.lowercased()
    func metadata(_ chat: String, migrated: Bool = false, archived: Bool = false, version: Int = 1)
      throws
    {
      let folder = host.appendingPathComponent("sessions/" + chat)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      let object: GrokJSON = [
        "schemaVersion": version, "sessionId": chat,
        "origin": migrated ? "migrated-from-renderer-cas" : "host-native",
        "title": "task", "createdAtMs": ms - 2000, "updatedAtMs": ms - 1000, "isArchived": archived,
      ]
      try JSONSerialization.data(withJSONObject: object).write(
        to: folder.appendingPathComponent("meta.json"), options: .atomic)
    }
    try metadata(id, migrated: true)
    try metadata(newID)
    let native = host.appendingPathComponent(
      "projects/home/agent-transcripts/" + newID + "/" + newID + ".jsonl")
    try fm.createDirectory(
      at: native.deletingLastPathComponent(), withIntermediateDirectories: true)
    let question = user.replacingOccurrences(
      of: "hidden", with: "<message_address>001</message_address>")
    let lines = question + "\n" + reply + "\n"
    try Data(lines.utf8).write(to: native)
    let multi = MultiAgentAdapter(adapters: [adapter])
    let tracker = LocalCompletionTracker()
    func snapshot(_ time: Date) -> [AgentSession] {
      tracker.reconcile(multi.snapshotDetailed(now: time), now: time)
    }
    let baseline = snapshot(now)
    let hostID = GrokWindow.key(newID)
    check(
      baseline.count == 2 && Set(baseline.map(\.id)).count == 2
        && baseline.allSatisfy { $0.title == "task" && $0.row(now: now).s == 8 },
      "Grok same-title host and migrated sessions, no cold alert or duplicate")
    try run("ALTER TABLE cursorDiskKV RENAME COLUMN value TO unavailable")
    let withoutIndex = try adapter.snapshot()
    check(withoutIndex.contains { $0.id == hostID && $0.message == "answer" } && adapter.snapshotIssue == .partial,
          "Grok host-native session survives renderer schema change")
    try run("ALTER TABLE cursorDiskKV RENAME COLUMN unavailable TO value")
    check(try adapter.snapshot().count == 2 && adapter.snapshotIssue == nil,
          "Grok renderer retries on next poll with native sessions intact")
    let fresh = baseline.first { $0.id == hostID }
    let hostDoc = try historyFixture(adapter, fresh)
    check(
      fresh?.prompt == "hello" && fresh?.message == "answer" && hostDoc.matches("hello").count == 1,
      "Grok native transcript without turn_ended")
    func emit(_ event: String, _ gen: String, _ seconds: Double) throws {
      let time = now.addingTimeInterval(seconds)
      let data = try JSONSerialization.data(withJSONObject: [
        "conversation_id": newID, "generation_id": gen,
        "hook_event_name": event, "status": "completed",
      ])
      guard let pulse = ProviderHook.decode(kind.hookName, data: data, now: time) else {
        throw SourceIssue.incompatible
      }
      let encoded = try JSONEncoder().encode(pulse)
      check(
        !String(decoding: encoded, as: UTF8.self).contains(newID) && encoded.count < 512,
        "Grok scoped hook contains no raw ID")
      multi.receive([pulse], now: time)
    }
    try emit("beforeSubmitPrompt", "second", 1)
    let green = snapshot(now.addingTimeInterval(1)).first { $0.id == hostID }
    check(
      green?.phase == .running && green?.message == "" && green?.turnID != fresh?.turnID,
      "Grok new hook hides previous answer")
    try emit("stop", "old", 1.5)
    check(
      snapshot(now.addingTimeInterval(1.5)).first { $0.id == hostID }?.phase == .running,
      "Grok late stop isolated")
    try Data((lines + lines.replacingOccurrences(of: "answer", with: "new answer")).utf8).write(
      to: native, options: .atomic)
    try emit("afterAgentResponse", "second", 2)
    check(
      snapshot(now.addingTimeInterval(2)).first { $0.id == hostID }?.phase == .running,
      "Grok partial reply is not a stop")
    try emit("stop", "second", 3)
    let finish = snapshot(now.addingTimeInterval(3))
    let blue = finish.first { $0.id == hostID }
    check(
      blue?.turnID == green?.turnID && blue?.message == "new answer" && blue?.phase == .completed
        && DotGrid(finish.map { $0.row(now: now) }).unread == 1,
      "Grok native verified turn green to blue")
    if let detail = blue?.row(now: now).live { tracker.acknowledge(detail) }
    check(
      snapshot(now.addingTimeInterval(4)).first { $0.id == hostID }?.read == .read,
      "Grok host receipt clears")
    let migration = try signal("beforeSubmitPrompt")
    multi.receive([migration], now: now)
    let handoff = snapshot(now.addingTimeInterval(5))
    let resumed = handoff.first { $0.id == GrokWindow.key(id) }
    check(
      handoff.count == 2 && resumed?.phase == .running && resumed?.message.isEmpty == true,
      "Grok migration waits for new transcript without replaying old text")
    try metadata(id, migrated: true, archived: true)
    check(try adapter.snapshot().map(\.id) == [hostID] && adapter.confirmedHiddenIDs == [GrokWindow.key(id)],
          "Grok host archive hides migrated cache and reports the precise withdrawal")
    try metadata(newID, version: 2)
    check(
      try adapter.snapshot().isEmpty && adapter.snapshotIssue == .partial && !adapter.confirmedHiddenIDs.contains(hostID),
      "Grok unrecognized native metadata rejected")
    try run("ALTER TABLE cursorDiskKV RENAME COLUMN value TO missing")
    check(try adapter.snapshot().isEmpty && adapter.confirmedHiddenIDs == [GrokWindow.key(id)],
          "a damaged renderer cannot erase explicit host withdrawal")
    try run("ALTER TABLE cursorDiskKV RENAME COLUMN missing TO value")
    let moved = dbFile.appendingPathExtension("offline")
    try fm.moveItem(at: dbFile, to: moved)
    check(try adapter.snapshot().isEmpty && adapter.confirmedHiddenIDs == [GrokWindow.key(id)],
          "a missing renderer cannot erase explicit host withdrawal")
    try fm.moveItem(at: moved, to: dbFile)
    try fm.removeItem(at: host)
    check(try adapter.snapshot().isEmpty && adapter.confirmedHiddenIDs.isEmpty,
          "Grok missing host metadata cannot restore an archived migration from a renderer copy")
    try metadata(id, migrated: true)
    check(try adapter.snapshot().first?.id == GrokWindow.key(id), "Grok explicit host restore re-admits migration")
    try fm.removeItem(at: host)
    try run("ALTER TABLE cursorDiskKV RENAME COLUMN value TO missing")
    check(
      try adapter.snapshot().isEmpty && adapter.snapshotIssue == .partial,
      "Grok invalid legacy index returns no cached task")
    try run("ALTER TABLE cursorDiskKV RENAME COLUMN missing TO value")
    check(try adapter.snapshot().first?.id == GrokWindow.key(id) && adapter.snapshotIssue == nil,
          "Grok legacy index recovers without a manual reset")
    print("PASS Grok Build desktop lifecycle, native read, search, hooks, rollback and isolation")
  } catch { check(false, "Grok desktop fixture: \(error)") }
}
