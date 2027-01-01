import CryptoKit
import Foundation

/// The transcript owns the turn. A unified inference record can advance activity
/// but cannot finish a turn or replace the assistant's answer.
final class GrokCLI {
    private struct State {
        var updated: Date
        var history: HistoryDocument?

        func flushHistory() {
            if let history, let turn { history.add(turn, question: userText, reply: message, at: updated) }
        }

        var started: Date?
        var turn: String?
        var title: String?
        var userText = ""
        var firstRequest: String?
        var cwd: String?
        var phase = AgentPhase.unknown
        var requestedAt: Date?
        var read = ReadState.unknown
        var message = ""
        var replies = ReplyStream()
        var messageID: String?
        var receiptAt: Date?
        var promptKnown = false
        var sawStart = false
        var retired = Set<String>()
        var recentEvents = [String]()
        var closed = false
        var appending = false
        var pendingSpacing = ""

        mutating func apply(_ params: GrokJSON, meta: GrokJSON, update: GrokJSON, at: Date,
                            start: Date?, offset: Int64, chunk: String?) {
            guard at >= updated else { return }
            let event = GrokData.string(meta["eventId"])
            let kind = update["sessionUpdate"] as? String ?? ""
            let prompt = GrokData.string(update["prompt_id"] ?? meta["promptId"] ?? update["promptId"])
            if let prompt, retired.contains(prompt) { return }
            let user = kind == "user_message_chunk" || kind == "turn_started"
            // Some partial logs contain only stop records. Accept an unseen
            // successor there, but never revisit a retired ID or replace an
            // explicitly started prompt with a foreign stop.
            let nextStop = !sawStart && closed && kind == "turn_completed" &&
                promptKnown && prompt != nil && prompt != turn && at > updated &&
                GrokData.matchesTurn(meta, turn: prompt) && GrokData.matchesTurn(update, turn: prompt)
            if user || turn == nil || nextStop {
                if user { sawStart = true }
                let id = prompt ?? event ?? "o\(offset)"
                if turn != id {
                    flushHistory()
                    if let turn, promptKnown { retired.insert(turn) }
                    firstRequest = firstRequest ?? CardContent.firstRequest(userText)
                    turn = id
                    promptKnown = prompt != nil
                    started = start ?? (user ? at : nil)
                    message = ""
                    replies = ReplyStream()
                    messageID = nil
                    userText = ""
                    read = .unknown
                    receiptAt = nil
                    phase = .unknown
                    requestedAt = nil
                    closed = false
                    appending = false
                    pendingSpacing = ""
                    recentEvents.removeAll(keepingCapacity: true)
                } else if user && started == nil { started = start ?? at }
            } else if let prompt, prompt != turn {
                // Only an explicit start can switch a known prompt. A first real
                // prompt ID may still replace an event/offset fallback.
                guard !promptKnown else { return }
                replies.provisionalTurnID = turn
                turn = prompt
                promptKnown = true
            }
            guard accept(event) else { return }
            if closed {
                // The final text may share the stop timestamp, even for an
                // unknown stop reason. It must not reopen or retime the turn.
                if at == updated, let chunk { append(chunk) }
                return
            }
            applyReceipt(meta, update, at: at)
            updated = at
            cwd = GrokData.directory(params["cwd"] ?? meta["cwd"] ?? update["cwd"]) ?? cwd
            if let name = GrokData.string(update["title"]) { title = String(name.prefix(512)) }
            switch kind {
            case "user_message_chunk", "turn_started":
                if kind == "user_message_chunk" {
                    if history != nil { userText += GrokData.text(update, full: true) }
                    else { userText = String((userText + GrokData.text(update)).prefix(1024)) }
                }
                phase = .running
            case "agent_message_chunk", "assistant_message_chunk":
                if !appending { messageID = event.map { "event:\($0)" } ?? "offset:\(offset)" }
                if let chunk { append(chunk) }
                phase = .running
            case "turn_completed":
                phase = GrokData.phase(update["stop_reason"]) ?? .unknown
                if update["error"] != nil && !(update["error"] is NSNull) { phase = .failed }
            case "tool_call", "tool_call_update":
                appending = false
                pendingSpacing = ""
                let status = GrokData.phase(update["status"])
                if let status, status == .approval || status == .question { phase = status }
                else if status == .running || status == .completed { phase = .running }
            default:
                if let next = GrokData.phase(kind) { phase = next }
                else if kind == "session_status_update" || kind == "turn_status" {
                    phase = GrokData.phase(update["status"]) ?? .unknown
                }
            }
            if phase.isWaiting {
                if GrokData.phase(kind)?.isWaiting == true || GrokData.phase(update["status"])?.isWaiting == true ||
                    GrokData.phase(update["stop_reason"])?.isWaiting == true {
                    requestedAt = at
                }
            } else { requestedAt = nil }
            // Pending requests can still resolve. An unrecognized stop reason
            // has no phase to display, but its stop record still closes the turn.
            closed = phase == .completed || phase == .failed || phase == .interrupted ||
                (kind == "turn_completed" && phase == .unknown)
            if closed { replies = ReplyStream() }
        }

