import Foundation

// Called on the serial monitor queue. A missing manager cannot invalidate other sources.
final class ProjectIndexes {
    private let adapters: [OrchestratorAdapter]
    private let codex: URL
    private var cached = ProjectLinks()
    private var refreshAfter: TimeInterval = 0
    private var codexRefresh:TimeInterval = 0
    private var previousCodex = CodexProjects()

    init(support: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support"),
         codex: URL = codexHome(), adapters: [OrchestratorAdapter]? = nil) {
        self.codex = codex
        self.adapters = adapters ?? [
            KettuProjectAdapter(base: support.appendingPathComponent("Kettu/state")),
            OrcaProjectAdapter(base: support.appendingPathComponent("orca"))
        ]
    }

    func snapshot(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> ProjectLinks {
        var result=managers(uptime:uptime)
        result.codex=legacyProjects(uptime:uptime)
        return result
    }

    func legacyProjects(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CodexProjects {
        guard SQLitePolicy.allowed else {return .unavailable}
        if uptime >= codexRefresh {
            previousCodex=(try? readCodex()) ?? .unavailable
            codexRefresh=uptime+3
        }
        return previousCodex
    }

    func managers(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> ProjectLinks {
        if uptime < refreshAfter { return cached }
        var bindings = [SessionBinding]()
        for adapter in adapters {
            guard let sessions = try? adapter.bindings() else { continue }
            bindings += sessions.filter { $0.manager == adapter.manager }
        }
        cached = ProjectLinks(managed: bindings)
        refreshAfter = uptime + 3
        return cached
    }

    private func readCodex() throws -> CodexProjects {
        let db = codex.appendingPathComponent(".codex-global-state.sqlite")
        let docs: ProjectStore.Object
        if ReadOnlySQLiteConnection.fileStatus(db.path) == .missing {
            // An old JSON export must never override a busy or damaged database.
            let legacy = codex.appendingPathComponent(".codex-global-state.json")
            if ReadOnlySQLiteConnection.fileStatus(legacy.path) == .missing { return CodexProjects() }
            docs = try ProjectStore.document(legacy)
        } else {
            docs = try ProjectStore.documents(db, .projects, """
                SELECT key, value FROM settings WHERE scope = 'global'
                  AND key IN ('local-projects','thread-project-assignments','projectless-thread-ids',
                              'thread-project-membership-host-ids','app-server-project-id-by-legacy-project-id-by-host')
                """, strict:true)
        }
        // The host is an opaque settings key. Normalizing its path can change
        // the identity (for example /private/var versus /var on macOS).
        return try CodexProjects(settings:docs,host:"local:" + codex.path)
    }
}
