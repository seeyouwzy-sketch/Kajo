import Darwin
import Foundation

/// A bounded in-memory projection. The cache never contains raw event records.
struct WorkBuddyTranscript {
    struct Tool {
        let activity: AgentActivity
        let started: Date
        let ended: Date?

        func progress(at now: Date) -> AgentProgress? {
            if let ended {
                // Most calls finish between two polls. Do not imply success or
                // keep claiming a completed operation is still running.
                return now.timeIntervalSince(ended) < 6 ? .recentTool(activity) : nil
            }
            return now.timeIntervalSince(started) < 900 ? .activity(activity) : nil
        }
    }

    struct Turn {
        var id: String?
        var prompt: String?
        var message = ""
        var tool: Tool?
        var questionAt: Date?
        var started: Date?
        var updated: Date?
    }

    // Only held during the reverse scan. Match results by both request and
    // call, then bind to the real user boundary before projecting any progress.
    private struct Tools {
        struct Key: Hashable { let request: String; let call: String }
        var ends = [Key: Date]()
        var latest = [String: Tool]()
        var assistant: (request: String, at: Date)?

        mutating func record(_ row: Object, request: String, at: Date) {
            guard !request.isEmpty, let call = row["callId"] as? String, !call.isEmpty else { return }
            let key = Key(request: request, call: call)
            if row["type"] as? String == "function_call_result" {
                ends[key] = max(ends[key] ?? at, at)
                return
            }
            guard latest[request] == nil else { return }
            let activity = AgentActivity.tool(row["name"] as? String)
            let end = ends[key]
            if let end, end < at { return }
            latest[request] = Tool(activity: activity, started: at, ended: end)
        }
    }

    private struct Stamp: Equatable {
        let inode: ino_t
        let size: off_t
        let modified: Int
        let nanos: Int
        let path: String
    }
    private(set) var invalid = false
    private var stamp: Stamp?
    private var turn = Turn()

