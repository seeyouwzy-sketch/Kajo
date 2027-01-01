import Foundation

extension AgentPhase {
    var isWaiting: Bool { self == .approval || self == .question }
    var isActive: Bool { self == .running || isWaiting }
    var isTerminal: Bool { self == .completed || self == .failed || self == .interrupted }

    // Match TRAE's waiting window. A title edit, unrelated heartbeat or
    // a clock/unit error must never keep an old request urgent indefinitely.
    static let waitWindow: TimeInterval = 1800
    func verifiedWait(since request: Date?, now: Date) -> AgentPhase {
        guard isWaiting else { return self }
        guard let request, (-300..<Self.waitWindow).contains(now.timeIntervalSince(request)) else { return .unknown }
        return self
    }
}

enum SourceIssue: Error {
    case partial, incompatible, unavailable
}

extension ProviderSnapshotStatus {
    var summary: String? {
        // Diagnostics remain available to checks. The menu describes only the
        // data that can actually be used in this sample.
        guard count > 0 else { return nil }
        return provider == .codex ? "Codex 桌面 \(desktopCount)/CLI \(cliCount)" : "\(provider.rawValue) \(count)"
    }
}

/// One observation per visible session. Only the immediately preceding poll
/// can witness a transition. An outage must not join two unrelated snapshots.
final class LocalCompletionTracker {
    private struct Observation {
        let phase: AgentPhase
        let turn: String?
        let started: Date?
        let updated: Date
        var pendingUnreadUntil: Date?
        var delivered = false
        var localUnread = false

        init(_ s: AgentSession) {
            phase = s.phase
            turn = s.turnID?.isEmpty == false ? s.turnID : nil
            started = s.started
            updated = s.updated
        }

        func sameTurn(as old: Self) -> Bool {
            if let turn, let previous = old.turn { return turn == previous }
            if let started, let previous = old.started { return started == previous }
            // Some event-only clients omit both IDs and times. Only trust
            // a directly observed transition, never an edit to a terminal row.
            return turn == old.turn && started == old.started
        }
    }

    private var previousPoll = [AgentProvider:Date]()
    private var previous = [String: Observation]()
    private var interrupted = Set<AgentProvider>()
    let receipts: LocalReadReceipts

    init(receiptsAt file: URL? = nil) {
        receipts = LocalReadReceipts(file: file)
    }

    func reconcile(_ snapshot: MultiAgentSnapshot, now: Date) -> [AgentSession] {
        let failed = Set(snapshot.statuses.filter(\.failed).map(\.provider))
        return reconcile(snapshot.sessions, now: now, failed: failed, sampled: snapshot.sampled)
    }

    func reconcile(_ sessions: [AgentSession], now: Date = Date(),
                   failed: Set<AgentProvider> = [], sampled:Set<AgentProvider>? = nil) -> [AgentSession] {
        var next = [String: Observation]()
        next.reserveCapacity(sessions.count)
        let result = sessions.map { session -> AgentSession in
            var s = session
            let key = "\(s.provider.rawValue)/\(s.id)"
            let old = previous[key]
            var current = Observation(s)
            let same = old.map { current.sameTurn(as: $0) } ?? false
            // Start + Stop may arrive in one FIFO batch after the reader
            // failed. Only a new, witnessed turn bypasses the recovery guard.
            let liveTurn = s.observedHookTurn && s.started.map { start in
                start > (previousPoll[s.provider] ?? .distantPast) && start <= s.updated &&
                    start <= now.addingTimeInterval(1)
            } == true
            let recovering = !liveTurn && (interrupted.contains(s.provider) || failed.contains(s.provider))
            let observed = same && old?.phase.isActive == true && s.updated >= (old?.updated ?? .distantPast)
            // A complete turn between polls needs a real new start. Discovery
            // time and updated_at alone are never evidence of a new turn.
            let short: Bool
            if !same, let start = s.started, let boundary = previousPoll[s.provider],
               start <= s.updated, start <= now.addingTimeInterval(1) {
                if let old {
                    // Some stores round to whole seconds. A changed ID and
                    // strictly newer start still distinguish a fast successor.
                    let earliest = Date(timeIntervalSince1970: floor(boundary.timeIntervalSince1970))
                    short = start >= earliest && start > old.updated && start > (old.started ?? .distantPast)
                } else {
                    short = start > boundary
                }
            } else { short = false }

            if same, let old {
                current.delivered = old.delivered
                current.localUnread = old.localUnread
            }
            let newCompletion = !recovering && !current.delivered && (observed || short || (liveTurn && !same))
            // WorkBuddy can report Stop before its SQLite unread bit changes.
            // Carry only a witnessed completion, never a cold or recovered row.
            var lateUnread = false
            if s.provider == .workbuddy, s.phase == .completed, !recovering {
                if newCompletion && observed && s.read == .read {
                    current.pendingUnreadUntil = now.addingTimeInterval(2)
                } else if same, let deadline = old?.pendingUnreadUntil, now <= deadline {
                    if s.read == .unread { lateUnread = true }
                    else { current.pendingUnreadUntil = deadline }
                }
            }
            if recovering || (s.phase == .completed && !newCompletion && !lateUnread) { s.suppressArrival = true }
            // ZCode Desktop can already have cleared unread_at on completion.
            // Otherwise native receipts take priority over inferred completion.
            let zcode = s.provider == .zcode && s.client == .desktop
            if s.phase == .completed {
                if s.read == .unknown || (zcode && s.read == .read) {
                    if newCompletion && !s.suppressArrival {
                        current.localUnread = true
                    }
                    if current.localUnread { s.read = .unread }
                } else {
                    current.localUnread = false
                }
                current.delivered = true
            } else if !s.phase.isActive || !current.delivered {
                // A temporary same-turn approval can mask a completed Hook.
                // Keep its unread bit until a receipt, terminal replacement
                // or new turn. Falling back must not replay the notification.
                current.localUnread = false
            }
            // A successful Kajo jump takes priority over a repeated native
            // unread flag, including after a restart or a gap in polling.
            if s.read != .read, !s.phase.isActive, let seen = receipts.receipt(for: key) {
                let reply = ReplyStamp(turnID: s.historyTurnID ?? s.turnID, started: s.started, visibleMessage: sanitizeVisibleText(s.message))
                if seen.covers(reply) || reply.precedes(seen) {
                    current.localUnread = false
                    s.read = .read
                } else if s.phase == .completed, s.read == .unknown, reply.hasAnswer {
                    // The reply can have arrived while Kajo was closed.
                    s.read = .unread
                }
            }
            next[key] = current
            return s
        }
        previous = next
        for provider in sampled ?? Set(AgentProvider.allCases) { previousPoll[provider]=now }
        interrupted = failed
        return result
    }

    func acknowledge(_ detail: LiveDetail, requestedAt: DispatchTime = .now()) {
        guard !detail.phase.isActive else { return }
        let key = "\(detail.provider.rawValue)/\(detail.nativeID)"
        // Save exactly what was clicked. Only reconcile may clear an unread
        // indicator, once it has compared the actual result to this receipt.
        receipts.mark(detail.replyStamp, for: key, requestedAt: requestedAt)
    }
}
