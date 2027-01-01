import Foundation
import Darwin

struct MiniMaxFiles {
    let home: URL

    init(home: URL) {
        // macOS temp directories use these system aliases. Do not resolve arbitrary links.
        let path = home.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            self.home = URL(fileURLWithPath: "/private" + path, isDirectory: true)
        } else {
            self.home = home
        }
    }

    enum FileStatus { case regular, missing, unsafe }

    func fileStatus(_ path: String) -> FileStatus {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unsafe }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return .unsafe }
        return .regular
    }

    private func children(_ dir: URL) -> [URL] {
        let fd = Darwin.open(dir.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return [] }
        guard let stream = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(stream) }
        var result = [URL]()
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if MiniMaxAdapter.validID(name) {
                result.append(dir.appendingPathComponent(name, isDirectory: true))
            }
        }
        return result
    }

    private func tail(_ url: URL, limit: Int = 2_097_152) -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
        let offset = max(0, info.st_size - off_t(limit))
        do {
            try file.seek(toOffset: UInt64(offset))
            guard let data = try file.read(upToCount: limit) else { return nil }
            if offset == 0 { return data }
            guard let newline = data.firstIndex(of: 10) else { return nil }
            return data.dropFirst(newline + 1)
        } catch { return nil }
    }

    typealias Object = [String: Any]

    private func json(_ data: Data?) -> Object? {
        guard let data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? Object
    }

    private func date(_ value: Any?) -> Date? {
        MiniMaxRecord.date((value as? NSNumber)?.stringValue ?? value as? String)
    }

    private func header(_ directory: URL, expectedID: String?, indexed: Bool) -> MiniMaxRecord? {
        let url=directory.appendingPathComponent("manifest.json")
        let manifest:Object
        if fileStatus(url.path) == .missing {
            manifest=[:]
        } else {
            guard let fields=json(tail(url,limit:65_536)),
                  AgentLogFormat.strings(fields,["sessionId","source","visibility","status","parentSessionId","parent_session_id"]),
                  fields["sessionId"] == nil || AgentLogFormat.text(fields["sessionId"]) != nil
            else {return nil}
            manifest=fields
        }
        // A directory name can only substitute for an ID authorized by a healthy index.
        guard let id = manifest["sessionId"] as? String ?? (indexed ? expectedID : nil),
              MiniMaxAdapter.validID(id), expectedID == nil || expectedID == id else { return nil }
        var item = MiniMaxRecord(id: id)
        item.checkpoint = date(manifest["updatedAtMs"]) ?? date(manifest["createdAtMs"]) ?? .distantPast
        let kinds = ["sessionKind", "sessionType", "purposeKind", "origin", "sessionOrigin",
                     "session_kind", "session_type", "purpose_kind"]
        let archived = (manifest["archived"] as? NSNumber)?.stringValue ?? manifest["archived"] as? String
        item.hidden = MiniMaxRecord.excluded(archived: archived, visibility: manifest["visibility"] as? String,
            parent: manifest["parentSessionId"] as? String ?? manifest["parent_session_id"] as? String,
            kinds: kinds.map { manifest[$0] as? String })
        item.title = manifest["title"] as? String ?? ""
        if manifest["source"] as? String == "cli" { item.client = .cli }
        item.phase = MiniMaxRecord.phase(manifest["status"] as? String)
        return item
    }

    private func history(_ directory: URL, header: MiniMaxRecord) throws -> MiniMaxRecord {
        var item = header
        if let data = tail(directory.appendingPathComponent("messages.jsonl")) {
            for line in data.split(separator: 10) {
                guard let row=try AgentLogFormat.miniMax.decode(Data(line),final:line.endIndex==data.endIndex),
                      let message = row["message"] as? Object,
                      let role = message["role"] as? String, ["assistant", "user", "toolResult"].contains(role),
                      let time = date(message["timestamp"]) else { continue }
                let turn = row["turn_id"] as? String
                if role == "assistant" || role == "user" {
                    let blocks = message["content"] as? [Object] ?? []
                    let text = message["content"] as? String ?? blocks.compactMap {
                        $0["type"] as? String == "text" ? $0["text"] as? String : nil
                    }.joined(separator: "\n")
                    if role == "user" {
                        item.quotaTurns.append(QuotaTurn(turn, at: time))
                        item.event(.running, at: time, turnID: turn, startsTurn: true, userText: text)
                    } else {
                        item.event(MiniMaxRecord.phase(message["stopReason"] as? String), at: time, turnID: turn, text: text)
                    }
                } else {
                    item.event(.running, at: time, turnID: turn)
                }
            }
        }
        return item
    }

    @discardableResult
    func loadHistories(into records: inout [String: MiniMaxRecord], indexed: Bool, managed: Set<String>,
                       onCLI: ((String, URL) -> Void)? = nil) -> Bool {
        var valid=true
        let legacy = home.appendingPathComponent("sessions")
        let base = home.appendingPathComponent("v2/sessions")
        if indexed {
            func authorized(_ directory: URL, id: String) -> MiniMaxRecord? {
                guard let entry = header(directory, expectedID: id, indexed: true), !entry.hidden else { return nil }
                guard let log=try? history(directory,header:entry) else {valid=false;return nil}
                return log.activity == nil ? nil : log
            }
            // The index owns visibility. Never walk workspace, follow manifest paths or
            // reintroduce an orphaned history from a deleted session.
            for (id, var item) in records where !item.hidden && item.message.isEmpty {
                let components = item.history?.components(separatedBy: "/") ?? []
                var fallback: MiniMaxRecord?
                if components.count == 4 && components.allSatisfy(MiniMaxAdapter.validID) {
                    fallback = authorized(components.reduce(base) { $0.appendingPathComponent($1) }, id: id)
                }
                if fallback == nil { fallback = authorized(legacy.appendingPathComponent(id), id: id) }
                guard let log = fallback, !log.hidden, item.turn == nil || item.turn == log.turn else { continue }
                item.prompt = item.prompt ?? log.prompt
                if item.quotaTurns.isEmpty { item.quotaTurns = log.quotaTurns }
                item.firstPrompt = item.firstPrompt ?? log.firstPrompt
                item.message = log.message
                item.messageAt = log.messageAt
                if log.client == .cli { item.client = .cli }
                if item.activity == nil { item.activity = log.activity }
                if item.turn == nil { item.turn = log.turn; item.started = log.started }
                if item.phase == .unknown { item.phase = log.phase; item.requestedAt = log.requestedAt }
                records[id] = item
            }
        }

        // Resolve ownership across copies before reading any unindexed message body.
        // Hidden/managed evidence wins even when an older CLI copy has a newer mtime.
        var blocked = managed
        var candidates = [(URL, MiniMaxRecord)]()
        func consider(_ dir: URL, expectedID: String?) {
            guard let entry = header(dir, expectedID: expectedID, indexed: false) else { return }
            if entry.hidden || entry.client != .cli { blocked.insert(entry.id) }
            else { candidates.append((dir, entry)) }
        }
        for dir in children(legacy) where records[dir.lastPathComponent] == nil {
            consider(dir, expectedID: dir.lastPathComponent)
        }
        if !indexed {
            var dates = [base]
            for length in [4, 2, 2] {
                dates = dates.flatMap(children).filter {
                    let name = $0.lastPathComponent
                    return name.count == length && name.allSatisfy(\.isNumber)
                }
            }
            for dir in dates.flatMap(children) { consider(dir, expectedID: nil) }
        }
        for (dir, entry) in candidates where !blocked.contains(entry.id) {
            guard let record=try? history(dir,header:entry) else {valid=false;continue}
            if let old = records[record.id], old.checkpoint > record.checkpoint ||
                (old.checkpoint == record.checkpoint && (old.activity ?? .distantPast) >= (record.activity ?? .distantPast)) { continue }
            records[record.id] = record
            onCLI?(record.id, dir)
        }
        return valid
    }
}

