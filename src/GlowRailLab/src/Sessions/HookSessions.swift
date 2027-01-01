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
    var pending = [String: AgentPhase]()
    var lastApprovalRelease: Date?
    var resolved = Set<String>()
    var retired = [String]()
    var admitted = false
    var historyPending = false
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
      // Unscoped events still wake the native reader. They cannot be attached
      // to whichever turn happens to be current when the event arrives.
      if provider == .codex && content.turn == nil { continue }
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
          current.pending[request] = phase
        } else if phase.isTerminal {
          current.pending.removeAll()
        } else if !content.starts && event.source != "agy" {
          let matched = current.pending.removeValue(forKey: request)
          if matched == .approval || event.event == "PermissionResult" || event.event == "PermissionDenied" {
            current.lastApprovalRelease = event.at
          }
          if !request.isEmpty && current.resolved.count < 64 { current.resolved.insert(request) }
        }
        if current.pending.isEmpty { current.phase = phase }
        else { current.phase = current.pending.values.contains(.approval) ? .approval : .question }
      }
      current.activity = content.activity
      current.updated = event.at
      current.historyPending = provider == .codex && history != nil
      sessions[provider, default: [:]][id] = current
      if let history, provider != .codex {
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
    reliable: Bool, excluded: Set<String> = [], hidden: Set<String> = []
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
      if hidden.contains(id) || excluded.contains(id.lowercased()) || age > 86400
        || (row == nil && reliable && record.admitted && age > 5)
      {
        history?.remove(provider, id)
        sessions[provider]?.removeValue(forKey: id)
        continue
      }
      let exact = record.turn != nil && record.turn == row?.turnID
      // A Codex hook may be from an unlisted ephemeral thread. Keep it
      // pending for index lag but publish nothing without an admitted turn.
      if provider == .codex && !exact {
        if age > 120 { sessions[provider]?.removeValue(forKey:id) }
        continue
      }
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
      if record.historyPending, let turn = record.turn {
        sessions[provider]?[id]?.historyPending = false
        history?.update(provider,id,turn:turn,prompt:record.prompt,answer:record.reply,time:record.updated)
      }
      let joined = same ? row : nil
      var phase = record.phase.verifiedWait(since: record.updated, now: now)
      if phase == .running && age >= 900 { phase = .unknown }
      // A fresh, same-turn native wait can refine a generic Stop. A scan
      // predating the corresponding release must not reinstate the old wait.
      var evidence = joined
      if let native = joined {
        let waitAt = native.waitingSince ?? native.updated
        let released: Bool
        if let key = native.waitingRequest {
          released = record.resolved.contains(key)
        } else {
          released = native.phase == .approval && (record.lastApprovalRelease.map { waitAt <= $0 } ?? false)
        }
        let freshWait = native.phase.isWaiting && !released
        if (freshWait && (phase == .running || (phase == .completed && waitAt > record.updated)))
          || (native.phase.isTerminal && !phase.isTerminal && native.updated >= record.updated)
          || (phase == .completed && native.phase == .failed && native.updated > record.updated)
          || (phase == .completed && native.phase == .running
              && native.updated > record.updated.addingTimeInterval(2))
          || (phase == .unknown && !released)
        {
          phase = native.phase
        }
        if native.phase.isWaiting && (released || native.phase != phase) {
          // A wait label carries the request, not assistant text. A late
          // file must not display it as a reply after the release Hook.
          evidence = nil
        }
      }
      let client = record.client ?? row?.client ?? (provider == .zcode ? .cli : .desktop)
      // Kimi Code edits state.json on rename without sending a new hook.
      let nativeTitle = provider == .kimi ? CardContent.name(joined?.title) : nil
      let title = nativeTitle ?? record.title ?? row?.title ?? CardContent.name(record.prompt) ?? provider.rawValue
      let body = record.reply ?? evidence?.message ?? ""
      // A Stop can be delivered a fraction of a second before the next
      // transcript scan. Keep the existing progress display for one poll.
      if phase == .completed && body.isEmpty && joined?.phase == .running && age < 1.2 {
        phase = .running
      }
      var read = evidence?.read ?? .unknown
      if provider == .antigravity && record.phase == .completed && phase == .completed,
         let viewed = evidence?.nativeViewedAt {
        // Step times often point to *start* of generation. An earlier view
        // cannot acknowledge an answer that had not yet been published.
        read = viewed >= record.updated ? .read : .unread
      }
      var item = AgentSession(
        provider: provider, id: id, client: client, title: title,
        cwd: record.cwd ?? row?.cwd ?? "", turnID: record.turn ?? record.token,
        phase: phase, message: body, read: read,
        started: record.began ? record.start : joined?.started ?? record.start,
        updated: max(record.updated, evidence?.updated ?? .distantPast),
        targetURL: row?.targetURL
          ?? (provider == .workbuddy ? WorkBuddyAdapter.link(id)?.absoluteString : nil),
        prompt: record.prompt ?? joined?.prompt, activity: record.activity,
        progress: evidence?.progress,
        asyncQuestion: phase == .question ? evidence?.asyncQuestion : nil,
        waitingSince: phase.isWaiting ? evidence?.waitingSince ?? record.updated : nil,
        nativeProjectID: row?.nativeProjectID,
        messageID: body == evidence?.message ? evidence?.messageID : nil)
      item.observedHookTurn = record.began && record.phase == phase
      item.historyTurnID = joined?.historyTurnID ?? joined?.turnID
      item.quotaTurns = row?.quotaTurns ?? []
      item.registeredProject = row?.registeredProject
      if phase == .running && body == evidence?.message { item.replyStream = evidence?.replyStream }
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
    guard provider != .codex else { return }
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
      // Only fresh rows can enrich a Hook. A failed reader has no evidence
      // of either a state change or a removal. ACP is independent of it.
      var items = status.failed ? [] : (groups[provider] ?? [])
      if let index = cliIndex[provider] {
        ACPIndex.include(index, provider: provider, rows: &items, now: now)
      }
      let hidden: Set<String> = status.failed ? [] : status.confirmedHiddenIDs
      if !hidden.isEmpty { items.removeAll { hidden.contains($0.id) } }
      items = hookState.project(items, provider: provider, now: now)
      let sampled = immediate == nil && (base.sampled?.contains(provider) ?? true)
      items = primary.project(
        items, provider: provider, now: now,
        reliable: sampled && status.issue == nil,
        excluded: provider == .codex ? excluded : [], hidden: hidden)
      let cli = items.filter { $0.client == .cli }.count
      let live = primary.hasRows(provider) || cliIndex[provider]?.isEmpty == false
      let issue: SourceIssue? = status.failed && live && !items.isEmpty ? .partial : status.issue
      statuses.append(
        ProviderSnapshotStatus(
          provider: provider, count: items.count, desktopCount: items.count - cli,
          cliCount: cli, issue: issue))
      result += items
    }
    result.sort(by: AgentSession.recentFirst)
    return MultiAgentSnapshot(
      sessions: result, statuses: statuses, sampled: immediate ?? base.sampled)
  }
}
