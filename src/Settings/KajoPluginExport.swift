import AppKit
import Darwin
import ImageIO

// The same generator feeds managed local installs and optional manual exports.
enum KajoPluginExport: String, CaseIterable {
    case miniMaxDesktop = "kajo-minimax-desktop"
    case miniMaxCLI = "kajo-minimax-cli"
    case workBuddy = "kajo-workbuddy-marketplace"
    case kimi = "kajo-kimi"

    var title: String {
        switch self {
        case .miniMaxDesktop: return "MiniMax Code 桌面扩展"
        case .miniMaxCLI: return "MiniMax Code CLI 命令钩子"
        case .workBuddy: return "WorkBuddy 本地市场（CodeBuddy 兼容格式）"
        case .kimi: return "Kimi Code 事件插件（与配置文件二选一）"
        }
    }

    private var guide: String {
        switch self {
        case .miniMaxDesktop:
            return """
                在 MiniMax Code 桌面端使用扩展工具预览此文件夹，核对权限后再安装。扩展只处理主会话的轮次和工具事件。
                通过本机 stdio MCP 向 Kajo 发送事件名、会话与轮次编号、用户提问和完成状态。宿主可能要求授权，拒绝后仍可使用 Kajo 原有读取功能。
                在 MiniMax Code 的插件管理中停用或卸载扩展，预览可用扩展工具撤回。
                https://code.minimax.io/docs/extension/quickstart
                """
        case .miniMaxCLI:
            return """
                用 mcode plugin marketplace list 确认当前配置的本地插件目录。复制此插件文件夹为该目录的直接子目录，再在 /plugins 的 Local 中核对启用情况。
                在 /plugins 中停用或移除。失败和取消可能没有 Stop 事件，请保留 Kajo 的定期检查。
                https://github.com/MiniMax-AI/minimax-code/blob/main/docs/examples.md#4-manage-plugins
                """
        case .workBuddy:
            return """
                使用 WorkBuddy 插件管理的添加市场入口。仅当当前版本支持本地目录时选择本文件夹，再安装 kajo-workbuddy。
                采用 CodeBuddy 的本地市场和命令钩子格式。桌面版事件覆盖需在实际会话核验。若只接受远端地址，请保留本机只读模式，不要上传此目录。
                在客户端停用或卸载 kajo-workbuddy，再移除 kajo-workbuddy-marketplace。
                https://www.workbuddy.cn/docs/cli/plugin-marketplaces
                """
        case .kimi:
            return """
                在支持 Kimi Code 命令钩子的宿主中安装本文件夹。CLI 可使用 /plugins install 加本地目录路径。在 /plugins 中停用，或用 /plugins remove kajo-kimi 卸载。
                与配置中心的 Kimi Code CLI 用户配置二选一，避免重复触发。桌面版需验证宿主是否实际加载命令钩子。
                https://www.kimi.com/code/docs/en/kimi-code-cli/customization/plugins.html
                """
        }
    }

    static let miniMaxEvents = ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop"]
    static let workBuddyEvents = [
        "SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "PostToolUseFailure",
        "Notification", "Stop", "StopFailure", "SessionEnd",
    ]
    static let desktopEvents = ["turn.start", "turn.complete", "tool.call", "tool.result"]

    private typealias Object = [String: Any]

    private static func json(_ object: Object) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func commandHooks(_ events: [String], command: Object) -> Object {
        Dictionary(uniqueKeysWithValues: events.map { ($0, [["hooks": [command]]]) })
    }

    static var desktopModuleHash: String {
        ConfigPatchManager.sha256Hex(Data(extensionModule.utf8))
    }