extension MiniMaxFiles {
    func supplement(_ item: MiniMaxRecord, document: HistoryDocument, batch: HistoryBatch, cli: URL? = nil) {
        let parts = item.history?.components(separatedBy: "/") ?? []
        var choices = [home.appendingPathComponent("sessions").appendingPathComponent(item.id)]
        if parts.count == 4 && parts.allSatisfy(MiniMaxAdapter.validID) {
            choices.insert(parts.reduce(home.appendingPathComponent("v2/sessions")) { $0.appendingPathComponent($1) }, at: 0)
        }
        if let cli { choices = [cli] }
        let databaseKeys = Set(document.turns.map(\.key))
        for dir in choices {
            let path = dir.appendingPathComponent("messages.jsonl").path
            guard let manifest = header(dir, expectedID: item.id, indexed: cli == nil), !manifest.hidden,
                  fileStatus(path) == .regular else { continue }
            // Some MiniMax envelopes contain large media parts. Keep only
            // allowlisted text blocks, with a firm per-record bound.
            var pending = [(String,String?,String?,Date)]()
            var fragments=false
            do {
                try HistoryLines.scan(path, document: document, format: .miniMax, maxRecord: 16 << 20,
                                      cancelled:batch.cancelled) { row,index in
                guard let msg = row["message"] as? Object,
                      let role = msg["role"] as? String, role == "user" || role == "assistant",
                      let time = date(msg["timestamp"]), row["source"] as? String != "subagent-lifecycle" else { return }
                let key = row["turn_id"] as? String
                if !databaseKeys.isEmpty {
                    guard role == "user", let key, databaseKeys.contains(key) else { return }
                }
                let blocks = msg["content"] as? [Object] ?? []
                let raw = msg["content"] as? String ?? blocks.compactMap {
                    $0["type"] as? String == "text" ? $0["text"] as? String : nil
                }.joined(separator: "\n")
                let text = MiniMaxVisibleText.extract(raw, full: true)
                if key == nil {fragments=true}
                pending.append((key ?? "file-\(index)",role=="user" ? text:nil,role=="assistant" ? text:nil,time))
                }
            } catch {document.partial=true;return}
            guard !batch.cancelled() else{return}
            document.fragments = document.fragments || fragments
            for (key,q,a,t) in pending { document.add(key,question:q,reply:a,at:t) }
            if !document.turns.isEmpty { return }
        }
    }
}
