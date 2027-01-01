import Foundation

struct AntigravityTurn {
    var id: String?
    var title = ""
    var prompt = ""
    var cwd = ""
    var phase = AgentPhase.unknown
    var message = ""
    var started: Date?
    var updated: Date?
    var visibleAt: Date?
    var requestedAt: Date?
    var excluded = false
    private(set) var quotaTurns = [QuotaTurn]()
    private var input: (id: String?, step: Int?, at: Date)?
    private var counted = Set<AntigravityQuotaGroup>()
    // The desktop transcript may omit a tool step until the user responds.
    // Never infer permission from an ordinary running tool or a different turn.
    private var pendingToolStep: Int?
    mutating func reconcileWait(stepIndex: Int?, updatedAt: Date?) {
        guard phase == .running, let step = pendingToolStep, step == stepIndex,
              let start = started, let time = updatedAt, time >= start.addingTimeInterval(-1),
              let updated, time >= updated.addingTimeInterval(-1) else { return }
        phase = .approval
        requestedAt = time
        self.updated = max(updated, time)
    }
    private var tasks = [String: Bool]()
    private var privateTags = [String]()
    private var pendingTag = ""

    init() {}

    private var historyKey: String?
    private var historyOrdinal = 0
    private var historyNative: String?

    init(file: FileHandle, id session: String, managed: Bool,
         history: HistoryDocument? = nil, cancelled: (() -> Bool)? = nil) throws {
        var line = Data()
        let limit = 4 << 20
        while let block = try file.read(upToCount: 65536), !block.isEmpty {
            if cancelled?() == true { return }
            var rest = block[...]
            while !rest.isEmpty {
                let end = rest.firstIndex(of: 10) ?? rest.endIndex
                guard line.count + end - rest.startIndex <= limit else {throw AgentLogFormat.Failure.incompatible}
                line.append(rest[..<end])
                if end == rest.endIndex { break }
                if let row=try AgentLogFormat.antigravity.decode(line) {try consume(row,session,managed,history)}
                line.removeAll(keepingCapacity: true)
                rest = rest[(end + 1)...]
            }
        }
        if let row=try AgentLogFormat.antigravity.decode(line,final:true) {try consume(row,session,managed,history)}
        tasks.removeAll()
        // A changed file is replayed from the start. Keep no raw tag attributes in the cache.
        pendingTag = ""
    }

    private typealias Object = [String: Any]

