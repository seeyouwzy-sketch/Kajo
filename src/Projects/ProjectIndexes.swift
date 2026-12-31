import Foundation

// A successful index has a short cache. Failure contributes no bindings to
// this read, without delaying the next attempt or affecting other indexes.
final class ProjectIndexes {
    final class Source {
        private let adapter: OrchestratorAdapter
        private var cached = [SessionBinding]()
        private var refreshAfter: TimeInterval = 0
        var manager: ProjectManager { adapter.manager }

        init(_ adapter: OrchestratorAdapter) { self.adapter = adapter }

        func read(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [SessionBinding] {
            if uptime < refreshAfter { return cached }
            guard let bindings = try? adapter.bindings() else { return [] }
            cached = bindings.filter { $0.manager == manager }
            refreshAfter = uptime + 3
            return cached
        }
    }
    let sources: [Source]
    private let codex: URL
    private var codexRefresh:TimeInterval = 0
    private var previousCodex = CodexProjects()

    init(support: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support"),
         codex: URL = codexHome(), adapters: [OrchestratorAdapter]? = nil) {
        self.codex = codex
        self.sources = (adapters ?? [
            KettuProjectAdapter(base: support.appendingPathComponent("Kettu/state")),
            OrcaProjectAdapter(base: support.appendingPathComponent("orca"))
        ]).map(Source.init)
    }

    func snapshot(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> ProjectLinks {
        var result=managers(uptime:uptime)
        result.codex=legacyProjects(uptime:uptime)
        return result
    }

    func legacyProjects(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CodexProjects {
        if uptime >= codexRefresh {
            guard let result = try? readCodex() else { return .unavailable }
            previousCodex = result
            codexRefresh=uptime+3
        }
        return previousCodex
    }

    func managers(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> ProjectLinks {
        ProjectLinks(managed: sources.flatMap { $0.read(uptime: uptime) })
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
