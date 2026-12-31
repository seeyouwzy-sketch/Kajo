import Foundation

enum AdapterRegistry {
    // Keep polling order independent of the display order and simulator slots.
    static let providers: [AgentProvider] = [
        .codex, .antigravity, .grok, .zcode, .minimax, .trae, .kimi, .workbuddy
    ]

    static func makeLiveAdapters() -> [AgentAdapter] {
        providers.map(makeAdapter(for:))
    }

    private static func makeAdapter(for provider: AgentProvider) -> AgentAdapter {
        switch provider {
        case .codex: return CodexAdapter.live()
        case .antigravity: return AntigravityAdapter()
        case .grok: return GrokAdapter()
        case .zcode: return ZCodeAdapter()
        case .minimax: return MiniMaxAdapter()
        case .trae: return TraeAdapter()
        case .kimi: return KimiAdapter()
        case .workbuddy: return WorkBuddyAdapter()
        }
    }

    static func makeAdapter(named raw: String) -> AgentAdapter? {
        let name = raw.lowercased()
        let aliases: [String:AgentProvider] = [
            "agy":.antigravity, "minimax-code":.minimax, "trae-cn":.trae, "kimi-code":.kimi, "kimi":.kimi
        ]
        let provider = aliases[name] ?? providers.first { $0.rawValue.lowercased() == name }
        return provider.map(makeAdapter(for:))
    }
}
