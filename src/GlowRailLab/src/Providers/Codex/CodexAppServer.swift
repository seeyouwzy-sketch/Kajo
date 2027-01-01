import Foundation

// One reader per poller/search. No resume, subscribe, write or start-server calls.
// Scope every enumeration to the current account before following a thread ID.
final class CodexAppServer {
    typealias Object = [String: Any]
    typealias Request = CodexTUI.Request
    private let home: URL
    private let injected: Request?
    private var socket: CodexControlSocket?
    private(set) var received = 0
    private var metadata = [String: Object]()
    private var parentsWithChildren = [String: Bool]()
    private var rescan = Date.distantPast
    // Even a rejected list entry must not be re-imported from a stale SQLite snapshot.
    private(set) var listed = Set<String>()
    private(set) var visible = Set<String>()
    private(set) var active = Set<String>()
    private(set) var partial = false
    private(set) var projects = [String: ProjectRoot]()
    private var projectRefresh = Date.distantPast

    init(home: URL, request: Request? = nil) {
        self.home = home
        injected = request
    }

    func historyReaders(count: Int) -> [CodexAppServer] {
        // Sandbox fixtures and single-session hovers stay serial. Never share a
        // socket or cursor between search workers.
        guard injected == nil, count > 3 else { return [self] }
        return (0..<4).map { _ in CodexAppServer(home: home) }
    }

    func finish() { socket = nil }
    func invalidate() {
        // SessionStart may attach a child to an otherwise idle parent.
        rescan = .distantPast
    }

    func read(_ method: String, _ params: Object) throws -> Object {
        guard
            [
                "thread/list", "thread/read", "thread/turns/list", "thread/items/list", "thread/queue/list",
                "project/list", "account/rateLimits/read",
            ].contains(method)
        else {
            throw SourceIssue.incompatible
        }
        if let injected { return try injected(method, params) }
        // Reconnect within the transport's byte/time budget for long histories.
        if socket?.needsRenewal != false {
            let next = try CodexControlSocket(home: home, desktop: true, timeout: 2)
            _ = try next.call(
                "initialize",
                [
                    "clientInfo": ["name": "kajo-reader", "version": "1"],
                    "capabilities": ["experimentalApi": true, "requestAttestation": false],
                ])
            try next.send(["method": "initialized", "params": Object()])
            socket = next
        }
        guard let socket else { throw SourceIssue.unavailable }
        let initial = socket.received
        defer { received += socket.received - initial }
        do { return try socket.call(method, params) } catch is CodexControlSocket.OversizedFrame {
            // Only retry idempotent reads. Do not raise the socket's frame cap
            // or discard the cursor when a page contains large inline items.
            self.socket = nil
            guard method == "thread/items/list" || method == "thread/list",
                let limit = params["limit"] as? Int, limit > 1
            else { throw SourceIssue.partial }
            var smaller = params
            smaller["limit"] = max(1, limit / 4)
            return try read(method, smaller)
        } catch is CodexControlSocket.UnsupportedParameters {
            // Some builds accept the stable pager but lack output/image deferral.
            guard method == "thread/items/list",params["deferImages"] != nil else { throw SourceIssue.partial }
            var stable=params
            stable.removeValue(forKey:"deferImages")
            stable.removeValue(forKey:"deferOutput")
            return try read(method,stable)
        } catch {
            self.socket = nil
            throw error
        }
    }

    func pages(
        _ method: String, _ params: Object, cancelled: () -> Bool = { false },
        consume: (Object, [Object]) throws -> Void
    ) throws {
        var args = params
        var cursors = Set<String>()
        while !cancelled() {
            let page = try read(method, args)
            guard let rows = page["data"] as? [Object] else { throw SourceIssue.incompatible }
            try consume(page, rows)
            guard let next = page["nextCursor"], !(next is NSNull) else { return }
            guard let cursor = next as? String, !cursor.isEmpty, cursors.insert(cursor).inserted,
                cursors.count <= 4096
            else { throw SourceIssue.incompatible }
            args["cursor"] = cursor
        }
        throw CancellationError()
    }

    static let filters: Object = [
        "limit": 60, "modelProviders": [String](), "useStateDbOnly": true,
        "sourceKinds": ["cli", "vscode", "exec", "appServer", "unknown"], "currentAccountOnly": true,
    ]

    // A positive ownership check for a click or a hover. A successful empty
    // response is authoritative. Never use a different account as a fallback.
    func current(_ id: String) throws -> Object? {
        var args = Self.filters
        args["includedThreadIds"] = [id]
        let page = try read("thread/list", args)
        guard let data = page["data"] as? [Object] else { throw SourceIssue.incompatible }
        guard data.count == 1, let row = data.first, row["id"] as? String == id else { return nil }
        return try resolve(row, id: id)
    }

    private func resolve(_ original: Object, id: String) throws -> Object? {
        guard !CodexSessionAdmission.disqualified(original) else {
            metadata[id] = nil
            return nil
        }
        var row = original
        let needsSource = !(row["threadSource"] is String)
        let needsDisplay = !(row["originator"] is String) || !(row["name"] is String)
        if needsSource || needsDisplay {
            let info: Object
            // Creation source is immutable per thread. Retry unknown evidence
            // on revision changes, and keep display fields revision-scoped.
            if let known = metadata[id],
               (!needsDisplay && known["threadSource"] is String
                || known["updatedAt"] as? Int == row["updatedAt"] as? Int) {
                info = known
            } else {
                guard let detail = try read("thread/read", ["threadId": id, "includeTurns": false])["thread"] as? Object,
                    detail["id"] as? String == id
                else { throw SourceIssue.incompatible }
                info = detail.filter { ["name", "originator", "updatedAt", "threadSource", "source",
                                        "ephemeral", "parentThreadId", "archived"].contains($0.key) }
                metadata[id] = info
            }
            guard !CodexSessionAdmission.disqualified(info) else { return nil }
            for key in ["originator", "name", "threadSource"] where !(row[key] is String) {
                row[key] = info[key]
            }
        }
        guard CodexSessionAdmission.userCreated(row["threadSource"] as? String) else { return nil }
        return row
    }

