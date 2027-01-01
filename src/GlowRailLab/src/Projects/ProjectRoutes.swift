import AppKit

extension MultiAgentAdapter {
    func snapshotWithProjects(_ managers: ProjectLinks, only:Set<AgentProvider>? = nil, legacy: (() -> CodexProjects)? = nil) -> (MultiAgentSnapshot, ProjectLinks) {
        var input=managers
        let codex = adapter(for: .codex) as? CodexAdapter
        codex?.projectManagers = input.codexManagers
        let snapshot = snapshotDetailed(only:only)
        if let legacy, snapshot.sessions.contains(where: { $0.provider == .codex && $0.registeredProject == nil }) {
            input.codex=legacy()
        }
        return (snapshot, input.excludingCodex(codex?.excludedIDs ?? []))
    }
}

extension ProjectLinks {
    // Filter a copy. A later account switch may legitimately restore a binding.
    func excludingCodex(_ excluded: Set<String>) -> Self {
        guard !excluded.isEmpty else { return self }
        var projects = self
        projects.codex.exclude(excluded)
        projects.managed.removeAll { item in
            item.agent == AgentProvider.codex.rawValue && item.nativeID.map(excluded.contains) == true
        }
        return projects
    }
}

extension Row {
    var kettuLink: URL? {
        guard let id = project?.kettuID, UUID(uuidString: id) != nil else { return nil }
        return URL(string: "kettu://session/\(id)")
    }

    var projectAction: String? {
        if kettuLink != nil { return "打开 KETTU" }
        if indexedOnly, project?.managers.contains(.orca) == true { return "打开 Orca" }
        return nil
    }

    // Only called for an explicit click. No URLs or bundle IDs from provider data.
    func openProjectSource(completion: @escaping (Bool) -> Void) {
        let workspace = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        let done: (NSRunningApplication?, Error?) -> Void = { app, error in
            DispatchQueue.main.async { completion(app != nil && error == nil) }
        }
        if let url = kettuLink {
            guard let handler = workspace.urlsForApplications(toOpen: url).first(where: {
                Bundle(url: $0)?.bundleIdentifier == "sh.kettu.app"
            }) else { completion(false); return }
            workspace.open([url], withApplicationAt: handler, configuration: config, completionHandler: done)
        } else if indexedOnly, project?.managers.contains(.orca) == true,
                  let app = workspace.urlForApplication(withBundleIdentifier: "com.stablyai.orca") {
            // No verified session-level route for an Orca-only entry.
            workspace.openApplication(at: app, configuration: config, completionHandler: done)
        } else {
            completion(false)
        }
    }
}
