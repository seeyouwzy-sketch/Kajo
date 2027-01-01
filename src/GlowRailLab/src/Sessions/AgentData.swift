import Foundation

enum AgentProvider: String, Codable, CaseIterable {
    // One order for card glyphs, filters and simulator slots.
    case codex = "Codex"
    case trae = "TRAE"
    case workbuddy = "WorkBuddy"
    case antigravity = "Antigravity"
    case minimax = "MiniMax"
    case kimi = "Kimi Code"
    case grok = "Grok"
    case zcode = "ZCode"

    var iconIndex: Int { Self.allCases.firstIndex(of: self)! }
}

enum AgentClient: String, Codable { case desktop, cli }
enum AgentPhase: String, Codable { case running, completed, approval, question, failed, interrupted, unknown }
enum ReadState: String, Codable { case read, unread, unknown }

// The same turn may continue working and publish several separate questions.
// A newer activity timestamp does not restart the user's waiting time.
struct AsyncQuestion: Equatable, Codable {
    let id: String
    let title: String
    let askedAt: Date
    // Present only for a complete, addressable question. This stays in the
    // live snapshot; it is never a preference or a local read receipt.
    var form: CodexQuestionForm?
}

// Only expose known activity categories. Tool arguments and raw names never
// belong in the assistant's reply or in a status label.
enum AgentActivity: String, Codable {
    case processing, reading, editing, searching, command

    static func tool(_ name: String?) -> AgentActivity {
        switch name?.lowercased() {
        case "read", "readfile", "read_file": return .reading
        case "edit", "write", "edit_file", "write_file", "multiedit": return .editing
        case "grep", "glob", "search", "web_search": return .searching
        case "bash", "shell", "run_command": return .command
        default: return .processing
        }
    }
}

// Only progress newer than the last public message may replace it temporarily.
// It never becomes the reply, the read receipt or evidence of completion.
enum AgentProgress: Codable, Equatable {
    case reasoningSummary(String)
    case activity(AgentActivity)
    case recentTool(AgentActivity)

    var activity: AgentActivity? {
        if case let .activity(value) = self { return value }
        return nil
    }
}

struct LiveDetail: Codable, Equatable {
    let provider: AgentProvider
    let nativeID: String
    let phase: AgentPhase
    let client: AgentClient
    let message: String
    let messageID: String?
    var historyTurnID: String? = nil
    let turnID: String?
    let read: ReadState
    let targetURL: String?
    let cwd: String?
    let prompt: String?
    let progress: AgentProgress?
    let started: Date?
    let updated: Date?
    let asyncQuestion: AsyncQuestion?
    var activity: AgentActivity? { progress?.activity }

    init(provider: AgentProvider, nativeID: String, phase: AgentPhase, client: AgentClient,
         message: String, turnID: String?, read: ReadState, targetURL: String? = nil, cwd: String? = nil,
         prompt: String? = nil, progress: AgentProgress? = nil, updated: Date? = nil,
         asyncQuestion: AsyncQuestion? = nil, started: Date? = nil, messageID: String? = nil, historyTurnID: String? = nil) {
        self.historyTurnID = historyTurnID
        self.asyncQuestion = asyncQuestion
        self.started = started
        self.updated = updated
        self.provider = provider
        self.nativeID = nativeID
        self.phase = phase
        self.client = client
        self.message = message
        self.messageID = messageID
        self.turnID = turnID
        self.read = read
        self.targetURL = targetURL
        self.cwd = cwd
        self.prompt = prompt
        self.progress = phase == .running ? progress ?? (message.isEmpty ? .activity(.processing) : nil) : nil
    }
}

struct AgentSession: Equatable {
    let provider: AgentProvider
    let id: String
    var client: AgentClient
    var title: String
    let cwd: String
    // Current human request, independent of the thread title and any reply.
    let prompt: String?
    let nativeProjectID: String?
    // Only a validated provider project record may populate this field.
    var registeredProject: ProjectRoot?
    let turnID: String?
    let asyncQuestion: AsyncQuestion?
    var waitingSince: Date?
    // In-memory only. A release for one interaction cannot settle a sibling.
    var waitingRequest: String?
    var phase: AgentPhase
    var suppressArrival = false
    // Both the beginning and the displayed state were observed via Hook.
    // A failed poll is not an interruption of that independent event stream.
    var observedHookTurn = false
    // Public assistant output or explicit request/outcome. Empty before the first reply.
    let message: String
    // Optional identity of the public text item, distinct from its enclosing turn.
    let messageID: String?
    var historyTurnID: String? = nil
    var replyStream: ReplyStream?
    var quotaTurns = [QuotaTurn]()
    let progress: AgentProgress?
    var activity: AgentActivity? { progress?.activity }
    var read: ReadState
    var nativeViewedAt: Date? = nil
    let started: Date?
    let updated: Date
    let targetURL: String?

