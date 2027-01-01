import AppKit
import Security

final class MiniMaxAdapter: AgentAdapter {
    private(set) var snapshotIssue: SourceIssue?
    private(set) var confirmedHiddenIDs = Set<String>()
    let provider: AgentProvider = .minimax
    private let home: URL
    private let clock: () -> Date
    private let snapshotLock = NSLock()
    private var indexedIDs = Set<String>()

    convenience init() {
        self.init(home: Self.dataDirectory(ProcessInfo.processInfo.environment))
    }

    init(home: URL, now: @escaping () -> Date = Date.init) {
        self.home = home
        self.clock = now
    }

    static func dataDirectory(_ environment: [String: String]) -> URL {
        for key in ["MINIMAX_DATA_DIR", "MAVIS_DATA_DIR"] {
            if let path = environment[key], path.hasPrefix("/"), path != "/" {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".minimax")
    }

    func snapshot() throws -> [AgentSession] {
        guard home.isFileURL, !home.pathComponents.contains(".."),
              !home.pathComponents.contains(where: { $0.lowercased() == "auth" }) else { return [] }
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        snapshotIssue = nil
        let files = MiniMaxFiles(home: home)
        var records = [String: MiniMaxRecord]()
        let now = clock()
        let indexed = files.loadIndex(into: &records, now: now)
        confirmedHiddenIDs = indexed ? Set(records.values.filter(\.withdrawn).map(\.id)) : []
        // Retain only ownership, never titles or messages, across a catalog outage.
        if indexed { indexedIDs = Set(records.keys) }
        else if !indexedIDs.isEmpty || files.fileStatus(files.indexPath) != .missing {
            snapshotIssue = .partial
        }
        if !files.loadHistories(into:&records,indexed:indexed,managed:indexedIDs) {snapshotIssue = .partial}
        return records.values.compactMap { $0.session(now: now) }.sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
    }

    static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func canOpen(_ detail: LiveDetail) -> Bool {
        detail.provider == .minimax && validID(detail.nativeID) && detail.targetURL == nil
    }

    static let trustedAppNames = ["MiniMax Code.app", "MCode.app"]
    static let knownBundleIDs = [
        "com.minimax.agent.cn",
        "com.minimax.agent",
        "com.minimax.agent.en",
        "com.minimax.code",
        "com.minimax.mcode",
    ]

    static func acceptsBundleID(_ id: String?) -> Bool {
        guard let id, !id.isEmpty, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46
        }) else { return false }
        let lower = id.lowercased()
        return knownBundleIDs.contains(lower) || lower.hasPrefix("com.minimax.")
    }

    // The registered scheme alone does not establish a session route.
    // Match both CN and international builds signed by MiniMax's Apple Team ID.
    static func trustedApp(_ url: URL) -> Bool {
        guard trustedAppNames.contains(url.lastPathComponent),
              url.resolvingSymlinksInPath().path == url.path,
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              acceptsBundleID(bundleID) else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "6A268D27Y7" and identifier "\#(bundleID)""#
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func candidateApps() -> [URL] {
        var found = [URL]()
        var seen = Set<String>()
        func add(_ url: URL) {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted { found.append(url) }
        }
        for id in knownBundleIDs {
            for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id) { add(url) }
        }
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        for dir in [URL(fileURLWithPath: "/Applications", isDirectory: true), userApps] {
            for name in trustedAppNames {
                let candidate = dir.appendingPathComponent(name, isDirectory: true)
                if FileManager.default.fileExists(atPath: candidate.path) { add(candidate) }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        guard Self.canOpen(detail) else { completion(false); return }
        let urls = Self.candidateApps()
        DispatchQueue.global(qos: .userInitiated).async {
            let app = urls.first(where: Self.trustedApp)
            DispatchQueue.main.async {
                guard let app else { completion(false); return }
                NSWorkspace.shared.openApplication(at: app, configuration: .init()) { running, error in
                    DispatchQueue.main.async { completion(error == nil && running != nil) }
                }
            }
        }
    }
}

struct MiniMaxRecord {
    let id: String
    var quotaTurns = [QuotaTurn]()
    var hidden = false
    var withdrawn = false
    var title = ""
    var project: ProjectRoot?
    var prompt: String?
    var firstPrompt: String?
    var cwd = ""
    var client: AgentClient = .desktop
    var receipt: ReadState = .unknown
    var readThrough: Date?
    var checkpoint = Date.distantPast
    var turn: String?
    private(set) var retiredTurns = Set<String>()
    var started: Date?
    var activity: Date?
    var requestedAt: Date?
    var childActivity: Date?
    var phase: AgentPhase = .unknown
    var message = ""
    var messageAt: Date?
    var history: String?

    static func excluded(archived: String?, visibility: String?, parent: String?, kinds: [String?]) -> Bool {
        if let archived, !["0", "false"].contains(archived.lowercased()) { return true }
        if let visibility, visibility.lowercased() != "visible" { return true }
        if let parent, !parent.isEmpty { return true }
        return kinds.compactMap { $0 }.contains {
            let kind = $0.lowercased().filter { $0 != "_" && $0 != "-" && !$0.isWhitespace }
            return ["task", "subtask", "subagent", "child", "childagent"].contains(kind)
        }
    }

    static func date(_ value: String?) -> Date? {
        guard let value, let ms = Double(value), ms > 0, ms < 253402300800000 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    static func phase(_ raw: String?) -> AgentPhase {
        switch raw?.lowercased() {
        case "started", "running", "processing", "accepted", "tooluse", "in_progress": return .running
        case "completed", "success", "succeeded", "stop", "length": return .completed
        case "approval", "pending_approval", "awaiting_approval", "waiting_for_approval", "permission_required": return .approval
        case "question", "awaiting_input", "waiting_for_input", "waiting_for_user", "pending_question": return .question
        case "failed", "error", "failure": return .failed
        case "interrupted", "aborted", "canceled", "cancelled", "stopped": return .interrupted
        default: return .unknown
        }
    }

    // Only an explicit user start can advance an established turn without ingress.
    // A terminal, tool or unscoped event must never establish a different owner.
    mutating func event(_ next: AgentPhase, at time: Date, turnID: String?,
                        startsTurn: Bool = false, text: String? = nil, userText: String? = nil) {
        guard time >= (activity ?? .distantPast) else { return }
        if let turn, turnID != turn {
            guard startsTurn, let turnID, !turnID.isEmpty, !retiredTurns.contains(turnID) else { return }
            retiredTurns.insert(turn)
        }
        if let turnID, !turnID.isEmpty, turnID != turn {
            turn = turnID
            started = time
            message = ""
            prompt = nil
            messageAt = nil
            phase = .unknown
        }
        activity = time
        if next != .unknown {
            phase = next
            requestedAt = next.isWaiting ? time : nil
        }
        if startsTurn {
            prompt = nil
            // Older logs omit turn IDs. A new user event still ends the old preview.
            if turnID == nil { started = time; message = ""; messageAt = nil }
        }
        if let userText {
            prompt = CardContent.request(MiniMaxVisibleText.extract(userText))
            firstPrompt = firstPrompt ?? CardContent.firstRequest(prompt)
        }
        if let visible = text.map(MiniMaxVisibleText.extract), !visible.isEmpty {
            message = visible
            messageAt = time
        }
    }

    func session(now: Date) -> AgentSession? {
        guard !hidden, checkpoint != .distantPast || activity != nil else { return nil }
        let updated = max(activity ?? childActivity ?? checkpoint, childActivity ?? .distantPast)
        let stale = phase == .running && now.timeIntervalSince(activity ?? checkpoint) > 900
        let read = readThrough.map { $0 >= (messageAt ?? activity ?? checkpoint) ? ReadState.read : .unread } ?? receipt
        var session = AgentSession(provider: .minimax, id: id, client: client, title: CardContent.name(title) ?? firstPrompt ?? "",
                            cwd: cwd, turnID: turn, phase: stale ? .unknown : phase.verifiedWait(since: requestedAt ?? activity ?? checkpoint, now: now), message: message,
                            read: read, started: started, updated: updated, prompt: prompt, registeredProject: project)
        session.quotaTurns = quotaTurns.filter { now.timeIntervalSince($0.started) < QuotaUsage.interval }
        return session
    }
}

extension MiniMaxAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws {
        guard home.isFileURL, !home.pathComponents.contains(".."),
              !home.pathComponents.contains(where: { $0.lowercased() == "auth" }) else { return }
        let files = MiniMaxFiles(home: home)
        var records = [String: MiniMaxRecord]()
        let indexed = files.loadIndex(into: &records, now: clock(), history: batch)
        guard batch.sessions.contains(where: { records[$0.key] == nil && $0.value.client == .cli }) else { return }
        // A renderer outage must not hide an independently admitted CLI log.
        // Preserve ownership checks for managed IDs without using old content.
        let managed = indexed ? Set(records.keys) : snapshotLock.withLock { indexedIDs }
        var paths = [String: URL]()
        files.loadHistories(into: &records, indexed: indexed, managed: managed) { paths[$0] = $1 }
        for (id, path) in paths where batch.wants(id, client: .cli) {
            guard let record = records[id], !record.hidden else { continue }
            let doc = HistoryDocument()
            files.supplement(record, document: doc, batch: batch, cli: path)
            batch.emit(id, doc)
        }
    }
}