        private mutating func accept(_ event: String?) -> Bool {
            guard let event else { return true }
            guard !recentEvents.contains(event) else { return false }
            if recentEvents.count == 32 { recentEvents.removeFirst() }
            recentEvents.append(event)
            return true
        }

        // A receipt is ordered against other valid receipts, never used as
        // task activity. An invalid or foreign receipt cannot advance this clock.
        mutating func applyReceipt(_ meta: GrokJSON, _ update: GrokJSON, at: Date) {
            guard let turn, at >= (receiptAt ?? .distantPast), at >= (started ?? .distantPast),
                  GrokData.matchesTurn(meta, turn: turn) else { return }
            let receipt = GrokData.receipt(update, turn: turn)
            guard receipt != .unknown else { return }
            read = receipt
            receiptAt = at
        }

        mutating func appendSpacing(_ text: String, meta: GrokJSON, update: GrokJSON, at: Date) {
            guard appending, at >= updated, !closed || at == updated,
                  GrokData.matchesTurn(meta, turn: turn), GrokData.matchesTurn(update, turn: turn),
                  accept(GrokData.string(meta["eventId"])) else { return }
            // Commit whitespace only between visible chunks. Trailing padding
            // must not push the existing preview out of its bounded buffer.
            pendingSpacing = String((pendingSpacing + text).suffix(2048))
        }

        private mutating func append(_ chunk: String) {
            if history != nil {
                if !appending { message = "" }
                message += pendingSpacing + chunk
            } else {
                message = String(((appending ? message : "") + pendingSpacing + chunk).suffix(2048))
                if !closed, let messageID { replies.put(id: messageID, text: message) }
            }
            pendingSpacing = ""
            appending = true
        }
    }

    private struct Log {
        var timeline = GrokTimeline()
        var states = [String: State]()
        var excludedIDs = Set<String>()
        var stamp: GrokFile.Stamp?
        var offset: Int64 = 0
        var prefixDigest: SHA256.Digest?

