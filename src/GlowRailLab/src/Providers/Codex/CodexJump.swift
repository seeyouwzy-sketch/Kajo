import AppKit

enum JumpDestination: Equatable {
    case original
    case terminal(CodexTerminal)
    case desktop  // Explicitly chosen after an unsuccessful terminal jump.
}

extension MultiAgentAdapter {
    var codexJump: CodexJump? { (adapter(for: .codex) as? CodexAdapter)?.jump }

    func open(_ detail: LiveDetail, via destination: JumpDestination, completion: @escaping (JumpIssue?) -> Void) {
        if detail.provider == .codex, let codexJump {
            codexJump.open(detail, via: destination, completion: completion)
        } else if let source = adapter(for: detail.provider) {
            source.openVerified(detail, completion: completion)
        } else {
            completion(.unavailable)
        }
    }
}

// Each adapter uses its own home, including in isolated tests. Nothing here
// runs on a poll. A hover may resolve an identity but can never request TCC,
// activate an application or acknowledge a completion.
final class CodexJump {
    typealias Locate = (String) throws -> CodexTerminal
    typealias Action = (CodexTerminal) throws -> Void
    typealias Desktop = (URL, @escaping (JumpIssue?) -> Void) -> Void
    private let queue = DispatchQueue(label: "Kajo.CodexJump", qos: .userInitiated)
    private let lock = NSLock()
    private var latest = UUID()
    private var pendingPreview: DispatchWorkItem?
    private let locate: Locate
    private let authorize: Action
    private let focus: Action
    private let desktop: Desktop

    convenience init(home: URL) {
        self.init(locate: { try CodexTerminal.locate(id: $0, home: home) },
                  authorize: TerminalFocus.authorize, focus: TerminalFocus.focus) { url, finish in
            guard let app = codexHandler(url) else { finish(.missingDesktop); return }
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { opened, error in
                DispatchQueue.main.async {
                    finish(error == nil && opened?.bundleIdentifier == "com.openai.codex" ? nil : .desktopRejected)
                }
            }
        }
    }

    init(locate: @escaping Locate, authorize: @escaping Action, focus: @escaping Action, desktop: @escaping Desktop) {
        self.locate = locate
        self.authorize = authorize
        self.focus = focus
        self.desktop = desktop
    }

    func preview(_ id: String, completion: @escaping (CodexTerminal?) -> Void) {
        let work = DispatchWorkItem { [locate] in
            let target = try? locate(id)
            DispatchQueue.main.async { completion(target) }
        }
        lock.withLock {
            pendingPreview?.cancel()
            pendingPreview = work
        }
        queue.async(execute: work)
    }

    func open(_ detail: LiveDetail, via destination: JumpDestination, completion: @escaping (JumpIssue?) -> Void) {
        guard detail.provider == .codex, let url = codexLink(detail.nativeID) else {
            completion(.invalidID); return
        }
        let request = UUID()
        lock.withLock {
            pendingPreview?.cancel()
            pendingPreview = nil
            latest = request
        }
        if detail.client == .desktop || destination == .desktop {
            desktop(url, completion)
            return
        }
        queue.async { [self] in
            let issue: JumpIssue?
            do {
                try returnToTerminal(detail.nativeID, via: destination, request: request)
                issue = nil
            } catch {
                issue = error as? JumpIssue ?? .unverified
            }
            DispatchQueue.main.async { [self] in
                completion(lock.withLock { latest == request } ? issue : .superseded)
            }
        }
    }

    private func returnToTerminal(_ id: String, via destination: JumpDestination, request: UUID) throws {
        func checkRequest() throws {
            if lock.withLock({ latest != request }) { throw JumpIssue.superseded }
        }
        try checkRequest()
        let target = try locate(id)
        if case .terminal(let shown) = destination, shown != target { throw JumpIssue.stale }
        try checkRequest()
        try authorize(target)
        // A user can switch threads or quit the TUI while the permission
        // prompt is open. A previously correct TTY is not a navigation grant.
        try checkRequest()
        guard try locate(id) == target else { throw JumpIssue.stale }
        try checkRequest()
        try focus(target)
    }
}
