import AppKit
import Darwin

enum TraeEdition: String, CaseIterable {
    case international = "trae", china = "trae-cn"

    var names: [String] {
        ["Trae", "TRAE", "TRAE SOLO"].map { $0 + (self == .china ? " CN" : "") }
    }
    var bundleID: String { self == .china ? "cn.trae.app" : "com.trae.app" }

    func accepts(_ url: URL, identifier: String?) -> Bool {
        url.isFileURL && identifier == bundleID &&
            names.contains { url.path == "/Applications/\($0).app" }
    }

    static func destination(_ detail: LiveDetail) -> TraeEdition? {
        let parts = detail.nativeID.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard detail.provider == .trae, detail.client == .desktop, detail.targetURL == nil,
              parts.count == 2, validID(String(parts[1])) else { return nil }
        return Self(rawValue: String(parts[0]))
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && !id.contains("/") && !id.contains("\\") &&
            id.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

final class TraeAdapter: AgentAdapter {
    private(set) var snapshotIssue: SourceIssue?
    let provider: AgentProvider = .trae
    private let home: URL
    private let inbox: URL
    private let now: () -> Date
    private var cache = [URL: TraeLog]()

    convenience init() { self.init(home: FileManager.default.homeDirectoryForCurrentUser) }

    init(home: URL, inbox: URL? = nil, now: @escaping () -> Date = Date.init) {
        // Foundation may normalize /private/var back to the /var symlink.
        if let resolved = realpath(home.path, nil) {
            self.home = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            free(resolved)
        } else {
            self.home = home
        }
        let support = self.home.appendingPathComponent("Library/Application Support")
        let current = support.appendingPathComponent("app.agenthud.mac")
        let legacy = support.appendingPathComponent("app.agenthud.next")
        let root = !FileManager.default.fileExists(atPath: current.path) &&
            FileManager.default.fileExists(atPath: legacy.path) ? legacy : current
        self.inbox = inbox ?? root.appendingPathComponent("hooks/inbox")
        self.now = now
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        guard let edition = TraeEdition.destination(detail) else { completion(false); return }
        // Hook data never supplies a URL, executable, or argument to Launch Services.
        for name in edition.names {
            let app = URL(fileURLWithPath: "/Applications/\(name).app", isDirectory: true)
            guard app.resolvingSymlinksInPath().path == app.path,
                  edition.accepts(app, identifier: Bundle(url: app)?.bundleIdentifier) else { continue }
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: edition.bundleID)
                .first(where: { $0.bundleURL?.path == app.path }) {
                completion(NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier || running.activate(options: []))
                return
            }
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { running, error in
                DispatchQueue.main.async {
                    completion(error == nil && running?.bundleIdentifier == edition.bundleID &&
                               running?.bundleURL?.path == app.path)
                }
            }
            return
        }
        completion(false)
    }

    func snapshot() throws -> [AgentSession] { try scan(history: nil) }

    private func scan(history: HistoryBatch?) throws -> [AgentSession] {
        snapshotIssue = nil
        var logs = [URL: TraeLog]()
        func collect(_ url: URL, edition: TraeEdition? = nil) {
            if history?.cancelled() == true { return }
            logs[url] = TraeLog.read(url, edition: edition, previous: history == nil ? cache[url] : nil,
                                      includeHistory: history != nil)
            if let log = logs[url], log.unrecognized { snapshotIssue = .partial }
        }
        let support = home.appendingPathComponent("Library/Application Support")
        for edition in TraeEdition.allCases {
            // Explicit event exports only. A settings file or running IDE proves no session.
            let roots = [home.appendingPathComponent(".\(edition.rawValue)")] +
                edition.names.map { support.appendingPathComponent($0) }
            for root in roots {
                collect(root.appendingPathComponent("hooks/events.jsonl"), edition: edition)
            }
            collect(support.appendingPathComponent("Kajo/hooks/\(edition.rawValue).jsonl"), edition: edition)
        }
        collect(support.appendingPathComponent("Kajo/hooks/events.jsonl"))
        // HUD filenames are hashes of source/session/kind. Require an explicit TRAE source.
        let directory = Darwin.open(inbox.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        defer { if directory >= 0 { Darwin.close(directory) } }
        if directory >= 0,
           let names = try? FileManager.default.contentsOfDirectory(atPath: inbox.path) {
            for name in names where name.hasSuffix(".json") && name.utf8.count == 69 &&
                name.dropLast(5).allSatisfy({ $0.isHexDigit }) {
                collect(inbox.appendingPathComponent(name))
            }
        }
        if history == nil { cache = logs }
        let time = now()
        var sessions = [String: TraeState]()
        var documents = [String: HistoryDocument]()
        var previous = [String: TraeEvent]()
        var seen = Set<String>()
        let events = logs.values.flatMap(\.events).filter { $0.isRetained(at: time) }
        for event in events.sorted(by: TraeEvent.precedes) {
            if history?.cancelled() == true { return [] }
            if event.date != .distantPast, let key = event.key, !seen.insert(key).inserted { continue }
            if let history, history.wants(event.id), let text = event.historyText {
                let doc = documents[event.id, default: HistoryDocument()]
                documents[event.id] = doc
                doc.fragments = true
                // The same event may arrive through both Kajo and HUD.
                if let old = previous[event.id], old.startsTurn == event.startsTurn,
                   old.historyText == text, old.date == event.date || (old.hud != event.hud &&
                    abs(old.date.timeIntervalSince(event.date)) < 2) { continue }
                previous[event.id] = event
                let key = event.key ?? "\(event.date.timeIntervalSince1970)-\(doc.turns.count)"
                doc.add(key, question: event.startsTurn ? text : nil, reply: event.startsTurn ? nil : text,
                        at: event.date == .distantPast ? nil : event.date)
            }
            sessions[event.id, default: TraeState()].apply(event)
        }
        let visible = sessions.compactMap { $1.session(id: $0, now: time) }
        if let history {
            for item in visible where history.wants(item.id) {
                history.emit(item.id, documents[item.id] ?? HistoryDocument())
            }
        }
        return visible.sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
    }
}

private struct TraeLog {
    let inode: ino_t
    let size: off_t
    let modified: timespec
    let events: [TraeEvent]
    var unrecognized = false

    static func read(_ url: URL, edition: TraeEdition?, previous: Self?, includeHistory: Bool) -> Self? {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else { return nil }
        let stamp = info.st_mtimespec
        if let previous, previous.inode == info.st_ino, previous.size == info.st_size,
           previous.modified.tv_sec == stamp.tv_sec, previous.modified.tv_nsec == stamp.tv_nsec {
            return previous
        }
        // HUD serializes source first. Skip unrelated records before reading their payload.
        let hud = url.pathExtension == "json"
        if hud {
            let header = try? file.read(upToCount: 21)
            guard let header, TraeEdition.allCases.contains(where: {
                header.starts(with: "{\"source\":\"\($0.rawValue)\"".utf8)
            }), (try? file.seek(toOffset: 0)) != nil else {
                return Self(inode: info.st_ino, size: info.st_size, modified: stamp, events: [])
            }
        }
        let limit = hud ? 1 << 20 : 8 << 20
        guard info.st_size <= limit, let bytes = try? file.read(upToCount: limit + 1),
              bytes.count == info.st_size else { return nil }
        let lines = hud ? [bytes] : bytes.split(separator: 10)
        var events=[TraeEvent]()
        do {
            for line in lines {
                guard line.count <= 1 << 20 else {throw AgentLogFormat.Failure.incompatible}
                guard let json=try AgentLogFormat.trae.decode(line,final:!hud && line.endIndex==bytes.endIndex),
                      let event=TraeEvent(json,edition:edition,hud:hud,includeHistory:includeHistory) else {continue}
                events.append(event)
            }
        } catch {
            return Self(inode:info.st_ino,size:info.st_size,modified:stamp,events:[],unrecognized:true)
        }
        return Self(inode: info.st_ino, size: info.st_size, modified: stamp, events: events,
                    unrecognized: !hud && !lines.isEmpty && events.isEmpty)
    }
}

private struct TraeEvent {
    typealias Object = [String: Any]
    let id: String
    let key: String?
    let date: Date
    let prompt: String?
    let title: String?
    let cwd: String?
    let turn: String?
    let verifiedStop: Bool
    let idleNotice: Bool
    let historyText: String?

    let message: String
    let activity: AgentActivity?
    let phase: AgentPhase
    let endsSession: Bool
    let startsTurn: Bool

    let name: String
    let request: String?
    let toolUseID: String?
    let hud: Bool
    var pendingKey: String? {
        if let request { return request }
        if let toolUseID { return "tool:" + toolUseID }
        return nil
    }
    // A start may announce the future completion token. It is only a
    // candidate until a Stop arrives at the encoded millisecond.
    var announcedStop: String? {
        guard startsTurn, let turn, turn.hasPrefix("stop-"),
              let ms = Int64(turn.dropFirst(5)), turn == "stop-\(ms)",
              Date(timeIntervalSince1970: Double(ms) / 1000) >= date else { return nil }
        return turn
    }

    var closesRequest: Bool {
        name == "session.request.closed" ||
            (request != nil && (name == "PermissionResponse" || name == "UserPromptAnswer")) ||
            (toolUseID != nil && name == "PostToolUse")
    }
    var opensRequest: Bool {
        name == "session.request.opened" ||
            (pendingKey != nil && (name == "PermissionRequest" || name == "Notification" || phase == .question || phase == .approval))
    }
    var terminal: Bool { phase == .completed || phase == .failed || phase == .interrupted }

    static let waitWindow = AgentPhase.waitWindow
    static let heartbeat: TimeInterval = 120

    func isRetained(at now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        guard age >= -60 else { return false }
        if name == "attention" { return age < Self.waitWindow }
        return !hud || age < 30 * 86400
    }

    // Replay evidence before its outcome. A same-time session teardown cannot
    // replace a real outcome, and request cleanup cannot outlive that outcome.
    private var priority: Int {
        if closesRequest { return 5 }
        if phase == .unknown { return 0 }
        if startsTurn { return 1 }
        if endsSession { return 7 }
        if terminal { return 6 }
        if phase == .question { return 4 }
        if phase == .approval { return 3 }
        return 2
    }

    static func precedes(_ a: Self, _ b: Self) -> Bool {
        if a.date != b.date { return a.date < b.date }
        if a.priority != b.priority { return a.priority < b.priority }
        // Equal-priority ties must not depend on directory iteration or file hashes.
        return a.tieBreak.lexicographicallyPrecedes(b.tieBreak)
    }

    private var tieBreak: [String] {
        [id, turn ?? "", name, request ?? "", key ?? "", phase.rawValue,
         prompt ?? "", title ?? "", cwd ?? "", message]
    }

    init?(_ record: Object, edition: TraeEdition?, hud: Bool, includeHistory: Bool) {
        self.hud = hud
        let agent = record["agent"] as? Object
        let source = record["source"] as? String ?? agent?["id"] as? String ?? edition?.rawValue
        guard let source, let brand = TraeEdition(rawValue: source),
              agent?["id"] == nil || agent?["id"] as? String == source,
              edition == nil || edition == brand else { return nil }
        let data = record["data"] as? Object ?? record["payload"] as? Object ?? [:]
        func field(_ names: String...) -> String? {
            for name in names {
                if let value = (data[name] ?? record[name]) as? String {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { return clean }
                }
            }
            return nil
        }
        guard let raw = field("native_session_id", "session_id", "sessionId"),
              let event = field("hook_event_name", "event", "type", "kind") else { return nil }
        let prefix = source + ":"
        name = event
        request = field("request_id", "requestId")
        toolUseID = field("tool_use_id", "toolUseId", "call_id")
        if event == "session.request.opened" || event == "session.request.closed" {
            guard request != nil else { return nil }
        }
        // Raw hooks and native_session_id are opaque. Only transport IDs have
        // the extra edition prefix, including when the native ID itself starts with it.
        let transport = field("native_session_id") == nil &&
            (event.hasPrefix("session.") || hud || field("sessionId") != nil)
        let native = transport && raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
        guard TraeEdition.validID(native) else { return nil }
        id = prefix + native
        key = field("event_id").map { prefix + $0 }
        if let value = record["atMs"] ?? record["timestamp_ms"] ?? record["timestamp"] ?? record["time"] {
            if let number = Double(String(describing: value)), number.isFinite {
                let ms = record["atMs"] != nil || record["timestamp_ms"] != nil || number >= 1e11
                date = Date(timeIntervalSince1970: ms ? number / 1000 : number)
            } else if let string = value as? String,
                      let parsed = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: string.contains("."))) {
                date = parsed
            } else { return nil }
            guard date.timeIntervalSince1970 > 0 else { return nil }
        } else {
            // The mtime belongs to the entire log. Undated records supply labels
            // only and sort before all timed events, even on a cold restart.
            date = .distantPast
        }
        let roots = (data["workspace_roots"] ?? record["workspace_roots"]) as? [String]
        cwd = [roots?.first, field("workspace", "cwd")].compactMap { $0 }.first { $0.hasPrefix("/") }
        let reportedTurn = field("turn_id", "turnId")
        startsTurn = ["UserPromptSubmit", "session.turn.started"].contains(event)
        endsSession = ["SessionEnd", "session.ended"].contains(event)
        prompt = startsTurn ? field("prompt").map { CardContent.request($0) } : nil
        let label = field("title")
        title = label.map { String($0.prefix(160)).replacingOccurrences(of: "\n", with: " ") }
        let state = field("status", "state", "outcome", "stop_reason", "reason")?.lowercased()
        let failed = field("error") != nil || (data["is_error"] ?? record["is_error"]) as? Bool == true
        let tool = field("tool_name", "tool")
        let notice = field("notification_type", "notificationType")
        idleNotice = event == "Notification" && notice == "idle_prompt"
        switch event {
        case "SessionStart", "session.created": phase = .unknown
        case "session.request.closed": phase = .unknown  // Queue mutation only.
        case "UserPromptSubmit", "session.turn.started", "PostToolUse", "PermissionResponse",
             "UserPromptAnswer": phase = .running
        case "PreToolUse": phase = tool == "AskUserQuestion" ? .question : .running
        case "PermissionRequest", "session.request.opened":
            phase = field("kind") == "question" || tool == "AskUserQuestion" ? .question : .approval
        case "Notification":
            switch notice {
            case "permission_prompt": phase = .approval
            case "idle_prompt":
                guard brand == .china, !hud else {return nil}
                phase = .completed
            case "ask_user_question", "question", "elicitation_dialog", "input_required", "agent_needs_input", "document_review", "browser_interaction": phase = .question
            default: return nil
            }
        case "attention", "session.waiting": phase = .approval
        case "session-observation":
            switch state {
            case "running": phase = .running
            case "waiting": phase = .approval
            default: return nil
            }
        case "Stop", "completion", "session.turn.completed":
            switch state {
            case "error", "failed", "failure": phase = .failed
            case "cancelled", "canceled", "aborted", "interrupted", "user_interrupt": phase = .interrupted
            default: phase = failed ? .failed : .completed
            }
        case "StopFailure", "Error", "TurnFailed", "session.turn.failed", "session.turn.limited": phase = .failed
        case "SessionEnd", "session.ended", "Interrupt", "TurnInterrupted", "session.turn.interrupted": phase = .interrupted
        default: return nil
        }
        // Both HUD transports synthesize stop-{milliseconds} for an untagged
        // Stop. Validate against the normalized time, never just the prefix.
        let milliseconds = Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded())
        let synthetic = milliseconds.map { reportedTurn == "stop-\($0)" } == true
        turn = reportedTurn
        verifiedStop = synthetic && (event == "completion" || event == "session.turn.completed")
        activity = event == "PreToolUse" && phase == .running ? .tool(tool) : nil
        // On a start or a tool hook "message" can be user input or tool output.
        let text: String?
        if idleNotice || startsTurn || event == "UserPromptAnswer" || event == "PermissionResponse" {
            text = nil
        } else if phase == .running {
            text = field("last_assistant_message") ?? (field("role") == "assistant" ? field("message") : nil)
        } else {
            text = field("last_assistant_message", "message", "error", "question")
        }
        message = String((text ?? "").prefix(event == "Stop" && !hud ? 32768 : 2000))
        // Generic "message" may be a notification, error or tool result.
        if !includeHistory || idleNotice { historyText = nil }
        else if startsTurn {
            historyText = field("prompt")
        } else if phase == .completed {
            historyText = field("last_assistant_message") ?? (field("role") == "assistant" ? field("message") : nil)
        } else { historyText = nil }
    }
}

