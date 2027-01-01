import Foundation

// Only injected by the explicit simulator. No access to provider services.
struct SimulatedQuotaAdapter: QuotaAdapter {
  let provider: AgentProvider

  func read() throws -> [QuotaWindow] {
    let weekly = [AgentProvider.codex: 34, .antigravity: 42, .minimax: 9, .kimi: 100][provider] ?? 65
    var windows = [QuotaWindow(minutes: 10080, used: Double(weekly), reset: nil)]
    if provider != .codex {
      windows.append(QuotaWindow(minutes: 300, used: provider == .minimax ? 0 : 30, reset: nil))
    }
    return windows
  }
}
