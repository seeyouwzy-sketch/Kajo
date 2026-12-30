import Foundation
import CryptoKit

// Manager records supply membership, never activity, receipts or assistant text.
enum ProjectManager: String, Decodable, CaseIterable {
    case kettu = "KETTU", orca = "Orca"
}

struct ProjectRoot: Hashable {
    let path: String
    let name: String

    init?(_ path: String?, name: String?, simulated: Bool = false) {
        guard let path, let key = SessionFolders.path(path, simulated: simulated),
              let label = simulated ? name : CardContent.projectName(name), !label.isEmpty else { return nil }
        self.path = key
        self.name = label
    }
}

struct SessionBinding: Equatable {
    let manager: ProjectManager
    let localID: String
    let agent: String
    let nativeID: String?
    let workspace: ProjectWorkspace
    var root: ProjectRoot { workspace.root }
    var worktree: String? { workspace.worktree }
    let title: String?
    let updated: Double
    var tasks: [TaskParticipation] = []
    var relations = Set<SessionRelation>()

    init?(manager: ProjectManager, localID: String?, provider: String?, nativeID: String?,
          root: ProjectRoot, worktree: String? = nil, title: String?, updated: Double?,
          workspaceID: String? = nil) {
        guard let localID, UUID(uuidString: localID) != nil, let provider,
              !provider.isEmpty, provider.utf8.count <= 48 else { return nil }
        let key = provider.lowercased()
        if let known = AgentProvider.allCases.first(where: { $0.rawValue.lowercased() == key }) {
            agent = known.rawValue
        } else {
            guard provider.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || [45, 95, 46].contains($0) }) else { return nil }
            agent = ["pi":"Pi", "claude":"Claude", "dsh":"DSH"][key] ?? key
        }
        self.manager = manager
        self.localID = localID.lowercased()
        self.nativeID = nativeID.flatMap(Self.canonical)
        workspace = ProjectWorkspace(root: root, id: workspaceID, worktree: worktree)
        self.title = agent == AgentProvider.codex.rawValue ? CardContent.sessionTitle(title) : CardContent.name(title)
        self.updated = max(0, (updated ?? 0) / 1000)
    }

    static func canonical(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= 4096, raw.rangeOfCharacter(from: .controlCharacters) == nil,
              raw == raw.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if UUID(uuidString: raw) != nil { return raw.lowercased() }
        // Some opaque handles (Pi) are file paths. Never persist a path as a bookmark key.
        if raw.contains("/") || raw.utf8.count > 128 {
            return "opaque-" + Data(SHA256.hash(data: Data(raw.utf8))).base64EncodedString()
        }
        return raw
    }

    var key: String {
        if let nativeID { return "\(agent)/\(nativeID)" }
        return "manager/\(manager.rawValue)/\(localID)"
    }
}

struct ProjectBinding: Decodable, Equatable {
    let path: String
    let name: String
    let agent: String
    let managers: [ProjectManager]
    let kettuID: String?
    var tasks: [TaskParticipation] = []
    var relations = Set<SessionRelation>()
    var root: ProjectRoot? { ProjectRoot(path, name: name) }
    var workflow: Bool { !tasks.isEmpty }

    var source: String? {
        guard !managers.isEmpty else { return nil }
        return ([agent] + managers.map(\.rawValue) + (workflow ? ["协作"] : [])).joined(separator: " · ")
    }
}

struct ProjectLinks: Equatable {
    var managed: [SessionBinding] = []
    var codex = CodexProjects()

    // Even an indexed ID must pass the catalog's originator and parent checks.
    var codexManagers: [String:Set<String>] {
        var result = [String:Set<String>]()
        for item in managed where item.agent == AgentProvider.codex.rawValue {
            if let id = item.nativeID, UUID(uuidString: id) != nil {
                result[id, default: []].insert(item.manager.rawValue.lowercased())
            }
        }
        return result
    }

    // Multiple manager records can describe one native thread. Its card belongs
    // to one primary section and retains all other explicit tasks in the details.
    private static func participation(_ refs: [SessionBinding]) -> [TaskParticipation] {
        var seen = Set<CollaborationTask.Key>()
        // Keep the section stable across heartbeat updates from either host.
        return refs.sorted {
            if $0.manager != $1.manager { return $0.manager.rawValue < $1.manager.rawValue }
            return $0.localID < $1.localID
        }.flatMap(\.tasks).filter { seen.insert($0.task.key).inserted }
    }

    func rows(_ sessions: [AgentSession], now: Date) -> [Row] {
        var groups = Dictionary(grouping: managed, by: \.key)
        // Resolve only the exact provider + session ID. A shared working
        // directory, worktree or parent thread never grants membership.
        let conflicts = Set(groups.compactMap { key, refs in
            refs.dropFirst().contains { $0.root != refs[0].root } ? key : nil
        })

        func binding(_ root: ProjectRoot, _ agent: String, _ refs: [SessionBinding]) -> ProjectBinding {
            let managers = ProjectManager.allCases.filter { manager in refs.contains { $0.manager == manager } }
            let kettu = Set(refs.filter { $0.manager == .kettu }.map(\.localID))
            return ProjectBinding(path: root.path, name: root.name, agent: agent,
                managers: managers, kettuID: kettu.count == 1 ? kettu.first : nil,
                tasks: Self.participation(refs), relations: Set(refs.flatMap(\.relations)))
        }

        var seen = Set<String>()
        var rows = [Row]()
        for session in sessions {
            let id = SessionBinding.canonical(session.id) ?? session.id
            let agent = session.provider.rawValue, key = "\(agent)/\(id)"
            guard seen.insert(key).inserted else { continue }
            var row = session.row(now: now)
            let refs = groups.removeValue(forKey: key) ?? []
            let native: ProjectRoot?
            if session.provider == .codex {
                if let server=session.registeredProject,
                   codex.contradicts(id.lowercased(),native:session.nativeProjectID,server:server) {
                    rows.append(row)
                    continue
                }
                native=session.registeredProject ?? codex.project(id.lowercased(),native:session.nativeProjectID)
            } else {
                native = session.registeredProject
            }
            // An import may outlive a reassignment in the original app. Do
            // not let manager priority silently override a different project.
            if !conflicts.contains(key), let root = refs.first?.root ?? native,
               native == nil || native == root {
                row.project = binding(root, agent, refs)
            }
            rows.append(row)
        }
        // A host-only session is discoverable in its folder and recent search. It
        // cannot generate a notification or fabricate a completion/read receipt.
        for (key, refs) in groups where !conflicts.contains(key) {
            guard let item = refs.max(by: { $0.updated < $1.updated }) else { continue }
            if item.agent == AgentProvider.codex.rawValue, let id = item.nativeID,
               let assigned = codex.project(id.lowercased(), native: nil), assigned != item.root { continue }
            let age = Int(min(52_596_000, max(0, (now.timeIntervalSince1970 - item.updated) / 60)))
            let icon = Row.agentNames.firstIndex(of: item.agent) ?? -1
            var row = Row(id: key, title: item.title ?? "\(item.agent) 会话", dir: item.worktree ?? item.root.path,
                          s: 8, a: icon, wait: age, age: age, suppressArrival: true)
            row.project = binding(item.root, item.agent, refs)
            rows.append(row)
        }
        // Preserve the native order within a minute. Break ties between index rows deterministically.
        return rows.sorted {
            if $0.wait != $1.wait { return $0.wait < $1.wait }
            if $0.live == nil && $1.live == nil { return $0.id < $1.id }
            return $0.live != nil && $1.live == nil
        }
    }
}