    private static var extensionModule: String {
        // Static literals are required by the MiniMax extension analyzer. The
        // extension cannot pass ctx to a helper or alias ctx.mcp.call.
        let listeners = desktopEvents.map { event -> String in
            let status = event == "turn.complete" ? ", status: e.status" : ""
            let prompt = event == "turn.start" ? ", ...(e.prompt?.text ? { prompt: e.prompt.text.slice(0, 2048) } : {})" : ""
            return """
                  on('\(event)', async (ctx, e) => {
                    if (e.agentId !== undefined) return;
                    const cancel = new AbortController();
                    const timer = ctx.clock.after(2000, () => cancel.abort());
                    try {
                      await ctx.mcp.call('kajo', 'refresh', {
                        hook_event_name: '\(event)', sessionId: e.sessionId, turnId: e.turnId\(status)\(prompt)
                      }, { signal: cancel.signal });
                    } catch {
                      // No approval, retry, or user-facing error on a failed wakeup.
                    } finally {
                      timer.dispose();
                    }
                  });
                """
        }
        return """
            import type { Register } from '@minimax/mcode-plugin-extension';
            export const register: Register = (on) => {
            \(listeners.joined(separator:"\n"))
            };
            """
    }

    // MiniMax's local reader requires a real image file even for observers
    // with no UI. Also support unsigned test and development executables.
    private static func desktopIcon() throws -> Data {
        guard
            let bitmap = CGContext(
                data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw CocoaError(.fileWriteUnknown) }
        bitmap.setFillColor(red: 0.08, green: 0.14, blue: 0.24, alpha: 1)
        bitmap.addPath(
            CGPath(
                roundedRect: CGRect(x: 0, y: 0, width: 128, height: 128),
                cornerWidth: 28, cornerHeight: 28, transform: nil))
        bitmap.fillPath()
        bitmap.setFillColor(red: 0.48, green: 0.73, blue: 1, alpha: 1)
        bitmap.addPath(
            CGPath(
                roundedRect: CGRect(x: 40, y: 86, width: 48, height: 10),
                cornerWidth: 5, cornerHeight: 5, transform: nil))
        bitmap.fillPath()
        bitmap.setStrokeColor(red: 0.36, green: 0.90, blue: 0.71, alpha: 1)
        bitmap.setLineWidth(8)
        bitmap.strokeEllipse(in: CGRect(x: 44, y: 28, width: 40, height: 40))
        let data = NSMutableData()
        guard let image = bitmap.makeImage(),
            let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    func package(executable: String) throws -> [String: Data] {
        guard executable.hasPrefix("/"), !executable.contains("'"),
            executable.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw ConfigPatchError.invalidExecutablePath
        }
        let name = self == .workBuddy ? "kajo-workbuddy" : rawValue
        var manifest: Object = ["name": name, "description": "通知本机 Kajo 刷新会话状态", "version": "1.0.0"]
        let readme = """
            # \(title)

            \(guide)

            Kajo 仅用作本机事件接收端，不审批、不回复、不写来源会话库。安装前请检查本地程序路径。
            此目录为导出副本。在宿主中卸载后可删除。删除导出副本不会自动卸载已安装的插件。
            """
        var files = ["README.md": Data(readme.utf8)]
        switch self {
        case .miniMaxDesktop:
            manifest["version"] = "1.1.0"
            manifest["schemaVersion"] = 1
            manifest["displayName"] = "Kajo"
            manifest["author"] = "Kajo"
            manifest["icon"] = "icon.png"
            files["icon.png"] = try Self.desktopIcon()
            manifest["category"] = "Productivity"
            manifest["exampleQueries"] = [String]()
            manifest["apps"] = [String]()
            manifest["skills"] = [String]()
            manifest["mcpServers"] = ["kajo.mcp.json"]
            manifest["hooks"] = ["hooks/hooks.json"]
            files[".minimax-plugin/plugin.json"] = try Self.json(manifest)
            files["hooks/hooks.json"] = try Self.json(["modules": ["./register.tsx"]])
            files["hooks/register.tsx"] = Data(Self.extensionModule.utf8)
            files["kajo.mcp.json"] = try Self.json([
                "schemaVersion": 1,
                "mcpServers": [
                    "kajo": ["type": "stdio", "command": "sh", "args": ["./bridge.sh"], "timeout": 2000] as Object
                ],
            ])
            files["bridge.sh"] = Data("exec '\(executable)' --kajo-minimax-mcp\n".utf8)
        case .miniMaxCLI:
            manifest["hooks"] = Self.commandHooks(
                Self.miniMaxEvents,
                command: [
                    "type": "command", "command": "sh", "args": ["${PLUGIN_ROOT}/wake.sh"], "timeout": 2,
                ])
            files[".claude-plugin/plugin.json"] = try Self.json(manifest)
            files["wake.sh"] = Data("exec '\(executable)' --record-hook minimax\n".utf8)
        case .workBuddy:
            files[".codebuddy-plugin/marketplace.json"] = try Self.json([
                "name": rawValue, "owner": ["name": "Kajo"],
                "plugins": [["name": name, "source": "./plugins/\(name)", "version": "1.0.0"]],
            ])
            let root = "plugins/\(name)/"
            // WorkBuddy 5.13 also uses this explicit relative path for its
            // built-in command hook packages. Do not rely on auto-discovery.
            manifest["hooks"] = "./hooks/hooks.json"
            files[root + ".codebuddy-plugin/plugin.json"] = try Self.json(manifest)
            files[root + "README.md"] = files["README.md"]
            let events = Self.commandHooks(
                Self.workBuddyEvents,
                command: [
                    "type": "command", "command": "'\(executable)' --record-hook workbuddy", "timeout": 2,
                ])
            files[root + "hooks/hooks.json"] = try Self.json(["hooks": events])
        case .kimi:
            manifest["hooks"] = ManagedConfigKind.kimiHooks.events.map {
                ["event": $0, "command": "'\(executable)' --record-hook kimi", "timeout": 2] as Object
            }
            files["kimi.plugin.json"] = try Self.json(manifest)
        }
        return files
    }

