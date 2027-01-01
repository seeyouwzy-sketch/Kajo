import Foundation

// A ranking unit is one billable pool, not one display row per time window.
// Only Antigravity currently publishes multiple independent model pools.
enum AntigravityQuotaGroup: String, CaseIterable {
  case gemini = "Gemini Models"
  case claudeGPT = "Claude and GPT models"

  init?(model: String) {
    let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch name.split(separator: "-").first {
    case "gemini": self = .gemini
    case "claude", "gpt": self = .claudeGPT
    default: return nil
    }
  }
}

struct QuotaPool: Hashable {
  let provider: AgentProvider
  let group: AntigravityQuotaGroup?

  init(_ provider: AgentProvider, group: AntigravityQuotaGroup? = nil) {
    self.provider = provider
    self.group = group
  }

  var sessionSuffix: String { group.map { "\0" + $0.rawValue } ?? "" }
}

extension QuotaReading {
  var pool: QuotaPool {
    // "CN · 本地快照" is a description, not another model family.
    let family = provider == .antigravity ? AntigravityQuotaGroup.allCases.first {
      $0.rawValue.caseInsensitiveCompare(group.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    } : nil
    return QuotaPool(provider, group: family)
  }
}

// Only time and a one-way turn key reach the usage cache. No text or model ID.
struct QuotaTurn: Equatable {
  let key: String
  let started: Date
  let group: AntigravityQuotaGroup?

  init(_ id: String?, at start: Date, group: AntigravityQuotaGroup? = nil) {
    key = HookPulse.digest(id.flatMap { $0.isEmpty ? nil : $0 } ?? String(start.timeIntervalSince1970))
    started = start
    self.group = group
  }
}
