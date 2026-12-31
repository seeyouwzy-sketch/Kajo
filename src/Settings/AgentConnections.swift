import Darwin
import Foundation

struct AgentConnection {
    let provider: AgentProvider
    let kinds: [ManagedConfigKind]
    let app: URL?
    let detected: Set<ManagedConfigKind>
    var title: String {
        switch provider {
        case .minimax: return "MiniMax Code"
        case .grok: return detected.contains(.grokWindowHooks) ? "Grok Build" : "Grok Build CLI"
        default: return kinds[0].providerName
        }
    }
    var usesACP: Bool {
        if provider == .grok { return detected.contains(.grokHooks) }
        return provider != .minimax || detected.contains(.miniMaxCLI)
    }
}

// A previous ledger entry stays reachable for rollback even after uninstall.
// A stale configuration directory alone is never evidence for a new install.
struct AgentDiscovery {
    let home: URL
    let appRoots: [URL]
    let binRoots: [URL]

    init(home: URL, applications: [URL]? = nil, bins: [URL]? = nil) {
        self.home = home
        appRoots = applications ?? [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        binRoots = bins ?? Self.binRoots(home: home)
    }

    static func binRoots(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".local/bin"), home.appendingPathComponent(".kimi-code/bin"),
            home.appendingPathComponent(".grok/bin"), home.appendingPathComponent(".local/share/minimax-code/bin"),
            URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin"),
        ]
    }

    static func executable(_ name: String, roots: [URL]) -> URL? {
        for base in roots {
            let path = base.appendingPathComponent(name)
            let real = path.resolvingSymlinksInPath()
            var info = stat()
            guard real.lastPathComponent == name, lstat(real.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_uid == getuid() || info.st_uid == 0, info.st_mode & 0o022 == 0,
                FileManager.default.isExecutableFile(atPath: real.path)
            else { continue }
            return real
        }
        return nil
    }

    private func application(_ kind: ManagedConfigKind) -> URL? {
        for base in appRoots {
            for name in kind.apps {
                let app = base.appendingPathComponent(name + ".app", isDirectory: true)
                guard let bundle = Bundle(url: app), let id = bundle.bundleIdentifier,
                    let exe = bundle.executableURL, FileManager.default.isExecutableFile(atPath: exe.path)
                else { continue }
                if kind == .grokWindowHooks && id != GrokWindow.bundleID { continue }
                if kind == .kimiHooks && id != KimiAdapter.desktopBundle { continue }
                if kind == .codexHooks && id != "com.openai.codex" { continue }
                if let edition = kind.edition, id != edition.bundleID { continue }
                return app
            }
        }
        return nil
    }

    func scan(ledger: [ConfigLedgerEntry]) -> [AgentConnection] {
        let registered = Set(ledger.map(\.id))
        let commands: [ManagedConfigKind: String] = [
            .codexHooks: "codex", .antigravityHooks: "agy", .miniMaxCLI: "mcode",
            .kimiHooks: "kimi", .grokHooks: "grok", .zcodeHooks: "zcode",
        ]
        let groups: [[ManagedConfigKind]] = [
            [.codexHooks], [.antigravityHooks], [.grokWindowHooks, .grokHooks], [.kimiHooks], [.miniMaxDesktop, .miniMaxCLI],
            [.traeCNHooks], [.traeHooks], [.workBuddyHooks], [.zcodeHooks],
        ]
        let rows: [AgentConnection] = groups.compactMap { group in
            var found = Set<ManagedConfigKind>()
            var app: URL?
            for kind in group {
                if let url = application(kind) {
                    app = url
                    found.insert(kind)
                }
                if let cmd = commands[kind], Self.executable(cmd, roots: binRoots) != nil { found.insert(kind) }
            }
            let kinds = group.filter { found.contains($0) || registered.contains($0.rawValue) }
            guard let first = kinds.first else { return nil }
            return AgentConnection(provider: first.provider, kinds: kinds, app: app, detected: found)
        }
        return rows.filter { !$0.detected.isEmpty } + rows.filter { $0.detected.isEmpty }
    }
}

struct ConnectResult {
    var issues = [ManagedConfigKind: String]()
    var finished = Set<ManagedConfigKind>()
    var changed = Set<ManagedConfigKind>()
}

extension ConfigPatchManager {
    // One failure cannot prevent the remaining independent agents being
    // configured. A corrupt ledger stops writes before any external change.
    func connect(_ kinds: [ManagedConfigKind], remove: Bool = false) -> ConnectResult {
        var result = ConnectResult()
        for kind in kinds {
            do {
                let prior = status(for: kind)
                if remove {
                    if prior.isActive {
                        _ = try revert(kind)
                        result.changed.insert(kind)
                    }
                } else {
                    let entry = try apply(kind)
                    let current = status(for: kind)
                    guard case .applied(let stored) = current, stored.afterSHA256 == entry.afterSHA256
                    else { throw ConfigPatchError.writeFailed("写入后无法验证，请重试") }
                    if prior != current {
                        result.changed.insert(kind)
                    }
                }
                result.finished.insert(kind)
            } catch {
                result.issues[kind] = error.localizedDescription
            }
        }
        return result
    }
}
