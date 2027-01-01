import Foundation

// Implementations only supply relationships. AgentAdapter owns text, activity and receipts.
protocol OrchestratorAdapter {
    var manager: ProjectManager { get }
    func bindings() throws -> [SessionBinding]
}

struct ProjectWorkspace: Equatable {
    let root: ProjectRoot
    let id: String?
    let worktree: String?

    init(root: ProjectRoot, id: String? = nil, worktree: String? = nil) {
        self.root = root
        self.id = id
        self.worktree = worktree.flatMap { SessionFolders.path($0) }
    }
}

struct CollaborationTask: Decodable, Equatable {
    // Task IDs are only unique within a manager and (for Orca) its run.
    struct Key: Decodable, Hashable {
        let manager: ProjectManager
        let run: String?
        let id: String
    }
    let key: Key
    let title: String?

    init?(manager: ProjectManager, run: String? = nil, id: String?, title: String?) {
        guard let id, !id.isEmpty, id.utf8.count <= 512, id.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        key = Key(manager: manager, run: run, id: id)
        self.title = CardContent.name(title)
    }
}

struct TaskParticipation: Decodable, Equatable {
    let task: CollaborationTask
    let role: String?
    let order: Int
    let executions: Int?
}

struct SessionRelation: Decodable, Hashable {
    enum Kind: String, Decodable { case parent, delegation }
    let manager: ProjectManager
    let kind: Kind
    let from: String
    let to: String
    let fromAgent: String
}

extension SessionBinding {
    // A delegated child can remain hidden as a card while its parent keeps the edge.
    static func relate(_ kind: SessionRelation.Kind, from parent: Int, to child: Int,
                       in sessions: inout [SessionBinding]) {
        let source = sessions[parent], destination = sessions[child]
        guard source.key != destination.key, source.manager == destination.manager,
              source.root == destination.root else { return }
        let link = SessionRelation(manager: source.manager, kind: kind, from: source.key,
                                   to: destination.key, fromAgent: source.agent)
        sessions[parent].relations.insert(link)
        sessions[child].relations.insert(link)
    }

    static func uniquePositions(_ sessions: [SessionBinding]) -> [String:Int] {
        let groups = Dictionary(grouping: sessions.indices) { sessions[$0].localID }
        return groups.compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}
