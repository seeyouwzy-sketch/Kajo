import AppKit
import SQLite3

/// Grok Build Agents Window uses the Cursor profile. Never use a path supplied
/// by a hook or an index entry. Only a main chat's canonical log is eligible.
final class GrokWindow {
  static let bundleID = "com.todesktop.230313mzl4w4u92"
  static func key(_ id: String) -> String { "window:" + id.lowercased() }
  static func installed(home: URL) -> URL? {
    for base in [
      URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
    ] {
      let app = base.appendingPathComponent("Grok Build.app")
      if Bundle(url: app)?.bundleIdentifier == bundleID { return app }
    }
    return nil
  }

  private let home: URL
  private var cache = [String: (stamp: GrokFile.Stamp, generation: String, turn: Turn)]()
  private(set) var partial = false
  private(set) var confirmedHiddenIDs = Set<String>()
  private var sawRenderer = false
  private let visibility = NSLock()
  private var withdrawn = Set<String>()
  init(home: URL) {
    self.home =
      home.path.hasPrefix("/var/") || home.path.hasPrefix("/tmp/")
      ? URL(fileURLWithPath: "/private" + home.path, isDirectory: true) : home
  }

  private struct Entry {
    let id: String
    let generation: String
    let name: String?
    let phase: AgentPhase
    let read: ReadState
    let updated: Date
    let created: Date
  }

