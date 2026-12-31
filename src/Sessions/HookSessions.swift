import Foundation

/// Primary, bounded, in-memory observations. A new user turn can exist before
/// any index or transcript. Never bootstrap from a heartbeat or a tool result.
struct HookSessions {
  private struct Current {
    let source: String
    var client: AgentClient?
    var turn: String?
    let token: String
    let start: Date
    var updated: Date
    var phase: AgentPhase
    var prompt: String?
    var reply: String?
    var title: String?
    var cwd: String?
    var activity: AgentActivity?
    var pending = Set<String>()
    var resolved = Set<String>()
    var retired = [String]()
    var admitted = false
    var began = false
    var nativeTurn: String?
    var pairedMiniMax = false
    var previousNative: String?
  }
  let history: HookHistory?
  init(history: HookHistory? = nil) { self.history = history }
  private var sessions = [AgentProvider: [String: Current]]()
  // Stop and permission events usually carry no prompt. Retain turn tombstones
  // across new submissions, and a session fallback only for untagged events.
  private var ignoredCodex = [String: (at: Date, tagged: Bool)]()

  private mutating func ignoresCodex(_ event: HookPulse, now: Date) -> Bool {
    if let session = event.ignoredCodexSession {
      ignoredCodex = ignoredCodex.filter { now.timeIntervalSince($0.value.at) < 86400 }
      for key in [session, event.identity].compactMap({ $0 }) {
        if ignoredCodex.count >= 1024,
          let oldest = ignoredCodex.min(by: { $0.value.at < $1.value.at })
        {
          ignoredCodex.removeValue(forKey: oldest.key)
        }
        ignoredCodex[key] = (event.at, event.identity != nil)
      }
      return true
    }
    guard !ignoredCodex.isEmpty, let content = event.content else { return false }
    if let key = event.identity, let entry = ignoredCodex[key],
      now.timeIntervalSince(entry.at) < 86400
    {
      return true
    }
    let session = HookPulse.digest(content.session)
    guard let entry = ignoredCodex[session], now.timeIntervalSince(entry.at) < 86400 else {
      return false
    }
    if content.starts && event.at >= entry.at {
      ignoredCodex.removeValue(forKey: session)
      return false
    }
    return !entry.tagged || event.identity == nil
  }

  func hasRows(_ provider: AgentProvider) -> Bool {
    sessions[provider]?.isEmpty == false
  }

  mutating func receive(_ batch: [HookPulse], now: Date) {
    for event in batch {
      guard let provider = event.provider, (-5...120).contains(now.timeIntervalSince(event.at)),
        provider != .codex || !ignoresCodex(event, now: now),
        let content = event.content
      else { continue }
      let id = content.session
      var old = sessions[provider]?[id]
      // MiniMax desktop emits both command hooks and extension events. Bind
      // the two only on an exact generation, or contemporaneous, equal input.
      let pair = old.map { prior in
        provider == .minimax && content.starts && prior.phase.isActive &&
          prior.client != content.client && prior.prompt != nil && prior.prompt == content.prompt &&
          event.at.timeIntervalSince(prior.start) <= 3 &&
          (prior.turn == nil || content.turn == nil || prior.turn == content.turn)
      } ?? false
      if let prior = old {
        guard prior.updated <= event.at, prior.source == event.source,
          pair || prior.pairedMiniMax || content.client == nil || prior.client == nil || content.client == prior.client
        else { continue }
        if let turn = content.turn, prior.retired.contains(turn) { continue }
      }
      let explicitChange = old?.turn != nil && content.turn != nil && old?.turn != content.turn
      let duplicate = content.turn != nil && content.turn == old?.turn
      let queuedStart =
        event.event == "TurnStarted" && old?.turn == nil && old?.phase.isActive == true
      let newStart = content.starts && !duplicate && !queuedStart && !pair
      if !newStart && explicitChange { continue }
      if newStart || old == nil {
        guard
          content.starts || content.reply != nil || content.phase?.isWaiting == true
            || (content.phase?.isTerminal == true && (content.turn != nil || content.prompt != nil))
        else { continue }
        var retired = old?.retired ?? []
        if let prior = old?.turn { retired.append(prior) }
        let priorTitle = old?.title
        let priorNative = old?.nativeTurn
        old = Current(
          source: event.source, client: content.client, turn: content.turn,
          token: "hook-" + UUID().uuidString, start: event.at, updated: event.at,
          phase: content.phase ?? .running, title: priorTitle, retired: Array(retired.suffix(8)),
          began: content.starts, previousNative: priorNative)
      }
      guard var current = old else { continue }
      if current.phase.isTerminal && current.updated != event.at {
        // An explicitly identified failure or fresh blocking request may
        // correct a provisional completion. Never reopen from a late tool.
        if current.phase == .completed && duplicate && !content.starts &&
            (content.phase == .failed || (content.phase?.isWaiting == true && event.request != nil)) {
          current.phase = .running
          current.activity = nil
        } else {
          guard current.reply == nil, content.reply != nil, !content.starts else { continue }
        }
      }
      if current.turn == nil { current.turn = content.turn }
      current.title = content.title ?? current.title
      current.pairedMiniMax = current.pairedMiniMax || pair
      current.client = current.pairedMiniMax ? .desktop : content.client ?? current.client
      current.cwd = content.cwd ?? current.cwd
      current.prompt = content.prompt ?? current.prompt
      current.reply = content.reply ?? current.reply
      let request = event.request ?? ""
      if let phase = content.phase, !current.phase.isTerminal {
        if phase.isWaiting {
          guard !current.resolved.contains(request), current.pending.count < 64 else { continue }
          current.pending.insert(request)
        } else if phase.isTerminal {
          current.pending.removeAll()
        } else if !content.starts && event.source != "agy" {
          current.pending.remove(request)
          if !request.isEmpty && current.resolved.count < 64 { current.resolved.insert(request) }
        }
        if current.pending.isEmpty || phase.isWaiting { current.phase = phase }
      }
      current.activity = content.activity
      current.updated = event.at
      sessions[provider, default: [:]][id] = current
      if let history {
        if let initial = old?.token, old?.turn == nil, current.turn != nil, !newStart {
          history.discard(provider, id, turn: initial)
        }
        history.update(
          provider, id, turn: current.turn ?? current.token, prompt: current.prompt,
          answer: current.reply, time: current.updated)
      }
      if let group = sessions[provider], group.count > 256,
        let first = group.min(by: { $0.value.updated < $1.value.updated })
      {
        history?.remove(provider, first.key)
        sessions[provider]?.removeValue(forKey: first.key)
      }
    }
  }

