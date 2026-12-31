import Foundation

extension CodexAppServer {
    private static func time(_ value: Any?, scale: Double = 1) -> Date? {
        guard let seconds = (value as? NSNumber)?.doubleValue, seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds / scale)
    }
    private static func publicText(_ item: Object) -> String? {
        guard item["type"] as? String == "agentMessage",
            ["", "commentary", "partial_answer", "final_answer", "final"].contains(item["phase"] as? String ?? ""),
            (item["questions"] as? [Any] ?? []).isEmpty,
            let text = item["text"] as? String
        else { return nil }
        let clean = sanitizeVisibleText(text)
        return clean.isEmpty ? nil : clean
    }
    private static func input(_ item: Object) -> [String] {
        guard item["type"] as? String == "userMessage" else { return [] }
        return (item["content"] as? [Object] ?? []).compactMap { part in
            guard ["text", "input_text", "Text"].contains(part["type"] as? String ?? "") else { return nil }
            return part["text"] as? String
        }
    }

    private func items(
        _ id: String, turn: String?, cancelled: () -> Bool, bulk: Bool = false,
        consume: (String, Object, Date?) -> Void
    ) throws {
        var args: Object = [
            "threadId": id, "limit": 100, "sortDirection": "asc", "deferImages": true,
            "deferOutput": ["commandExecution": true, "mcpToolCall": true],
        ]
        if let turn {
            args["turnId"] = turn
            args["limit"] = 32
        }
        let initial = received
        try pages("thread/items/list", args, cancelled: cancelled) { page, entries in
            // Don't evade the existing per-connection budget by repeatedly
            // reconnecting to fetch tool payloads for one long search result.
            // SQLite can select just the two visible message roles in this case.
            if bulk, page["nextCursor"] is String,
                received - initial > CodexControlSocket.readBudget
            {
                throw SourceIssue.partial
            }
            for entry in entries {
                guard !cancelled() else { throw CancellationError() }
                guard let key = entry["turnId"] as? String, turn == nil || key == turn,
                    let item = entry["item"] as? Object
                else { throw SourceIssue.incompatible }
                let date = Self.time(entry["startedAtMs"] ?? item["startedAtMs"], scale: 1000)
                consume(key, item, date)
            }
        }
    }

    // Display callers can still use a verified header when an item page
    // fails. An action must also require the complete page.
    func latestPage(_ id: String) throws -> (turn: CodexTurn, complete: Bool) {
        let page = try read("thread/turns/list", ["threadId": id, "limit": 1, "itemsView": "summary"])
        guard let row = (page["data"] as? [Object])?.first,
            let key = row["id"] as? String, !key.isEmpty
        else { throw SourceIssue.partial }
        let phase: AgentPhase
        switch row["status"] as? String {
        case "inProgress": phase = .running
        case "completed": phase = .completed
        case "interrupted": phase = .interrupted
        case "failed": phase = .failed
        default: throw SourceIssue.incompatible
        }
        let start = Self.time(row["startedAt"])
        var update = Self.time(row["completedAt"]) ?? start
        var prompt: String?
        var summary: String?
        var final = false
        var replies = ReplyStream()
        var questions = CodexQuestions()
        func append(_ item: Object, at date: Date?) {
            if let date { update = max(date, update ?? date) }
            let itemID = item["id"] as? String
            if item["type"] as? String == "agentMessage", item["delivery"] as? String == "async",
                let forms = item["questions"] as? [Any], !forms.isEmpty
            {
                questions.add(id: itemID, items: forms, at: date ?? start)
            } else if let text = Self.publicText(item), let itemID {
                replies.put(id: itemID, text: String(text.prefix(4000)))
                final = ["final_answer", "final"].contains(item["phase"] as? String ?? "")
                summary = nil
            } else if phase == .running, item["type"] as? String == "reasoning",
                let raw = (item["summary"] as? [String])?.last
            {
                summary = CodexTurn.publicSummary(raw)
            }
            for text in Self.input(item) {
                if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(CodexQuestions.replyTag) {
                    questions.answer(text, at: date ?? start)
                } else {
                    let clean = CardContent.request(text)
                    if !clean.isEmpty {
                        prompt = clean
                        summary = nil
                    }
                }
            }
        }
        let preview = row["items"] as? [Object] ?? []
        var complete = true
        do {
            if phase.isActive || !preview.contains(where: { Self.publicText($0) != nil }) {
                try items(id, turn: key, cancelled: { false }) { _, item, date in append(item, at: date) }
            } else {
                for item in preview {
                    append(item, at: Self.time(item["startedAtMs"], scale: 1000))
                }
                // Summary is the opening prompt. A user may have steered the same
                // turn several times. Look back to the last genuine user item.
                var args: Object = [
                    "threadId": id, "turnId": key, "sortDirection": "desc", "limit": 48, "deferImages": true,
                    "deferOutput": ["commandExecution": true, "mcpToolCall": true],
                ]
                var seen = Set<String>()
                findPrompt: while true {
                    let batch = try read("thread/items/list", args)
                    guard let entries = batch["data"] as? [Object] else { throw SourceIssue.incompatible }
                    for entry in entries {
                        guard entry["turnId"] as? String == key, let item = entry["item"] as? Object else {
                            throw SourceIssue.incompatible
                        }
                        for text in Self.input(item).reversed() {
                            let clean = CardContent.request(text)
                            if !clean.isEmpty {
                                prompt = clean
                                break findPrompt
                            }
                        }
                    }
                    guard let next = batch["nextCursor"] as? String else { break }
                    guard seen.insert(next).inserted, seen.count < 128 else { throw SourceIssue.partial }
                    args["cursor"] = next
                }
            }
        } catch {
            // An interrupted item page cannot establish a pending question or
            // replace the turn ID. Retain only what the summary itself proves.
            complete = false
            update = Self.time(row["completedAt"]) ?? start
            prompt = nil
            summary = nil
            final = false
            replies = ReplyStream()
            questions = CodexQuestions()
            for item in preview where Self.publicText(item) != nil || item["type"] as? String == "userMessage" {
                append(item, at: Self.time(item["startedAtMs"], scale: 1000))
            }
        }
        let last = replies.messages.last
        let turn = CodexTurn(
            id: key, phase: phase, message: last?.text ?? "", started: start, updated: update,
            prompt: prompt, summary: final ? nil : summary, isFinal: final,
            asyncQuestions: questions, messageID: last?.id, replies: replies)
        return (turn, complete)
    }

    func history(_ id: String, cancelled: () -> Bool, bulk: Bool = false) throws -> HistoryDocument {
        let document = HistoryDocument()
        try items(id, turn: nil, cancelled: cancelled, bulk: bulk) { key, item, date in
            for question in Self.input(item)
            where !question.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(CodexQuestions.replyTag) {
                document.add(key, question: question, at: date)
            }
            if let text = Self.publicText(item) { document.add(key, reply: text, at: date) }
        }
        return document
    }

    func replies(_ id: String, turn: String, cancelled: () -> Bool) throws -> TurnAnswer {
        var stream = ReplyStream()
        try items(id, turn: turn, cancelled: cancelled) { _, item, _ in
            if let text = Self.publicText(item), let key = item["id"] as? String {
                stream.put(id: key, text: text, keepTurn: true)
            }
        }
        return TurnAnswer(stream.messages, partial: false)
    }
}
