import Foundation

func verifyLocalReadReceipts(_ check: (Bool, String) -> Void) {
    let fs = FileManager.default
    let dir = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fs.removeItem(at: dir) }
    let file = dir.appendingPathComponent("read-receipts.json")
    let now = Date(), start = now.addingTimeInterval(-30)
    let id = UUID().uuidString.lowercased()
    let providers = AgentProvider.allCases
    func item(_ provider: AgentProvider, turn: String? = "private-turn", text: String = "private-answer",
              phase: AgentPhase = .completed, read: ReadState = .unread, began: Date? = nil,
              edit: Bool = false) -> AgentSession {
        AgentSession(provider: provider, id: id, client: edit ? .cli : .desktop,
                     title: edit ? "renamed" : "private-title", cwd: "/private-project",
                     turnID: turn, phase: phase, message: text, read: read, started: began,
                     updated: edit ? now.addingTimeInterval(10) : now, prompt: "private-prompt")
    }

    // Reuse an ID across providers, then change route and client without
    // changing the underlying native thread or reply.
    let model = LiveProjection(receiptsAt: file)
    var projects = ProjectLinks()
    projects.managed = [SessionBinding(manager: .kettu, localID: UUID().uuidString, provider: "Codex",
        nativeID: id, root: ProjectRoot("/fixture", name: "fixture")!, title: nil, updated: nil)!]
    let snapshot = MultiAgentSnapshot(sessions: providers.map { item($0, began: start) }, statuses: [])
    let rows = model.feed(snapshot, projects: projects, dark: false, now: now)!.visible
    guard let first = rows.first(where: { $0.live?.provider == .codex }) else {
        check(false, "missing receipt fixture")
        return
    }
    check(first.kettuLink != nil && rows.count == providers.count && rows.allSatisfy(\.blue),
          "native unread reaches the manager and regular cards")
    for row in rows { model.recordJump(row, issue: .unavailable) }
    model.recordJump(first, issue: .superseded)
    model.recordJump(first, issue: .stale)
    let unchanged = model.feed(snapshot, projects: projects, dark: true, now: now)
    check(unchanged?.visible.allSatisfy(\.blue) == true && !fs.fileExists(atPath: file.path),
          "failed and superseded opens keep all unread flags and write nothing")
    model.recordJump(first, issue: nil)
    let one = model.feed(snapshot, projects: ProjectLinks(), dark: true, now: now)?.visible ?? []
    check(one.filter(\.blue).count == providers.count - 1 &&
          one.first(where: { $0.id == first.id })?.live?.read == .read, "KETTU and direct routes share only one receipt")
    for row in one where row.blue { model.recordJump(row, issue: nil) }
    let opened = model.feed(snapshot, projects: projects, dark: false, now: now)?.visible ?? []
    check(opened.count == providers.count && opened.allSatisfy { $0.blue != $0.opensExactSession },
          "app activation and workspace requests never count as exact navigation")
    let cn = LiveDetail(provider: .trae, nativeID: "trae-cn:test", phase: .completed, client: .desktop,
                        message: "answer", turnID: "turn", read: .unread)
    let card = Row(id: "TRAE/trae-cn:test", title: "fixture", dir: "", s: 4, a: 0, wait: 0, live: cn)
    check(card.foregroundMatches("cn.trae.app") && !card.foregroundMatches("com.trae.app") &&
          !card.foregroundMatches(nil), "TRAE CN foreground must match the clicked edition")
    let failed = Row(id: card.id, title: card.title, dir: "", s: 3, a: 0, wait: 0, live: cn)
    check(!failed.foregroundMatches("cn.trae.app"), "foreground does not clear a failure")
    let activated = opened.first { $0.foregroundMatches("dev.zcode.app") }
    if let activated { model.markViewed(activated) }
    let after = model.feed(snapshot, projects: projects, dark: false, now: now)?.visible ?? []
    check(activated != nil && after.count == opened.count &&
          after.filter(\.blue).count == opened.filter(\.blue).count - 1 &&
          after.first(where: { $0.id == activated?.id })?.blue == false, "foreground clears only clicked blue card")
    for row in after where row.blue { model.markViewed(row) }
    let cleared = model.feed(snapshot, projects: projects, dark: true, now: now)
    check(cleared?.visible.allSatisfy { $0.s == 8 && $0.live?.read == .read } == true,
          "explicit reads and exact routes override unchanged native unread flags")
    let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    check(!saved.isEmpty && !saved.contains("private-") && !saved.contains(id), "no raw user data in receipt file")

    let restored = LocalCompletionTracker(receiptsAt: file)
    let edits = providers.map { item($0, text: "<think>hidden</think>private-answer ", began: start, edit: true) }
    check(restored.reconcile(edits).allSatisfy { $0.read == .read }, "restart, metadata, markup and client changes")
    _ = restored.reconcile([])
    _ = restored.reconcile(providers.map { item($0, read: .read, began: start) })
    check(restored.reconcile(snapshot.sessions).allSatisfy { $0.read == .read }, "recovery and native unread replay")
    let next = providers.map { item($0, turn: "next", began: now) }
    check(restored.reconcile(next).allSatisfy { $0.read == .unread }, "same answer in a new turn is unread")
    for row in rows { restored.acknowledge(row.live!) }
    check(restored.reconcile(next).allSatisfy { $0.read == .unread }, "late jump cannot acknowledge another turn")
    let replay = LocalCompletionTracker()
    _ = replay.reconcile(next)
    for session in next { replay.acknowledge(session.row(now: now).live!) }
    check(replay.reconcile(snapshot.sessions).allSatisfy { $0.read != .unread },
          "an older fallback snapshot cannot resurrect old unread flags")
    let partial = providers.map { item($0, turn: "next", text: "", began: now) }
    let partialRows = replay.reconcile(partial)
    for session in partialRows { replay.acknowledge(session.row(now: now).live!) }
    check(replay.reconcile(next).allSatisfy { $0.read == .read },
          "opening again during a partial read preserves known reply text")
    let more = providers.map { item($0, text: "follow-up", read: .unknown, began: start) }
    let reopened = LocalCompletionTracker(receiptsAt: file)
    check(reopened.reconcile(more).allSatisfy { $0.read == .unread && $0.suppressArrival },
          "a new answer during downtime is visible without a false live arrival")
    for row in rows { reopened.acknowledge(row.live!) }
    check(reopened.reconcile(more).allSatisfy { $0.read == .unread }, "late callback for a previous answer in one turn")
    let latest = more[0].row(now: now)
    let old = snapshot.sessions[0].row(now: now)
    check(!old.matchesJumpTarget(latest) && old.matchesJumpTarget(old), "a replaced answer cancels a stale press")
    let earlierClick = DispatchTime.now()
    reopened.acknowledge(latest.live!, requestedAt: earlierClick + .milliseconds(1))
    _ = reopened.reconcile([])
    reopened.acknowledge(old.live!, requestedAt: earlierClick)
    check(LocalCompletionTracker(receiptsAt: file).reconcile(more)[0].read == .read,
          "late old success cannot replace newer persisted success")
    let inFlight = LocalCompletionTracker()
    _ = inFlight.reconcile(snapshot.sessions)
    _ = inFlight.reconcile(more)
    inFlight.acknowledge(old.live!)
    check(inFlight.reconcile(more)[0].read == .unread,
          "a new answer with no native receipt remains unread if it arrives during the first jump")

    let anonymous = LocalCompletionTracker()
    let noID = item(.trae, turn: nil, began: start)
    _ = anonymous.reconcile([noID])
    anonymous.acknowledge(noID.row(now: now).live!)
    check(anonymous.reconcile([item(.trae, turn: nil, began: start, edit: true)])[0].read == .read &&
          anonymous.reconcile([item(.trae, turn: nil, began: now)])[0].read == .unread,
          "start time separates identical anonymous turns")
    let bare = item(.kimi, turn: nil)
    _ = anonymous.reconcile([bare])
    anonymous.acknowledge(bare.row(now: now).live!)
    check(anonymous.reconcile([item(.kimi, turn: nil, text: "")])[0].read == .read &&
          anonymous.reconcile([item(.kimi, turn: nil, text: "different", read: .unknown)])[0].read == .unread,
          "missing text cannot reset a receipt, new visible text can")
    for phase in [AgentPhase.running, .approval, .question] {
        let active = item(.grok, phase: phase)
        _ = anonymous.reconcile([active])
        anonymous.acknowledge(active.row(now: now).live!)
        check(anonymous.reconcile([active])[0].phase == phase &&
              anonymous.reconcile([item(.grok)])[0].read == .unread, "opening \(phase) cannot consume the final answer")
    }
    for phase in [AgentPhase.failed, .unknown] {
        let tracker = LocalCompletionTracker()
        let result = item(.workbuddy, phase: phase)
        _ = tracker.reconcile([result])
        tracker.acknowledge(result.row(now: now).live!)
        check(tracker.reconcile([result])[0].row(now: now).s == 8, "successful jump clears \(phase) unread")
    }

    do {
        let parent = dir.appendingPathComponent("blocked")
        let dest = parent.appendingPathComponent("receipts.json")
        try Data().write(to: parent)
        let tracker = LocalCompletionTracker(receiptsAt: dest)
        _ = tracker.reconcile([bare])
        tracker.acknowledge(bare.row(now: now).live!)
        check(tracker.receipts.unsaved && tracker.reconcile([bare])[0].read == .read, "local save failure keeps memory state")
        try fs.removeItem(at: parent)
        tracker.receipts.flush()
        check(!tracker.receipts.unsaved && LocalCompletionTracker(receiptsAt: dest).reconcile([bare])[0].read == .read,
              "local save survives a transient disk error")
    } catch { check(false, "receipt failure fixture") }
    print("PASS local jump receipts, \(providers.count) providers, restart, late callbacks and storage isolation")
}
