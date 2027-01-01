import Foundation

// Owned by the monitor queue. An authoritative event may refine the phase of
// a known turn. It never changes ownership, timing of the source, read receipts,
// routing or the answer. Without a stable turn, only wake the provider.
struct HookState {
    private struct Evidence {
        var latest: Date
        var pending = [String: Date]()
        var resolved = Set<String>()
        var result: AgentPhase?
        let client: AgentClient?
    }
    private var evidence = [AgentProvider: [String: Evidence]]()

    mutating func receive(_ pulses: [HookPulse], now: Date) {
        expire(now: now)
        for pulse in pulses {
            guard let provider = pulse.provider, provider != .codex, provider != .trae,
                let key = pulse.identity, let phase = pulse.phase,
                (-5...120).contains(now.timeIntervalSince(pulse.at))
            else { continue }
            var prior = evidence[provider]?[key] ?? Evidence(latest: pulse.at, client: pulse.client)
            guard prior.client == pulse.client, pulse.at >= prior.latest, prior.result == nil else { continue }
            let request = pulse.request ?? ""
            switch phase {
            case .approval:
                guard !prior.resolved.contains(request), prior.pending[request] == nil,
                    prior.pending.count < 64
                else { continue }
                prior.pending[request] = pulse.at
            case .running:
                if ["PermissionResult", "PermissionDenied", "PostToolUse", "PostToolUseFailure", "tool.result"]
                    .contains(pulse.event)
                {
                    if !request.isEmpty {
                        prior.pending.removeValue(forKey: request)
                        if prior.resolved.count < 64 { prior.resolved.insert(request) }
                    } else if pulse.event == "PermissionResult" || pulse.event == "PermissionDenied" {
                        prior.pending.removeValue(forKey: "")
                    } else {
                        continue
                    }
                }
            case .failed, .completed, .interrupted:
                prior.pending.removeAll()
                prior.result = phase
            default: continue
            }
            prior.latest = pulse.at
            evidence[provider, default: [:]][key] = prior
            if let group = evidence[provider], group.count > 256,
                let oldest = group.min(by: { $0.value.latest < $1.value.latest })
            {
                evidence[provider]?.removeValue(forKey: oldest.key)
            }
        }
    }

    mutating func expire(now: Date) {
        for provider in Array(evidence.keys) {
            evidence[provider] = evidence[provider]?.filter {
                now.timeIntervalSince($0.value.latest) < AgentPhase.waitWindow
            }
        }
    }

    mutating func project(_ rows: [AgentSession], provider: AgentProvider, now: Date) -> [AgentSession] {
        guard let group = evidence[provider], !group.isEmpty else { return rows }
        var output = rows
        for index in output.indices {
            let row = output[index]
            guard let turn = row.turnID, !turn.isEmpty else { continue }
            let key = HookPulse.key(provider, row.id, turn)
            guard let note = group[key], note.client == nil || note.client == row.client else { continue }
            guard !row.phase.isTerminal, row.updated <= note.latest, (row.started ?? .distantPast) <= note.latest else {
                evidence[provider]?.removeValue(forKey: key)
                continue
            }
            if let result = note.result {
                output[index].phase = result
                output[index].waitingSince = nil
                output[index].replyStream = nil
            } else if let since = note.pending.values.min(), now.timeIntervalSince(since) < AgentPhase.waitWindow {
                output[index].phase = .approval
                output[index].waitingSince = min(since, row.waitingSince ?? since)
                output[index].replyStream = nil
            } else if row.phase == .unknown && now.timeIntervalSince(note.latest) < 15 {
                output[index].phase = .running
            }
        }
        return output
    }
}
