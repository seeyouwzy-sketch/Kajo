import Foundation

/// Pull one consistent set of statuses and public replies on the monitor queue.
/// Each reader advances its own source cursor. The returned tail is a value,
/// so a second display, a skipped frame or a retry cannot consume another's data.
protocol AgentStream: AgentAdapter {
    func pollStream() throws -> [StreamedSession]
}

struct StreamedSession {
    var session: AgentSession
    let replies: ReplyStream?

    static func recentFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        let a = lhs.session, b = rhs.session
        return a.updated == b.updated ? a.id < b.id : a.updated > b.updated
    }

    init(_ session: AgentSession, replies: ReplyStream? = nil) {
        self.session = session
        // A request, terminal state or lagging secondary source always yields
        // to the canonical snapshot. Never replay a previous turn over it.
        if session.phase == .running, session.turnID != nil || session.started != nil,
           let replies, let last = replies.messages.last,
           last.text == sanitizeVisibleText(session.message) {
            self.replies = replies
        } else {
            self.replies = nil
        }
    }
}

extension AgentStream {
    func snapshot() throws -> [AgentSession] {
        try pollStream().map(\.session)
    }
}

extension AgentAdapter {
    func liveSnapshot() throws -> [AgentSession] {
        guard let stream = self as? AgentStream else { return try snapshot() }
        return try stream.pollStream().map { update in
            var session = update.session
            session.replyStream = update.replies
            return session
        }
    }
}

/// A bounded suffix of one turn, ordered by source position (not wall time).
/// Messages carry cumulative text. A revision replaces its item in place.
struct ReplyStream: Equatable {
    struct Message: Equatable {
        let id: String
        let text: String
    }

    static let limit = 32
    private(set) var messages = [Message]()
    // Some clients supply the real turn ID only after the first user event.
    // This alias is local to presentation and never affects receipts.
    var provisionalTurnID: String?

    // Missing anchor means replacement, rotation or a gap larger than the
    // retained tail. The caller should settle on the new tail without replay.
    func updates(after anchor: Message?) -> ArraySlice<Message>? {
        guard let anchor else { return messages[...] }
        guard let i = messages.lastIndex(where: { $0.id == anchor.id }) else { return nil }
        return messages[(messages[i] == anchor ? i + 1 : i)...]
    }

    mutating func put(id: String, text: String, keepTurn: Bool = false) {
        let visible = sanitizeVisibleText(text)
        guard !id.isEmpty, !visible.isEmpty else { return }
        let item = Message(id: id, text: visible)
        if let index = messages.lastIndex(where: { $0.id == id }) {
            messages[index] = item
        } else {
            if !keepTurn && messages.count == Self.limit { messages.removeFirst() }
            messages.append(item)
        }
    }
}
