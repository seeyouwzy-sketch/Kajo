import Foundation

/// Test the boundary between ingestion, monitor snapshots and the actual
/// focused-card layout. No app, display link or live client is needed.
func verifyAgentStream(_ check: (Bool, String) -> Void) {
    let now = Date()
    func session(_ text: String, id: String = "one", turn: String = "t",
                 phase: AgentPhase = .running, progress: AgentProgress? = nil) -> AgentSession {
        AgentSession(provider: .kimi, id: id, client: .cli, title: "test", cwd: "",
                     turnID: turn, phase: phase, message: text, read: .unknown,
                     started: now, updated: now, prompt: "question", progress: progress)
    }
    final class Source: AgentStream {
        let provider = AgentProvider.kimi
        var updates = [StreamedSession]()
        var calls = 0
        var failed = false
        func pollStream() throws -> [StreamedSession] {
            calls += 1
            if failed { throw SourceIssue.unavailable }
            return updates
        }
    }
    struct SnapshotOnly: AgentAdapter {
        let provider = AgentProvider.kimi
        let value: AgentSession
        func snapshot() throws -> [AgentSession] { [value] }
    }
    let legacy = session("plain")
    let fallback = MultiAgentAdapter(adapters: [SnapshotOnly(value: legacy)]).snapshotDetailed()
    check(fallback.sessions == [legacy] && fallback.sessions.first?.replyStream == nil,
          "adapter without stream keeps its original snapshot")
    let source = Source()
    let monitor = MultiAgentAdapter(adapters: [source])
    func card(_ value: AgentSession, _ replies: ReplyStream? = nil, follow: Bool = true) -> RunningReply {
        source.updates = [StreamedSession(value, replies: replies)]
        let row = monitor.snapshotDetailed().sessions[0].row(now: now)
        return RunningReply(row, layout: PreviewLayout(row, liveMode: true),
                            pose: DeckPose(0,anchor:250), dark: true, follow: follow)
    }
    var stream = ReplyStream()
    stream.put(id:"hidden", text:"<think>private</think>")
    stream.put(id:"a", text:"甲")
    stream.put(id:"b", text:"乙")
    let initial = card(session(""))
    let two = card(session("乙"), stream)
    check(source.calls == 2 && two.body?.stream?.messages.map(\.text) == ["甲","乙"],
          "one scan per source delivers ordered visible replies through the monitor")
    let latest = stream.messages.last
    check(stream.updates(after: latest)?.isEmpty == true &&
          StreamedSession(session("newer"), replies: stream).replies == nil,
          "replayed data is idempotent and the latest snapshot wins on disagreement")
    var first: ReplyFlow?
    var second: ReplyFlow?
    two.updateFlow(&first, from: initial, at: 0, animated: true)
    two.updateFlow(&second, from: initial, at: 0, animated: true)
    check(first?.lines == ["甲"] && second?.lines == ["甲"],
          "two visible cards consume the same burst independently")
    stream.put(id:"b", text:"乙修订")
    stream.put(id:"c", text:"丙")
    let three = card(session("丙"), stream)
    three.updateFlow(&first, from: two, at: 0.01, animated: true)
    _ = first?.advance(at: 0.4)
    check(first?.lines == ["甲","乙修订"] && second?.lines == ["甲"],
          "pending correction replaces only its own message")
    _ = first?.advance(at: 1)
    check(first?.lines == ["甲","乙修订","丙"], "burst preserves order across polls")
    _ = first?.advance(at: 5)
    three.updateFlow(&first, from: three, at: 6, animated: true)
    check(first?.advance(at: 6) == false && first?.lines == ["甲","乙修订","丙"],
          "identical stream never replays")
    three.updateFlow(&second, from: two, at: 0.02, animated: false)
    check(second?.lines == first?.lines && second?.advance(at: 1) == false,
          "reduced motion jumps to the settled tail without pending work")

    let summary = card(session("丙", progress: .reasoningSummary("progress")), stream)
    summary.updateFlow(&first, from: three, at: 7, animated: true)
    check(first == nil, "temporary status is never an assistant message")
    three.updateFlow(&first, from: summary, at: 8, animated: true)
    check(first?.lines == ["甲","乙修订","丙"] && first?.advance(at: 8) == false,
          "returning from temporary status does not replay prior replies")
    for phase in [AgentPhase.question,.approval,.failed,.interrupted,.completed,.unknown] {
        two.updateFlow(&first, from: initial, at: 10, animated: true)
        let changed = card(session("乙", phase: phase), two.body?.stream)
        changed.updateFlow(&first, from: two, at: 10.01, animated: true)
        check(first == nil && changed.body == nil, "non-running status cancels queued text")
    }
    for other in [session("新", id:"two"),session("新", turn:"other")] {
        var replacement = ReplyStream()
        replacement.put(id:"a", text:"新")
        two.updateFlow(&first, from: initial, at: 11, animated: true)
        let next = card(other, replacement)
        next.updateFlow(&first, from: two, at: 11.01, animated: true)
        check(first?.lines == ["新"] && first?.advance(at:12) == false,
              "reused card never borrows text from another session or turn")
    }
    check(card(session("丙"), stream, follow: false).body == nil, "compact cards stay snapshot-only")
    var linked = stream
    linked.provisionalTurnID = "provisional"
    let before = card(session("", turn:"provisional"))
    let after = card(session("丙", turn:"confirmed"), linked)
    check(after.followsSameTurn(as: before) && !after.followsSameTurn(as: initial),
          "explicit turn adoption preserves only the matching placeholder")
    source.failed = true
    check(monitor.snapshotDetailed().sessions.isEmpty, "a failed scan cannot replay a stale stream")
    source.failed = false
    check(monitor.snapshotDetailed().sessions.first?.replyStream == linked,
          "a fresh stream is accepted on the very next scan")
    var rotated = ReplyStream()
    for i in 0...ReplyStream.limit { rotated.put(id:String(i),text:"line \(i)") }
    check(rotated.messages.count == ReplyStream.limit && rotated.updates(after: latest) == nil,
          "bounded window detects a missing anchor")
    first?.receive(rotated, at: 12, animated: true)
    check(first?.lines.last == "line \(ReplyStream.limit)" && first?.advance(at:12) == false,
          "rotation settles directly without replaying the backlog")
}
