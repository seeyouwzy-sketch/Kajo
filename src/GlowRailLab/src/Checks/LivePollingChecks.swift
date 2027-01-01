import Foundation

// Gates prove causal independence without relying on a particular machine's
// scan speed. There is no AppKit, user home, or external process in this test.
func verifyLivePolling(_ check: (Bool, String) -> Void) {
    final class Reader: AgentAdapter {
        let provider: AgentProvider
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var calls = 0
        private var busy = false
        private var overlap = false
        private let block: Bool
        var counts: (Int, Bool) { lock.withLock { (calls, overlap) } }

        init(_ provider: AgentProvider, block: Bool = false) {
            self.provider = provider
            self.block = block
        }

        func snapshot() -> [AgentSession] {
            let number = lock.withLock { () -> Int in
                if busy { overlap = true }
                busy = true
                calls += 1
                return calls
            }
            defer { lock.withLock { busy = false } }
            if block && number == 1 {
                entered.signal()
                _ = release.wait(timeout: .now() + 8)
            }
            return [AgentSession(provider: provider, id: "s", client: .desktop, title: "fixture",
                cwd: "", turnID: String(number), phase: .running, message: "", read: .unknown,
                started: Date(), updated: Date())]
        }
    }

    final class Manager: OrchestratorAdapter {
        let manager: ProjectManager = .kettu
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        func bindings() throws -> [SessionBinding] {
            entered.signal()
            _ = release.wait(timeout: .now() + 8)
            return []
        }
    }

    final class Results {
        var turns = [AgentProvider: [String]]()
        let fast = DispatchSemaphore(value: 0)
        let slow = DispatchSemaphore(value: 0)
        let newer = DispatchSemaphore(value: 0)
        func receive(_ snapshot: MultiAgentSnapshot, _ links: ProjectLinks, _ excluded: Set<String>) {
            for session in snapshot.sessions where snapshot.sampled?.contains(session.provider) == true {
                turns[session.provider, default: []].append(session.turnID ?? "-")
                switch session.provider {
                case .minimax: fast.signal()
                case .workbuddy: slow.signal()
                case .kimi: newer.signal()
                default: break
                }
            }
        }
    }

    func arrived(_ signal: DispatchSemaphore) -> Bool { signal.wait(timeout: .now() + 2) == .success }
    let delivery = DispatchQueue(label: "Kajo.Offline.Delivery")
    let manager = Manager()
    let projects = ProjectIndexes(codex: FileManager.default.temporaryDirectory, adapters: [manager])
    let slow = Reader(.workbuddy, block: true), fast = Reader(.minimax), old = Reader(.kimi, block: true)
    let results = Results()
    let poller = LivePolling(adapters: [slow, fast, old], delivery: delivery, projects: projects,
                             receive: results.receive)
    defer {
        manager.release.signal()
        slow.release.signal()
        old.release.signal()
        withExtendedLifetime(poller) {}
    }
    poller.poll()
    check(arrived(slow.entered) && arrived(old.entered) && arrived(manager.entered), "independent scans entered")
    check(arrived(results.fast), "fast provider published while other sources and manager are blocked")
    poller.poll(only: [.minimax])
    check(arrived(results.fast), "fast provider polls again without waiting for its peers")

    let now = Date()
    let bytes = Data(#"{"hook_event_name":"TurnStarted","session_id":"s","turn_id":"2","client_type":"kimi_code_desktop","prompt":"new"}"#.utf8)
    guard let event = ProviderHook.decode("kimi", data: bytes, now: now) else { check(false, "turn fixture"); return }
    delivery.sync { poller.received([event], at: now) }
    for _ in 0..<25 { poller.poll(only: [.kimi]) }
    delivery.sync {}
    check(old.counts == (1, false), "overlapping ticks never enter an active reader")
    old.release.signal()
    check(arrived(results.newer), "one catch-up after a burst")
    slow.release.signal()
    check(arrived(results.slow), "independent slow scan eventually publishes")
    let seen = delivery.sync { results.turns }
    check(seen[.minimax] == ["1","2"] && seen[.workbuddy] == ["1"] && seen[.kimi] == ["2"] &&
          old.counts == (2, false), "superseded read cannot commit or overwrite another provider")
    print("PASS per-Agent delivery, slow source and manager isolation, burst coalescing and old-turn suppression")
}
