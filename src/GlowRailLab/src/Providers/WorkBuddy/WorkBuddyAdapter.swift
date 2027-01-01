import AppKit
import Darwin
import SQLite3

/// WorkBuddy Desktop stores the list and receipts in SQLite. Transcripts only
/// supply visible content for IDs explicitly admitted by the current index.
final class WorkBuddyAdapter: AgentAdapter {
    let provider: AgentProvider = .workbuddy
    private(set) var snapshotIssue: SourceIssue?
    private(set) var confirmedHiddenIDs = Set<String>()
    private var admitted: Set<String>? // nil until the first successful index read
    private let home: URL
    private var transcripts = [String: WorkBuddyTranscript]()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy")) {
        let path = home.path
        self.home = path.hasPrefix("/var/") || path.hasPrefix("/tmp/")
            ? URL(fileURLWithPath: "/private" + path, isDirectory: true) : home
    }

    func snapshot() throws -> [AgentSession] {
        snapshotIssue = nil
        confirmedHiddenIDs.removeAll()
        let current: Index
        do {
            guard let value = try index(previous: admitted ?? []) else {
                if admitted != nil { snapshotIssue = .unavailable }
                transcripts.removeAll()
                return []
            }
            current = value
        }
        catch {
            // The index owns visibility. A failed read is neither an empty
            // index nor permission to replay a previously visible transcript.
            snapshotIssue = error as? SourceIssue ?? .unavailable
            transcripts.removeAll()
            return []
        }
        confirmedHiddenIDs = current.hidden
        var active = Set(current.rows.map(\.id))
        if current.partial {
            snapshotIssue = .partial
            // Preserve only the IDs to recheck after a space lookup recovers.
            if let admitted { active.formUnion(admitted.subtracting(current.hidden)) }
        }
        admitted = active
        let now = Date()
        var keep = [String: WorkBuddyTranscript]()
        let sessions = current.rows.map { item in
            var transcript = transcripts[item.id] ?? WorkBuddyTranscript()
            let turn = transcript.read(home: home, cwd: item.cwd, id: item.id)
            if transcript.invalid { snapshotIssue = .partial }
            keep[item.id] = transcript
            let title = item.title ?? CardContent.name(turn.prompt) ?? "未命名会话"
            let updated = max(item.updated, turn.updated ?? .distantPast)
            // A crash may leave a working row behind until WorkBuddy next starts.
            let stale = item.phase == .running && now.timeIntervalSince(updated) > 900
            var phase = stale ? AgentPhase.unknown : item.phase.verifiedWait(since: item.updated, now: now)
            if item.pending, let at = turn.questionAt, let start = turn.started, at >= start {
                phase = AgentPhase.question.verifiedWait(since: at, now: now)
            }
            return AgentSession(provider: provider, id: item.id, client: .desktop,
                title: title, cwd: item.cwd, turnID: turn.id, phase: phase,
                message: turn.message, read: item.read, started: turn.started, updated: updated,
                targetURL: item.link.absoluteString, prompt: turn.prompt,
                progress: turn.tool?.progress(at: now))
        }
        transcripts = keep
        return sessions
    }

    static func timestamp(_ ms: Double) -> Date? {
        guard ms > 0, ms <= (Date().timeIntervalSince1970 + 300) * 1000 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    private static func phase(_ status: String?) -> AgentPhase {
        switch status?.lowercased() {
        case "planning", "working", "streaming", "running": return .running
        case "waiting_permission": return .approval
        case "waiting_question": return .question
        case "completed": return .completed
        case "error", "failed": return .failed
        case "interrupted", "terminated", "cancelled", "canceled": return .interrupted
        default: return .unknown // active, pending and paused don't identify a specific action.
        }
    }

    private struct Entry {
        let id: String
        let link: URL
        let title: String?
        let cwd: String
        let pending: Bool
        let phase: AgentPhase
        let read: ReadState
        let updated: Date
    }

    private struct Index {
        let rows: [Entry]
        let hidden: Set<String>
        let partial: Bool
    }

    private func index(previous: Set<String> = []) throws -> Index? {
        let directory = Darwin.open(home.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard directory >= 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        defer { close(directory) }
        let url = home.appendingPathComponent("workbuddy.db")
        if ReadOnlySQLiteConnection.fileStatus(url.path) == .missing { return nil }
        guard let connection = ReadOnlySQLiteConnection(url: url) else { throw CocoaError(.fileReadUnknown) }
        defer { connection.close() }
        try SQLitePolicy.verify(connection.handle,.workBuddy,url)
        let fields = SQLitePolicy.columns(connection.handle, "sessions")
        let optional = ["custom_title", "title", "unread", "last_activity_at", "updated_at"].map {
            fields.contains($0) ? $0 : "NULL AS " + $0
        }.joined(separator: ", ")
        let hasSpaces = SQLitePolicy.hasTable(connection.handle, "spaces")
        let membership = hasSpaces
            ? "LEFT JOIN spaces p ON p.id=s.space_id AND p.deleted_at<0 AND p.status='active'" : ""
        let activeSpace = hasSpaces ? " OR p.id IS NOT NULL" : ""

        // Only follow explicit space relationships. If more than one local account
        // owns tasks, don't guess which one is active or consult login data.
        // With no verified space table only unscoped tasks remain admissible.
        let sql = """
            WITH local AS (
                SELECT id, cwd, status, created_at, space_id, session_settings, user_id, \(optional)
                FROM sessions
                WHERE transport='local' AND (deleted_at IS NULL OR deleted_at<0)
                  AND lower(status) NOT IN ('archived','deleted')
                  AND coalesce(lower(visibility),'') NOT IN ('hidden','private','internal')
            )
            SELECT s.id, s.cwd, s.custom_title, s.title, s.status, s.unread,
                   coalesce(s.last_activity_at,s.updated_at,s.created_at) AS activity
            FROM local s \(membership)
            WHERE (SELECT count(DISTINCT nullif(user_id,'')) FROM local) <= 1
              AND (s.space_id IS NULL OR s.space_id='-1'\(activeSpace))
              AND CASE WHEN json_valid(s.session_settings) THEN
                  coalesce(json_extract(s.session_settings,'$.conversationTags.wbQuickAsk'),'') NOT IN ('1',1)
              AND coalesce(json_extract(s.session_settings,'$.conversationTags.wbHomeTaskPrewarm'),'') NOT IN ('1',1)
              AND coalesce(json_extract(s.session_settings,'$.conversationTags.wbBtwParent'),'')=''
                  ELSE 1 END
            ORDER BY activity DESC, s.id
            """
        var statement: OpaquePointer?
        guard SQLitePolicy.prepare(connection.handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw SourceIssue.sqlite(connection.handle) }
        defer { sqlite3_finalize(statement) }
        func text(_ column: Int32) -> String? {
            guard let data = sqlite3_column_text(statement, column) else { return nil }
            return String(bytes: UnsafeBufferPointer(start: data, count: Int(sqlite3_column_bytes(statement, column))),
                          encoding: .utf8)
        }
        var records = [Entry]()
        var result = SQLitePolicy.step(statement)
        while result == SQLITE_ROW {
            defer { result = SQLitePolicy.step(statement) }
            guard let id = text(0), let link = Self.link(id) else { continue }
            let cwd = text(1) ?? ""
            let title = [text(2), text(3)].compactMap(CardContent.name).first { $0 != id }
            let receipt = text(5)
            let updated = Self.timestamp(sqlite3_column_double(statement, 6)) ?? .distantPast
            records.append(Entry(id: id, link: link, title: title,
                cwd: cwd.hasPrefix("/") && !cwd.contains("\0") ? cwd : "",
                pending: text(4)?.lowercased() == "pending", phase: Self.phase(text(4)), read: receipt == "1" ? .unread : receipt == "0" ? .read : .unknown,
                updated: updated))
        }
        guard result == SQLITE_DONE else { throw SourceIssue.sqlite(connection.handle) }
        let missing = previous.subtracting(records.map(\.id))
        let hidden = Self.withdrawals(in: connection.handle, candidates: missing)
        return Index(rows: records, hidden: hidden, partial: !hasSpaces)
    }

    // Missing space metadata is not evidence of removal. Recheck only IDs
    // that disappeared, in this same verified read transaction. A failed
    // batch supplies no evidence either way.
    private static func withdrawals(in db: OpaquePointer, candidates: Set<String>) -> Set<String> {
        var result = Set<String>()
        let ids = Array(candidates)
        for start in stride(from: 0, to: ids.count, by: 128) {
            let batch = ids[start..<min(ids.count, start + 128)]
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let sql = """
                SELECT id FROM sessions WHERE transport='local' AND id IN (\(placeholders))
                GROUP BY id HAVING count(*)=1 AND (deleted_at>=0 OR lower(status) IN ('archived','deleted')
                    OR lower(visibility) IN ('hidden','private','internal'))
                """
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard SQLitePolicy.prepare(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
            let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard batch.enumerated().allSatisfy({
                sqlite3_bind_text(stmt, Int32($0.offset + 1), $0.element, -1, copied) == SQLITE_OK
            }) else { continue }
            var verified = Set<String>()
            var code = SQLitePolicy.step(stmt)
            while code == SQLITE_ROW {
                if let raw = sqlite3_column_text(stmt, 0) {
                    let id = String(cString: raw)
                    if candidates.contains(id) { verified.insert(id) }
                }
                code = SQLitePolicy.step(stmt)
            }
            if code == SQLITE_DONE { result.formUnion(verified) }
        }
        return result
    }

    static func link(_ id: String) -> URL? {
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        return URL(string: "workbuddy://chat/\(id)")
    }

    static func handler(for url: URL) -> URL? {
        NSWorkspace.shared.urlsForApplications(toOpen: url).first {
            Bundle(url: $0)?.bundleIdentifier == "com.tencent.workbuddy.mac"
        }
    }

    // Recheck visibility on click, independent of the monitor's last good poll.
    func target(_ detail: LiveDetail) -> URL? {
        guard detail.provider == provider, detail.client == .desktop,
              let link = Self.link(detail.nativeID), detail.targetURL == link.absoluteString,
              (try? index()?.rows.contains { $0.id == detail.nativeID }) == true else { return nil }
        return link
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        openVerified(detail) { completion($0 == nil) }
    }

    func openVerified(_ detail: LiveDetail, completion: @escaping (JumpIssue?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let link = self.target(detail)
            DispatchQueue.main.async {
                guard let link else { completion(.sourceUnavailable); return }
                guard let app = Self.handler(for: link) else { completion(.unavailable); return }
                NSWorkspace.shared.open([link], withApplicationAt: app, configuration: .init()) { running, error in
                    DispatchQueue.main.async { completion(error == nil && running != nil ? nil : .unavailable) }
                }
            }
        }
    }
}

extension WorkBuddyAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws {
        guard let visible = try? index() else { return }
        for item in visible.rows where batch.wants(item.id, client: .desktop) {
            WorkBuddyTranscript.history(home: home, cwd: item.cwd, id: item.id, batch: batch)
        }
    }
}