        mutating func consume(_ line: Data, unified: Bool, at offset: Int64, now: Date, history: HistoryBatch? = nil, final:Bool=false) throws {
            let format:AgentLogFormat = unified ? .grokActivity : .grok
            guard let row=try format.decode(line,final:final) else {return}
            if unified {
                guard row["msg"] as? String == "shell.turn.inference_done",
                      let id = Self.id(row["sid"]), let ctx = row["ctx"] as? GrokJSON else { return }
                if GrokData.excluded(ctx) || GrokData.excluded(row) {
                    excludedIDs.insert(id)
                    return
                }
                guard let at = timeline.date(row["ts"], now: now),
                      let input = GrokData.count(ctx["prompt_tokens"]),
                      GrokData.count(ctx["completion_tokens"]) != nil,
                      let cached = GrokData.count(ctx["cached_prompt_tokens"] ?? 0), cached <= input,
                      at >= states[id]?.updated ?? .distantPast else { return }
                var state = State(updated: at)
                state.cwd = GrokData.directory(ctx["cwd"] ?? row["cwd"])
                states[id] = state
                return
            }
            guard let p = row["params"] as? GrokJSON, let id = Self.id(p["sessionId"]),
                  let update = p["update"] as? GrokJSON, let kind = update["sessionUpdate"] as? String
            else {throw AgentLogFormat.Failure.incompatible}
            if let history, !history.wants(id, client: .cli) { return }
            let meta = p["_meta"] as? GrokJSON ?? [:]
            // Visibility belongs to the session, not to a particular prompt,
            // timestamp, chunk, or deduplication window.
            if GrokData.excluded(p) || GrokData.excluded(meta) || GrokData.excluded(update) {
                excludedIDs.insert(id)
                return
            }
            guard let at = timeline.date(meta["agentTimestampMs"], now: now, milliseconds: true) else { return }
            if kind == "read_state_update" {
                states[id]?.applyReceipt(meta, update, at: at)
                return
            }
            var chunk: String?
            if kind == "agent_message_chunk" || kind == "assistant_message_chunk" {
                let text = GrokData.text(update, full: history != nil)
                guard !text.isEmpty, !text.contains("\0") else { return }
                if text.allSatisfy(\.isWhitespace) {
                    states[id]?.appendSpacing(text, meta: meta, update: update, at: at)
                    return
                }
                chunk = text
            }
            let start = timeline.date(meta["turnStartMs"], now: now, milliseconds: true)
            if history != nil, states[id] == nil { states[id] = State(updated: at, history: HistoryDocument()) }
            states[id, default: State(updated: at)].apply(p, meta: meta, update: update, at: at,
                start: start, offset: offset, chunk: chunk)
        }

        static func id(_ value: Any?) -> String? {
            guard let id = value as? String, (1...256).contains(id.utf8.count),
                  id.utf8.allSatisfy({ $0.isGrokIDByte || $0 == 46 }), id != ".", id != ".." else { return nil }
            return id
        }

        // A writer can replace any earlier record while retaining the same
        // inode and tail. Verify all previously consumed bytes before appending.
        mutating func read(_ file: GrokFile, unified: Bool, now: Date, history: HistoryBatch? = nil) throws {
            if !timeline.reusable(at: now) { self = Log() }
            if stamp == file.stamp { return }
            let handle = file.handle
            var hash = SHA256()
            var resume = false
            if let prefixDigest, stamp?.inode == file.stamp.inode, file.stamp.size > offset {
                var remaining = offset
                while remaining > 0 {
                    guard let bytes = try handle.read(upToCount: min(65536, Int(remaining))),
                          !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    hash.update(data: bytes)
                    remaining -= Int64(bytes.count)
                }
                let previous = hash
                resume = previous.finalize() == prefixDigest
            }
            if !resume {
                self = Log()
                hash = SHA256()
                try handle.seek(toOffset: 0)
            }
            var cursor = offset
            var line = Data()
            let maxLine = 2 * 1024 * 1024
            while cursor < file.stamp.size {
                if history?.cancelled() == true { return }
                guard let block = try handle.read(upToCount: min(65536, Int(file.stamp.size - cursor))),
                      !block.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                hash.update(data: block)
                var start = block.startIndex
                while start < block.endIndex {
                    let end = block[start...].firstIndex(of: 10) ?? block.endIndex
                    if line.count <= maxLine { line.append(block[start..<end]) }
                    if line.count > maxLine && line.first==123 {throw AgentLogFormat.Failure.incompatible}
                    cursor += Int64(end - start)
                    if end == block.endIndex { break }
                    if line.count <= maxLine { try consume(line, unified: unified, at: offset, now: now, history: history) }
                    line.removeAll(keepingCapacity: true)
                    cursor += 1
                    offset = cursor
                    start = end + 1
                }
            }
            if !line.isEmpty, line.count <= maxLine {
                // Support a valid final record without a newline. Reparse on a later append.
                try consume(line, unified: unified, at: offset, now: now, history: history, final:true)
            }
            prefixDigest = offset == file.stamp.size ? hash.finalize() : nil
            stamp = file.stamp
        }
    }

    private(set) var partial = false
    private var logs = [URL: Log]()