  mutating func project(
    _ input: [AgentSession], provider: AgentProvider, now: Date,
    reliable: Bool, excluded: Set<String> = []
  ) -> [AgentSession] {
    guard let group = sessions[provider], !group.isEmpty else { return input }
    var output = input
    var positions = [String: Int]()
    for (i, item) in input.enumerated() { positions[item.id] = i }
    for (id, record) in group {
      let i = positions[id]
      let row = i.map { input[$0] }
      let age = now.timeIntervalSince(record.updated)
      // Respect removals after a confirmed join, not a damaged store.
      if excluded.contains(id.lowercased()) || age > 86400
        || (row == nil && reliable && record.admitted && age > 5)
      {
        history?.remove(provider, id)
        sessions[provider]?.removeValue(forKey: id)
        continue
      }
      let exact = record.turn != nil && record.turn == row?.turnID
      let named = record.source == "grok-window" || provider == .trae || record.turn == nil
      let matchingPrompt = record.prompt != nil && record.prompt == row?.prompt
      // A cached reply with the same prompt is not evidence of a new
      // generation. Only join anonymous events to a fresh observation.
      let nearStart =
        row.map {
          $0.updated >= record.start
            || ($0.updated >= record.start.addingTimeInterval(-1) && $0.phase.isActive
              && matchingPrompt)
        } ?? false
      // Antigravity floors event times to whole seconds. Retain an already
      // matched step on completion, even if the first poll missed its start.
      let bound = record.nativeTurn != nil && record.nativeTurn == row?.turnID
      let rounded = provider == .antigravity && matchingPrompt && row?.turnID != nil
        && row?.turnID != record.previousNative
        && (row?.started ?? .distantPast).timeIntervalSince1970 >= floor(record.start.timeIntervalSince1970)
      let priorStep = record.previousNative != nil && record.previousNative == row?.turnID
      let same = exact || (named && !priorStep && (bound || (record.nativeTurn == nil && (nearStart || rounded))))
      if let row {
        if let client = record.client, client != row.client { continue }
        if !same && row.turnID != nil
          && (!record.began || (row.started ?? row.updated) > record.updated.addingTimeInterval(1))
        {
          history?.remove(provider, id)
          sessions[provider]?.removeValue(forKey: id)
          continue
        }
        if same && reliable {
          sessions[provider]?[id]?.admitted = true
          if named { sessions[provider]?[id]?.nativeTurn = row.turnID }
        }
      }
      let joined = same ? row : nil
      var phase = record.phase.verifiedWait(since: record.updated, now: now)
      if phase == .running && age >= 900 { phase = .unknown }
      // A pending, structured native question must remain answerable.
      // A continuation/newer completion can supersede a tentative Stop.
      if let native = joined {
        if native.asyncQuestion != nil && !phase.isTerminal
          || native.phase.isWaiting && phase == .running
          || native.phase.isTerminal && !phase.isTerminal && native.updated >= record.start
          || native.phase.isActive && phase.isTerminal
            && native.updated > record.updated.addingTimeInterval(2)
          || (phase == .completed && native.updated > record.updated &&
              (native.phase.isWaiting || native.phase == .failed))
          || phase == .unknown
        {
          phase = native.phase
        }
      }
      let client = record.client ?? row?.client ?? (provider == .zcode ? .cli : .desktop)
      // Kimi Code edits state.json on rename without sending a new hook.
      let nativeTitle = provider == .kimi ? CardContent.name(joined?.title) : nil
      let title = nativeTitle ?? record.title ?? row?.title ?? CardContent.name(record.prompt) ?? provider.rawValue
      let body = record.reply ?? joined?.message ?? ""
      // A Stop can be delivered a fraction of a second before the next
      // transcript scan. Keep the existing progress display for one poll.
      if phase == .completed && body.isEmpty && joined?.phase == .running && age < 1.2 {
        phase = .running
      }
      var read = joined?.read ?? .unknown
      if provider == .antigravity && record.phase == .completed && phase == .completed,
         let viewed = joined?.nativeViewedAt {
        // Step times often point to *start* of generation. An earlier view
        // cannot acknowledge an answer that had not yet been published.
        read = viewed >= record.updated ? .read : .unread
      }
      var item = AgentSession(
        provider: provider, id: id, client: client, title: title,
        cwd: record.cwd ?? row?.cwd ?? "", turnID: record.turn ?? record.token,
        phase: phase, message: body, read: read,
        started: record.began ? record.start : joined?.started ?? record.start,
        updated: max(record.updated, joined?.updated ?? .distantPast),
        targetURL: row?.targetURL
          ?? (provider == .workbuddy ? WorkBuddyAdapter.link(id)?.absoluteString : nil),
        prompt: record.prompt ?? joined?.prompt, activity: record.activity,
        progress: joined?.progress,
        asyncQuestion: phase == .question ? joined?.asyncQuestion : nil,
        waitingSince: phase.isWaiting ? joined?.waitingSince ?? record.updated : nil,
        nativeProjectID: row?.nativeProjectID,
        messageID: body == joined?.message ? joined?.messageID : nil)
      item.historyTurnID = joined?.historyTurnID ?? joined?.turnID
      item.registeredProject = row?.registeredProject
      if phase == .running && body == joined?.message { item.replyStream = joined?.replyStream }
      if let i { output[i] = item } else { output.append(item) }
    }
    return output
  }
}

