import Foundation
import SQLite3

final class LatencyGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
}
let slowSQLGate = LatencyGate()
func lockCheck(_ dir: URL) throws {
    let slow = dir.appendingPathComponent("slow.db")
    let fast = dir.appendingPathComponent("fast.db")
    try writeSQL(slow, dbSetup)
    try writeSQL(fast, dbSetup)
    let slowConn = try openVerified(slow)
    defer { slowConn.close() }
    guard
        sqlite3_create_function_v2(
            slowConn.handle, "qaWait", 0, SQLITE_UTF8, nil,
            { ctx, _, _ in
                slowSQLGate.entered.signal()
                _ = slowSQLGate.release.wait(timeout: .now() + 3)
                sqlite3_result_int(ctx, 1)
            }, nil, nil, nil) == SQLITE_OK
    else { throw SourceIssue.unavailable }
    guard let stmt = prepared(slowConn.handle, "SELECT qaWait() FROM settings") else { throw SourceIssue.unavailable }
    defer { sqlite3_finalize(stmt) }
    let address = UInt(bitPattern: stmt)
    DispatchQueue.global().async {
        _ = SQLitePolicy.step(OpaquePointer(bitPattern: address))
        slowSQLGate.done.signal()
    }
    guard slowSQLGate.entered.wait(timeout: .now() + 0.8) == .success else { throw SourceIssue.unavailable }
    let sem = DispatchSemaphore(value: 0)
    let high = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        if readScalar(fast) == 42 { sem.signal() }
    }
    let pulse = try makePulse("TurnStarted", 0)
    DispatchQueue.global().async {
        let source = Fixed(.kimi)
        let multi = MultiAgentAdapter(adapters: [source])
        multi.receive([pulse], now: stamp)
        if multi.snapshotDetailed(now: stamp).sessions.first?.phase == .running { high.signal() }
    }
    let deadline = DispatchTime.now() + 0.7
    let pass = sem.wait(timeout: deadline) == .success
    let merge = high.wait(timeout: deadline) == .success
    slowSQLGate.release.signal()
    expect(slowSQLGate.done.wait(timeout: .now() + 1) == .success, "slow SQL released")
    expect(pass, "healthy DB finishes before independent SQL gate opens")
    expect(merge, "non-SQLite Kimi + Hook merge before independent SQL gate opens")
}
final class GateSource: AgentAdapter {
    let provider: AgentProvider
    let block: Bool
    let gate = LatencyGate()
    let lock = NSLock()
    var count = 0, active = 0, peak = 0
    init(_ p: AgentProvider, _ hold: Bool) {
        provider = p
        block = hold
    }
    func snapshot() throws -> [AgentSession] {
        lock.lock()
        count += 1
        let version = count
        active += 1
        peak = max(peak, active)
        lock.unlock()
        defer {
            lock.lock()
            active -= 1
            lock.unlock()
            gate.done.signal()
        }
        if block && version == 1 {
            gate.entered.signal()
            _ = gate.release.wait(timeout: .now() + 6)
        }
        return [
            item(
                provider, .running, 0, turn: String(version), id: "id_" + provider.rawValue,
                body: "version-\(version)", live: true)
        ]
    }
    func observed() -> (Int, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (count, peak)
    }
}
@discardableResult func until(_ t: Double, _ pred: () -> Bool) -> Bool {
    let start = ProcessInfo.processInfo.systemUptime
    repeat {
        if pred() { return true }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    } while ProcessInfo.processInfo.systemUptime - start < t
    return pred()
}
func monitor() throws {
    let slow = GateSource(.workbuddy, true)
    let fast = GateSource(.minimax, false)
    let events = Fixed(.kimi)
    let displays = DisplayController()
    let monitor = LiveMonitor(
        displays: displays, adapters: [slow, fast, events], projects: ProjectIndexes(codex: qaRoot, adapters: []),
        receiptsAt: nil)
    func visible(_ p: AgentProvider) -> Row? { displays.lastFeed?.visible.first { $0.live?.provider == p } }
    monitor.refresh()
    guard until(1, { slow.gate.entered.wait(timeout: .now()) == .success }) else { throw SourceIssue.unavailable }
    monitor.receiveHooks([try makePulse("TurnStarted", 0, realtime: true)])
    let firstFast = until(0.8, { visible(.minimax)?.live?.turnID == "1" })
    expect(firstFast, "fast provider publishes before blocked provider releases")
    expect(until(0.6, { visible(.kimi)?.live?.phase == .running }), "hook publishes before blocked provider releases")
    monitor.refresh()
    expect(
        until(0.8, { visible(.minimax)?.live?.turnID == "2" }),
        "fast provider can refresh twice before blocked provider releases")
    expect(slow.observed() == (1, 1), "same provider does not overlap")
    monitor.receiveHooks([try makePulse("Stop", 0, realtime: true)])
    expect(until(0.5, { visible(.kimi)?.blue == true }), "hook can publish unread before blocked provider releases")
    slow.gate.release.signal()
    expect(until(1.2, { visible(.workbuddy) != nil }), "slow provider can finish later")
    _ = until(0.15, { false })
    expect(
        visible(.kimi)?.blue == true && visible(.minimax)?.live?.turnID == "2",
        "late result cannot revert fast provider or hook")
    expect(slow.observed().1 == 1 && fast.observed().1 == 1, "no same-provider concurrency")
    let bad = Fixed(.workbuddy)
    bad.sourceIssue = .incompatible
    let silent = LiveMonitor(
        displays: displays, adapters: [bad], projects: ProjectIndexes(codex: qaRoot, adapters: []), receiptsAt: nil)
    silent.refresh()
    _ = until(0.4, { false })
    guard bad.hits > 0 else { throw SourceIssue.unavailable }
    let title = silent.statusTitle
    expect(
        !["格式不兼容", "暂停", "数据库", "失败", "不可用", "缓存", "错误"].contains(where: title.contains), "actual status item silent")
}