    // Never overwrite a user-edited export, a live marketplace, or a host config.
    // Create each package under an exclusive private folder within Kajo's data root.
    func write(in support: URL, executable: String) throws -> URL {
        let files = try package(executable: executable)
        let fm = FileManager.default
        let path = support.standardizedFileURL.path
        let base = URL(fileURLWithPath: path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path)
        guard base.isFileURL, support.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
        if !fm.fileExists(atPath: base.path) {
            let parent = Darwin.open(base.deletingLastPathComponent().path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard parent >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            defer { close(parent) }
            guard mkdirat(parent, base.lastPathComponent, 0o700) == 0 || errno == EEXIST else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        let fd = Darwin.open(base.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        let folder = "plugin-export-" + UUID().uuidString
        guard mkdirat(fd, folder, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        let export = base.appendingPathComponent(folder, isDirectory: true)
        let destination = export.appendingPathComponent(rawValue, isDirectory: true)
        do {
            for (file, contents) in files {
                let url = destination.appendingPathComponent(file)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: url, options: .withoutOverwriting)
            }
            return destination
        } catch {
            try? fm.removeItem(at: export)
            throw error
        }
    }

    static func present(from window: NSWindow) {
        let panel = NSAlert()
        panel.messageText = "导出接入插件"
        panel.informativeText =
            "仅在 Kajo 目录生成文件，导出后请按 README 在原客户端安装、审核和卸载。MiniMax 桌面扩展使用本机 stdio MCP，可能需要授权。WorkBuddy 和 Kimi Code 的桌面支持须由客户端确认。"
        let options = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28), pullsDown: false)
        options.addItems(withTitles: allCases.map(\.title))
        panel.accessoryView = options
        panel.addButton(withTitle: "导出并在访达显示")
        panel.addButton(withTitle: "取消")
        panel.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn, allCases.indices.contains(options.indexOfSelectedItem) else {
                return
            }
            do {
                let directory = try allCases[options.indexOfSelectedItem].write(
                    in: ConfigPatchManager.defaultSupportRoot(), executable: ConfigPatchManager.defaultExecutablePath())
                NSWorkspace.shared.activateFileViewerSelecting([directory])
            } catch {
                NSAlert(error: error).beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }
}