    /// WorkBuddy flattens cwd into a single folder under projects. Its long
    /// names use a UTF-8 prefix and a base-36 DJB2 suffix.
    static func projectKey(_ cwd: String) -> String? {
        guard cwd.hasPrefix("/"), cwd.rangeOfCharacter(from: .controlCharacters) == nil,
              !cwd.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        let key = cwd.components(separatedBy: CharacterSet(charactersIn: "/\\:-"))
            .filter { !$0.isEmpty }.joined(separator: "-")
        guard !key.isEmpty, key != ".", key != ".." else { return nil }
        guard key.utf8.count > 255 else { return key }
        let hash = key.utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) }
        var prefix = ""
        for scalar in key.unicodeScalars {
            guard prefix.utf8.count + scalar.utf8.count <= 180 else { break }
            prefix.unicodeScalars.append(scalar)
        }
        return "\(prefix)-\(String(hash, radix: 36))"
    }

    mutating func read(home: URL, cwd: String, id: String) -> Turn {
        invalid = false
        guard let key = Self.projectKey(cwd), UUID(uuidString: id) != nil else { return Turn() }
        let path = home.appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true).appendingPathComponent(id + ".jsonl").path
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return Turn() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0 else { return Turn() }
        let current = Stamp(inode: info.st_ino, size: info.st_size, modified: info.st_mtimespec.tv_sec,
                            nanos: info.st_mtimespec.tv_nsec, path: path)
        if stamp == current { return turn }
        let latest: Turn
        do {latest = try Self.latest(file, size: info.st_size, id: id)}
        catch {
            invalid=true
            stamp=nil
            turn=Turn()
            return turn
        }
        stamp = current
        turn = latest
        return latest
    }

    // Scan backwards to the last real user message. Tool records can be large,
    // so do not parse an entire history on each poll or trust a partial first line.
    private static func latest(_ file: FileHandle, size: off_t, id: String) throws -> Turn {
        var turn = Turn()
        var tools = Tools()
        let lower = max(0, size - 2_097_152)
        var offset = size
        var partial = Data()
        var readingTail = true
        var newest = true
        while offset > lower {
            let count = Int(min(offset - lower, 65_536))
            offset -= off_t(count)
            try file.seek(toOffset: UInt64(offset))
            guard var data = try file.read(upToCount: count), data.count == count else {
                throw CocoaError(.fileReadUnknown)
            }
            data.append(partial)
            if offset > 0 {
                guard let newline = data.firstIndex(of: 10) else { partial = data; continue }
                partial = data.prefix(upTo: newline)
                data = data.dropFirst(newline + 1)
            }
            for line in data.split(separator: 10).reversed() {
                let final=readingTail && line.endIndex==data.endIndex
                guard let row=try AgentLogFormat.workBuddy(id).decode(Data(line),final:final) else {continue}
                // Current desktop builds omit conversationRequestId on this call.
                // Only the last complete record can establish an outstanding question.
                defer { newest = false }
                if newest, row["type"] as? String == "function_call",
                   row["name"] as? String == "AskUserQuestion",
                   let call = row["callId"] as? String, !call.isEmpty,
                   let raw = row["arguments"] as? String, raw.utf8.count <= 65536,
                   let args = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? Object,
                   let questions = args["questions"] as? [Object],
                   let q = questions.first?["question"] as? String, !q.isEmpty,
                   let ms = row["timestamp"] as? NSNumber {
                    turn.questionAt = WorkBuddyAdapter.timestamp(ms.doubleValue)
                }
                if consume(row, turn: &turn, tools: &tools) { return turn }
            }
            readingTail=false
        }
        return turn
    }

    static func history(home: URL, cwd: String, id: String, batch: HistoryBatch) {
        guard let key = projectKey(cwd), UUID(uuidString: id) != nil else { return }
        let path = home.appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true).appendingPathComponent(id + ".jsonl").path
        let doc = HistoryDocument()
        var turn = Turn(), tools = Tools()
        do {
            try HistoryLines.scan(path, document: doc, format: .workBuddy(id), cancelled: batch.cancelled) { row, index in
                _ = consume(row, turn:&turn, tools:&tools, history:doc, index:index)
            }
        } catch {return}
        batch.emit(id, doc)
    }

    private typealias Object = [String: Any]
    private static func consume(_ row: Object, turn: inout Turn, tools: inout Tools,
                                history: HistoryDocument? = nil, index: Int = 0) -> Bool {
        guard let kind = row["type"] as? String else {return false}
        let meta = row["providerData"] as? Object ?? [:]
        guard row["isMeta"] as? Bool != true,
              !["isMeta", "backgroundTaskNotification", "isCompactInternal", "isSummary",
                "isCompacted", "codebuddy.ai/referenceSnapshotContext"].contains(where: { meta[$0] as? Bool == true })
        else { return false }
        let at = (row["timestamp"] as? NSNumber).flatMap { WorkBuddyAdapter.timestamp($0.doubleValue) }
        let request = meta["conversationRequestId"] as? String
        if kind == "function_call" || kind == "function_call_result" {
            if history == nil, turn.message.isEmpty, let request, let at, row["role"] as? String != "user" {
                tools.record(row, request: request, at: at)
            }
            return false
        }
        guard kind == "message", let role = row["role"] as? String,
              role == "assistant" || role == "user" else { return false }
        let blocks = row["content"] as? [Object] ?? []
        if role == "user" {
            if history != nil { turn = Turn(); tools = Tools() }
            // Older records only have an event ID. Compare request IDs only
            // when both sides explicitly supply one.
            if let request, let reply = turn.id, request != reply {
                turn.message = ""
                turn.updated = nil
            }
            // Some user rows have only an event ID. A later assistant envelope
            // (even with no text) can corroborate the tool's request in this turn.
            var scope = request
            if scope == nil, let evidence = tools.assistant, let at, evidence.at >= at {
                scope = evidence.request
            }
            if history != nil, let request { tools.assistant = (request, at ?? .distantPast) }
            turn.id = request ?? (row["id"] as? String)
            turn.started = at
            turn.updated = turn.updated ?? at
            if let scope, let tool = tools.latest[scope], tool.activity != .processing,
               tool.started >= (turn.updated ?? .distantPast), tool.started >= (at ?? .distantPast) {
                turn.tool = tool
                turn.updated = tool.ended ?? tool.started
            }
            // Input also contains environment, identity, document and history
            // context. Only expose text inside the explicit user_query envelope.
            for block in blocks.reversed() where block["type"] as? String == "input_text" {
                guard let raw = block["text"] as? String,
                      let start = raw.range(of: "<user_query>", options: .backwards),
                      let end = raw.range(of: "</user_query>", range: start.upperBound..<raw.endIndex) else { continue }
                let prompt = CardContent.request(String(raw[start.upperBound..<end.lowerBound]), full: history != nil)
                if let history {
                    let key = turn.id ?? "input-\(index)"
                    turn.id = key
                    history.add(key, question: prompt, at: at)
                }
                if !prompt.isEmpty { turn.prompt = prompt }
                break
            }
            return true
        }
        guard turn.message.isEmpty, let status = row["status"] as? String,
              ["completed", "in_progress", "streaming"].contains(status) else { return false }
        if history == nil, tools.assistant == nil, let request, let at { tools.assistant = (request, at) }
        let text = blocks.compactMap { block -> String? in
            guard block["type"] as? String == "output_text" else { return nil }
            return block["text"] as? String
        }.joined(separator: "\n")
        let visible = sanitizeVisibleText(text)
        if let history {
            // Legacy inputs have an event ID only. The first assistant request
            // identifies this boundary. Later foreign requests stay separate.
            if let request, turn.id != nil, tools.assistant == nil {
                tools.assistant = (request, at ?? .distantPast)
            }
            let key = request == nil || request == tools.assistant?.request ? turn.id ?? request : request
            history.add(key ?? "message-\(index)", reply: visible, at: at)
            return false
        }
        if !visible.isEmpty {
            turn.id = request
            turn.message = String(visible.prefix(4096))
            turn.updated = at
        }
        return false
    }
}
