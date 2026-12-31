import AppKit

// Remember explicit connection choices in Kajo, never CLI secrets or session data.
// A failed or untrusted handshake leaves the current native adapter intact.
final class ACPMenu: NSObject {
    private struct Host {
        let provider: AgentProvider
        let name: String
        let args: [String]
        func executable() -> URL? {
            AgentDiscovery.executable(
                name, roots: AgentDiscovery.binRoots(home: FileManager.default.homeDirectoryForCurrentUser))
        }
    }
    private let hosts = [
        Host(
            provider: .antigravity, name: "agy",
            args: ["acp", "--stdio", "--disable-telemetry", "--log-file", "/dev/null"]),
        Host(provider: .minimax, name: "mcode", args: ["acp"]),
        Host(provider: .kimi, name: "kimi", args: ["acp"]),
        Host(provider: .grok, name: "grok", args: ["agent", "stdio"]),
    ]
    private var controls = [NSMenuItem]()
    private var enabled = [Int: URL]()
    private var attempts = [Int: UUID]()
    private var last = [Int: Date]()
    private let settings = ConfigPatchManager.defaultSupportRoot().appendingPathComponent("cli-index.json")
    private var selected = Set<AgentProvider>()
    private(set) var results = [AgentProvider: String]()
    private var timer: Timer?
    private let queue = DispatchQueue(label: "Kajo.ACP", qos: .utility)
    private let receive: (AgentProvider, [String: ACPIndex.Entry]) -> Void

    init(receive: @escaping (AgentProvider, [String: ACPIndex.Entry]) -> Void) { self.receive = receive }
    deinit { timer?.invalidate() }

    func install(in menu: NSMenu) {
        let root = menu.addItem(withTitle: "本机 CLI 会话列表（ACP）", action: nil, keyEquivalent: "")
        let list = NSMenu()
        menu.setSubmenu(list, for: root)
        list.addItem(withTitle: "自动接入已识别的 CLI，可单独关闭", action: nil, keyEquivalent: "")
        list.addItem(withTitle: "只读列出 CLI 会话，相同目录和 ID 的会话合并显示", action: nil, keyEquivalent: "")
        list.addItem(.separator())
        for (index, host) in hosts.enumerated() {
            let path = host.executable()
            let item = list.addItem(
                withTitle: host.provider.rawValue + " · " + (path == nil ? "未找到 " + host.name : "未连接"),
                action: path == nil ? nil : #selector(toggle(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.toolTip = path.map { ([$0.path] + host.args).joined(separator: " ") }
            controls.append(item)
        }
        if let data = try? Data(contentsOf: settings), data.count < 4096,
            let saved = try? JSONDecoder().decode([String].self, from: data)
        {
            // A retired provider must not discard the other saved selections.
            selected = Set(saved.compactMap(AgentProvider.init(rawValue:)))
            for provider in selected { set(provider, active: true, save: false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            for i in self.enabled.keys { self.query(i) }
        }
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        let i = sender.tag
        guard hosts.indices.contains(i) else { return }
        set(hosts[i].provider, active: enabled[i] == nil)
    }

    func set(_ provider: AgentProvider, active: Bool, save: Bool = true) {
        guard let i = hosts.firstIndex(where: { $0.provider == provider }), controls.indices.contains(i) else { return }
        let item = controls[i]
        if !active {
            selected.remove(provider)
            enabled[i] = nil
            attempts[i] = nil
            last[i] = nil
            results[provider] = nil
            item.state = .off
            item.title = provider.rawValue + " · 未连接"
            receive(provider, [:])
        } else if let url = hosts[i].executable() {
            selected.insert(provider)
            enabled[i] = url
            item.isEnabled = true
            item.action = #selector(toggle(_:))
            item.state = .on
            query(i)
        } else {
            return
        }
        if save {
            do {
                try FileManager.default.createDirectory(
                    at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(selected).write(to: settings, options: .atomic)
            } catch { results[provider] = "仅本次生效" }
        }
    }

    func notify(_ providers: Set<AgentProvider>) {
        for i in enabled.keys where providers.contains(hosts[i].provider) { query(i) }
    }

    private func query(_ i: Int) {
        guard let executable = enabled[i], attempts[i] == nil,
            Date().timeIntervalSince(last[i] ?? .distantPast) > 3
        else { return }
        let host = hosts[i]
        let token = UUID()
        attempts[i] = token
        last[i] = Date()
        results[host.provider] = "正在查询 CLI"
        controls[i].title = host.provider.rawValue + " · 正在读取"
        queue.async { [weak self] in
            let result: Result<[String: ACPIndex.Entry], Error> = Result {
                guard host.executable() == executable else { throw ACPIndex.Failure.unavailable }
                return try ACPProcess().list(executable, arguments: host.args)
            }
            DispatchQueue.main.async {
                guard let self, self.attempts[i] == token else { return }
                self.attempts[i] = nil
                switch result {
                case .success(let index):
                    self.controls[i].title = host.provider.rawValue + " · 列表 \(index.count) 条"
                    self.results[host.provider] = "CLI 已连接 · \(index.count) 条"
                    self.receive(host.provider, index)
                case .failure(let error):
                    let reason = (error as? ACPIndex.Failure)?.message ?? "查询失败"
                    self.controls[i].title = host.provider.rawValue + " · " + reason + "，点此重试"
                    self.controls[i].state = .off
                    self.results[host.provider] = "CLI 暂不可用，沿用本地读取"
                    self.enabled[i] = nil
                    self.last[i] = nil
                    self.receive(host.provider, [:])
                }
            }
        }
    }
}
