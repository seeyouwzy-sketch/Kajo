import Darwin
import Foundation

// Only locally visible fields cross the owner-only FIFO. Do not put these in
// HookPulse's normal Codable representation, notifications or receipt files.
struct HookContent: Codable {
  let session: String
  let turn: String?
  let client: AgentClient?
  let prompt: String?
  let reply: String?
  let title: String?
  let cwd: String?
  let activity: AgentActivity?
  let starts: Bool
  let phase: AgentPhase?

  init?(_ pulse: HookPulse, _ body: [String: Any]) {
    guard let provider = pulse.provider else { return nil }
    let source = pulse.source
    let event = pulse.event
    let window = source == "grok-window"
    let idKey =
      window
      ? "conversation_id"
      : source == "agy"
        ? "conversationId" : source == "grok" || event.contains(".") ? "sessionId" : "session_id"
    guard let raw = body[idKey] as? String, TraeEdition.validID(raw), raw != ".", raw != "..",
      body["parent_session_id"] == nil, body["parentSessionId"] == nil,
      body["subagent_id"] == nil, body["parent_agent_id"] == nil,
      body["is_subagent"] as? Bool != true, body["isSubagent"] as? Bool != true,
      body["is_internal"] as? Bool != true, body["is_meta"] as? Bool != true,
      body["archived"] as? Bool != true, body["hidden"] as? Bool != true,
      body["private"] as? Bool != true
    else { return nil }
    if let visibility = body["visibility"] as? String,
      ["hidden", "internal", "private"].contains(visibility.lowercased())
    {
      return nil
    }
    if let agent = body["agent_id"], !(agent is NSNull), agent as? String != "main" { return nil }
    if provider == .codex && UUID(uuidString: raw) == nil { return nil }
    if provider == .minimax && !MiniMaxAdapter.validID(raw) { return nil }
    if provider == .workbuddy, let tags = body["conversationTags"] as? [String: Any],
      ["wbQuickAsk", "wbHomeTaskPrewarm", "wbBtwParent"].contains(where: { tags[$0] != nil })
    {
      return nil
    }
    session = window ? GrokWindow.key(raw) : provider == .trae ? source + ":" + raw : raw
    let keys =
      window || source == "workbuddy"
      ? ["generation_id"] : source == "grok" ? ["promptId", "prompt_id"] : ["turn_id", "turnId"]
    turn =
      keys.compactMap { key -> String? in
        if let id = body[key] as? String { return id }
        return (body[key] as? NSNumber)?.stringValue
      }.first
    var route = pulse.client
    if source == "agy", let path = body["transcriptPath"] as? String {
      // Classify only. Never open a hook-provided path.
      route = path.contains("/antigravity-cli/brain/") ? .cli : .desktop
    }
    if provider == .trae { route = .desktop }
    if provider == .codex && ["cli", "codex-tui"].contains(body["client_type"] as? String ?? "") {
      route = .cli
    }
    client = route
    var begins = ["UserPromptSubmit", "beforeSubmitPrompt", "turn.start", "TurnStarted"].contains(
      event)
    var state = pulse.phase
    var question: String?
    var answer: String?
    if begins {
      question = provider == .kimi ? KimiWire.words(body["prompt"]) : body["prompt"] as? String
    }
    if event == "turn.start" {
      question = (body["prompt"] as? [String: Any])?["text"] as? String ?? question
    }
    if source == "agy" {
      question = body["lastUserInput"] as? String
      if event == "PreInvocation" {
        begins = AgentLogFormat.number(body["invocationNum"]) == 0 || body["invocationNum"] == nil
        state = .running
      }
      if event == "Stop" {
        guard AgentLogFormat.flag(body["fullyIdle"]), body["fullyIdle"] as? Bool == true else {
          return nil
        }
        switch body["terminationReason"] as? String {
        case "NO_TOOL_CALL", "TERMINAL_STEP_TYPE", "TERMINAL_CUSTOM_HOOK", "INJECTED_RESPONSE":
          state = .completed
        case "ERROR", "MAX_TOKEN_BUDGET_EXCEEDED", "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS":
          state = .failed
        case "USER_CANCELED": state = .interrupted
        default: return nil
        }
      }
    } else if event == "Stop" {
      answer =
        (source == "kimi" ? body["response_text"] : body["last_assistant_message"]) as? String
      if source == "grok" { answer = answer ?? body["lastAssistantMessage"] as? String }
      switch (body["status"] ?? body["stop_reason"] ?? body["finish_reason"]) as? String {
      case "failed", "error", "failure": state = .failed
      case "aborted", "cancelled", "canceled", "interrupted", "user_interrupt": state = .interrupted
      default: state = body["is_error"] as? Bool == true ? .failed : .completed
      }
    } else if event == "afterAgentResponse" {
      answer = body["text"] as? String
    } else if event == "Notification" {
      switch (body["notification_type"] ?? body["notificationType"]) as? String {
      case "idle_prompt" where source == "trae-cn": state = .completed
      case "ask_user_question", "elicitation_dialog", "document_review", "browser_interaction",
        "agent_needs_input":
        state = .question
      default: break
      }
    }
    if event == "PermissionRequest", body["tool_name"] as? String == "AskUserQuestion" {
      state = .question
    }
    if event == "PostToolUseFailure", body["is_interrupt"] as? Bool == true { state = .interrupted }
    if provider == .trae, event == "Stop" { answer = answer ?? body["message"] as? String }
    if event == "SessionStart" || event == "UserPromptQueued" { return nil }
    if event == "StopCancelled" {
      switch body["reason"] as? String {
      case "user_interrupt", "interrupted", "user_cancelled": state = .interrupted
      case "max_turns", "no_progress": state = .failed
      default: state = .unknown
      }
    }
    // Closing an idle Kimi Code session (or archiving it) is not a turn interruption.
    if provider == .kimi {
      if event == "SessionEnd" || (event == "UserPromptSubmit" && body["is_steer"] as? Bool == true) { return nil }
      // StopFailure from 1.9 has no turn_id. Wake the wire reader without
      // applying a delayed failure to a different active turn.
      if event == "StopFailure" && turn == nil { return nil }
    }
    if event == "SessionEnd" { state = .interrupted }
    guard begins || state != nil || answer != nil else { return nil }
    starts = begins
    phase = state
    let visible = CardContent.request(question)
    prompt = visible.isEmpty ? nil : visible
    let text = sanitizeVisibleText(answer ?? "")
    if provider == .kimi {
      // Keep the same end of the reply as Wire. A byte-truncated prefix can
      // split a Chinese character and prevent the full turn from matching.
      var tail = text.suffix(4000)
      while tail.utf8.count > 16384 { tail = tail.dropFirst() }
      reply = tail.isEmpty ? nil : String(tail)
    } else {
      reply = text.isEmpty ? nil : String(decoding: text.utf8.prefix(16384), as: UTF8.self)
    }
    let label = provider == .kimi ? body["session_title"] : body["title"]
    title = CardContent.name(label as? String).map { String($0.prefix(160)) }
    cwd = GrokData.directory(body["cwd"])
    activity =
      ["PostToolUse", "PostToolUseFailure", "tool.result"].contains(event)
      ? AgentActivity.tool(body["tool_name"] as? String) : nil
  }
}

