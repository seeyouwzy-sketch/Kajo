import Foundation

enum ManagedConfigKind: String, Codable, CaseIterable {
    case codexHooks = "codex-hooks"
    case traeCNHooks = "trae-cn-hooks"
    case traeHooks = "trae-hooks"
    case antigravityHooks = "agy-hooks"
    case grokWindowHooks = "grok-window-hooks"
    case grokHooks = "grok-hooks"
    case zcodeHooks = "zcode-hooks"
    case kimiHooks = "kimi-hooks"
    case workBuddyHooks = "workbuddy-hooks"
    case miniMaxDesktop = "minimax-desktop"
    case miniMaxCLI = "minimax-cli"

    var plugin: KajoPluginExport? {
        switch self {
        case .miniMaxDesktop: return .miniMaxDesktop
        case .miniMaxCLI: return .miniMaxCLI
        default: return nil
        }
    }

    var hookName: String { plugin == nil ? String(rawValue.dropLast("-hooks".count)) : "minimax" }
    var marker: String { "--record-hook \(hookName)" }
    var edition: TraeEdition? { TraeEdition(rawValue: hookName) }

    var provider: AgentProvider {
        switch self {
        case .codexHooks: return .codex
        case .traeCNHooks, .traeHooks: return .trae
        case .antigravityHooks: return .antigravity
        case .grokWindowHooks, .grokHooks: return .grok
        case .zcodeHooks: return .zcode
        case .kimiHooks: return .kimi
        case .workBuddyHooks: return .workbuddy
        case .miniMaxDesktop, .miniMaxCLI: return .minimax
        }
    }

    var providerName: String {
        switch self {
        case .traeCNHooks: return "TRAE CN"
        case .traeHooks: return "TRAE 国际版"
        case .grokWindowHooks: return "Grok Build 桌面端"
        case .grokHooks: return "Grok Build CLI"
        case .kimiHooks: return "Kimi Code"
        case .miniMaxDesktop: return "MiniMax Code"
        case .miniMaxCLI: return "MiniMax CLI"
        default: return provider.rawValue
        }
    }

    var title: String { providerName + (plugin == nil ? " · 官方 Hooks" : " · 本地插件") }

    var summary: String {
        switch self {
        case .workBuddyHooks:
            return "直接使用 WorkBuddy 自带的事件设置，无需导入市场。"
        case .miniMaxDesktop:
            return "将本地扩展加入 MiniMax Code。若客户端提示授权，请确认 Kajo 的本机事件服务。"
        case .miniMaxCLI:
            return "本地插件会在启动新会话或刷新插件列表后加载。"
        case .codexHooks:
            return "向本机 Kajo 提供会话事件和可见问答，不参与审批。请在 Codex 设置 → Hooks 或 CLI /hooks 中审核并信任。"
        case .traeCNHooks, .traeHooks:
            return "在 Kajo 目录保留有限的事件与可见文本。请在 TRAE 设置 → Hooks 开启全局 Hooks，并确认允许运行 Kajo。"
        case .antigravityHooks:
            return "App、IDE 与 CLI 共用全局配置。只添加独立的 Kajo 规则。CLI 可通过 /hooks 核对是否加载。"
        case .grokWindowHooks:
            return "使用桌面端的全局事件设置，保留已有规则。向本机 Kajo 提供会话事件和可见问答。"
        case .grokHooks:
            return "Grok Build CLI 的新会话会读取独立的 Kajo 配置。"
        case .zcodeHooks:
            return "添加用户级事件。请在 ZCode 新开会话或执行 /reload 载入。不会自动开启已被禁用的全局 Hooks。"
        case .kimiHooks:
            return "仅追加独立的 Kajo 区块。与 Kimi 接入插件二选一。关闭文件监听时请执行 /reload。"
        }
    }

    var events: [String] {
        switch self {
        case .workBuddyHooks: return KajoPluginExport.workBuddyEvents
        case .miniMaxDesktop: return KajoPluginExport.desktopEvents
        case .miniMaxCLI: return KajoPluginExport.miniMaxEvents
        case .codexHooks: return CodexHook.events
        case .traeCNHooks, .traeHooks:
            return ["SessionStart", "UserPromptSubmit", "PostToolUse", "Stop", "Notification"]
        case .antigravityHooks:
            return ["SessionStart", "PreInvocation", "PostInvocation", "PostToolUse", "Stop"]
        case .grokWindowHooks:
            return ["beforeSubmitPrompt", "afterAgentResponse", "stop"]
        case .grokHooks:
            return [
                "SessionStart", "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "Notification",
                "PermissionDenied", "Stop", "StopFailure", "StopCancelled", "SessionEnd",
            ]
        case .zcodeHooks:
            return [
                "SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "PostToolUseFailure", "Stop",
            ]
        case .kimiHooks:
            return [
                "SessionStart", "UserPromptSubmit", "UserPromptQueued", "TurnStarted", "PermissionRequest",
                "PermissionResult", "PostToolUse", "PostToolUseFailure", "Stop", "StopFailure", "Interrupt",
                "SessionEnd",
            ]
        }
    }

    private var relativePath: String {
        switch self {
        case .codexHooks: return ".codex/hooks.json"
        case .traeCNHooks, .traeHooks: return ".\(hookName)/hooks.json"
        case .antigravityHooks: return ".gemini/config/hooks.json"
        case .grokWindowHooks: return ".cursor/hooks.json"
        case .grokHooks: return ".grok/hooks/kajo.json"
        case .zcodeHooks: return ".zcode/cli/config.json"
        case .kimiHooks: return ".kimi-code/config.toml"
        case .workBuddyHooks: return ".workbuddy/settings.json"
        case .miniMaxDesktop: return ".minimax/plugins/kajo-minimax-desktop"
        case .miniMaxCLI: return ".minimax/plugins/kajo-minimax-cli"
        }
    }

    func targetURL(home: URL) -> URL { home.appendingPathComponent(relativePath, isDirectory: false) }

    var apps: [String] {
        switch self {
        case .codexHooks: return ["ChatGPT", "Codex"]
        case .traeCNHooks, .traeHooks: return edition?.names ?? []
        case .antigravityHooks: return ["Antigravity"]
        case .grokWindowHooks: return ["Grok Build"]
        case .grokHooks: return []
        case .zcodeHooks: return ["ZCode"]
        case .kimiHooks: return ["Kimi", "Kimi Code"]
        case .workBuddyHooks: return ["WorkBuddy"]
        case .miniMaxDesktop: return ["MiniMax Code", "MCode"]
        case .miniMaxCLI: return []
        }
    }

    func installStatusLabel(
        applicationsRoot: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let fm = FileManager.default
        if apps.contains(where: { fm.fileExists(atPath: applicationsRoot.appendingPathComponent($0 + ".app").path) }) {
            return "检测到 App"
        }
        if let folder = relativePath.split(separator: "/").first,
            fm.fileExists(atPath: home.appendingPathComponent(String(folder)).path)
        {
            return "检测到配置目录"
        }
        return "未检测到"
    }
}
