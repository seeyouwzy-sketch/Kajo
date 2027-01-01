import Foundation

/// Only the live desktop can report a request that has not reached either
/// local store. Only an explicit release can clear an unchanged local request.
struct CodexLiveStatus {
    typealias Targets = [String:String] // native thread ID → current turn ID
    typealias Query = (Targets) throws -> [String:AgentPhase]
    private struct Request: Equatable {
        let phase: AgentPhase
        let at: Date?
        let id: String?

        init?(_ item: CodexTurn) {
            guard item.phase.isWaiting else { return nil }
            phase = item.phase
            at = item.requestedAt
            id = item.requestID
        }
    }
    private struct Clock {
        let turn: String
        var released: Request?
        var request: Request?
        var phase: AgentPhase = .running
        var since: Date?
    }

    private let query: Query?
    private var clocks = [String:Clock]()
    private(set) var requested = 0
    private(set) var matched = 0
    init(query: Query?) { self.query = query }

    mutating func poll(_ targets: Targets) -> [String:AgentPhase] {
        requested = targets.count
        matched = 0
        clocks = clocks.filter { targets[$0.key] == $0.value.turn }
        guard !targets.isEmpty, let query, let states = try? query(targets) else { return [:] }
        let result = states.filter { targets[$0.key] != nil && $0.value.isActive }
        matched = result.count
        return result
    }

    // A history-only wait has no request timestamp. The latest public text
    // can estimate the first wait, but later messages cannot move it forward.
    mutating func resolve(_ id: String, before: CodexTurn, current: CodexTurn,
                          live: AgentPhase?, at now: Date) -> (AgentPhase, Date?) {
        let localTime = current.requestedAt ?? current.updated
        guard let turn = current.id, before.id == turn, current.phase.isActive else {
            clocks[id] = nil
            return (current.phase.verifiedWait(since:localTime,now:now), localTime)
        }
        var clock = clocks[id] ?? Clock(turn:turn)
        let evidence = Request(current)
        if clock.released != evidence { clock.released = nil }
        // Only dismiss the exact local state we queried. A new named request
        // or a new phase can have appeared while the socket was in flight.
        if live == .running, Request(before) == evidence {
            clock = Clock(turn:turn,released:evidence)
        }
        let local = clock.released == nil ? evidence : nil
        let phase: AgentPhase
        if live == .approval || local?.phase == .approval { phase = .approval }
        else if live == .question || local?.phase == .question { phase = .question }
        else {
            // On a missed query keep only the original clock, never a stale
            // live-only alert. A confirmed release above has already reset it.
            clocks[id] = clock
            return (.running,nil)
        }
        let request = local?.phase == phase ? local : nil
        let newRequest = request != nil && clock.request != nil && clock.request != request
        var since = request == nil ? now : localTime
        if clock.phase == phase, !newRequest, let first = clock.since {
            since = min(first, since ?? first)
        }
        clock.phase = phase
        clock.request = request
        clock.since = since
        clocks[id] = clock
        return (phase.verifiedWait(since:since,now:now),since)
    }

    static func desktop(home: URL) -> Query {
        { targets in
            guard !targets.isEmpty else { return [:] }
            let socket = try CodexControlSocket(home:home,desktop:true)
            defer { socket.closeConnection() }
            _ = try socket.call("initialize", [
                "clientInfo":["name":"kajo-status","version":"1"],
                "capabilities":["experimentalApi":false,"requestAttestation":false]
            ])
            try socket.send(["method":"initialized","params":[String:Any]()])
            return try read(targets, request:socket.call)
        }
    }

    static func read(_ targets: Targets, request: CodexTUI.Request) throws -> [String:AgentPhase] {
        let ids = targets.keys.sorted()
        var phases = [String:AgentPhase]()
        for start in stride(from:0,to:ids.count,by:32) {
            let batch = Array(ids.dropFirst(start).prefix(32))
            let page: [String:Any]
            do {
                page = try request("thread/list", [
                    "includedThreadIds":batch, "sourceKinds":["vscode"], "useStateDbOnly":true,
                    "limit":batch.count, "currentAccountOnly":true, "modelProviders":[String]()
                ])
            } catch {
                if phases.isEmpty { throw error }
                break // An unavailable later batch cannot invalidate confirmed earlier ones.
            }
            guard let rows = page["data"] as? [[String:Any]] else { continue }
            var seen = Set<String>()
            for row in rows {
                guard let id = row["id"] as? String, batch.contains(id), let turn = targets[id] else { continue }
                guard seen.insert(id).inserted else { phases[id] = nil; continue }
                guard let status = row["status"] as? [String:Any], status["type"] as? String == "active",
                      let flags = status["activeFlags"] as? [String],
                      [row["activeTurnId"],row["turnId"],status["turnId"],status["activeTurnId"]]
                        .compactMap({ $0 }).allSatisfy({ $0 as? String == turn }) else { continue }
                if flags.contains("waitingOnApproval") { phases[id] = .approval }
                else if flags.contains("waitingOnUserInput") { phases[id] = .question }
                else if flags.isEmpty { phases[id] = .running }
            }
        }
        return phases
    }
}
