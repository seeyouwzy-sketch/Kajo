import Darwin
import Foundation

// An advisory wake-up, never a source of authority for a state transition.
// Distributed notifications carry no paths, session IDs, questions or tool arguments.
final class CodexHook {
    static let events = ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt"]

    // Codex can submit its own housekeeping through the same hook as a user.
    // Match the envelope only at the start, never a quotation in ordinary text.
    static func generatedRequest(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            .hasPrefix("This is an app-generated request for ")
    }

    static func internalEvent(_ body: [String: Any]) -> Bool {
        if ["ephemeral", "is_ephemeral", "is_internal", "is_meta"].contains(where: { body[$0] as? Bool == true }) {
            return true
        }
        for key in ["thread_source", "threadSource"] {
            if let source = body[key], !(source is NSNull),
               !CodexSessionAdmission.userCreated(source as? String) { return true }
        }
        guard body["hook_event_name"] as? String == "UserPromptSubmit" else { return false }
        let prompt = body["prompt"] as? String
        return generatedRequest(prompt) || generatedRequest(CardContent.request(prompt))
    }
    private static var name: String { "local.kajo.codex.refresh.\(getuid())" }
    private var tokens = [NSObjectProtocol]()
    private var scheduled = false

    static func receive(_ data: Data, signal: (() -> Void)? = nil) -> Bool {
        guard data.count <= 1 << 20,
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let event = body["hook_event_name"] as? String, events.contains(event),
            let id = body["session_id"] as? String, UUID(uuidString: id) != nil
        else { return false }
        if let signal {
            signal()
        } else {
            let eventName = event == "SessionStart" ? name + ".discover" : name
            DistributedNotificationCenter.default().postNotificationName(
                .init(eventName), object: nil, userInfo: nil, deliverImmediately: true)
        }
        return true
    }

    private var discover = false
    func observe(_ refresh: @escaping (Bool) -> Void) {
        guard tokens.isEmpty else { return }
        for name in [Self.name, Self.name + ".discover"] {
            let token = DistributedNotificationCenter.default().addObserver(
                forName: .init(name), object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.discover = self.discover || name.hasSuffix(".discover")
                guard !self.scheduled else { return }
                self.scheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self else { return }
                    self.scheduled = false
                    refresh(self.discover)
                    self.discover = false
                }
            }
            tokens.append(token)
        }
    }

    deinit { for token in tokens { DistributedNotificationCenter.default().removeObserver(token) } }
}