    init(provider: AgentProvider, id: String, client: AgentClient, title: String, cwd: String,
         turnID: String?, phase: AgentPhase, message: String, read: ReadState,
         started: Date?, updated: Date, targetURL: String? = nil,
         prompt: String? = nil, activity: AgentActivity? = nil,
         progress: AgentProgress? = nil, asyncQuestion: AsyncQuestion? = nil, waitingSince: Date? = nil,
         nativeProjectID: String? = nil, registeredProject: ProjectRoot? = nil, messageID: String? = nil) {
        self.provider = provider
        self.id = id
        self.client = client
        self.title = title
        self.cwd = cwd
        self.prompt = prompt
        self.nativeProjectID = nativeProjectID
        self.registeredProject = registeredProject
        self.turnID = turnID
        self.asyncQuestion = phase == .running ? asyncQuestion : nil
        self.waitingSince = self.asyncQuestion?.askedAt ?? (phase.isWaiting ? waitingSince : nil)
        self.phase = self.asyncQuestion == nil ? phase : .question
        self.message = self.asyncQuestion?.title ?? message
        self.messageID = self.asyncQuestion == nil ? messageID : nil
        // Older providers have no relative event order. Their activity remains
        // a fallback only until the first visible message in this turn.
        let fallback = activity.flatMap { sanitizeVisibleText(message).isEmpty ? AgentProgress.activity($0) : nil }
        self.progress = self.phase == .running ? progress ?? fallback : nil
        self.read = read
        self.started = started
        self.updated = updated
        self.targetURL = targetURL
    }
}

protocol AgentAdapter {
    var provider: AgentProvider { get }
    var snapshotIssue: SourceIssue? { get }
    var confirmedHiddenIDs: Set<String> { get }
    func snapshot() throws -> [AgentSession]
    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void)
    func openVerified(_ detail: LiveDetail, completion: @escaping (JumpIssue?) -> Void)
}

extension AgentAdapter {
    var snapshotIssue: SourceIssue? { nil }
    var confirmedHiddenIDs: Set<String> { [] }
    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        completion(false)
    }
    func openVerified(_ detail: LiveDetail, completion: @escaping (JumpIssue?) -> Void) {
        open(detail) { completion($0 ? nil : .unavailable) }
    }
}

struct ProviderSnapshotStatus: Equatable {
    let provider: AgentProvider
    let count: Int
    let desktopCount: Int
    let cliCount: Int
    let issue: SourceIssue?
    // Explicit native removals are still meaningful when a different
    // record or optional query in the same source was unreadable.
    var confirmedHiddenIDs = Set<String>()
    var failed: Bool { issue == .incompatible || issue == .unavailable }
}

struct MultiAgentSnapshot: Equatable {
    let sessions: [AgentSession]
    let statuses: [ProviderSnapshotStatus]
    // nil denotes a normal full scan. Unrefreshed sources keep their own
    // observation clock when another provider fires a hook.
    var sampled:Set<AgentProvider>? = nil
    var anySucceeded: Bool { statuses.contains { !$0.failed } }
}

// The only fallback on an unsuccessful read is an independent source. Reusing a
// previous poll would turn an old approval or read flag into current evidence.
struct ProviderSample {
    let sessions: [AgentSession]
    let status: ProviderSnapshotStatus

    init(_ adapter: AgentAdapter, now: Date) {
        let provider = adapter.provider
        let issue: SourceIssue?
        var items: [AgentSession]
        do {
            items = try adapter.liveSnapshot()
            issue = adapter.snapshotIssue
            if issue == .unavailable || issue == .incompatible { items = [] }
        } catch {
            issue = error as? SourceIssue ?? .unavailable
            items = []
        }
        let hidden = issue == .unavailable || issue == .incompatible ? [] : adapter.confirmedHiddenIDs
        var seen = Set<String>()
        items.removeAll { $0.provider != provider || hidden.contains($0.id) || !seen.insert($0.id).inserted }
        for i in items.indices where items[i].phase.isWaiting {
            let since = items[i].waitingSince ?? items[i].updated
            items[i].phase = items[i].phase.verifiedWait(since: since, now: now)
        }
        let cli = items.filter { $0.client == .cli }.count
        status = ProviderSnapshotStatus(provider: provider, count: items.count,
            desktopCount: items.count - cli, cliCount: cli, issue: issue, confirmedHiddenIDs: hidden)
        sessions = items
    }
}

// Only the providers that actually returned have a new observation time.
// Unrequested providers keep their latest sample until their own read finishes.
struct SessionSamples {
    let providers: [AgentProvider]
    var latest = [AgentProvider: ProviderSample]()

    func snapshot(sampled: Set<AgentProvider>?) -> MultiAgentSnapshot {
        let statuses = providers.map { provider in
            latest[provider]?.status ?? ProviderSnapshotStatus(provider: provider, count: 0,
                desktopCount: 0, cliCount: 0, issue: nil)
        }
        let sessions = providers.flatMap { latest[$0]?.sessions ?? [] }.sorted(by: AgentSession.recentFirst)
        return MultiAgentSnapshot(sessions: sessions, statuses: statuses, sampled: sampled)
    }
}