// A TRAE token can be the session ID on every turn. The interval, not the
// token, owns activity and requests. Events arrive in normalized time order.
private struct TraeInterval {
    private(set) var token: String?
    private(set) var start: Date?
    private(set) var prompt: String?
    private(set) var reply = ""
    private var stopAlias: String?
    private var activity: TraeEvent?
    private var pending = [String: TraeEvent]()
    // Only overlapping starts leave callbacks outstanding. These tokens are
    // scoped to this overlap, not banned from future intervals.
    private var displaced = Set<String>()
    // Turns that already reached a terminal or displaced state cannot override
    // a later ended interval via delayed Stop callbacks unless explicitly restarted.
    private var retiredTurns = Set<String>()

    private var ended: Bool { activity?.terminal == true }

    private mutating func begin(_ event: TraeEvent) {
        if let token { retiredTurns.insert(token) }
        if let stopAlias { retiredTurns.insert(stopAlias) }
        if ended {
            displaced.removeAll()
        } else {
            if let token { displaced.insert(token) }
            if let stopAlias { displaced.insert(stopAlias) }
        }
        stopAlias = event.announcedStop
        if let incoming = event.turn {
            displaced.remove(incoming)
            retiredTurns.remove(incoming)
        }
        token = event.turn
        start = event.date
        prompt = event.prompt
        reply = ""
        activity = nil
        pending.removeAll()
    }

