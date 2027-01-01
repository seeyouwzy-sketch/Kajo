import AppKit
import Darwin

final class AntigravityAdapter: AgentAdapter {
    private(set) var snapshotIssue: SourceIssue?
    private(set) var confirmedHiddenIDs = Set<String>()
    let provider: AgentProvider = .antigravity
    private static let folders = ["antigravity", "antigravity-ide", "antigravity-cli", "antigravity-agent-hud"]
    private let home: URL
    private let snapshots: AntigravityWAL
    private var cache = [URL: (AntigravityStamp, AntigravityTurn)]()
    // A missing database or note does not undo previously verified exclusion.
    // Scope each ID to its client. Never cache a task state or reply here.
    private var childIDs = Set<String>()
    private var archivedIDs = Set<String>()

    convenience init() {
        self.init(home: Self.profile(base: FileManager.default.homeDirectoryForCurrentUser,
                                     override: ProcessInfo.processInfo.environment["GEMINI_CLI_HOME"]))
    }

    static func profile(base: URL, override: String?) -> URL {
        guard let override, override.hasPrefix("/") else { return base.appendingPathComponent(".gemini") }
        let root = physicalRoot(URL(fileURLWithPath: override, isDirectory: true))
        if root.lastPathComponent == ".gemini" { return root }
        // Accept both a replacement home and a directly supplied data directory.
        for name in folders {
            let fd = Darwin.open(root.appendingPathComponent(name).path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            if fd >= 0 { close(fd); return root }
        }
        return root.appendingPathComponent(".gemini")
    }

    // The injected root is the .gemini directory. Never fall back to another profile.
    init(home: URL, temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.home = Self.physicalRoot(home)
        snapshots = AntigravityWAL(root: Self.physicalRoot(temporaryDirectory))
    }

    static func physicalRoot(_ home: URL) -> URL {
        // Foundation may spell /private/var as /var even after resolving symlinks.
        if home.path.hasPrefix("/var/") || home.path.hasPrefix("/tmp/") {
            return URL(fileURLWithPath: "/private" + home.path, isDirectory: true)
        }
        return home
    }

    func snapshot() throws -> [AgentSession] { try scan(history: nil) }

    private func scan(history: HistoryBatch?) throws -> [AgentSession] {
        var documents = [String: HistoryDocument]()
        snapshotIssue = nil
        var sessions = [String: AgentSession]()
        var hidden = Set<String>()
        var next = [URL: (AntigravityStamp, AntigravityTurn)]()
        let now = Date()
        for folder in Self.folders {
            let client: AgentClient = folder == "antigravity" || folder == "antigravity-ide" ? .desktop : .cli
            let root = home.appendingPathComponent(folder)
            let brain = root.appendingPathComponent("brain")
            let databases = root.appendingPathComponent("conversations")
            var ids = Set(names(brain))
            for file in names(databases) where file.hasSuffix(".db") {
                ids.insert(String(file.dropLast(3)))
            }
            sessionLoop: for id in ids where Self.validID(id) {
                if let history, !history.wants(id, client: client) { continue }
                let key = folder + "/" + id
                let note = AntigravityNote(root.appendingPathComponent("annotations/\(id).pbtxt"))
                if note.archived {
                    if history == nil { archivedIDs.insert(key) }
                    hidden.insert(id)
                    continue
                }
                if !note.available && archivedIDs.contains(key) { snapshotIssue = .partial; continue }
                if history == nil { archivedIDs.remove(key) }
                let database = databases.appendingPathComponent("\(id).db")
                guard let db = try? AntigravityMetadata(database, snapshots: snapshots) else {
                    snapshotIssue = .partial
                    continue
                }
                if db.child {
                    if history == nil { childIDs.insert(key) }
                    hidden.insert(id)
                    continue
                }
                if !db.hasDatabase && childIDs.contains(key) { snapshotIssue = .partial; continue }
                if history == nil { childIDs.remove(key) }
                let logs = brain.appendingPathComponent("\(id)/.system_generated/logs")
                var turn = AntigravityTurn()
                var document: HistoryDocument?
                for name in ["transcript_full.jsonl", "transcript.jsonl"] {
                    let url = logs.appendingPathComponent(name)
                    guard let file = try? AntigravityFile(url) else { continue }
                    if history == nil, let (stamp, previous) = cache[url], file.stamp == stamp {
                        turn = previous
                    } else {
                        document = history.map { _ in HistoryDocument() }
                        do {
                            turn = try AntigravityTurn(file:file.handle,id:id,managed:folder=="antigravity-agent-hud",
                                                       history:document,cancelled:history?.cancelled)
                        } catch {
                            snapshotIssue = .partial
                            continue sessionLoop
                        }
                    }
                    next[url] = (file.stamp, turn)
                    if turn.updated != nil || turn.excluded { break }
                }
                if client == .desktop { turn.reconcileWait(stepIndex: db.waitingStep, updatedAt: db.updated) }
                guard !turn.excluded else { hidden.insert(id); continue }
                guard let updated = turn.updated ?? db.updated else { continue }
                var phase = turn.phase.verifiedWait(since: turn.requestedAt, now: now)
                if phase == .running && now.timeIntervalSince(updated) > 1800 { phase = .unknown }
                let receiptTime = phase == .completed ? turn.visibleAt ?? updated : updated
                let read: ReadState = note.viewed.map { $0 >= receiptTime ? .read : .unread } ?? .unknown
                let title = [CardContent.name(note.title) ?? "", turn.title, "Antigravity · \(id.prefix(8))"]
                    .compactMap { $0.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty } ?? "Antigravity"
                var item = AgentSession(provider: provider, id: id, client: client,
                    title: title.count > 60 ? String(title.prefix(59)) + "…" : title,
                    cwd: db.cwd ?? turn.cwd, turnID: turn.id ?? db.turnID, phase: phase,
                    message: turn.message, read: read, started: turn.started ?? db.created, updated: updated, prompt: turn.prompt)
                item.nativeViewedAt = note.viewed
                item.quotaTurns = turn.quotaTurns.filter { now.timeIntervalSince($0.started) < QuotaUsage.interval }
                if let previous = sessions[id], previous.updated >= updated { continue }
                sessions[id] = item
                documents[id] = document
            }
        }
        if let history {
            for (id, document) in documents where !history.cancelled() { history.emit(id, document) }
        } else {
            confirmedHiddenIDs = hidden.subtracting(sessions.keys)
            cache = next
        }
        return sessions.values.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
    }

    private func names(_ directory: URL) -> [String] {
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        return antigravityEntries(fd)?.filter { !$0.hasPrefix(".") } ?? []
    }

    private static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func accepts(_ detail: LiveDetail, bundleID: String?) -> Bool {
        detail.provider == .antigravity && detail.client == .desktop && validID(detail.nativeID) && bundleID == "com.google.antigravity"
    }

    // No supported per-conversation URL. Never dispatch a URI or workspace from a log.
    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        guard detail.client == .desktop else { completion(false); return }
        let app = URL(fileURLWithPath: "/Applications/Antigravity.app", isDirectory: true)
        guard app.resolvingSymlinksInPath().path == app.path,
              Self.accepts(detail, bundleID: Bundle(url: app)?.bundleIdentifier) else {
            completion(false)
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { running, error in
            let ok = error == nil && running?.bundleIdentifier == "com.google.antigravity"
            DispatchQueue.main.async { completion(ok) }
        }
    }
}

struct AntigravityStamp: Equatable {
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanos: Int
}

struct AntigravityFile {
    let handle: FileHandle
    let stamp: AntigravityStamp

    init?(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else {
            close(fd)
            throw CocoaError(.fileReadCorruptFile)
        }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        stamp = AntigravityStamp(inode: s.st_ino, size: s.st_size, seconds: s.st_mtimespec.tv_sec,
                                  nanos: s.st_mtimespec.tv_nsec)
    }
}

// Enumerate the opened directory, even if its pathname changes during the scan.
func antigravityEntries(_ directory: Int32) -> [String]? {
    let fd = dup(directory)
    guard fd >= 0 else { return nil }
    guard let dir = fdopendir(fd) else { close(fd); return nil }
    defer { closedir(dir) }
    var result = [String]()
    while true {
        errno = 0
        guard let entry = readdir(dir) else { return errno == 0 ? result : nil }
        let length = Int(entry.pointee.d_namlen)
        let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
        if name != "." && name != ".." { result.append(name) }
    }
}

extension AntigravityAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws { _ = try scan(history: batch) }
}
