import Foundation

func verifyKajoPluginExport(_ check: (Bool, String) -> Void) {
    typealias Object = [String: Any]
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("kajo-plugin-check-" + UUID().uuidString)
    let support = root.appendingPathComponent("Kajo")
    let executable = "/fixture/Local Apps/Kajo.app/Contents/MacOS/Kajo"
    defer { try? fm.removeItem(at: root) }
    func json(_ base: URL, _ path: String) throws -> Object {
        guard
            let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent(path)))
                as? Object
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return obj
    }
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for plugin in KajoPluginExport.allCases {
            let dir = try plugin.write(in: support, executable: executable)
            check(
                dir.lastPathComponent == plugin.rawValue
                    && fm.fileExists(atPath: dir.appendingPathComponent("README.md").path),
                "plugin and host-specific instructions")
            switch plugin {
            case .miniMaxDesktop:
                let manifest = try json(dir, ".minimax-plugin/plugin.json")
                let icon = try Data(contentsOf: dir.appendingPathComponent("icon.png"))
                check(
                    manifest["icon"] as? String == "icon.png" && icon.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                    "MiniMax desktop manifest references a packaged PNG")
                let hooks = try json(dir, "hooks/hooks.json")
                let mcp = try json(dir, "kajo.mcp.json")
                let server = (mcp["mcpServers"] as? [String: Object])?["kajo"]
                let script = try String(contentsOf: dir.appendingPathComponent("bridge.sh"), encoding: .utf8)
                let ext = try String(contentsOf: dir.appendingPathComponent("hooks/register.tsx"), encoding: .utf8)
                check(
                    manifest["hooks"] as? [String] == ["hooks/hooks.json"]
                        && hooks["modules"] as? [String] == ["./register.tsx"]
                        && manifest["mcpServers"] as? [String] == ["kajo.mcp.json"]
                        && server?["type"] as? String == "stdio" && server?["command"] as? String == "sh"
                        && server?["args"] as? [String] == ["./bridge.sh"]
                        && script == "exec '\(executable)' --kajo-minimax-mcp\n", "MiniMax desktop stdio wiring")
                check(
                    KajoPluginExport.desktopEvents.allSatisfy { ext.contains("on('\($0)'") }
                        && ext.contains("e.agentId !== undefined") && ext.contains("e.prompt.text.slice(0, 2048)")
                        && !ext.contains("e.input") && !ext.contains("e.output") && !ext.contains("ctx.http"),
                    "main turn prompt is bounded, no tool arguments or results")
            case .miniMaxCLI:
                let manifest = try json(dir, ".claude-plugin/plugin.json")
                let actions = manifest["hooks"] as? [String: [Object]]
                let script = try String(contentsOf: dir.appendingPathComponent("wake.sh"), encoding: .utf8)
                check(
                    KajoPluginExport.miniMaxEvents.allSatisfy { actions?[$0]?.count == 1 }
                        && script == "exec '\(executable)' --record-hook minimax\n",
                    "MiniMax CLI hooks use a local script")
            case .workBuddy:
                let market = try json(dir, ".codebuddy-plugin/marketplace.json")
                let plugin = try json(dir, "plugins/kajo-workbuddy/.codebuddy-plugin/plugin.json")
                let hooks = try json(dir, "plugins/kajo-workbuddy/hooks/hooks.json")["hooks"] as? [String: [Object]]
                check(
                    (market["plugins"] as? [Object])?.first?["source"] as? String == "./plugins/kajo-workbuddy"
                        && plugin["name"] as? String == "kajo-workbuddy"
                        && plugin["hooks"] as? String == "./hooks/hooks.json"
                        && KajoPluginExport.workBuddyEvents.allSatisfy {
                            let commands = hooks?[$0]?.first?["hooks"] as? [Object]
                            return commands?.first?["command"] as? String == "'\(executable)' --record-hook workbuddy"
                        }, "WorkBuddy local market and event hooks")
            case .kimi:
                let manifest = try json(dir, "kimi.plugin.json")
                let hooks = manifest["hooks"] as? [Object]
                check(
                    hooks?.compactMap { $0["event"] as? String } == ManagedConfigKind.kimiHooks.events
                        && hooks?.first?["command"] as? String == "'\(executable)' --record-hook kimi",
                    "Kimi plugin follows CLI event set")
            }
        }
        let original = try KajoPluginExport.kimi.write(in: support, executable: executable)
        let note = original.appendingPathComponent("README.md")
        try Data("edited".utf8).write(to: note)
        let later = try KajoPluginExport.kimi.write(in: support, executable: executable)
        check(
            later != original && (try? Data(contentsOf: note)) == Data("edited".utf8), "re-export preserves user edits")
        let link = root.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: support)
        check(
            (try? KajoPluginExport.workBuddy.write(in: link, executable: executable)) == nil
                && (try? KajoPluginExport.kimi.write(in: support, executable: "/unsafe'path")) == nil,
            "reject links and malformed executable names")
        var server = KajoMiniMaxBridge()
        var received = [Data]()
        func request(_ method: String, _ params: Object = [:], _ id: Int? = 1) throws -> Object? {
            var fields: Object = ["jsonrpc": "2.0", "method": method, "params": params]
            fields["id"] = id
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            guard
                let response = server.handle(
                    bytes,
                    notify: {
                        received.append($0)
                        return true
                    })
            else { return nil }
            return try JSONSerialization.jsonObject(with: response) as? Object
        }
        let initialize = try request("initialize", ["protocolVersion": "2025-06-18"])
        let early = try request("tools/list")
        let ready = try request("notifications/initialized", [:], nil)
        let tools = try request("tools/list")?["result"] as? Object
        check(
            (initialize?["result"] as? Object)?["protocolVersion"] as? String == "2025-06-18" && early?["error"] != nil
                && ready == nil && (tools?["tools"] as? [Object])?.count == 1, "MCP handshake and single capability")
        for event in KajoPluginExport.desktopEvents {
            var body: Object = ["hook_event_name": event, "sessionId": "fixture", "turnId": "turn-1"]
            if event == "turn.complete" { body["status"] = "completed" }
            let result = try request("tools/call", ["name": "refresh", "arguments": body])
            check((result?["result"] as? Object)?["isError"] as? Bool == false, "MCP accepts bounded desktop event")
            for bad in [["agentId": "child"], ["text": "private"], ["sessionId": "../path"], ["status": "invalid"]] {
                let reply = try request(
                    "tools/call", ["name": "refresh", "arguments": body.merging(bad) { _, new in new }])
                check(reply?["error"] != nil, "reject extra fields and subagents")
            }
        }
        check(
            received.count == KajoPluginExport.desktopEvents.count
                && received.allSatisfy {
                    ProviderHook.decode("minimax", data: $0, now: Date())?.client == .desktop
                }, "only validated metadata can wake MiniMax")
        let start:Object = ["hook_event_name":"turn.start","sessionId":"fixture","turnId":"turn","prompt":"hello"]
        let accepted = try request("tools/call",["name":"refresh","arguments":start])
        check(accepted?["error"] == nil && received.last.flatMap { ProviderHook.decode("minimax",data:$0,now:Date()) }?.content?.prompt == "hello","desktop prompt reaches hook feed")
        for bad in [["prompt":String(repeating:"x",count:2049)], ["hook_event_name":"tool.call"], ["agentId":"sub"]] {
            let response = try request("tools/call",["name":"refresh","arguments":start.merging(bad){_,new in new}])
            check(response?["error"] != nil,"desktop rejects unrelated text")
        }
        print("PASS plugin exports, isolation, stdio handshake, event whitelist and subagent rejection")
    } catch { check(false, "Kajo plugin export fixture failed") }
}