    // Returns whether this event may also supply session metadata.
    mutating func apply(_ event: TraeEvent) -> Bool {
        if let start, event.date < start { return false }
        let exact = event.turn != nil && (event.turn == token || event.turn == stopAlias)
        let matches = exact || event.turn == nil || token == nil || (event.verifiedStop && stopAlias == nil)
        // A CN idle notification is a completion hint, not an input request.
        // Only a positive turn match can end running work. Never release an
        // active approval, replace a real Stop, or publish notification text.
        if event.idleNotice {
            guard exact, pending.isEmpty, activity?.phase == .running, displaced.isEmpty else {return false}
            activity=event
            return false
        }
        if activity?.idleNotice == true, event.terminal, !event.endsSession,
           exact || (event.turn == nil && event.name == "Stop" && event.date.timeIntervalSince(activity?.date ?? .distantPast)<2) {
            activity=event
            return true
        }
        if event.closesRequest {
            if let id = event.pendingKey, let opened = pending[id],
               matches, event.date.timeIntervalSince(opened.date) < TraeEvent.waitWindow {
                pending.removeValue(forKey: id)
                // Queue cleanup cannot set activity, timestamps, or metadata. A
                // native user response, in contrast, is an explicit activity hook.
                if event.name == "session.request.closed" { return false }
            } else if event.name == "session.request.closed" || event.name == "PermissionResponse" || event.name == "UserPromptAnswer" {
                return false
            }
            // For PostToolUse with an unrelated toolUseID, let activity update to
            // .running below while leaving unrelated pending approvals intact.
        }

        if event.name == "attention" {
            guard let last = activity, last.name == "session-observation",
                  last.phase == .running, last.date < event.date else { return false }
        }
        if event.startsTurn {
            if event.date == start, activity?.startsTurn == true {
                if exact || event.turn == token { return false }
                // Coalesce the two names without opening an overlapping interval.
                // Keep the session token canonical in either lexical order.
                if let incoming = event.turn, let current = token {
                    if let alias = event.announcedStop, stopAlias == nil {
                        stopAlias = alias
                        displaced.remove(alias)
                        retiredTurns.remove(alias)
                        return true
                    }
                    if current == stopAlias, event.announcedStop == nil {
                        token = incoming
                        displaced.remove(incoming)
                        retiredTurns.remove(incoming)
                        return true
                    }
                }
            }
            begin(event)
        } else {
            if let incoming = event.turn, displaced.contains(incoming) { return false }
            if event.terminal, !event.verifiedStop, let id = event.turn,
               id.hasPrefix("stop-"), Int64(id.dropFirst(5)) != nil { return false }
            if ended {
                if let incoming = event.turn, retiredTurns.contains(incoming) { return false }
                // A subscriber may receive only completions, or miss the next
                // prompt. Later work or an outcome can open its own interval.
                guard let outcome = activity, event.date > outcome.date,
                      !event.endsSession, event.phase != .unknown else { return false }
                // Kajo and HUD can deliver the same completion a few milliseconds apart.
                // Preserve only the question. Keep the token and status rules unchanged.
                let duplicate = event.terminal && outcome.hud != event.hud && outcome.phase == event.phase &&
                    ((event.name == "Stop" && outcome.verifiedStop) || (outcome.name == "Stop" && event.verifiedStop)) &&
                    event.date.timeIntervalSince(outcome.date) < 0.25 &&
                    !event.message.isEmpty && event.message == outcome.message
                let question = duplicate ? prompt : nil
                begin(event)
                prompt = question
            } else {
                guard matches, event.phase != .unknown || start == nil else { return false }
                // When the active interval has an explicit turn token and displaced an
                // overlapping turn, reject untagged outcomes. When the active interval is
                // untagged (e.g. raw TRAE UserPromptSubmit arriving 1ms after HUD
                // session-observation), allow untagged Stop and verifiedStop completions.
                if !displaced.isEmpty && token != nil && !exact && !event.closesRequest { return false }
                if start == nil { begin(event) }
            }
        }

        if token == nil { token = event.turn }
        if event.opensRequest, let id = event.pendingKey {
            pending[id] = event
        } else {
            if event.terminal { pending.removeAll() }
            if event.phase == .running && !event.message.isEmpty { reply = event.message }
            activity = event
        }
        return true
    }