    private mutating func consume(_ obj: Object, _ session: String, _ managed: Bool, _ history: HistoryDocument?) throws {
        if obj["archived"] as? Bool == true || obj["is_subagent"] as? Bool == true ||
            !(obj["parent_id"] as? String ?? "").isEmpty { excluded = true; return }
        guard let kind = obj["type"] as? String,
              let at = Self.date(obj["created_at"]) ?? Self.date(obj["timestamp"]) else { throw AgentLogFormat.Failure.incompatible }
        let status = (obj["status"] as? String ?? "").uppercased()
        let text = obj["content"] as? String ?? ""
        let step = (obj["step_index"] as? Int).map { "step-\($0)" }
        if kind == "SYSTEM_MESSAGE" {
            if obj["source"] as? String == "SYSTEM", notice(text) { updated = max(updated ?? at, at) }
            return
        }
        let user = kind == "USER_INPUT"
        let tool = kind == "GENERIC" || kind == "TOOL_RESPONSE"
        let waiting = ["WAITING", "CORTEX_STEP_STATUS_WAITING", "WAITING_FOR_APPROVAL"].contains(status)
            || obj["status"] as? Int == 9 || kind == "ASK_QUESTION" || kind == "PERMISSION_REQUEST"
        let request = (obj["requestedInteraction"] ?? obj["requested_interaction"]) as? Object
        let interaction = waiting ? Self.interaction(request ?? obj) : nil
        if waiting && interaction == nil && kind != "PLANNER_RESPONSE" { return }
        let background = kind == "GENERIC" && status == "RUNNING" && startTask(text, session)
        if obj["source"] as? String == "SYSTEM" && !background {
            if user { input = nil }
            return
        }
        guard user || kind == "PLANNER_RESPONSE" || interaction != nil || background ||
              (tool && updated != nil) else { return }
        updated = max(updated ?? at, at)
        if started == nil { started = at }
        if let path = obj["cwd"] as? String, path.hasPrefix("/") { cwd = path }
        pendingToolStep = nil
        if user {
            id = obj["turn_id"] as? String ?? step
            input = (obj["turn_id"] as? String, obj["step_index"] as? Int, at)
            counted.removeAll(keepingCapacity: true)
            phase = .running
            started = at
            visibleAt = nil
            message = ""
            privateTags.removeAll()
            pendingTag = ""
            let visible = Self.visible(text, user: true)
            prompt = CardContent.request(visible)
            if let history {
                historyOrdinal += 1
                historyNative = obj["turn_id"] as? String
                let key = historyNative ?? step ?? "input-\(historyOrdinal)"
                historyKey = key
                history.add(key, question: visible, at: at)
            }
            if title.isEmpty || CardContent.firstRequest(title) == nil {
                let first = CardContent.firstRequest(prompt) ?? (title.isEmpty ? prompt : title)
                title = String(first.prefix(61))
            }
            return
        }
        id = id ?? obj["turn_id"] as? String ?? step
        let calls = obj["tool_calls"] as? [Any] ?? []
        if kind == "PLANNER_RESPONSE" {
            // Many planner steps may belong to the same user request. The
            // response model, never text or quota remaining, attributes usage.
            if let input, at >= input.at,
               input.id == nil || obj["turn_id"] == nil || (obj["turn_id"] as? String) == input.id,
               (obj["step_index"] as? Int ?? Int.max) >= (input.step ?? 0),
               let model = obj["model"] as? String, let group = AntigravityQuotaGroup(model: model),
               counted.insert(group).inserted {
                let key = input.id ?? input.step.map { "step-\($0)" }
                quotaTurns.append(QuotaTurn(key, at: input.at, group: group))
            }
            var orphan = false
            let visible = Self.visible(text, user: false, stack: &privateTags, pending: &pendingTag) { orphan = true }
            if orphan {
                message = ""; visibleAt = nil
                if let historyKey { history?.discardReplies(historyKey) }
            }
            if let history, let historyKey, !visible.isEmpty {
                let explicit = obj["turn_id"] as? String
                if historyNative == nil { historyNative = explicit }
                let key = explicit.flatMap { $0 == historyNative ? nil : $0 } ?? historyKey
                history.add(key, reply: visible, at: at)
            }
            if !visible.isEmpty { message = String(visible.suffix(2000)); visibleAt = at }
        }
        let cancelled = ["CANCELED","CANCELLED","INTERRUPTED"].contains(status)
        let denied = status == "ERROR" && (obj["error"] as? String)?.contains("user denied") == true
        // Only the managed ACP server ends a turn on a tool refusal/cancellation.
        if (kind == "PLANNER_RESPONSE" && cancelled) || (managed && tool && (denied || cancelled)) {
            tasks.removeAll()
            phase = .interrupted
        } else if kind == "PLANNER_RESPONSE" && ["ERROR","FAILED"].contains(status) {
            tasks.removeAll()
            phase = .failed
        } else if let interaction {
            phase = interaction
            requestedAt = at
        } else if kind == "PLANNER_RESPONSE" {
            if status == "DONE", calls.count == 1, let call = calls.first as? Object,
               let name = call["name"] as? String, ["run_command", "write_file", "edit_file"].contains(name),
               let index = obj["step_index"] as? Int,
               index >= 0, index < Int.max {
                pendingToolStep = index + 1
            }
            if calls.contains(where: Self.questionCall) {
                phase = .question
                requestedAt = at
            } else {
                phase = status == "DONE" && calls.isEmpty && tasks.isEmpty ? .completed : .running
            }
        } else if tool && ([.approval, .question].contains(phase) || status == "RUNNING") {
            phase = .running
        }
    }

    private static func nonempty(_ raw: Any?) -> Bool {
        guard let text = raw as? String else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func hasQuestion(_ raw: Any?) -> Bool {
        guard let questions = (raw as? Object)?["questions"] as? [Any] else { return false }
        return questions.contains { nonempty(($0 as? Object)?["question"]) }
    }

    private static func questionCall(_ raw: Any) -> Bool {
        guard let call = raw as? Object, call["name"] as? String == "ask_question" else { return false }
        return hasQuestion(call["args"] ?? call["arguments"])
    }

    private static func interaction(_ request: Object) -> AgentPhase? {
        if let permission = request["permission"] as? Object {
            guard let resource = permission["resource"] as? Object,
                  nonempty(resource["action"]), nonempty(resource["target"]) else { return nil }
            return .approval
        }
        return hasQuestion(request["askQuestion"] ?? request["ask_question"]) ? .question : nil
    }

    private mutating func startTask(_ raw: String, _ session: String) -> Bool {
        let lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline)
        let prefix = "Tool is running as a background task with task id: "
        guard let first = lines.first, first.hasPrefix(prefix) else { return false }
        let key = first.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        let start = session + "/task-"
        guard key.hasPrefix(start), key.count > start.count,
              key.dropFirst(start.count).utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        tasks[key] = lines.dropFirst().contains { $0.hasPrefix("Task Description: Timer:") }
        return true
    }