// Darwin guarantees atomic FIFO writes only through PIPE_BUF. Split larger
// envelopes into numbered frames. Interleaved senders cannot join each other's
// messages, and a killed writer leaves no usable partial text.
struct HookDelivery: Codable {
  let pulse: HookPulse
  let content: HookContent
  private static let size = 448
  private static let limit = 98304
  static func send(_ pulse: HookPulse, to fd: Int32) -> Bool {
    func write(_ bytes: Data) -> Bool {
      let end = DispatchTime.now() + .milliseconds(120)
      repeat {
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, bytes.count) }
        if n == bytes.count { return true }
        guard n < 0 && (errno == EAGAIN || errno == EINTR) else { return false }
        usleep(1000)
      } while DispatchTime.now() < end
      return false
    }
    guard let content = pulse.content else {
      guard var data = try? JSONEncoder().encode(pulse), data.count < 512 else { return false }
      data.append(10)
      return write(data)
    }
    guard let bytes = try? JSONEncoder().encode(Self(pulse: pulse, content: content)),
      bytes.count <= limit
    else { return false }
    let id = UUID().uuidString
    let end = DispatchTime.now() + .milliseconds(250)
    for i in stride(from: 0, to: bytes.count, by: size) {
      let last = min(bytes.count, i + size)
      var frame = Data("@\(id):\(i/size):\(last == bytes.count ? 1 : 0):".utf8)
      frame.append(bytes[i..<last])
      frame.append(10)
      guard DispatchTime.now() < end, write(frame) else { return false }
    }
    return true
  }

  struct Reader {
    private var pending = [UUID: (at: Date, bytes: Data)]()
    mutating func read(_ line: Data, now: Date) -> HookPulse? {
      if line.first != 64 { return try? JSONDecoder().decode(HookPulse.self, from: line) }
      let parts = line.dropFirst().split(
        separator: 58, maxSplits: 3, omittingEmptySubsequences: false)
      guard parts.count == 4, let id = UUID(uuidString: String(decoding: parts[0], as: UTF8.self)),
        let index = Int(String(decoding: parts[1], as: UTF8.self)), (0...220).contains(index),
        parts[2].count == 1, parts[3].count <= size
      else { return nil }
      if index == 0 { pending = pending.filter { now.timeIntervalSince($0.value.at) < 2 } }
      var item = pending.removeValue(forKey: id) ?? (at: now, bytes: Data())
      guard item.bytes.count == index * size, now.timeIntervalSince(item.at) < 2,
        item.bytes.count + parts[3].count <= limit
      else { return nil }
      item.bytes.append(parts[3])
      if parts[2].first == 48 {
        if pending.count < 32 && parts[3].count == size { pending[id] = item }
        return nil
      }
      guard parts[2].first == 49,
        let packet = try? JSONDecoder().decode(HookDelivery.self, from: item.bytes),
        TraeEdition.validID(packet.content.session)
      else { return nil }
      var pulse = packet.pulse
      pulse.content = packet.content
      return pulse
    }
  }
}
