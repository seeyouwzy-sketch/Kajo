import Foundation

final class GrokAdapter: AgentStream {
    private(set) var snapshotIssue: SourceIssue?
    var confirmedHiddenIDs: Set<String> { window?.confirmedHiddenIDs ?? [] }
    let provider: AgentProvider = .grok
    private let home: URL
    private let clock: () -> Date
    private let cli = GrokCLI()
    private let window: GrokWindow?

    convenience init() {
        let user = FileManager.default.homeDirectoryForCurrentUser
        let override = ProcessInfo.processInfo.environment["GROK_HOME"]
        let root = override.flatMap { $0.hasPrefix("/") && !$0.contains("\0") ? URL(fileURLWithPath: $0) : nil }
        self.init(home: root ?? user.appendingPathComponent(".grok"),
                  window: root == nil && GrokWindow.installed(home: user) != nil ? GrokWindow(home: user) : nil)
    }

    init(home: URL, window: GrokWindow? = nil, now: @escaping () -> Date = Date.init) {
        self.home = home
        self.window = window
        self.clock = now
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        openVerified(detail) { completion($0 == nil) }
    }

    func openVerified(_ detail: LiveDetail, completion: @escaping (JumpIssue?) -> Void) {
        guard detail.provider == .grok, detail.client == .desktop, detail.targetURL == nil
        else { completion(.sourceUnavailable); return }
        guard let window else { completion(.unavailable); return }
        window.activate(detail.nativeID, completion: completion)
    }

    func receive(_ events: [HookPulse], now: Date) {
        window?.receive(events, now: now)
    }

    func pollStream() throws -> [StreamedSession] {
        let now = clock()
        var sessions = cli.sessions(home: home, now: now)
        snapshotIssue = cli.partial ? .partial : nil
        if let window {
            do {
                sessions += try window.sessions(now: now).map { StreamedSession($0) }
                if window.partial { snapshotIssue = .partial }
            } catch {
                // A desktop format error must not suppress independently verified CLI logs.
                snapshotIssue = .partial
            }
        }
        return sessions.sorted(by: StreamedSession.recentFirst)
    }
}

typealias GrokJSON = [String: Any]

enum GrokData {
    static func object(_ bytes: Data) -> GrokJSON? {
        (try? JSONSerialization.jsonObject(with: bytes)) as? GrokJSON
    }

    static func string(_ raw: Any?) -> String? {
        guard let value = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.contains("\0") else { return nil }
        return value
    }

