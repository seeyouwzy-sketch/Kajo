import CryptoKit
import Darwin
import Foundation

// The wake-up is metadata only. Visible fields travel in a separate, bounded
// local envelope and are never written to receipt files or notifications.
struct HookPulse: Codable {
    let source: String
    let event: String
    let identity: String?
    let request: String?
    let phase: AgentPhase?
    let client: AgentClient?
    let at: Date
    // The native desktop index lists the conversation but omits generation IDs.
    var conversation: String? = nil
    // A background turn sends only its scope, never its prompt or result.
    var ignoredCodexSession: String? = nil

    var content: HookContent? = nil
    private enum CodingKeys: String, CodingKey {
        case source, event, identity, request, phase, client, at, conversation, ignoredCodexSession
    }

    static func key(_ provider: AgentProvider, _ session: String, _ turn: String) -> String {
        digest(provider.rawValue + "\0" + session + "\0" + turn)
    }

    static func digest(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    var provider: AgentProvider? { ProviderHook.provider(source) }
}

enum ProviderHook {
    static func provider(_ source: String) -> AgentProvider? {
        if source == "minimax" { return .minimax }
        if source == "workbuddy" { return .workbuddy }
        return ManagedConfigKind.allCases.first { $0.hookName == source }?.provider
    }

    static func events(_ source: String) -> [String] {
        if source == "minimax" { return KajoPluginExport.miniMaxEvents + KajoPluginExport.desktopEvents }
        if source == "workbuddy" { return KajoPluginExport.workBuddyEvents }
        return ManagedConfigKind.allCases.first { $0.hookName == source }?.events ?? []
    }

