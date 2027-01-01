import Foundation

func verifyACPIndex(_ check: (Bool, String) -> Void) {
    typealias Obj = ACPIndex.Object
    let capabilities: Obj = ["protocolVersion": 1, "agentCapabilities": ["sessionCapabilities": ["list": Obj()]]]
    let today = Date(timeIntervalSinceNow: -30)
    let stamp = ISO8601DateFormatter().string(from: today)
    let first: Obj = ["sessionId": "one", "cwd": "/fixture/a", "updatedAt": stamp, "title": "Official", "future": true]
    let second: Obj = ["sessionId": "two", "cwd": "/fixture/b", "updatedAt": stamp, "title": "Elsewhere"]
    do {
        var calls = [String]()
        let result = try ACPIndex.read { method, args in
            calls.append(method)
            if method == "initialize" { return capabilities }
            guard method == "session/list" else { throw ACPIndex.Failure.unsupported }
            return args["cursor"] == nil ? ["sessions": [first], "nextCursor": "two"] : ["sessions": [second]]
        }
        check(
            calls == ["initialize", "session/list", "session/list"] && result.count == 2,
            "ACP only negotiates and lists")
        func row(_ id: String, _ client: AgentClient, _ cwd: String = "/fixture/a") -> AgentSession {
            AgentSession(
                provider: .antigravity, id: id, client: client, title: "Native", cwd: cwd, turnID: "turn",
                phase: .running,
                message: "visible", read: .unread, started: today, updated: today)
        }
        var sessions = [row("one", .cli), row("one", .desktop), row("two", .cli)]
        ACPIndex.merge(result, into: &sessions)
        check(
            sessions.map(\.title) == ["Official", "Native", "Native"]
                && sessions.allSatisfy { $0.message == "visible" && $0.read == .unread && $0.phase == .running },
            "ACP honors ownership, cwd, status, body and receipt")
        var attempted = false
        do {
            _ = try ACPIndex.read { method, _ in
                if method != "initialize" { attempted = true }
                return ["protocolVersion": 1, "agentCapabilities": ["sessionCapabilities": ["load": Obj()]]]
            }
            check(false, "unsupported ACP silently accepted")
        } catch ACPIndex.Failure.unsupported { check(!attempted, "no session/list without advertised capability") }
        for malformed: Obj in [
            ["sessions": [first, first]], ["sessions": [["sessionId": "one"]]], ["sessions": false],
            ["sessions": [], "nextCursor": "loop"], ["sessions": [["sessionId": "two", "cwd": 4]]],
        ] {
            do {
                _ = try ACPIndex.read { name, _ in name == "initialize" ? capabilities : malformed }
                check(false, "invalid ACP page or cyclic cursor accepted")
            } catch ACPIndex.Failure.incompatible {}
        }
        print(
            "PASS ACP negotiation, read-only method allowlist, pagination, malformed pages, CLI identity and visible fields"
        )
    } catch { check(false, "ACP fixture failed") }
}