// LiveMonitor owns this on its delivery queue. Merge only immutable source
// snapshots, so a slow filesystem poll never holds up a live hook or ACP list.
struct OfficialSessions {
  private var active = false
  private var hookState = HookState()
  private var primary: HookSessions
  init(history: HookHistory? = nil) { primary = HookSessions(history: history) }
  private var cliIndex = [AgentProvider: [String: ACPIndex.Entry]]()

  mutating func updateIndex(_ provider: AgentProvider, _ index: [String: ACPIndex.Entry]) {
    cliIndex[provider] = index.isEmpty ? nil : index
  }

  mutating func receive(_ events: [HookPulse], now: Date = Date()) {
    active = true
    primary.receive(events, now: now)
    hookState.receive(events, now: now)
  }

  mutating func merge(
    _ base: MultiAgentSnapshot, now: Date, excluded: Set<String> = [],
    immediate: Set<AgentProvider>? = nil
  ) -> MultiAgentSnapshot {
    guard active || !cliIndex.isEmpty else { return base }
    hookState.expire(now: now)
    let groups = Dictionary(grouping: base.sessions, by: { $0.provider })
    var result = [AgentSession]()
    var statuses = [ProviderSnapshotStatus]()
    for status in base.statuses {
      let provider = status.provider
      var items = groups[provider] ?? []
      if let index = cliIndex[provider] {
        ACPIndex.include(index, provider: provider, rows: &items, now: now)
      }
      items = hookState.project(items, provider: provider, now: now)
      let sampled = immediate == nil && (base.sampled?.contains(provider) ?? true)
      items = primary.project(
        items, provider: provider, now: now,
        reliable: sampled && status.issue == nil && SQLitePolicy.allowed,
        excluded: provider == .codex ? excluded : [])
      let cli = items.filter { $0.client == .cli }.count
      let live = primary.hasRows(provider) || cliIndex[provider]?.isEmpty == false
      let issue: SourceIssue? = status.failed && live && !items.isEmpty ? .partial : status.issue
      statuses.append(
        ProviderSnapshotStatus(
          provider: provider, count: items.count, desktopCount: items.count - cli,
          cliCount: cli, issue: issue))
      result += items
    }
    result.sort {
      if $0.updated != $1.updated { return $0.updated > $1.updated }
      if $0.provider != $1.provider { return $0.provider.rawValue < $1.provider.rawValue }
      return $0.id < $1.id
    }
    return MultiAgentSnapshot(
      sessions: result, statuses: statuses, sampled: immediate ?? base.sampled)
  }
}
