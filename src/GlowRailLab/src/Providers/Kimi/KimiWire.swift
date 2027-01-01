import Foundation

typealias KimiObject = [String: Any]

/// Kimi Code 2.x emits dotted events. Older CLI versions wrap messages in
/// {timestamp, message: {type, payload}}. Only visible text enters the snapshot.
struct KimiWire {
    var history: HistoryDocument?
    private var historyOrdinal = 0
    private var historyKey: String?
    private var includeHistory = true
    private var quotaTurns = [QuotaTurn]()

    mutating func flushHistory() {
        guard let history, includeHistory, let key = historyKey, !message.isEmpty else { return }
        history.add(key, reply: message, at: updated)
    }

    private var firstPrompt = ""
    private var userPrompt: String?
    private var cwd: String?
    private var client: AgentClient = .cli
    private var turn: String?
    // A prompt can precede the first step carrying its ID. Keep the previous
    // boundary even while the new turn has no ID.
    private var highestTurn: Int64?
    private var retiredNames = Set<String>()
    private var started: Date?
    private var updated: Date?
    private var phase: AgentPhase = .unknown
    private var message = ""
    private var activity: AgentActivity?
    private var streaming = false
    private(set) var replies = ReplyStream()
    private var stepID: String?
    private var stepNumber: String?
    private var messageNumber = 0
    private var messageID = ""
    private var recentParts = [String]()
    private var pending = [(id: String, phase: AgentPhase, text: String, at: Date?)]()
    private var resolved = Set<String>()
    private var seen = false