    private static func id(_ raw: Any?) -> String? {
        if let string = raw as? String, (1...512).contains(string.utf8.count),
            string.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
        {
            return string
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let i = number as? Int64, i >= 0
        {
            return String(i)
        }
        return nil
    }

    static func decode(_ name: String, data: Data, now: Date) -> HookPulse? {
        guard let provider = provider(name), !data.isEmpty, data.count <= 1 << 20,
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        guard var pulse = signal(name, provider: provider, body: body, data: data, now: now) else {return nil}
        if provider == .codex, let session = body["session_id"] as? String,
           UUID(uuidString: session) != nil, CodexHook.internalEvent(body) {
            pulse.ignoredCodexSession = HookPulse.digest(session)
            return pulse
        }
        pulse.content = HookContent(pulse,body)
        return pulse
    }

    private static func signal(_ name: String, provider: AgentProvider, body:[String:Any], data:Data, now:Date) -> HookPulse? {
        let supported = events(name)
        var event = body["hook_event_name"] as? String
        if let alternate = body["hookEventName"] {
            guard let raw = alternate as? String else { return nil }
            let second =
                name == "grok"
                ? supported.first { value in
                    let snake = value.replacingOccurrences(
                        of: "([a-z])([A-Z])", with: "$1_$2", options: .regularExpression
                    ).lowercased()
                    return raw == snake || raw == value
                } : raw
            guard let second, event == nil || event == second else { return nil }
            event = second
        }
        guard let event, supported.contains(event),
            body["hook_event_name"] == nil || body["hook_event_name"] is String
        else { return nil }
        for version in ["schemaVersion", "schema_version"] where body[version] != nil {
            guard AgentLogFormat.number(body[version]) == 1 else { return nil }
        }
        if name == "grok-window" {
            guard let chat = body["conversation_id"] as? String, UUID(uuidString: chat) != nil,
                  let generation = body["generation_id"] as? String, id(generation) != nil,
                  body["subagent_id"] == nil, body["subagent_type"] == nil, body["subagentType"] == nil,
                  body["session_id"] == nil || body["session_id"] as? String == chat
            else { return nil }
            let phase: AgentPhase?
            switch event {
            case "beforeSubmitPrompt": phase = .running
            case "afterAgentResponse": phase = nil
            case "stop":
                switch body["status"] as? String {
                case "completed": phase = .completed
                case "aborted": phase = .interrupted
                case "error": phase = .failed
                default: return nil
                }
            default: return nil
            }
            return HookPulse(source: name, event: event,
                identity: HookPulse.key(.grok, GrokWindow.key(chat), generation),
                request: nil, phase: phase, client: .desktop, at: now,
                conversation: HookPulse.digest(GrokWindow.key(chat)))
        }
        let sessionKey =
            name == "agy" ? "conversationId" : name == "grok" || event.contains(".") ? "sessionId" : "session_id"
        guard let session = body[sessionKey] as? String, id(session) != nil else { return nil }
        for key in ["session_id", "sessionId"] where body[key] != nil {
            guard body[key] as? String == session else { return nil }
        }
        if name == "agy" {
            guard UUID(uuidString: session) != nil else { return nil }
            if let parent = body["rootConversationId"], parent as? String != session { return nil }
        }
        if name == "workbuddy", UUID(uuidString: session) == nil { return nil }
        if name == "kimi" {
            guard KimiAdapter.validID(session),
                  body["agent_id"] == nil || body["agent_id"] as? String == "main",
                  body["session_kind"] == nil || body["session_kind"] as? String == "conversation",
                  body["client_type"] == nil || ["kimi_code_cli", "kimi_code_desktop"].contains(body["client_type"] as? String ?? ""),
                  body["origin_kind"] == nil || body["origin_kind"] as? String == "user"
            else { return nil }
        }
        if body["subagentType"] is String || body["subagent_type"] is String { return nil }
        if event.contains(".") && body["agentId"] != nil { return nil }
        if name == "trae" || name == "trae-cn" {
            guard (try? AgentLogFormat.trae.decode(data)) != nil else { return nil }
        }
        var turn: String?
        let keys =
            name == "grok"
            ? ["promptId", "prompt_id"] : name == "workbuddy" ? ["generation_id"] : ["turnId", "turn_id"]
        for key in keys {
            guard let raw = body[key], !(raw is NSNull) else { continue }
            guard let part = id(raw), turn == nil || turn == part else { return nil }
            turn = part
        }
        let legacyRequest = body["tool_use_id"] ?? body["toolCallId"] ?? body["request_id"]
        // Kimi Code pairs PermissionRequest/Result with id. tool_call_id identifies the tool, not its approval.
        let request = id(name == "kimi" ? body["id"] ?? legacyRequest ?? body["tool_call_id"] : legacyRequest).map(HookPulse.digest)
        var at = now
        if let raw = body["timestamp"] {
            if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                at = Date(timeIntervalSince1970: n.doubleValue / (n.doubleValue > 1e11 ? 1000 : 1))
            } else if let s = raw as? String,
                let parsed = try? Date(
                    s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: s.contains(".")))
            {
                at = parsed
            } else {
                return nil
            }
            guard (-5...120).contains(now.timeIntervalSince(at)) else { return nil }
        }
        let client: AgentClient?
        switch provider {
        case .grok: client = .cli
        case .minimax: client = event.contains(".") ? .desktop : .cli
        case .workbuddy: client = .desktop
        case .kimi:
            switch body["client_type"] as? String {
            case "kimi_code_desktop": client = .desktop
            case "kimi_code_cli": client = .cli
            default: client = nil
            }
        default: client = nil
        }
        var phase: AgentPhase?
        switch event {
        case "PermissionRequest": phase = .approval
        case "Notification":
            if (body["notification_type"] ?? body["notificationType"]) as? String == "permission_prompt" {
                phase = .approval
            }
        case "PermissionResult", "PermissionDenied", "PostToolUse", "PostToolUseFailure", "tool.result":
            phase = .running
        case "TurnStarted", "turn.start", "UserPromptSubmit": phase = .running
        case "StopFailure": phase = .failed
        case "Interrupt": phase = .interrupted
        case "turn.complete":
            switch body["status"] as? String {
            case "completed": phase = .completed
            case "aborted": phase = .interrupted
            case "error": phase = .failed
            default: return nil
            }
        case "Stop" where name == "agy":
            // PostInvocation and a Stop with work left are not a completion.
            if body["fullyIdle"] as? Bool == true {
                switch body["terminationReason"] as? String {
                case "ERROR": phase = .failed
                case "USER_CANCELED": phase = .interrupted
                default: break
                }
            }
        default: break  // Stop may continue, a notification alone is not a receipt.
        }
        if event.contains("."), turn == nil { return nil }
        return HookPulse(
            source: name, event: event, identity: turn.map { HookPulse.key(provider, session, $0) },
            request: request, phase: phase, client: client, at: at)
    }