    func sessions(home: URL, now: Date, history: HistoryBatch? = nil) -> [StreamedSession] {
        partial = false
        var keep = [URL: Log]()
        var transcripts = [String: State]()
        var inference = [String: State]()
        var hidden = Set<String>()
        for (folder, name) in [("sessions", "updates.jsonl"), ("logs", "unified.jsonl")] {
            let root = home.appendingPathComponent(folder, isDirectory: true)
            let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey]
            guard GrokFile.isDirectory(root), let files = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            let unified = folder == "logs"
            for case let url as URL in files {
                guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink == false else { continue }
                if values.isDirectory == true {
                    if files.level >= 12 { files.skipDescendants() }
                    continue
                }
                guard url.lastPathComponent == name, let file = GrokFile(url) else { continue }
                if history?.cancelled() == true { return [] }
                var log = history == nil ? logs.removeValue(forKey: url) ?? Log() : Log()
                do { try log.read(file, unified: unified, now: now, history: history) } catch { partial = true; continue }
                if !unified && log.offset > 0 && log.states.isEmpty && log.excludedIDs.isEmpty { partial = true }
                keep[url] = log
                hidden.formUnion(log.excludedIDs)
                let dir = url.deletingLastPathComponent()
                let summary = unified ? nil : GrokFile(dir.appendingPathComponent("summary.json"))?
                    .bytes(limit: 1_048_576).flatMap(GrokData.object)
                let workspace = dir.deletingLastPathComponent().lastPathComponent.removingPercentEncoding
                let archived = url.pathComponents.dropFirst(root.pathComponents.count).contains {
                    ["archive", "archived", "subagents", "subagent", "archived_sessions"].contains($0.lowercased())
                }
                for (id, var state) in log.states {
                    if archived || GrokData.excluded(summary ?? [:]) {
                        hidden.insert(id)
                        continue
                    }
                    if unified {
                        if state.updated > inference[id]?.updated ?? .distantPast { inference[id] = state }
                        continue
                    }
                    guard state.updated > transcripts[id]?.updated ?? .distantPast else { continue }
                    if let summary {
                        state.title = ["title", "generated_title", "session_summary"].compactMap {
                            CardContent.name(summary[$0] as? String)
                        }.first ?? state.title
                        state.cwd = GrokData.directory(summary["cwd"] ?? summary["working_dir"] ?? summary["workspace"]) ?? state.cwd
                        let read = GrokData.receipt(summary, turn: state.turn)
                        if read != .unknown {
                            state.read = read
                        }
                    }
                    state.cwd = state.cwd ?? GrokData.directory(workspace)
                    transcripts[id] = state
                }
            }
        }
        if let history {
            for (id, state) in transcripts where !hidden.contains(id) {
                guard let doc = state.history else { continue }
                state.flushHistory()
                history.emit(id, doc)
            }
            return []
        }
        logs = keep
        return Set(transcripts.keys).union(inference.keys).subtracting(hidden).compactMap { id in
            guard let state = transcripts[id] ?? inference[id] else { return nil }
            let cwd = state.cwd ?? inference[id]?.cwd ?? ""
            let fallback = transcripts[id] == nil ? "Grok · \(id.prefix(8))" : "Grok CLI"
            let request = state.firstRequest ?? CardContent.firstRequest(state.userText)
            let title = CardContent.name(state.title) ?? request ?? fallback
            let updated = max(state.updated, inference[id]?.updated ?? .distantPast)
            let stale = state.phase == .running && now.timeIntervalSince(updated) > 900
            let session = AgentSession(provider: .grok, id: id, client: .cli, title: GrokData.title(title), cwd: cwd,
                turnID: state.turn, phase: stale ? .unknown : state.phase.verifiedWait(since: state.requestedAt, now: now),
                message: state.message.trimmingCharacters(in: .whitespacesAndNewlines), read: state.read,
                started: state.started, updated: updated, prompt: state.userText)
            return StreamedSession(session, replies: state.replies)
        }
    }
}

extension UInt8 {
    var isGrokIDByte: Bool {
        (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self) || self == 45 || self == 95
    }
}