  private func legacyIndex() throws -> [Entry]? {
    let url = home.appendingPathComponent(
      "Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    if ReadOnlySQLiteConnection.fileStatus(url.path) == .missing { return nil }
    guard GrokFile.isDirectory(url.deletingLastPathComponent()),
      let db = ReadOnlySQLiteConnection(url: url)
    else { throw SourceIssue.unavailable }
    defer { db.close() }
    try SQLitePolicy.verify(db.handle, .grokWindow, url)
    // Select only session metadata. Do not materialize other keys, draft
    // text, model context, attached files or tool calls in Kajo.
    let sql = """
      SELECT substr(key,14), json_extract(value,'$.latestChatGenerationUUID'),
        json_extract(value,'$.name'), json_extract(value,'$.status'),
        json_type(value,'$.hasUnreadMessages'), json_extract(value,'$.lastUpdatedAt'),
        json_extract(value,'$.createdAt')
      FROM cursorDiskKV
      WHERE key GLOB 'composerData:*' AND length(key)=49 AND
        CASE WHEN json_valid(value) THEN
          json_extract(value,'$._v')=18 AND key='composerData:'||json_extract(value,'$.composerId')
          AND json_type(value,'$.isNAL')='true' AND json_type(value,'$.isDraft')='false'
          AND coalesce(json_type(value,'$.isArchived'),'false')='false'
          AND coalesce(json_type(value,'$.isDeleted'),'false')='false'
          AND coalesce(json_type(value,'$.isHidden'),'false')='false'
          AND coalesce(json_type(value,'$.isSubagent'),'false')='false'
          AND coalesce(json_type(value,'$.isBestOfNSubcomposer'),'false')='false'
          AND json_extract(value,'$.parentComposerId') IS NULL
          AND json_type(value,'$.createdAt')='integer' AND json_type(value,'$.lastUpdatedAt')='integer'
        ELSE 0 END
      """
    var stmt: OpaquePointer?
    guard SQLitePolicy.prepare(db.handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw SourceIssue.sqlite(db.handle)
    }
    defer { sqlite3_finalize(stmt) }
    func text(_ i: Int32) -> String? {
      guard sqlite3_column_type(stmt, i) == SQLITE_TEXT, let p = sqlite3_column_text(stmt, i) else {
        return nil
      }
      return String(
        bytes: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(stmt, i))),
        encoding: .utf8)
    }
    var result = [Entry]()
    while true {
      switch SQLitePolicy.step(stmt) {
      case SQLITE_DONE: return result
      case SQLITE_ROW:
        guard let id = text(0), UUID(uuidString: id) != nil,
          let turn = text(1), UUID(uuidString: turn) != nil,
          let modified = GrokData.date(sqlite3_column_int64(stmt, 5), milliseconds: true),
          let created = GrokData.date(sqlite3_column_int64(stmt, 6), milliseconds: true)
        else { continue }
        let receipt: ReadState = text(4) == "true" ? .unread : text(4) == "false" ? .read : .unknown
        result.append(
          Entry(
            id: id, generation: turn, name: CardContent.name(text(2)),
            phase: text(3) == "generating" ? .running : GrokData.phase(text(3)) ?? .unknown,
            read: receipt, updated: modified,
            created: created))
      default: throw SourceIssue.sqlite(db.handle)
      }
    }
  }

  private func files(_ ids: Set<String>, at root: URL) -> [String: URL] {
    func children(_ directory: URL) -> [URL] {
      guard GrokFile.isDirectory(directory) else { return [] }
      return
        (try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil,
          options: .skipsHiddenFiles)) ?? []
    }
    var paths = [String: URL]()
    var ambiguous = Set<String>()
    guard !ids.isEmpty else { return paths }
    for project in children(root) {
      for folder in children(project.appendingPathComponent("agent-transcripts")) {
        let id = folder.lastPathComponent
        guard ids.contains(id), GrokFile.isDirectory(folder) else { continue }
        if paths[id] != nil { ambiguous.insert(id) }
        paths[id] = folder.appendingPathComponent(id + ".jsonl")
      }
    }
    for id in ambiguous { paths.removeValue(forKey: id) }
    return paths
  }

  private struct Turn {
    var prompt: String?
    var reply = ""
    var phase: AgentPhase = .unknown
    var boundary: Int?
    var ordinal = 0
  }

  private func scan(_ url: URL, history: HistoryDocument? = nil, cancelled: () -> Bool = { false })
    throws -> Turn
  {
    var turn = Turn()
    try HistoryLines.scan(
      url.path, document: history ?? HistoryDocument(), format: .grokWindow, cancelled: cancelled
    ) { row, line in
      if row["type"] as? String == "turn_ended" {
        switch row["status"] as? String {
        case "success", "completed": turn.phase = .completed
        case "aborted", "cancelled", "canceled": turn.phase = .interrupted
        case "error", "failed": turn.phase = .failed
        default: turn.phase = .unknown
        }
        return
      }
      guard let role = row["role"] as? String, let message = row["message"] as? GrokJSON,
        let parts = message["content"] as? [GrokJSON]
      else { return }
      if role == "user" {
        turn = Turn(ordinal: turn.ordinal)
        for part in parts.reversed() where part["type"] as? String == "text" {
          guard let raw = part["text"] as? String,
            let start = raw.range(of: "<user_query>", options: .backwards),
            let end = raw.range(of: "</user_query>", range: start.upperBound..<raw.endIndex)
          else { continue }
          let q = CardContent.request(
            String(raw[start.upperBound..<end.lowerBound]), full: history != nil)
          guard !q.isEmpty else { break }
          turn = Turn(prompt: q, phase: .running, boundary: line, ordinal: turn.ordinal + 1)
          history?.add("host-\(turn.ordinal)", question: q)
          break
        }
      } else if role == "assistant", turn.boundary != nil {
        let text = parts.compactMap {
          $0["type"] as? String == "text" ? $0["text"] as? String : nil
        }
        let visible = sanitizeVisibleText(text.joined(separator: "\n"))
        if !visible.isEmpty {
          turn.reply = String(visible.prefix(4000))
          history?.add("host-\(turn.ordinal)", reply: visible)
        }
      }
    }
    return turn
  }

  // New desktop builds write host-native sessions alongside migrated chats.
  // The host manifest controls visibility. A migrated chat can still have
  // its only transcript in the old profile. Never join chats by title.
  private struct Native {
    let id: String
    let title: String?
    let created: Date
    let updated: Date
    let migrated: Bool
  }

  private struct Catalog {
    var legacy = [Entry]()
    var native = [Native]()
    var migrating = [Native]()
    var paths = [String: URL]()
    var partial = false
    var hidden = Set<String>()
    var hasRenderer = false
    var denied = Set<String>()
  }

  private func catalog() throws -> Catalog {
    let host = home.appendingPathComponent(".grok/agent-host-daemon")
    let sessions = host.appendingPathComponent("sessions")
    var result = Catalog()
    var owned = Set<String>()
    var metadata = [Native]()
    if GrokFile.isDirectory(sessions) {
      for folder in try FileManager.default.contentsOfDirectory(
        at: sessions, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
      {
        let id = folder.lastPathComponent
        guard UUID(uuidString: id) != nil else { continue }
        owned.insert(Self.key(id))
        guard GrokFile.isDirectory(folder),
          let bytes = GrokFile(folder.appendingPathComponent("meta.json"))?.bytes(limit: 1 << 20),
          let row = GrokData.object(bytes), AgentLogFormat.number(row["schemaVersion"]) == 1,
          row["sessionId"] as? String == id, AgentLogFormat.flag(row["isArchived"]),
          let origin = row["origin"] as? String,
          ["host-native", "migrated-from-renderer-cas"].contains(origin),
          let start = AgentLogFormat.number(row["createdAtMs"]),
          let update = AgentLogFormat.number(row["updatedAtMs"]), start <= update,
          let created = GrokData.date(start, milliseconds: true),
          let updated = GrokData.date(update, milliseconds: true)
        else {
          result.partial = true
          continue
        }
        if ["isArchived", "isHidden", "isDeleted"].contains(where: {
          AgentLogFormat.flag(row[$0]) && row[$0] as? Bool == true
        }) {
          result.hidden.insert(Self.key(id))
          continue
        }
        guard !GrokData.excluded(row), row["isDraft"] as? Bool != true,
          row["isHidden"] as? Bool != true, row["parentComposerId"] == nil
        else { continue }
        metadata.append(
          Native(
            id: id, title: CardContent.name(row["title"] as? String),
            created: created, updated: updated, migrated: origin == "migrated-from-renderer-cas"))
      }
    }
    let old: [Entry]
    do {
      let entries = try legacyIndex()
      result.hasRenderer = entries != nil
      old = entries ?? []
    } catch {
      // An explicit host archive remains authoritative even when the
      // legacy index is down and there are no other visible native rows.
      guard !metadata.isEmpty || !result.hidden.isEmpty else { throw error }
      result.partial = true
      old = []
    }
    let newer = files(Set(metadata.map(\.id)), at: host.appendingPathComponent("projects"))
    let migrated = Set(metadata.filter { $0.migrated && newer[$0.id] == nil }.map(\.id))
    // An archived host conversation must not leak back through a legacy
    // renderer copy while its visibility manifest rotates or disappears.
    let visible = metadata.map { Self.key($0.id) }
    result.denied = visibility.withLock { withdrawn }.subtracting(visible).union(result.hidden)
    result.legacy = old.filter {
      let key = Self.key($0.id)
      return !result.denied.contains(key) && (!owned.contains(key) || migrated.contains($0.id))
    }
    let retained = Set(result.legacy.map(\.id))
    result.native = metadata.filter { !retained.contains($0.id) }
    result.migrating = metadata.filter { retained.contains($0.id) }
    let previous = files(
      retained.union(migrated), at: home.appendingPathComponent(".cursor/projects"))
    result.paths = previous.merging(newer) { _, new in new }
    return result
  }

  private struct Flight {
    let generation: String
    let start: Date
    let ordinal: Int
    var stop: Date?
    var result: AgentPhase?
  }
  private var flights = [String: Flight]()
  private var nativeCache = [String: (stamp: GrokFile.Stamp, turn: Turn)]()
  private var ordinals = [String: Int]()

  // The pipe carries digests only. A hook can refine an admitted local session
  // but cannot introduce a path, message, or an unlisted conversation.
  func receive(_ events: [HookPulse], now: Date) {
    flights = flights.filter {
      $0.value.result != nil || now.timeIntervalSince($0.value.start) < 1800
    }
    for event in events where event.source == "grok-window" && event.client == .desktop {
      guard let key = event.conversation, let generation = event.identity,
        (-5...120).contains(now.timeIntervalSince(event.at))
      else { continue }
      if event.event == "beforeSubmitPrompt" {
        if let prior = flights[key], prior.generation == generation || prior.start >= event.at {
          continue
        }
        if flights.count >= 256, let first = flights.min(by: { $0.value.start < $1.value.start }) {
          flights.removeValue(forKey: first.key)
        }
        flights[key] = Flight(
          generation: generation, start: event.at, ordinal: (ordinals[key] ?? 0) + 1)
      } else if event.event == "stop", let result = event.phase, result.isTerminal,
        var current = flights[key], current.generation == generation, current.start <= event.at,
        current.stop == nil
      {
        current.stop = event.at
        current.result = result
        flights[key] = current
      }
    }
  }

  private func nativeSessions(_ catalog: Catalog, now: Date) -> [AgentSession] {
    partial = partial || catalog.partial
    var keep = [String: (stamp: GrokFile.Stamp, turn: Turn)]()
    var counts = [String: Int]()
    var rows = [AgentSession]()
    for item in catalog.native where item.updated <= now.addingTimeInterval(300) {
      let id = Self.key(item.id)
      let key = HookPulse.digest(id)
      var turn = Turn()
      var updated = item.updated
      if let path = catalog.paths[item.id], let file = GrokFile(path) {
        do {
          if let cached = nativeCache[path.path], cached.stamp == file.stamp {
            turn = cached.turn
          } else {
            turn = try scan(path)
            guard GrokFile(path)?.stamp == file.stamp else { continue }
          }
          keep[path.path] = (file.stamp, turn)
          let date = Date(
            timeIntervalSince1970: Double(file.stamp.seconds) + Double(file.stamp.nanos) / 1e9)
          if date <= now.addingTimeInterval(300) { updated = max(updated, date) }
        } catch {
          partial = true
          continue
        }
      }
      counts[key] = turn.ordinal
      var start: Date? = turn.ordinal == 1 ? item.created : nil
      // Host transcripts can end with plain assistant text. Without a matching
      // stop, text alone proves neither ongoing work nor a fresh completion.
      var phase: AgentPhase = turn.phase.isTerminal ? turn.phase : .unknown
      if let flight = flights[key], flight.ordinal >= turn.ordinal,
        flight.result != nil || now.timeIntervalSince(flight.start) < 900
      {
        if turn.ordinal < flight.ordinal { turn = Turn(ordinal: flight.ordinal) }
        start = flight.start
        updated = max(updated, flight.stop ?? flight.start)
        phase = flight.result ?? (turn.phase.isTerminal ? turn.phase : .running)
      } else if turn.boundary == nil {
        continue
      }
      rows.append(
        AgentSession(
          provider: .grok, id: id, client: .desktop,
          title: item.title ?? CardContent.name(turn.prompt) ?? "Grok Build", cwd: "",
          turnID: "host-\(turn.ordinal)", phase: phase, message: turn.reply, read: .unknown,
          started: start, updated: updated, prompt: turn.prompt))
    }
    nativeCache = keep
    ordinals = counts
    return rows
  }

  func sessions(now: Date) throws -> [AgentSession] {
    partial = false
    confirmedHiddenIDs.removeAll()
    var catalog = try catalog()
    if sawRenderer && !catalog.hasRenderer { partial = true }
    if catalog.hasRenderer { sawRenderer = true }
    visibility.withLock { withdrawn = catalog.denied }
    confirmedHiddenIDs = catalog.hidden
    // Before the first host transcript is flushed, a migrated conversation
    // still points at the previous renderer answer. Suppress it during handoff.
    for item in catalog.migrating {
      guard let flight = flights[HookPulse.digest(Self.key(item.id))],
        now.timeIntervalSince(flight.stop ?? flight.start) < (flight.stop == nil ? 900 : 15)
      else { continue }
      catalog.paths.removeValue(forKey: item.id)
      catalog.legacy.removeAll { $0.id == item.id }
      catalog.native.append(item)
    }
    let entries = catalog.legacy
    let paths = catalog.paths
    var keep = [String: (stamp: GrokFile.Stamp, generation: String, turn: Turn)]()
    var result = [AgentSession]()
    for entry in entries where entry.updated <= now.addingTimeInterval(300) {
      var turn = Turn()
      var updated = entry.updated
      if let url = paths[entry.id], let file = GrokFile(url) {
        do {
          if let old = cache[url.path], old.stamp == file.stamp {
            // The index can advance before the transcript. An unchanged file
            // must never give the previous reply to a different generation.
            keep[url.path] = old
            if old.generation == entry.generation { turn = old.turn }
          } else {
            turn = try scan(url)
            guard GrokFile(url)?.stamp == file.stamp else { continue }
            keep[url.path] = (file.stamp, entry.generation, turn)
          }
          let modified = Date(
            timeIntervalSince1970: Double(file.stamp.seconds) + Double(file.stamp.nanos) / 1e9)
          if modified <= now.addingTimeInterval(300) { updated = max(updated, modified) }
          // The desktop can publish a new generation before replacing
          // the previous transcript. Do not reuse that earlier answer.
          if entry.phase == .running && turn.phase.isTerminal { turn = Turn() }
        } catch {
          partial = true
          continue
        }
      }
      guard turn.boundary != nil || entry.phase.isActive else { continue }
      var phase = entry.phase == .unknown ? turn.phase : entry.phase
      if phase == .running && now.timeIntervalSince(updated) > 900 { phase = .unknown }
      phase = phase.verifiedWait(since: updated, now: now)
      var session = AgentSession(
        provider: .grok, id: Self.key(entry.id), client: .desktop,
        title: entry.name ?? CardContent.name(turn.prompt) ?? "Grok Build", cwd: "",
        turnID: entry.generation, phase: phase, message: turn.reply, read: entry.read,
        started: turn.boundary == 0 ? entry.created : nil, updated: updated, prompt: turn.prompt)
      if turn.boundary != nil { session.historyTurnID = "host-\(turn.ordinal)" }
      result.append(session)
    }
    cache = keep
    result += nativeSessions(catalog, now: now)
    return result
  }

  func history(_ batch: HistoryBatch) throws {
    for (id, url) in try catalog().paths
    where !batch.cancelled() && batch.wants(Self.key(id), client: .desktop) {
      let doc = HistoryDocument()
      guard (try? scan(url, history: doc, cancelled: batch.cancelled)) != nil, !batch.cancelled()
      else { continue }
      batch.emit(Self.key(id), doc)
    }
  }

  func activate(_ id: String, completion: @escaping (JumpIssue?) -> Void) {
    // There is no verified per-chat URI. Only activate the signed-in desktop app.
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      let valid = (try? catalog().paths.keys.contains { Self.key($0) == id }) == true
      DispatchQueue.main.async { [self] in
        guard valid else { completion(.sourceUnavailable); return }
        guard let app = Self.installed(home: home) else { completion(.unavailable); return }
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { running, error in
          completion(error == nil && running?.bundleIdentifier == Self.bundleID ? nil : .unavailable)
        }
      }
    }
  }
}
