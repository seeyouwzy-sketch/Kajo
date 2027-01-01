import Foundation

struct QuotaWindow: Equatable {
  let minutes: Int
  let used: Double
  let reset: Date?

  var group: String = ""
  var period: String? = nil

  static func date(_ value: String) -> Date? {
    let parser = ISO8601DateFormatter()
    if let date = parser.date(from:value) { return date }
    parser.formatOptions.insert(.withFractionalSeconds)
    return parser.date(from:value)
  }

  var label: String {
    if let period { return period }
    if minutes % 1440 == 0 { return "\(minutes / 1440) 天" }
    if minutes % 60 == 0 { return "\(minutes / 60) 小时" }
    return "\(minutes) 分钟"
  }
}

struct QuotaReading: Equatable {
  let provider: AgentProvider
  let windows: [QuotaWindow]
  var group: String { windows[0].group }
  var title: String { group.isEmpty ? provider.rawValue : provider.rawValue + " · " + group }

  init?(_ provider: AgentProvider, _ candidates: [QuotaWindow], now: Date) {
    var seen = Set<Int>()
    let valid = candidates.filter {
      ($0.minutes > 0 || ($0.minutes == 0 && $0.period != nil)) && (0...100).contains($0.used) && ($0.reset ?? .distantFuture) > now
        && seen.insert($0.minutes).inserted
    }.sorted { $0.minutes > $1.minutes }
    guard !valid.isEmpty else { return nil }
    self.provider = provider
    windows = valid.count > 2 ? [valid[0], valid[valid.count-1]] : valid
  }
}

protocol QuotaAdapter {
  var provider: AgentProvider { get }
  func read() throws -> [QuotaWindow]
}

struct QuotaRegistry {
  let adapters: [QuotaAdapter]

  func readings(for visible: Set<AgentProvider>, now: Date) -> [QuotaReading] {
    var seen = Set<AgentProvider>()
    return adapters.flatMap { adapter -> [QuotaReading] in
      let agent = adapter.provider
      guard visible.contains(agent), seen.insert(agent).inserted,
            let windows = try? adapter.read() else { return [] }
      let pools = Dictionary(grouping: windows, by: \.group)
      return pools.keys.sorted().compactMap { QuotaReading(agent, pools[$0] ?? [], now: now) }
    }
  }
}

extension QuotaRegistry {
  // Kettu 0.2.1 excludes external MCP callers from account limits.
  static let live = QuotaRegistry(adapters: [
    CodexQuotaAdapter(), TraeQuotaAdapter(), AntigravityQuotaAdapter(),
    MiniMaxQuotaAdapter(), KimiQuotaAdapter()
  ])
}