    func evidence(at now: Date) -> TraeEvent? {
        pending.values.lazy.filter { now.timeIntervalSince($0.date) < TraeEvent.waitWindow }
            .max(by: TraeEvent.precedes) ?? activity
    }
}

private struct TraeState {
    private var quotaTurns = [QuotaTurn]()
    private var hasUndatedStart = false
    private var firstPrompt: String?
    private var title: String?
    private var initialTitle: String?
    private var cwd: String?
    private var interval = TraeInterval()

    mutating func apply(_ event: TraeEvent) {
        if event.date == .distantPast {
            guard !event.hud, event.startsTurn || event.phase == .unknown && !event.closesRequest else { return }
            hasUndatedStart = true
        } else {
            guard interval.apply(event) else { return }
            if event.startsTurn && event.id.hasPrefix(TraeEdition.china.rawValue + ":") {
                quotaTurns.append(QuotaTurn(interval.token, at: event.date))
            }
            cwd = event.cwd ?? cwd
        }
        firstPrompt = firstPrompt ?? CardContent.firstRequest(event.prompt)
        // A HUD event may carry a prompt-derived label rather than a rename.
        if let label = CardContent.name(event.title) {
            if event.hud { firstPrompt = firstPrompt ?? CardContent.firstRequest(label) }
            else if ["SessionStart", "session.created"].contains(event.name) { initialTitle = label }
            else { title = label }
        }
    }

    func session(id: String, now: Date) -> AgentSession? {
        guard interval.start != nil || hasUndatedStart else { return nil }
        let active = interval.evidence(at: now)
        let updated = active?.date ?? interval.start ?? .distantPast
        let age = now.timeIntervalSince(updated)
        var phase = active?.phase ?? .unknown
        if (phase == .running && age >= TraeEvent.heartbeat) ||
            ((phase == .approval || phase == .question) && age >= TraeEvent.waitWindow) {
            phase = .unknown
        }
        let output: String
        switch phase {
        case .running: output = interval.reply
        case .unknown: output = ""
        default: output = active?.idleNotice == true ? interval.reply : active?.message ?? ""
        }
        var session = AgentSession(provider: .trae, id: id, client: .desktop,
                            title: title ?? firstPrompt ?? initialTitle ?? "", cwd: cwd ?? "", turnID: interval.token,
                            phase: phase, message: output,
                            read: .unknown, started: interval.start, updated: updated, prompt: interval.prompt,
                            activity: active?.activity)
        session.quotaTurns = quotaTurns.filter { now.timeIntervalSince($0.started) < QuotaUsage.interval }
        return session
    }
}

extension TraeAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws { _ = try scan(history: batch) }
}