    private static func identifier(_ value: Any?) -> String? {
        if let text=AgentLogFormat.text(value),text.utf8.count<=256 {return text}
        if AgentLogFormat.number(value) != nil, let number = value as? Int64 { return String(number) }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        if let value = value as? String, Double(value) == nil {
            let parser = ISO8601DateFormatter()
            parser.formatOptions.insert(.withFractionalSeconds)
            return parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        }
        guard let n = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init),
              n.isFinite, n > 0, n < 1e14 else { return nil }
        return Date(timeIntervalSince1970: n >= 1e11 ? n / 1000 : n)
    }

    // Filter each input part before joining so a cut-off marker cannot hide the next part.
    private static func visibleInput(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var visible = text
        if visible.contains("<attachment>") {
            visible = visible.replacingOccurrences(of: #"(?s)<attachment>\s*\{.*?(?:</attachment>|\z)"#,
                                                   with: "", options: .regularExpression)
        }
        // Composer prefixes the prompt with a self-closing awareness tag. Saved titles
        // can end inside that tag. Keep ordinary HTML and examples in the body intact.
        if visible.contains("<meta") {
            visible = visible.replacingOccurrences(of: #"\A(?:\s*<meta\s+awareness\s*=[^<>\r\n]*(?:/>|\z))+"#,
                                                   with: "", options: .regularExpression)
        }
        return visible
    }

    static func words(_ content: Any?) -> String {
        if let text = content as? String { return visibleInput(text) }
        return (content as? [KimiObject] ?? []).compactMap { part -> String? in
            guard part["type"] == nil || part["type"] as? String == "text" else { return nil }
            return (part["text"] as? String).map(visibleInput)
        }.joined(separator: "\n")
    }

    private static func clean(_ text: String, limit: Int = 4000) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    private mutating func begin(_ id: String?, _ time: Date?) {
        if history != nil {
            flushHistory()
            historyOrdinal += 1
            historyKey = id ?? "input-\(historyOrdinal)"
        }
        phase = .running
        if let turn, turn != id, Int64(turn) == nil { retiredNames.insert(turn) }
        turn = id
        started = time
        replies = ReplyStream()
        messageNumber = 0
        stepID = nil
        stepNumber = nil
        recentParts.removeAll(keepingCapacity: true)
        message = ""
        activity = nil
        userPrompt = nil
        streaming = false
        pending.removeAll()
        resolved.removeAll()
    }

    private mutating func prompt(_ input: Any?) {
        let words = Self.words(input)
        if let history, let historyKey, includeHistory {
            flushHistory()
            history.add(historyKey, question: words, at: started)
        }
        let inputText = Self.clean(words)
        replies = ReplyStream()
        stepID = nil
        stepNumber = nil
        message = ""
        activity = nil
        streaming = false
        userPrompt = CardContent.request(inputText)
        if firstPrompt.isEmpty { firstPrompt = CardContent.firstRequest(inputText) ?? "" }
    }

    private mutating func finish(_ outcome: AgentPhase) {
        replies = ReplyStream()
        phase = outcome
        activity = nil
        pending.removeAll()
        streaming = false
    }

    private mutating func request(_ payload: KimiObject, id: String?, kind: AgentPhase, at: Date?) {
        let key = id ?? kind.rawValue
        let question = (payload["questions"] as? [KimiObject])?.first?["question"] as? String
        let summary = kind == .question ? question ?? payload["question"] as? String : payload["action"] as? String
        guard !phase.isTerminal, !resolved.contains(key), !pending.contains(where: { $0.id == key }) else { return }
        pending.append((key, kind, Self.clean(summary ?? ""), at))
        phase = .running
    }

    mutating func consume(_ bytes: Data) {
        if let row=try? AgentLogFormat.kimi.decode(bytes) {try? consumeRecord(row)}
    }

    mutating func consumeRecord(_ row:KimiObject) throws {
        let outer = row["type"] as? String
        let event: KimiObject
        if outer == "context.append_loop_event" {
            guard let loop = row["event"] as? KimiObject else { return }
            event = loop
        } else if outer == nil, let message = row["message"] as? KimiObject {
            event = message
        } else {
            event = row
        }
        guard let kind = event["type"] as? String, (event["agentId"] as? String ?? "main") == "main" else { return }
        let payload = event["payload"] as? KimiObject ?? event
        let stamp = row["time"] ?? row["timestamp"]
        let time = Self.date(stamp)
        if stamp != nil, time == nil || AgentLogFormat.flag(stamp) { throw AgentLogFormat.Failure.incompatible }
        // Validate every scope before mutating client, clock, content or requests.
        // Kimi writes numeric IDs on prompts and string IDs on loop events.
        var id: String?
        for scope in [row, event, payload, payload["request"] as? KimiObject,
                      payload["response"] as? KimiObject, payload["message"] as? KimiObject] {
            guard let scope else { continue }
            for key in ["turnId", "turn_id"] {
                guard let value = scope[key], !(value is NSNull) else { continue }
                guard let candidate = Self.identifier(value), id == nil || id == candidate else {throw AgentLogFormat.Failure.incompatible}
                id = candidate
            }
        }
        let promptStart = kind == "turn.prompt" || kind == "TurnBegin"
        let stepStart = kind == "step.begin" || kind == "StepBegin"
        if let id {
            if id == turn {
                if promptStart { return }
            } else {
                guard turn == nil || promptStart || stepStart else { return }
                if let number = Int64(id), let highestTurn, number <= highestTurn { return }
                if retiredNames.contains(id) { return }
            }
        }
        let origin = payload["origin"] as? KimiObject
        let internalInput = ["injection", "system_trigger"].contains(origin?["kind"] as? String ?? "")
        let requestID = Self.identifier(payload["request_id"] ?? payload["requestId"] ?? payload["id"])
        switch kind {
        case "profile.bind":
            if cwd == nil { cwd = (payload["environmentDisclosure"] as? KimiObject)?["cwd"] as? String }
            return
        case "turn.prompt", "TurnBegin":
            begin(id, time)
            includeHistory = !internalInput
            let metadata = origin?["clientMetadata"]
            let fields = (metadata as? [Any]) ?? [metadata as Any]
            client = fields.contains { entry in
                let object = entry as? KimiObject
                return entry as? String == "kimi_code_composer" || object?["source"] as? String == "kimi_code_composer"
                    || object?["kimi_code_composer"] is KimiObject
            } ? .desktop : .cli
            if !internalInput {
                if let time { quotaTurns.append(QuotaTurn(id, at: time)) }
                prompt(payload["input"] ?? payload["user_input"] ?? payload["userInput"])
            }
            if cwd == nil { cwd = payload["cwd"] as? String }
        case "turn.steer", "SteerInput":
            guard !internalInput else { return }
            prompt(payload["input"] ?? payload["user_input"])
        case "step.begin", "StepBegin", "StepRetry":
            if phase != .running || (id != nil && turn != nil && turn != id) {
                begin(id, time)
            }
            started = started ?? time
            activity = nil
            streaming = false
            stepID = Self.identifier(payload["stepUuid"] ?? event["uuid"])
            stepNumber = Self.identifier(payload["step"] ?? payload["n"])
        case "content.part", "ContentPart", "TextPart":
            let part = payload["part"] as? KimiObject ?? payload
            // A nested part cannot override a user/tool role on the envelope.
            for scope in [row, event, payload, part] {
                if let role = scope["role"] as? String, role != "assistant" { return }
            }
            guard part["type"] as? String == "text" || (kind == "TextPart" && part["type"] == nil),
                  let text = part["text"] as? String, !text.isEmpty else { return }
            if !seen { begin(id, time) }
            let uuid = Self.identifier(event["uuid"])
            if let uuid {
                guard !recentParts.contains(uuid) else { return }
                if recentParts.count == ReplyStream.limit { recentParts.removeFirst() }
                recentParts.append(uuid)
            }
            // A part UUID identifies a fragment, not a whole assistant step.
            if let number = Self.identifier(payload["step"]) {
                if let stepNumber, stepNumber != number { streaming = false; stepID = nil }
                stepNumber = number
            }
            if let key = Self.identifier(payload["stepUuid"]) {
                if let stepID, stepID != key { streaming = false }
                stepID = key
            }
            if !streaming {
                flushHistory()
                message = ""
                messageNumber += 1
                messageID = stepID.map { "step:\($0)" } ?? uuid.map { "part:\($0)" } ?? "message:\(messageNumber)"
            }
            activity = nil
            if history != nil { message += text }
            else {
                message = String((message + text).suffix(4000))
                replies.put(id: messageID, text: message)
            }
            streaming = true
        case "interaction.request", "ApprovalRequest", "QuestionRequest", "Question":
            let info = payload["request"] as? KimiObject ?? payload
            let type = payload["kind"] as? String
            let key = requestID ?? Self.identifier(info["id"])
            if kind == "interaction.request" && key == nil { return }
            if type == "approval" || kind == "ApprovalRequest" {
                request(info, id: key, kind: .approval, at: time)
            } else if type == "question" || kind == "Question" || kind == "QuestionRequest" {
                request(info, id: key, kind: .question, at: time)
            } else { return }
            if cwd == nil { cwd = (info["display"] as? KimiObject)?["cwd"] as? String }
        case "interaction.resolved", "ApprovalResponse", "ApprovalRequestResolved", "QuestionResponse":
            guard let index = pending.lastIndex(where: {
                if let requestID { return $0.id == requestID }
                return kind != "interaction.resolved" && $0.phase == (kind == "QuestionResponse" ? .question : .approval)
            }) else { return }
            if let time, let requested = pending[index].at, time < requested { return }
            if let requestID { resolved.insert(requestID) }
            pending.remove(at: index)
        case "turn.ended", "TurnEnd":
            let reason = payload["reason"] as? String
            let hasError = payload["error"].map { !($0 is NSNull) } ?? false
            if hasError || reason == "failed" || reason == "error" {
                if message.isEmpty, let error = payload["error"] as? KimiObject {
                    // Display only a fixed explanation. The upstream error can
                    // contain request IDs, headers or private provider details.
                    let text = (error["message"] as? String ?? "").lowercased()
                    if text.contains("quota") || text.contains("额度") {
                        message = "本周期额度已用完，请在 Kimi Code 中查看额度。"
                    } else if error["code"] as? String == "provider.auth_error" {
                        message = "Kimi Code 未能授权本次请求，请在原应用查看原因。"
                    } else if error["code"] as? String == "provider.api_error" {
                        message = "模型请求失败，请在 Kimi Code 中查看原因。"
                    }
                }
                finish(.failed)
            } else if ["cancelled", "canceled", "interrupted"].contains(reason ?? "") {
                finish(.interrupted)
            } else if phase != .failed && phase != .interrupted {
                finish(reason == "completed" || (kind == "TurnEnd" && reason == nil) ? .completed : .unknown)
            }
        case "Error", "error", "turn.failed":
            finish(.failed)
        case "Interrupted", "StepInterrupted", "TurnInterrupted", "turn.interrupted":
            finish(.interrupted)
        case "tool.call", "tool.result", "step.end", "llm.request":
            if !seen { begin(id, time) }
            streaming = false
            stepID = nil
            stepNumber = nil
            activity = kind == "tool.call" ? .tool(payload["name"] as? String) : nil
        case "StatusUpdate", "status.update", "usage.record":
            if !seen { begin(id, time) }
        default:
            return
        }
        turn = turn ?? id
        if let id, let number = Int64(id) { highestTurn = number }
        seen = true
        if let time { updated = max(updated ?? time, time) }
    }

    func session(id: String, state: KimiObject, modified: Date, now: Date) -> AgentSession? {
        guard seen else { return nil }
        let date = updated ?? modified
        let stale = phase == .running && now.timeIntervalSince(date) > 900
        let name = CardContent.name(Self.visibleInput(state["custom_title"] as? String ?? ""))
            ?? CardContent.name(Self.visibleInput(state["title"] as? String ?? ""))
        let waiting = pending.last { $0.phase.verifiedWait(since: $0.at, now: now).isWaiting }
        let summary = waiting?.text ?? ""
        let source = (state["clientKind"] as? String).flatMap(AgentClient.init(rawValue:)) ?? client
        var session = AgentSession(provider: .kimi, id: id, client: source,
                            title: name ?? firstPrompt, cwd: state["cwd"] as? String ?? cwd ?? "",
                            turnID: turn, phase: waiting?.phase ?? (stale || !pending.isEmpty ? .unknown : phase),
                            message: summary.isEmpty ? Self.clean(message) : summary, read: .unknown,
                            started: started, updated: waiting?.at ?? date,
                            targetURL: KimiAdapter.desktopLink(id, state: state)?.absoluteString, prompt: userPrompt,
                            activity: activity, waitingSince: waiting?.at)
        session.waitingRequest = waiting.map { HookPulse.digest($0.id) }
        session.quotaTurns = quotaTurns.filter { now.timeIntervalSince($0.started) < QuotaUsage.interval }
        return session
    }
}