// Probe the actual monitor's production scheduler with blocked synthetic
// snapshots. Gates isolate retrieval, publication and catch-up behavior.
private final class Reorder: AgentAdapter {
    let provider = AgentProvider.kimi
    let first = LatencyGate(), second = LatencyGate()
    private let sync = NSLock()
    private var passes = 0, active = 0, peak = 0
    var counts: (Int, Int) {
        sync.lock()
        defer { sync.unlock() }
        return (passes, peak)
    }
    func snapshot() throws -> [AgentSession] {
        sync.lock()
        passes += 1
        let round = passes
        active += 1
        peak = max(peak, active)
        sync.unlock()
        let gate = (round == 1 ? first : second)
        defer {
            sync.lock()
            active -= 1
            sync.unlock()
            gate.done.signal()
        }
        gate.entered.signal()
        if round <= 2 { _ = gate.release.wait(timeout: .now() + 4) }
        return [
            item(
                provider, round == 1 ? .approval : .completed, 0, turn: round == 1 ? "1" : "2",
                body: round == 1 ? "old" : "approved-response", live: true)
        ]
    }
}
func storm() throws {
    let delayed = Reorder()
    let displays = DisplayController()
    let monitor = LiveMonitor(
        displays: displays, adapters: [delayed], projects: ProjectIndexes(codex: qaRoot, adapters: []),
        receiptsAt: nil)
    func visible() -> Row? { displays.lastFeed?.visible.first }
    monitor.refresh()
    guard until(1, { delayed.first.entered.wait(timeout: .now()) == .success }) else { throw SourceIssue.unavailable }
    monitor.receiveHooks([try makePulse("TurnStarted", 0, turn: "2", realtime: true)])
    expect(
        until(0.45, { visible()?.live?.turnID == "2" && visible()?.live?.phase == .running }),
        "new turn visible during prior scan")
    monitor.receiveHooks([try makePulse("Stop", 0, turn: "2", realtime: true)])
    expect(until(0.45, { visible()?.blue == true }), "new completion visible during prior scan")
    for _ in 0..<25 { monitor.refresh() }
    _ = until(0.12, { false })
    expect(delayed.counts == (1, 1), "25 overlapping ticks never start duplicate scans")
    delayed.first.release.signal()
    expect(until(1, { delayed.second.entered.wait(timeout: .now()) == .success }), "one coalesced catch-up")
    _ = until(0.13, { false })
    expect(
        visible()?.live?.turnID == "2" && visible()?.blue == true && visible()?.liveMessage == "approved-response",
        "late prior approval ignored before catch-up")
    delayed.second.release.signal()
    _ = until(0.24, { false })
    expect(delayed.counts == (2, 1), "exactly one serialized catch-up under burst")
    expect(
        visible()?.blue == true && visible()?.live?.turnID == "2", "same turn terminal confirmation preserves unread")
}

private final class HeldManager: OrchestratorAdapter {
    let manager: ProjectManager
    let gate = LatencyGate()
    let held: Bool
    let lock = NSLock()
    var count = 0
    init(_ name: ProjectManager, held: Bool) {
        self.manager = name
        self.held = held
    }
    func bindings() throws -> [SessionBinding] {
        lock.lock()
        count += 1
        let pass = count
        lock.unlock()
        gate.entered.signal()
        if held && pass == 1 { _ = gate.release.wait(timeout: .now() + 4) }
        defer { gate.done.signal() }
        if held { throw SourceIssue.unavailable }
        guard let root = ProjectRoot("/fixture", name: "Demo"),
            let linked = SessionBinding(
                manager: manager, localID: UUID().uuidString, provider: AgentProvider.kimi.rawValue,
                nativeID: "session_probe", root: root, title: "Entry", updated: Date().timeIntervalSince1970 * 1000)
        else { throw SourceIssue.unavailable }
        return [linked]
    }
}
func managers() throws {
    let kettu = HeldManager(.kettu, held: true)
    let orca = HeldManager(.orca, held: false)

    let client = Fixed(.kimi)
    client.items = [item(.kimi, .running, 0, live: true)]
    let displays = DisplayController()
    let monitor = LiveMonitor(
        displays: displays, adapters: [client], projects: ProjectIndexes(codex: qaRoot, adapters: [kettu, orca]),
        receiptsAt: nil)
    func card() -> Row? { displays.lastFeed?.visible.first { $0.live?.provider == .kimi } }
    monitor.refresh()
    guard until(0.8, { kettu.gate.entered.wait(timeout: .now()) == .success }) else { throw SourceIssue.unavailable }
    expect(until(0.8, { card() != nil }), "independent card displays ahead of blocked project manager")
    expect(
        until(0.4, { card()?.project?.managers.contains(.orca) == true }),
        "independent Orca assignment arrives ahead of blocked KETTU")
    kettu.gate.release.signal()
    expect(until(1.1, { kettu.gate.done.wait(timeout: .now()) == .success }), "failed project manager returns")
    expect(
        until(0.6, { card()?.project?.managers.contains(.orca) == true }),
        "failed project lookup cannot remove other membership")
    monitor.refresh()
    expect(
        until(0.6, { kettu.gate.entered.wait(timeout: .now()) == .success }),
        "failed manager lookup retries next refresh")
    _ = until(0.1, { false })
}
