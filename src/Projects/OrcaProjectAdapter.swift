import Foundation
import Darwin

struct OrcaProjectAdapter: OrchestratorAdapter {
    let base: URL
    let manager = ProjectManager.orca
    private typealias Object = ProjectStore.Object

    private func workspaces(_ profile: URL) throws -> [String:ProjectRoot] {
        let docs = try ProjectStore.documents(profile.appendingPathComponent("profile-state.db"), .orcaProfile, """
            SELECT domain, payload FROM profile_state_documents
              WHERE domain IN ('projects','projectHostSetups','worktreeMeta')
            """)
        guard let projects = docs["projects"] as? [Object],
              let setups = docs["projectHostSetups"] as? [Object],
              let trees = docs["worktreeMeta"] as? [String:Object] else { throw SourceIssue.incompatible }
        let byID = Dictionary(grouping: projects) { $0["id"] as? String }
        let bySetup = Dictionary(grouping: setups) { $0["id"] as? String }
        var result = [String:ProjectRoot]()
        for (workspace, tree) in trees where tree["hostId"] as? String == "local" {
            guard !workspace.isEmpty, let pid = tree["projectId"] as? String, !pid.isEmpty,
                  let project = byID[pid], project.count == 1,
                  let sid = tree["projectHostSetupId"] as? String, !sid.isEmpty,
                  let setup = bySetup[sid], setup.count == 1,
                  setup[0]["hostId"] as? String == "local", setup[0]["projectId"] as? String == pid,
                  let root = ProjectRoot(setup[0]["path"] as? String, name: project[0]["displayName"] as? String)
            else { continue }
            result[workspace] = root
        }
        return result
    }

    func bindings() throws -> [SessionBinding] {
        let directory = base.appendingPathComponent("profiles", isDirectory: true)
        let fd = Darwin.open(directory.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw SourceIssue.unavailable }
        defer { close(fd) }
        let profiles = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])
        var roots = [String:ProjectRoot]()
        var conflicts = Set<String>()
        for profile in profiles {
            guard let workspaces = try? workspaces(profile) else { continue }
            for (id, root) in workspaces {
                if let existing = roots[id], existing != root { conflicts.insert(id) }
                roots[id] = root
            }
        }
        guard !roots.isEmpty else { return [] }
        var sessions = [SessionBinding]()
        // Only project-facing fields from local worktrees. Resolve the latest provider handle
        // once per record, even when a reconnect appended the same handle to the chain.
        try ProjectStore.query(base.appendingPathComponent("agent-session-domain.db"), .orcaSessions, """
            SELECT session_id, json_extract(record_json,'$.location.workspaceId'),
                   json_extract(record_json,'$.provider'),
                   CASE json_extract(record_json,'$.provider')
                     WHEN 'codex' THEN json_extract(record_json,'$.providerHandleChain[#-1].handle.threadId')
                     WHEN 'claude' THEN json_extract(record_json,'$.providerHandleChain[#-1].handle.sessionId')
                     ELSE json_extract(record_json,'$.providerHandleChain[#-1].handle.nativeId')
                   END,
                   substr(json_extract(record_json,'$.conversationName'),1,1024),
                   json_extract(record_json,'$.updatedAt')
            FROM agent_session_records
            WHERE json_valid(record_json)
              AND json_extract(record_json,'$.location.executionHostId') = 'local'
              AND json_extract(record_json,'$.location.workspaceKind') = 'git-worktree'
              AND json_extract(record_json,'$.archivedAt') IS NULL
              AND json_extract(record_json,'$.deletedAt') IS NULL
            ORDER BY session_id
            """) { fields in
            guard let workspace = fields[1], !conflicts.contains(workspace), let root = roots[workspace],
                  let session = SessionBinding(manager: .orca, localID: fields[0], provider: fields[2],
                      nativeID: fields[3], root: root, title: fields[4], updated: fields[5].flatMap(Double.init),
                      workspaceID: workspace)
            else { return }
            sessions.append(session)
        }
        // Missing orchestration data does not discard the workspace catalog.
        if let dispatches = try? readDispatches() {
            attach(dispatches, to: &sessions)
        }
        return sessions
    }


    private struct Dispatch {
        let task: CollaborationTask
        let assignee: String
        let creator: String?
        let coordinator: String?
    }

    private func readDispatches() throws -> [Dispatch] {
        var result = [Dispatch]()
        // A terminal or a shared worktree is insufficient evidence. Orca explicitly
        // binds dispatches to session IDs in dispatch_contexts.
        try ProjectStore.query(base.appendingPathComponent("orchestration.db"), .orcaTasks, """
            SELECT t.run_id, t.id, substr(coalesce(nullif(t.display_name,''),t.task_title),1,1024),
                   d.assignee_orca_session_id, d.creator_orca_session_id, r.coordinator_orca_session_id
            FROM dispatch_contexts d
            JOIN tasks t ON t.id=d.task_id AND t.run_id=d.run_id
            JOIN runs r ON r.id=t.run_id
            WHERE d.assignee_orca_session_id IS NOT NULL
            ORDER BY t.created_at DESC,t.id,d.created_at,d.id
            """) { f in
            guard let run = f[0], !run.isEmpty, let session = f[3],
                  let task = CollaborationTask(manager: manager, run: run, id: f[1], title: f[2]) else { return }
            result.append(Dispatch(task: task, assignee: session.lowercased(), creator: f[4]?.lowercased(),
                                   coordinator: f[5]?.lowercased()))
        }
        return result
    }

    private func attach(_ dispatches: [Dispatch], to sessions: inout [SessionBinding]) {
        let positions = SessionBinding.uniquePositions(sessions)
        var byTask = [CollaborationTask.Key:[Dispatch]]()
        for entry in dispatches { byTask[entry.task.key, default: []].append(entry) }
        var visited = Set<CollaborationTask.Key>()
        for first in dispatches where visited.insert(first.task.key).inserted {
            let entries = byTask[first.task.key] ?? []
            var workers = [Int:[Int]]()
            var creators = Set<Int>()
            for (order, entry) in entries.enumerated() {
                guard let worker = positions[entry.assignee] else { continue }
                workers[worker, default: []].append(order + 1)
                if let id = entry.creator, let creator = positions[id], creator != worker,
                   sessions[creator].root == sessions[worker].root {
                    creators.insert(creator)
                    SessionBinding.relate(.delegation, from: creator, to: worker, in: &sessions)
                }
            }
            let roots = Set(workers.keys.map { sessions[$0].root })
            if let id = first.coordinator, let coordinator = positions[id], roots.contains(sessions[coordinator].root) {
                creators.insert(coordinator)
            }
            for creator in creators where workers[creator] == nil {
                let role = sessions[creator].localID == first.coordinator ? "协调" : "发起"
                sessions[creator].tasks.append(TaskParticipation(task: first.task, role: role, order: 0, executions: nil))
            }
            for (worker, orders) in workers {
                sessions[worker].tasks.append(TaskParticipation(task: first.task, role: "执行",
                                                               order: orders.first ?? .max, executions: orders.count))
            }
        }
    }
}