    private mutating func notice(_ raw: String) -> Bool {
        guard !tasks.isEmpty else { return false }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "[Notice] All your background tasks have been stopped due to server restart." ||
           text == "[Notice] All your subagents and background tasks have been stopped due to server restart." {
            tasks.removeAll()
            phase = .interrupted
            return true
        }
        guard text.hasPrefix("[Message] "), let split = text.range(of: " content=") else { return false }
        let senders = text[..<split.lowerBound].split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("sender=") }
        guard senders.count == 1, let sender = senders.first else { return false }
        let key = String(sender.dropFirst(7))
        guard let timer = tasks[key] else { return false }
        let body = text[split.upperBound...]
        if timer || body.hasPrefix("Task id \"\(key)\" finished with result:") ||
            body.hasPrefix("Task id \"\(key)\" was canceled with result:") { tasks[key] = nil }
        phase = .running
        return true
    }

    private static let hidden: Set<String> = [
        "additional_metadata", "user_settings_change", "context_summary",
        "think", "thinking", "reasoning", "tool_call"
    ]

    // Parse before extracting USER_REQUEST: a private block can contain a fake
    // request. Unclosed blocks and mismatched nesting never release their tail.
    static func visible(_ raw: String, user: Bool) -> String {
        var isolated = [String]()
        var pending = ""
        return visible(raw, user: user, stack: &isolated, pending: &pending)
    }

    private static func visible(_ raw: String, user: Bool, stack: inout [String], pending: inout String,
                                onOrphan: () -> Void = {}) -> String {
        let input = pending + raw
        pending = ""
        var rest = input.utf8[...]
        var output = [UInt8]()
        while let open = rest.firstIndex(of: 60) {
            if stack.isEmpty { output.append(contentsOf: rest[..<open]) }
            rest = rest[open...].dropFirst()
            var tag = rest
            let closing = tag.first == 47
            if closing { tag = tag.dropFirst() }
            let name = tag.prefix { (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }
            let key = String(decoding: name, as: UTF8.self).lowercased()
            // A partial name (including just "<" or "</") is undecidable until
            // the next event. Ordinary markup is released as soon as it diverges.
            if name.endIndex == tag.endIndex && hidden.contains(where: { $0.hasPrefix(key) }) {
                pending = String(decoding: input.utf8[open...], as: UTF8.self)
                if closing && stack.isEmpty { output.removeAll() }
                rest = rest[rest.endIndex...]
                break
            }
            guard hidden.contains(key) else {
                if stack.isEmpty { output.append(60) }
                continue
            }
            rest = tag.dropFirst(name.count)
            var quote: UInt8?
            var closed = false
            var previous: UInt8?
            while let byte = rest.popFirst() {
                if let q = quote {
                    if byte == q { quote = nil }
                } else if byte == 34 || byte == 39 {
                    quote = byte
                } else if byte == 62 {
                    closed = true
                    break
                }
                previous = byte
            }
            if !closed {
                pending = String(decoding: input.utf8[open...], as: UTF8.self)
                if closing && stack.isEmpty { output.removeAll() }
                break
            }
            if closing {
                // A missing opener can mean the event begins inside a private span.
                if stack.isEmpty { output.removeAll(); onOrphan() }
                if stack.last == key { stack.removeLast() }
            } else if previous != 47 {
                stack.append(key)
            }
        }
        if stack.isEmpty { output.append(contentsOf: rest) }
        var text = String(decoding: output, as: UTF8.self)
        if user, let start = text.range(of: "<USER_REQUEST>") {
            guard let end = text[start.upperBound...].range(of: "</USER_REQUEST>") else { return "" }
            text = String(text[start.upperBound..<end.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func date(_ raw: Any?) -> Date? {
        if let value = AgentLogFormat.number(raw) {
            let seconds = value > 1e12 ? value / 1000 : value
            return seconds > 0 && seconds < 253402300800 ? Date(timeIntervalSince1970: seconds) : nil
        }
        guard let value = raw as? String else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }
}
