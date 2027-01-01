import AppKit

// All effects are injected. --offline never contacts a server, reads real
// process metadata, activates a terminal or asks for Automation permission.
func verifyCodexJumps(_ check: (Bool, String) -> Void) {
    let id = UUID().uuidString, other = UUID().uuidString
    let endpoint = "http://127.0.0.1:32001"
    var loaded = [id, other], state = "connected", samePort = false, child = false
    var cursor: Any = NSNull()
    func request(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        switch method {
        case "thread/loaded/list": return ["data": loaded, "nextCursor": cursor]
        case "mcpServerStatus/list":
            check(params["serverName"] as? String == "codex_tui", "only query the TUI client")
            let isTarget = params["threadId"] as? String == id
            return ["data": [["name": "codex_tui", "runtimeStatus": state,
                              "httpOrigin": isTarget || samePort ? endpoint : "http://127.0.0.1:32002"]]]
        case "thread/read":
            check(params["includeTurns"] as? Bool == false, "no terminal lookup reads conversation history")
            return ["thread": ["id": other, "parentThreadId": child ? id as Any : NSNull()]]
        default: check(false, "unexpected RPC in terminal lookup"); throw JumpIssue.unverified
        }
    }
    func fails(_ expected: JumpIssue, _ block: () throws -> Void) -> Bool {
        do { try block(); return false } catch { return error as? JumpIssue == expected }
    }
    func resolve() throws -> String { try CodexTUI.origin(for: id, request: request) }
    check((try? resolve()) == endpoint, "distinct terminal clients resolve by session ID")
    samePort = true
    check(fails(.ambiguous) { _ = try resolve() }, "one TUI with multiple roots is ambiguous")
    child = true
    check((try? resolve()) == endpoint, "a child agent does not compete for its parent's terminal")
    state = "failed"
    check(fails(.disconnected) { _ = try resolve() }, "disconnected origin is not a live binding")
    loaded = [other]
    check(fails(.notRunning) { _ = try resolve() }, "closed thread")
    cursor = "next"
    check(fails(.unverified) { _ = try resolve() }, "incomplete inventory")
    check(CodexTerminal.validTTY("/dev/ttys005") &&
          !["ttys005","/dev/tty","/dev/ttys12\n","/dev/ttys1;exit","/dev/../ttys1"].contains(where: CodexTerminal.validTTY),
          "only full terminal device paths are accepted")
    check(fails(.focusMismatch) { try TerminalFocus.verify("ok", frontmost: false, stillCurrent: true) } &&
          fails(.focusMismatch) { try TerminalFocus.verify("ok", frontmost: true, stillCurrent: false) } &&
          fails(.focusMismatch) { try TerminalFocus.verify("mismatch", frontmost: true, stillCurrent: true) } &&
          fails(.missingPane) { try TerminalFocus.verify("missing", frontmost: true, stillCurrent: true) } &&
          fails(.permission) { try TerminalFocus.verify("permission", frontmost: false, stillCurrent: true) },
          "successful dispatch alone cannot confirm focus")

    func target(_ birth: UInt64) -> CodexTerminal {
        var bsd = proc_bsdinfo()
        bsd.pbi_pid = 42
        bsd.pbi_start_tvusec = birth
        let instance = CodexTerminal.ProcessID(bsd)
        return CodexTerminal(process: instance, tty: "/dev/ttys005", host: .iterm, app: instance, origin: endpoint)
    }
    let original = target(1), reused = target(2)
    var selected = original, changeOnPermission = false, denied = false
    var authorizations = 0, activations = 0, links = [URL]()
    let jump = CodexJump(locate: { _ in selected }, authorize: { _ in
        authorizations += 1
        if denied { throw JumpIssue.permission }
        if changeOnPermission { selected = reused }
    }, focus: { _ in activations += 1 }, desktop: { url, done in links.append(url); done(nil) })
    let adapter = MultiAgentAdapter(adapters: [CodexAdapter(home: URL(fileURLWithPath: "/fixture"), jump: jump)])
    let now = Date()
    func session(_ client: AgentClient, _ phase: AgentPhase, turn: String = "t") -> AgentSession {
        AgentSession(provider: .codex, id: id, client: client, title: "fixture", cwd: "/same",
                     turnID: turn, phase: phase, message: "fixture", read: .unknown, started: now, updated: now)
    }
    let tracker = LocalCompletionTracker()
    _ = tracker.reconcile([session(.cli, .running)])
    let done = session(.cli, .completed)
    let cli = tracker.reconcile([done])[0].row(now: now)
    let desktop = session(.desktop, .completed).row(now: now)
    func waitFor(_ condition: () -> Bool) {
        let stop = Date().addingTimeInterval(2)
        while !condition(), Date() < stop { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        check(condition(), "navigation completed within deadline")
    }
    var preview: CodexTerminal?
    jump.preview(id) { preview = $0 }
    waitFor { preview != nil }
    check(preview == original && authorizations == 0 && activations == 0 && links.isEmpty,
          "hover never requests permission or changes focus")
    func open(_ row: Row, _ destination: JumpDestination) -> JumpIssue? {
        var finished = false, failure: JumpIssue?
        adapter.open(row.live!, via: destination) { issue in
            if issue == nil { tracker.acknowledge(row.live!) }
            failure = issue
            finished = true
        }
        waitFor { finished }
        return failure
    }
    denied = true
    check(open(cli, .original) == .permission && tracker.reconcile([done])[0].read == .unread,
          "failed jump keeps a local unread")
    denied = false
    changeOnPermission = true
    check(open(cli, .terminal(original)) == .stale && open(cli, .terminal(original)) == .stale &&
          activations == 0 && links.isEmpty, "PID/TTY reuse during authorization or after hover cannot redirect")
    changeOnPermission = false
    selected = original
    check(open(cli, .original) == nil && activations == 1 && links.isEmpty &&
          tracker.reconcile([done])[0].read == .read, "verified CLI focus acknowledges just the local completion")
    check(open(cli, .desktop) == nil && open(desktop, .original) == nil &&
          links == [codexLink(id)!, codexLink(id)!] && activations == 1, "desktop is an explicit fallback only")
    let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    var attempts = 0, focused = 0, replies = [JumpIssue?]()
    let rapid = CodexJump(locate: { _ in original }, authorize: { _ in
        attempts += 1
        if attempts == 1 {
            started.signal()
            _ = release.wait(timeout: .now() + 2)
        }
    }, focus: { _ in focused += 1 }, desktop: { _, reply in reply(.desktopRejected) })
    rapid.open(cli.live!, via: .original) { replies.append($0) }
    check(started.wait(timeout: .now() + 1) == .success, "first click reached authorization")
    rapid.open(cli.live!, via: .original) { replies.append($0) }
    release.signal()
    waitFor { replies.count == 2 }
    check(focused == 1 && replies == [.superseded, nil], "old clicks cannot move focus after a new click")
    let otherAgent = AgentSession(provider:.kimi, id:id, client:.cli, title:"test", cwd:"", turnID:"t",
                                  phase:.running, message:"", read:.unknown, started:now, updated:now).row(now:now)
    for pose in [DeckPose(0,anchor:250), DeckPose(1,anchor:250,onLeft:true)] {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x:pose.frame.minX + pose.scale*x, y:pose.frame.minY + pose.scale*y)
        }
        guard let cliIcon = CodexJumpIcon(cli,pose:pose,clip:pose.frame),
              let appIcon = CodexJumpIcon(desktop,pose:pose,clip:pose.frame) else {
            check(false,"missing Codex icon targets"); return
        }
        check(cliIcon.contains(point(34,31)) && cliIcon.contains(point(50,39)) &&
              appIcon.contains(point(34,31)) && !appIcon.contains(point(50,39)) &&
              !cliIcon.contains(point(50,23)) && !cliIcon.contains(point(61,31)) &&
              !cliIcon.contains(point(110,68)) && !cliIcon.contains(point(375,100)),
              "only the scaled icon and CLI badge own a tooltip")
        check(CodexJumpIcon(otherAgent,pose:pose,clip:pose.frame) == nil &&
              CodexJumpIcon(cli,pose:pose,clip:pose.frame.insetBy(dx:0,dy:pose.frame.height/2)) == nil,
              "other agents and clipped icons have no jump tooltip")
        check(cliIcon.hint(target:original,checked:true) == "点击返回 iTerm2 原分屏" &&
              cliIcon.hint(target:nil,checked:true).contains("点击重试") &&
              appIcon.hint(target:nil,checked:false).contains("桌面端"),"human-readable targets without device paths")
    }
    let long = AgentSession(provider:.codex, id:id, client:.cli, title:"test", cwd:"", turnID:"t",
                            phase:.running, message:String(repeating:"long reply ", count:80), read:.unknown,
                            started:now, updated:now).row(now:now)
    let layout = PreviewLayout(long,liveMode:true)
    let rendering = RunningReply(long,layout:layout,pose:DeckPose(0,anchor:250),dark:false)
    check(rendering.lines.count == 5 && rendering.lastWidth == PreviewLayout.right-PreviewLayout.left-14
          - layout.stampWidth, "jump hints reserve no space in the reply")
    print("PASS Codex terminal identity, failed focus, explicit desktop fallback, hover and read isolation")
}
