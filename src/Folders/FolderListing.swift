import Foundation

// Filtering is local to the open project. The rail and other panels always
// keep the complete feed. Each canonical row has one position in this list.
struct FolderListing {
    struct Section {
        let task: CollaborationTask?
        let rows: [Row]
    }
    let agents: [String]
    let counts: [String:Int]
    let selected: String?
    let sections: [Section]
    let hasTasks: Bool
    var rows: [Row] { sections.flatMap(\.rows) }

    init(_ input: [Row], selecting agent: String? = nil, matching: (([Row]) -> [Row])? = nil) {
        let byAgent = Dictionary(grouping: input, by: \.folderAgent)
        counts = byAgent.mapValues(\.count)
        agents = byAgent.keys.sorted {
            let a = Row.agentNames.firstIndex(of: $0) ?? Int.max
            let b = Row.agentNames.firstIndex(of: $1) ?? Int.max
            return a == b ? $0 < $1 : a < b
        }
        let filter = agent.flatMap { byAgent[$0] == nil ? nil : $0 }
        selected = filter
        // Keep tabs and their totals available even when a search has no results.
        let candidates = filter.flatMap { byAgent[$0] } ?? input
        let visible = matching?(candidates) ?? candidates
        hasTasks = input.contains { $0.primaryTask != nil }
        var order = [CollaborationTask]()
        var groups = [CollaborationTask.Key:[Row]]()
        var others = [Row]()
        for row in visible {
            guard let task = row.primaryTask?.task else { others.append(row); continue }
            if groups[task.key] == nil { order.append(task) }
            groups[task.key, default: []].append(row)
        }
        var result = [Section]()
        for task in order {
            let members = (groups[task.key] ?? []).sorted {
                ($0.primaryTask?.order ?? .max) < ($1.primaryTask?.order ?? .max)
            }
            result.append(Section(task: task, rows: members))
        }
        if !others.isEmpty { result.append(Section(task: nil, rows: others)) }
        sections = result
    }
}

extension Row {
    var folderAgent: String { project?.agent ?? live?.provider.rawValue ?? agent }
    var primaryTask: TaskParticipation? { project?.tasks.first }

    var taskLabels: [String] {
        (project?.tasks ?? []).flatMap { [$0.task.title, $0.role].compactMap { $0 } }
    }

    var relationshipLabel: String? {
        guard let links = project?.relations, !links.isEmpty else { return nil }
        let nativeKey = live.map { $0.provider.rawValue + "/" + (SessionBinding.canonical($0.nativeID) ?? $0.nativeID) } ?? id
        var labels = [String]()
        let parents = Set(links.filter { $0.to == nativeKey && $0.kind == .parent }.map(\.fromAgent))
        if !parents.isEmpty { labels.append("派生自 " + parents.sorted().joined(separator: "、")) }
        let delegated = links.filter { $0.from == nativeKey && $0.kind == .delegation }
        if !delegated.isEmpty { labels.append("已委派 \(delegated.count) 个会话") }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }

    var folderHelp: String {
        var lines = [title, liveSource ?? folderAgent]
        for participation in project?.tasks ?? [] {
            let task = participation.task
            var parts = [task.key.manager.rawValue, task.title ?? "协作任务"]
            if let role = participation.role { parts.append(role) }
            if let count = participation.executions { parts.append("\(count) 次执行") }
            lines.append(parts.joined(separator: " · "))
        }
        if let label = relationshipLabel { lines.append(label) }
        return lines.joined(separator: "\n")
    }
}
