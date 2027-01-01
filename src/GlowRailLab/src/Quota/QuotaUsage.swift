import Foundation

extension LiveDetail {
  // Only the China edition supplies the credit pool displayed for TRAE.
  var quotaProvider: AgentProvider? {
    if provider == .trae && TraeEdition.destination(self) != .china { return nil }
    return provider
  }
}

// Shared by every display. Keep observed turns through partial
// snapshots, limited to visible sessions and the rolling time window.
final class QuotaUsage {
  static let interval: TimeInterval = 72 * 3600
  private static let providers = Set(QuotaRegistry.live.adapters.map(\.provider))
  private typealias Sessions = [String: [String: Date]]
  private var sessions = Sessions()
  private var active = [QuotaPool: [Date]]()
  private let file: URL?
  private let writer = DispatchQueue(label: "Kajo.QuotaUsage", qos: .utility)

  init(file: URL? = nil) {
    self.file = file
    if let file, let data = try? Data(contentsOf: file),
       let saved = try? JSONDecoder().decode(Sessions.self, from: data) {
      sessions = saved
    }
  }

  func observe(_ rows: [Row], now: Date) {
    let cutoff = now.addingTimeInterval(-Self.interval)
    var changed = false
    for (id, turns) in sessions where turns.values.contains(where: { $0 <= cutoff || $0 > now }) {
      let valid = turns.filter { $0.value > cutoff && $0.value <= now }
      sessions[id] = valid.isEmpty ? nil : valid
      changed = true
    }

    active.removeAll(keepingCapacity: true)
    var seen = Set<String>()
    for row in rows {
      guard let live = row.live, let provider = live.quotaProvider, Self.providers.contains(provider) else { continue }
      let session = row.preferenceID
      guard seen.insert(session).inserted else { continue }
      func include(_ pool: QuotaPool, _ starts: [QuotaTurn]) {
        let id = HookPulse.digest(session + pool.sessionSuffix)
        var stored = sessions[id] ?? [:]
        let original = stored.count
        for turn in starts where turn.started > cutoff && turn.started <= now && stored[turn.key] == nil {
          // A provisional hook and the native response can use different IDs.
          if pool.group != nil || !stored.values.contains(turn.started) { stored[turn.key] = turn.started }
        }
        if stored.count != original {
          sessions[id] = stored
          changed = true
        }
        if !stored.isEmpty { active[pool, default: []].append(contentsOf: stored.values) }
      }
      if provider == .antigravity {
        // Legacy provider-wide entries cannot identify a model. Rebuild from
        // confirmed responses, never distribute the old total to either group.
        if sessions.removeValue(forKey: HookPulse.digest(session)) != nil { changed = true }
        for family in AntigravityQuotaGroup.allCases {
          include(QuotaPool(provider, group: family), row.quotaTurns.filter { $0.group == family })
        }
      } else {
        var turns = row.quotaTurns
        if let start = live.started, start > cutoff, start <= now {
          turns.append(QuotaTurn(live.historyTurnID ?? live.turnID, at: start))
        }
        include(QuotaPool(provider), turns)
      }
    }
    if changed, let file {
      writer.async { [sessions] in
        do {
          try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
          try JSONEncoder().encode(sessions).write(to: file, options: .atomic)
        } catch { /* The in-memory ranking still works without a writable cache. */ }
      }
    }
  }

  func flush() { writer.sync {} }

  func ranked(at now: Date) -> [QuotaPool] {
    let cutoff = now.addingTimeInterval(-Self.interval)
    let stats = active.mapValues { dates in
      let recent = dates.filter { $0 > cutoff && $0 <= now }
      return (count: recent.count, last: recent.max() ?? .distantPast)
    }
    return stats.filter { $0.value.count > 0 }.sorted { a, b in
      if a.value.count != b.value.count { return a.value.count > b.value.count }
      if a.value.last != b.value.last { return a.value.last > b.value.last }
      return (a.key.provider.iconIndex, a.key.group?.rawValue ?? "") < (b.key.provider.iconIndex, b.key.group?.rawValue ?? "")
    }.map(\.key)
  }
}