extension AgentSession {
    static func recentFirst(_ a: Self, _ b: Self) -> Bool {
        if a.updated != b.updated { return a.updated > b.updated }
        if a.provider != b.provider { return a.provider.rawValue < b.provider.rawValue }
        return a.id < b.id
    }
}

final class MultiAgentAdapter {
    let adapters: [AgentAdapter]
    private var samples: SessionSamples
    private var official = OfficialSessions()

    func updateIndex(_ provider: AgentProvider, _ index: [String:ACPIndex.Entry]) {
        official.updateIndex(provider,index)
    }

    func receive(_ events: [HookPulse], now: Date = Date()) {
        official.receive(events, now:now)
        (adapter(for: .grok) as? GrokAdapter)?.receive(events, now: now)
    }

    init(adapters: [AgentAdapter]) {
        self.adapters = adapters
        samples = SessionSamples(providers: adapters.map(\.provider))
    }

    // Synchronous snapshots for diagnostics and fixtures only. LiveMonitor
    // publishes each provider separately through LivePolling.
    func snapshotDetailed(now: Date = Date(), only requested: Set<AgentProvider>? = nil) -> MultiAgentSnapshot {
        let only = samples.latest.isEmpty ? nil : requested
        for adapter in adapters where only?.contains(adapter.provider) ?? true {
            samples.latest[adapter.provider] = ProviderSample(adapter, now: now)
        }
        return official.merge(samples.snapshot(sampled: only), now: now,
            excluded: (adapter(for: .codex) as? CodexAdapter)?.excludedIDs ?? [])
    }

    func adapter(for provider: AgentProvider) -> AgentAdapter? {
        adapters.first { $0.provider == provider }
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        guard let adapter = adapter(for: detail.provider) else {
            completion(false)
            return
        }
        adapter.open(detail, completion: completion)
    }
}

// History scans can encounter thousands of markup-bearing messages. Compile
// these immutable patterns once and apply them in the same order as the cards.
private let visibleTextFilters: [NSRegularExpression] = ["think", "thinking", "reasoning", "system-reminder", "analysis"].flatMap { tag in
    let paired = #"(?is)<\s*\#(tag)\b[^>]*>.*?<\s*/\s*\#(tag)\s*>"#
    let unclosed = #"(?is)<\s*\#(tag)\b[^>]*>.*$"#
    let orphanClose = #"(?i)<\s*/\s*\#(tag)\s*>"#
    return [paired, unclosed, orphanClose].compactMap { try? NSRegularExpression(pattern: $0) }
}

/// Strips only known internal model/system wrapper blocks (`<think>`, `<thinking>`,
/// `<reasoning>`, `<system-reminder>`, `<analysis>`) while preserving ordinary XML/code.
func sanitizeVisibleText(_ raw: String) -> String {
    var text = raw
    if raw.contains("<") {
        for rx in visibleTextFilters {
            let range = NSRange(text.startIndex..., in: text)
            if rx.firstMatch(in: text, range: range) != nil {
                text = rx.stringByReplacingMatches(in: text, range: range, withTemplate: "")
                if !text.contains("<") { break }
            }
        }
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

func firstDisplayLine(_ text: String) -> String {
    guard let end = text.rangeOfCharacter(from: .newlines)?.lowerBound else { return text }
    return text[..<end].trimmingCharacters(in: .whitespaces)
}

extension AgentSession {
    func row(now: Date) -> Row {
        func minutes(_ time: Date) -> Int {
            Int(min(52_596_000, max(0, now.timeIntervalSince(time) / 60)))
        }
        let age = minutes(updated)
        let cleanMessage = sanitizeVisibleText(message)
        let state: Int
        let since = waitingSince ?? updated
        let phase = self.phase.verifiedWait(since: since, now: now)
        switch phase {
        case .approval: state = 0
        case .question: state = 2
        case .failed: state = read == .unread || (read == .unknown && age < 1440) ? 3 : 8
        case .completed: state = read == .unread ? 4 : 8
        case .running: state = cleanMessage.isEmpty ? 6 : 5
        case .interrupted: state = 8
        case .unknown: state = read == .unread ? 7 : 8
        }
        let cleanTitle = (provider == .codex ? CardContent.sessionTitle(title) : CardContent.name(title)) ?? "未命名会话"
        var row = Row(id: "\(provider.rawValue)/\(id)", title: cleanTitle, dir: cwd,
                   s: state, a: provider.iconIndex, wait: phase.isWaiting ? minutes(since) : age, minutes: started.map(minutes), age: age,
                   live: LiveDetail(provider: provider, nativeID: id, phase: phase, client: client,
                                    message: cleanMessage, turnID: turnID, read: read, targetURL: targetURL, cwd: cwd,
                                    prompt: CardContent.question(prompt, title: cleanTitle, message: cleanMessage),
                                    progress: progress, updated: updated,
                                    asyncQuestion: phase == .question ? asyncQuestion : nil, started: started,
                                    messageID: messageID, historyTurnID: historyTurnID))
        row.quotaTurns = quotaTurns
        row.suppressArrival = suppressArrival
        if phase == .running { row.replyStream = replyStream }
        return row
    }
}