    // Timestamp-only files in a private Kajo-owned directory let the configuration
    // UI distinguish installed rules from an actual signal. No event is persisted.
    private static func directory(_ root: URL, create: Bool) -> Int32 {
        let path = root.appendingPathComponent("hook-receipts").path
        if create {
            guard (try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)) != nil else {
                return -1
            }
            let parent = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard parent >= 0 else { return -1 }
            defer { close(parent) }
            guard mkdirat(parent, "hook-receipts", 0o700) == 0 || errno == EEXIST else { return -1 }
        }
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        var info = stat()
        guard fd >= 0 else { return -1 }
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    static func lastSeen(_ name: String, root: URL = ConfigPatchManager.defaultSupportRoot()) -> Date? {
        guard provider(name) != nil else { return nil }
        let dir = directory(root, create: false)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        var info = stat()
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_uid == getuid(),
            info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size == 0
        else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    static func stamp(_ name: String, root: URL = ConfigPatchManager.defaultSupportRoot()) {
        guard provider(name) != nil else { return }
        let dir = directory(root, create: true)
        guard dir >= 0 else { return }
        defer { close(dir) }
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_nlink == 1, info.st_size == 0
        else { return }
        _ = futimes(fd, nil)
    }

    private static let channel = "refresh.pipe"
    private static func pipe(_ root: URL, reader: Bool) -> Int32 {
        let dir = directory(root, create: reader)
        guard dir >= 0 else { return -1 }
        defer { close(dir) }
        if reader, mkfifoat(dir, channel, 0o600) != 0 && errno != EEXIST { return -1 }
        var info = stat()
        guard fstatat(dir, channel, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFIFO,
            info.st_nlink == 1, info.st_uid == getuid(), info.st_mode & 0o077 == 0
        else { return -1 }
        let fd = openat(dir, channel, (reader ? O_RDWR : O_WRONLY) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return -1 }
        var actual = stat()
        guard fstat(fd, &actual) == 0, actual.st_ino == info.st_ino, actual.st_dev == info.st_dev,
            actual.st_mode & S_IFMT == S_IFIFO
        else {
            close(fd)
            return -1
        }
        return fd
    }

    @discardableResult
    static func receive(_ name: String, data: Data, root: URL = ConfigPatchManager.defaultSupportRoot()) -> Bool {
        guard let pulse = decode(name, data: data, now: Date()) else { return false }
        return send(pulse, root: root)
    }

    static func send(_ pulse: HookPulse, root: URL) -> Bool {
        let fd = pipe(root, reader: false)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        return HookDelivery.send(pulse, to: fd)
    }

    static func observe(
        root: URL = ConfigPatchManager.defaultSupportRoot(), queue: DispatchQueue,
        accept: @escaping ([HookPulse]) -> Void
    ) -> DispatchSourceRead? {
        let fd = pipe(root, reader: true)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        var buffer = Data()
        var reader = HookDelivery.Reader()
        source.setEventHandler {
            var bytes = [UInt8](repeating: 0, count: 8192)
            var batch = [HookPulse]()
            for _ in 0..<8 {
                let n = Darwin.read(fd, &bytes, bytes.count)
                guard n > 0 else { break }
                buffer.append(contentsOf: bytes.prefix(n))
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[..<end]
                    defer { buffer.removeSubrange(...end) }
                    guard line.count < 512, let pulse = reader.read(line, now:Date()),
                        events(pulse.source).contains(pulse.event), abs(pulse.at.timeIntervalSinceNow) < 120
                    else { continue }
                    batch.append(pulse)
                }
                if buffer.count >= 512 { buffer.removeAll() }
            }
            for name in Set(batch.map(\.source)) { stamp(name, root: root) }
            if !batch.isEmpty { accept(batch) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }
}
