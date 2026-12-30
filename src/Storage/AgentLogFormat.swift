import Foundation

/// Validate a complete, recognized envelope before touching its projection. Callers
/// own the candidate (one file, or one session for multiplexed logs) and discard
/// it on error. A file mismatch never trips the global SQLite circuit breaker.
enum AgentLogFormat {
    typealias Object = [String: Any]
    enum Failure: Error { case incompatible }
    case antigravity, kimi, miniMax, grok, grokActivity, grokWindow, trae
    case workBuddy(String)

    static func text(_ value: Any?) -> String? {
        guard let s = value as? String, !s.isEmpty, !s.contains("\0"),
            !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return s
    }

    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            n.doubleValue.isFinite
        else { return nil }
        return n.doubleValue
    }

    static func flag(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    static func positiveTime(_ value: Any?) -> Bool {
        guard let n = number(value) ?? text(value).flatMap(Double.init) else { return false }
        return n > 0 && n < 253_402_300_800_000
    }

    static func strings(_ obj: Object, _ keys: [String]) -> Bool {
        keys.allSatisfy { obj[$0] == nil || obj[$0] is NSNull || obj[$0] is String }
    }

    /// A valid final object need not have a newline. Only an unfinished
    /// last record may be retried after append. Older logs can contain literal
    /// diagnostic lines interleaved with events; these have no JSON envelope.
    func decode(_ bytes: Data, final: Bool = false) throws -> Object? {
        guard !bytes.isEmpty else { return nil }
        guard let row = (try? JSONSerialization.jsonObject(with: bytes)) as? Object else {
            if final { return nil }
            if case .grokWindow = self { throw Failure.incompatible }
            if bytes.contains(123) && bytes.contains(34) { throw Failure.incompatible }
            return nil
        }
        if case .trae = self, row.isEmpty { return nil }
        for field in ["schemaVersion", "schema_version"] where row[field] != nil {
            guard Self.number(row[field]) == 1 else { throw Failure.incompatible }
        }
        switch self {
        case .antigravity:
            guard Self.text(row["type"]) != nil,
                row["created_at"] != nil || row["timestamp"] != nil,
                Self.strings(row, ["content", "turn_id", "parent_id"]),
                ["is_subagent", "archived"].allSatisfy({ row[$0] == nil || Self.flag(row[$0]) }),
                row["status"] == nil || row["status"] is String || Self.number(row["status"]) != nil,
                row["step_index"] == nil || Self.number(row["step_index"]) != nil,
                row["tool_calls"] == nil || row["tool_calls"] is [Any]
            else { throw Failure.incompatible }
        case .kimi:
            guard Self.strings(row, ["agentId", "type"]) else { throw Failure.incompatible }
            if let agent = row["agentId"] as? String, agent != "main" { return nil }
            let event: Object
            if row["type"] as? String == "context.append_loop_event" {
                guard let loop = row["event"] as? Object else { throw Failure.incompatible }
                event = loop
            } else if row["type"] == nil {
                guard let message = row["message"] as? Object else { throw Failure.incompatible }
                event = message
            } else {
                event = row
            }
            guard let kind = Self.text(event["type"]), Self.strings(event, ["agentId"]),
                event["payload"] == nil || event["payload"] is Object
            else { throw Failure.incompatible }
            if let agent = event["agentId"] as? String, agent != "main" { return nil }
            let payload = event["payload"] as? Object ?? event
            if ["interaction.request", "interaction.resolved"].contains(kind) {
                guard
                    Self.text(
                        payload["id"] ?? payload["request_id"] ?? payload["requestId"]
                            ?? (payload["request"] as? Object)?["id"]) != nil
                else { throw Failure.incompatible }
            }
            if ["content.part", "ContentPart", "TextPart"].contains(kind) {
                let part = payload["part"] as? Object ?? payload
                guard payload["part"] == nil || payload["part"] is Object,
                    part["type"] is String || kind == "TextPart",
                    !(part["type"] as? String == "text" || kind == "TextPart") || part["text"] is String
                else { throw Failure.incompatible }
            }
        case .miniMax:
            // A journal can contain separate runtime metadata records.
            if row["source"] as? String == "subagent-lifecycle" { return nil }
            guard let message = row["message"] as? Object,
                let role = Self.text(message["role"]), Self.positiveTime(message["timestamp"]),
                Self.strings(row, ["turn_id"]), Self.strings(message, ["stopReason"])
            else { throw Failure.incompatible }
            guard ["user", "assistant", "toolResult"].contains(role) else { throw Failure.incompatible }
            if ["user", "assistant"].contains(role), let content = message["content"] {
                guard content is String || content is [Object] else { throw Failure.incompatible }
                for block in content as? [Object] ?? [] where block["type"] as? String == "text" {
                    guard block["text"] is String else { throw Failure.incompatible }
                }
            }
        case .grokWindow:
            if row["type"] as? String == "turn_ended" {
                guard row["role"] == nil, Self.text(row["status"]) != nil else { throw Failure.incompatible }
            } else {
                guard let role = row["role"] as? String, ["user", "assistant", "tool", "system"].contains(role),
                      let message = row["message"] as? Object, let content = message["content"] as? [Object]
                else { throw Failure.incompatible }
                for part in content {
                    guard let type = Self.text(part["type"]), type != "text" || part["text"] is String else {
                        throw Failure.incompatible
                    }
                }
            }
        case .grokActivity:
            guard row["msg"] as? String == "shell.turn.inference_done" else { return nil }
            guard Self.text(row["sid"]) != nil, row["ctx"] is Object, row["ts"] != nil else {
                throw Failure.incompatible
            }
        case .grok:
            guard let method = Self.text(row["method"]) else { throw Failure.incompatible }
            guard ["session/update", "_x.ai/session/update"].contains(method) else { return nil }
            guard let p = row["params"] as? Object, Self.text(p["sessionId"]) != nil,
                let update = p["update"] as? Object, Self.text(update["sessionUpdate"]) != nil,
                let meta = p["_meta"] as? Object, Self.positiveTime(meta["agentTimestampMs"])
            else { throw Failure.incompatible }
        case .workBuddy(let id):
            guard let kind = Self.text(row["type"]) else { throw Failure.incompatible }
            guard ["message", "function_call", "function_call_result"].contains(kind) else { return nil }
            if kind != "message", row["sessionId"] == nil { return nil }
            guard let owner = Self.text(row["sessionId"]) else { throw Failure.incompatible }
            // A foreign envelope cannot be used as evidence for this task.
            guard owner == id else { return nil }
            guard let time = Self.number(row["timestamp"]), WorkBuddyAdapter.timestamp(time) != nil,
                row["providerData"] == nil || row["providerData"] is Object,
                Self.strings(row, ["role", "status", "callId"]),
                row["isMeta"] == nil || Self.flag(row["isMeta"])
            else { throw Failure.incompatible }
            if let provider = row["providerData"] as? Object {
                guard Self.strings(provider, ["conversationRequestId"]) else { throw Failure.incompatible }
            }
            if kind == "message" {
                guard let role = Self.text(row["role"]) else { throw Failure.incompatible }
                guard ["user", "assistant"].contains(role) else { return nil }
                if role == "assistant" {
                    guard let status = Self.text(row["status"]),
                        [
                            "completed", "in_progress", "streaming", "incomplete", "failed", "cancelled", "canceled",
                            "error",
                        ].contains(status)
                    else { throw Failure.incompatible }
                }
                guard let blocks = row["content"] as? [Object] else { throw Failure.incompatible }
                for block in blocks {
                    guard let kind = Self.text(block["type"]) else { throw Failure.incompatible }
                    if ["output_text", "input_text"].contains(kind), !(block["text"] is String) {
                        throw Failure.incompatible
                    }
                }
            }
        case .trae:
            guard Self.strings(row, ["source", "hook_event_name", "session_id", "sessionId", "native_session_id"]),
                row["data"] == nil || row["data"] is Object,
                row["payload"] == nil || row["payload"] is Object
            else { throw Failure.incompatible }
            let payload = row["data"] as? Object ?? row["payload"] as? Object ?? [:]
            let merged = row.merging(payload) { _, new in new }
            guard ["session_id", "sessionId", "native_session_id"].contains(where: { Self.text(merged[$0]) != nil }),
                let event = ["hook_event_name", "event", "type", "kind"].compactMap({ Self.text(merged[$0]) }).first,
                Self.strings(
                    merged,
                    [
                        "turn_id", "turnId", "request_id", "requestId", "tool_use_id", "toolUseId",
                        "hook_event_name", "notification_type", "notificationType", "session_id", "sessionId",
                        "native_session_id",
                    ])
            else { throw Failure.incompatible }
            if event == "Notification" {
                guard let notice = Self.text(merged["notification_type"] ?? merged["notificationType"]),
                    [
                        "permission_prompt", "ask_user_question", "document_review", "browser_interaction",
                        "idle_prompt",
                        "agent_needs_input", "question", "elicitation_dialog", "input_required",
                    ].contains(notice)
                else { throw Failure.incompatible }
            }
            if ["session.request.opened", "session.request.closed"].contains(event) {
                guard Self.text(merged["request_id"] ?? merged["requestId"]) != nil else { throw Failure.incompatible }
            }
        }
        return row
    }
}