    func list(managers: [String: Set<String>]) throws -> [CodexRecord] {
        var byID = [String: Object]()
        var receipts = Object()
        var loaded = Set<String>()
        partial = false
        func collect(_ page: Object, _ items: [Object]) throws {
            let states = page["readStates"] as? Object
            for item in items {
                guard let id = item["id"] as? String, UUID(uuidString: id) != nil else {
                    throw SourceIssue.incompatible
                }
                byID[id] = item
                receipts[id] = states?[id]
                if (item["status"] as? Object)?["type"] as? String == "active" { loaded.insert(id) }
            }
        }
        try pages("thread/list", Self.filters, consume: collect)
        let parents = byID.keys.sorted()
        let full = Date() >= rescan
        var nextChildren = [String: Bool]()
        // Attached desktop conversations are omitted from ordinary listings. Probe
        // on discovery and periodically, and revalidate known parents on every poll.
        for parent in parents {
            if !full, parentsWithChildren[parent] == false, !loaded.contains(parent) {
                nextChildren[parent] = false
                continue
            }
            var args = Self.filters
            args["attachedToThreadId"] = parent
            var hasChildren = false
            do {
                try pages("thread/list", args) { page, items in
                    guard items.allSatisfy({ $0["attachedToThreadId"] as? String == parent }) else {
                        throw SourceIssue.incompatible
                    }
                    if !items.isEmpty { hasChildren = true }
                    try collect(page, items)
                }
                nextChildren[parent] = hasChildren
            } catch {
                // Older servers may support only the main list.
                partial = true
                break
            }
        }
        if full { rescan = Date().addingTimeInterval(30) }
        parentsWithChildren = nextChildren
        listed = Set(byID.keys)
        metadata = metadata.filter { byID[$0.key] != nil }
        var records = [CodexRecord]()
        for (id, raw) in byID {
            let row: Object
            do {
                guard let resolved = try resolve(raw, id: id) else { continue }
                row = resolved
            } catch {
                partial = true
                continue
            }
            let source = (row["source"] as? String ?? "").lowercased()
            let origin = (row["originator"] as? String ?? "").lowercased()
            let native = ["codex desktop", "codex_work_desktop"].contains(origin)
            let managed = ["kettu", "orca"].contains(origin) && managers[id.lowercased()]?.contains(origin) == true
            let client: AgentClient
            if origin == "codex-tui" || source == "cli" || source == "exec" {
                client = .cli
            } else if native || managed {
                client = .desktop
            } else {
                continue
            }
            guard let timestamp = (row["updatedAt"] as? NSNumber)?.doubleValue, timestamp.isFinite else {
                partial = true
                continue
            }
            let name =
                CardContent.sessionTitle(row["name"] as? String) ?? CardContent.firstRequest(row["preview"] as? String)
                ?? ""
            let receipt = receipts[id] as? Object
            var mark: ReadState = .unknown
            if receipt?["revision"] is String {
                if receipt?["firstUnread"] is NSNull {
                    mark = .read
                } else if let pos = receipt?["firstUnread"] as? Object,
                    ["turn", "threadStart"].contains(pos["type"] as? String ?? "")
                {
                    mark = .unread
                }
            }
            let path = home.appendingPathComponent("sessions")
            var file = path.appendingPathComponent(id + ".jsonl")
            if let rawPath = row["path"] as? String, rawPath.hasPrefix("/") {
                let url = URL(fileURLWithPath: rawPath).standardizedFileURL
                if url.path.hasPrefix(path.path + "/"), url.lastPathComponent.hasSuffix(id + ".jsonl") { file = url }
            }
            let desktop =
                native && source == "vscode" && !(row["attachedToThreadId"] is String)
            records.append(
                CodexRecord(
                    id: id, client: client, title: name, cwd: row["cwd"] as? String ?? "",
                    rollout: file, updated: Date(timeIntervalSince1970: timestamp), firstUnread: nil,
                    lastPublished: nil,
                    nativeDesktop: desktop, projectID: row["projectId"] as? String, apiRead: mark,
                    revision: receipt?["revision"] as? String))
        }
        visible = Set(records.map(\.id))
        active = loaded.intersection(visible)
        if records.contains(where: { $0.projectID != nil }), Date() >= projectRefresh {
            var roots = [String: ProjectRoot]()
            do {
                try pages("project/list", ["limit": 80]) { _, items in
                    for item in items {
                        guard let id = item["id"] as? String, let paths = item["roots"] as? [Object], paths.count == 1,
                            let root = ProjectRoot(paths[0]["path"] as? String, name: item["name"] as? String)
                        else { continue }
                        roots[id] = root
                    }
                }
                projectRefresh = Date().addingTimeInterval(3)
            } catch {
                roots.removeAll()
                projectRefresh = .distantPast
            }
            projects = roots
        }
        return records.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
    }

    func queued(_ questions: CodexQuestions, thread: String, now: Date) throws -> CodexQuestions {
        var result = questions
        try pages("thread/queue/list", ["threadId": thread, "limit": 100]) { _, items in
            for entry in items {
                for field in entry["input"] as? [Object] ?? [] where field["type"] as? String == "text" {
                    if let text = field["text"] as? String { result.answer(text, at: now, queued: true) }
                }
            }
        }
        return result
    }
}