    static func title(_ value: String) -> String {
        let line = value.prefix(while: { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
        return line.count > 60 ? String(line.prefix(59)) + "…" : line
    }

    static func directory(_ value: Any?) -> String? {
        guard let path = string(value), path.hasPrefix("/"), path.utf8.count <= 4096,
              !path.split(separator: "/").contains(".."),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return path
    }

    static func date(_ raw: Any?, milliseconds: Bool = false) -> Date? {
        let number: Double
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            number = n.doubleValue
        } else if let s = string(raw) {
            if let n = Double(s) { number = n }
            else {
                return (try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
                    (try? Date(s, strategy: .iso8601))
            }
        } else { return nil }
        let seconds = milliseconds || number >= 1e11 ? number / 1000 : number
        guard seconds > 0, seconds < 253402300800 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func excluded(_ row: GrokJSON) -> Bool {
        for key in ["archived", "isArchived", "is_archived", "deleted", "isDeleted", "isSubagent", "isSubAgent", "is_subagent",
                    "isHiddenFromSidebar", "isRemovedFromSidebar"] {
            if row[key] as? Bool == true { return true }
        }
        for key in ["parentSessionId", "parent_session_id", "parentAgentId", "parentBotId", "parentId", "archivedAt", "archived_at", "deletedAt"] {
            if string(row[key]) != nil || (row[key] as? NSNumber)?.doubleValue ?? 0 > 0 { return true }
        }
        return ["status", "kind", "type", "source"].contains {
            ["archived", "deleted", "subagent", "sub_agent", "sub-agent"].contains(string(row[$0])?.lowercased() ?? "")
        }
    }

    // JSONSerialization bridges true/false to NSNumber and allows 0/1 to
    // cast to Bool. Validate the JSON type before interpreting either field.
    static func count(_ raw: Any?) -> UInt64? {
        let digits: String
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           !CFNumberIsFloatType(number) {
            digits = number.stringValue
        } else if let value = raw as? String {
            digits = value
        } else { return nil }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt64(digits)
    }

    static func matchesTurn(_ row: GrokJSON, turn: String?) -> Bool {
        for key in ["promptId", "prompt_id", "turnId", "turnID", "turn_id", "requestId", "request_id"] {
            guard let raw = row[key] else { continue }
            guard let turn, let owner = raw as? String, !owner.isEmpty, owner == turn else { return false }
        }
        return true
    }

    static func receipt(_ row: GrokJSON, turn: String?) -> ReadState {
        guard matchesTurn(row, turn: turn) else { return .unknown }
        if let raw = row["unreadCount"] {
            guard let count = count(raw) else { return .unknown }
            return count > 0 ? .unread : .read
        }
        for key in ["unread", "isUnread", "hasUnread", "read", "isRead"] {
            guard let raw = row[key] else { continue }
            guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return .unknown }
            let unread = key == "unread" || key == "isUnread" || key == "hasUnread"
            return flag.boolValue == unread ? .unread : .read
        }
        switch string(row["readState"] ?? row["read_state"]) {
        case "read": return .read
        case "unread": return .unread
        default: return .unknown
        }
    }

    static func phase(_ raw: Any?) -> AgentPhase? {
        switch string(raw)?.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "running", "in_progress", "turn_started": return .running
        case "completed", "end_turn", "turn_completed": return .completed
        case "approval", "approval_required", "approval_requested", "permission_request",
             "request_permission", "pending_approval", "awaiting_approval": return .approval
        case "question", "question_requested", "request_user_input", "ask_user", "ask_user_question", "input_required", "awaiting_input": return .question
        case "failed", "error", "turn_failed", "turn_error": return .failed
        case "cancelled", "canceled", "interrupted", "turn_cancelled", "aborted": return .interrupted
        default: return nil
        }
    }

    // Only call for visible user or assistant content. Never flatten arbitrary JSON or tool arguments.
    static func text(_ row: GrokJSON) -> String { text(row, full: false) }
    static func text(_ row: GrokJSON, full: Bool) -> String {
        if let type = row["type"] as? String, !["text", "output_text", "markdown"].contains(type) { return "" }
        if let s = row["text"] as? String { return full ? s : String(s.prefix(2048)) }
        if let s = row["content"] as? String { return full ? s : String(s.prefix(2048)) }
        if let part = row["content"] as? GrokJSON { return text(part, full: full) }
        var result = ""
        for part in row["content"] as? [GrokJSON] ?? [] {
            result += text(part, full: full)
            if !full && result.count >= 2048 { break }
        }
        return full ? result : String(result.prefix(2048))
    }
}

/// A cached reduction is valid until an excluded timestamp comes into range,
/// or the clock moves back far enough to invalidate an accepted timestamp.
struct GrokTimeline {
    private var latestAccepted = Date.distantPast
    private var firstRejected = Date.distantFuture

    func reusable(at now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(300)
        return latestAccepted <= cutoff && cutoff < firstRejected
    }

    mutating func date(_ raw: Any?, now: Date, milliseconds: Bool = false) -> Date? {
        guard let date = GrokData.date(raw, milliseconds: milliseconds) else { return nil }
        guard date.timeIntervalSince(now) <= 300 else {
            firstRejected = min(firstRejected, date)
            return nil
        }
        latestAccepted = max(latestAccepted, date)
        return date
    }
}

// Open only allowlisted files. Refuse links in any path component, special files and hard links.
struct GrokFile {
    struct Stamp: Equatable {
        let inode: ino_t
        let size: Int64
        let seconds: Int
        let nanos: Int
        let changeSeconds: Int
        let changeNanos: Int
    }
    let handle: FileHandle
    let stamp: Stamp

    static func isDirectory(_ url: URL) -> Bool {
        guard let path = localPath(url) else { return false }
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return false }
        Darwin.close(fd)
        return true
    }

    private static func localPath(_ url: URL) -> String? {
        guard url.isFileURL else { return nil }
        let path = url.path
        guard !path.contains("\0"), !path.split(separator: "/").contains("..") else { return nil }
        return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    init?(_ url: URL) {
        guard let local = Self.localPath(url) else { return nil }
        let fd = Darwin.open(local, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
        handle = file
        stamp = Stamp(inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                      nanos: info.st_mtimespec.tv_nsec, changeSeconds: info.st_ctimespec.tv_sec,
                      changeNanos: info.st_ctimespec.tv_nsec)
    }

    func bytes(limit: Int) -> Data? {
        guard stamp.size > 0, stamp.size <= limit,
              let data = try? handle.read(upToCount: Int(stamp.size)), data.count == stamp.size else { return nil }
        return data
    }
}

extension GrokAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws {
        if let window, batch.sessions.values.contains(where: { $0.client == .desktop }) {
            try? window.history(batch)
        }
        if batch.sessions.values.contains(where: { $0.client == .cli }) {
            _ = cli.sessions(home: home, now: clock(), history: batch)
        }
    }
}
