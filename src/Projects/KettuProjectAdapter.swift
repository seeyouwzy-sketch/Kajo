import Foundation

struct KettuProjectAdapter: OrchestratorAdapter {
    let base: URL
    let manager = ProjectManager.kettu
    private typealias Object = ProjectStore.Object

    private struct Round {
        let root: String
        let task: CollaborationTask
        let session: String
        let agent: String?
        let step: String?
        let order: Int
    }

    // Repeated reviews can reuse a thread. Only extract IDs, display labels and order.
    private func rounds() throws -> [Round] {
        var rounds = [Round]()
        try ProjectStore.query(base.appendingPathComponent("threads.db"), .kettu, """
            SELECT w.task_id, w.project_path, substr(json_extract(w.json,'$.title'),1,1024),
                   json_extract(r.value,'$.sessionId'), json_extract(r.value,'$.by.agentId'),
                   json_extract(r.value,'$.stepId'), r.key
            FROM workflow_tasks w, json_each(CASE WHEN json_valid(w.json) THEN w.json END,'$.rounds') r
            WHERE r.type = 'object' AND json_extract(w.json,'$.archivedAt') IS NULL
            ORDER BY w.updated_at DESC, w.task_id, r.key
            """) { f in
            guard let root = f[1].flatMap({ SessionFolders.path($0) }),
                  let task = CollaborationTask(manager: manager, id: f[0], title: f[2]),
                  let session = f[3], let order = f[6].flatMap(Int.init) else { return }
            rounds.append(Round(root: root, task: task, session: session.lowercased(),
                                agent: f[4]?.lowercased(), step: f[5], order: order))
        }
        return rounds
    }

    func bindings() throws -> [SessionBinding] {
        var projects = [String:ProjectRoot]()
        var conflicts = Set<String>()
        for project in try ProjectStore.json(base.appendingPathComponent("projects.json"), list: "projects") {
            guard let path = project["path"] as? String, let key = SessionFolders.path(path) else { continue }
            guard let root = ProjectRoot(key, name: project["name"] as? String),
                  projects[key] == nil || projects[key] == root else {
                conflicts.insert(key)
                continue
            }
            projects[key] = root
        }
        let records = try ProjectStore.json(base.appendingPathComponent("sessions.json"), list: "sessions")
        let bySession = Dictionary(grouping: (try? rounds()) ?? [], by: \.session)
        var sessions = [SessionBinding]()
        var parents = [Int:String]()
        var delegates = Set<Int>()
        for item in records {
            guard item["scratch"] as? Bool != true, item["hasMessages"] as? Bool != false,
                  (item["archivedAt"] as? Double ?? 0) <= (item["unarchivedAt"] as? Double ?? 0),
                  let path = item["projectPath"] as? String, let key = SessionFolders.path(path),
                  !conflicts.contains(key), let root = projects[key], let agent = item["agentId"] as? String,
                  var session = SessionBinding(manager: manager, localID: item["id"] as? String,
                      provider: agent, nativeID: item["acpSessionId"] as? String,
                      root: root, worktree: (item["worktree"] as? Object)?["path"] as? String,
                      title: item["title"] as? String, updated: item["updatedAt"] as? Double) else { continue }
            let index = sessions.count
            if let parent = item["parentId"] as? String { parents[index] = parent.lowercased() }
            if item["origin"] as? String == "subagent" { delegates.insert(index) }
            let metadata = item["task"] as? Object
            let declared = CollaborationTask(manager: manager, id: metadata?["taskId"] as? String,
                                             title: metadata?["taskTitle"] as? String)
            let step = metadata?["stepId"] as? String
            let role = CardContent.name(metadata?["stepName"] as? String)
            let matches = (bySession[session.localID] ?? []).filter { round in
                round.root == key && (round.agent == nil || round.agent == agent.lowercased()) &&
                    (declared == nil || declared?.key == round.task.key) &&
                    (step == nil || round.step == nil || step == round.step)
            }
            let counts = Dictionary(grouping: matches, by: { $0.task.key })
            var seen = Set<CollaborationTask.Key>()
            for round in matches where seen.insert(round.task.key).inserted {
                session.tasks.append(TaskParticipation(task: round.task, role: role, order: round.order,
                                                        executions: counts[round.task.key]?.count))
            }
            if session.tasks.isEmpty, let declared {
                // The lightweight index may precede the first workflow round.
                session.tasks = [TaskParticipation(task: declared, role: role, order: .max, executions: nil)]
            }
            sessions.append(session)
        }
        let positions = SessionBinding.uniquePositions(sessions)
        for (child, id) in parents {
            guard let parent = positions[id] else { continue }
            SessionBinding.relate(delegates.contains(child) ? .delegation : .parent,
                                  from: parent, to: child, in: &sessions)
        }
        // Keep delegation edges for the parent without creating child notifications.
        return sessions.indices.compactMap { delegates.contains($0) ? nil : sessions[$0] }
    }
}
